import AppKit
import ApplicationServices
import ScreenCaptureKit
import VideoToolbox

struct CapturedGameImage {
    let image: CGImage
    let time: ContinuousClock.Instant
    var previousCapture: ContinuousClock.Instant?
}

// Keep one window-only stream open during a run. Never carry a buffered frame
// across a reward input or a reconnection.
private final class WindowFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    private let lock = NSLock()
    private var latest: CMSampleBuffer?
    private var failure: Error?
    private let observations: AsyncStream<CapturedGameImage>.Continuation?
    // Screen samples are delivered on a serial queue.
    private var previousCapture: ContinuousClock.Instant?

    init(observations: AsyncStream<CapturedGameImage>.Continuation?) {
        self.observations = observations
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { failure = error; latest = nil }
        observations?.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = metadata.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue, sample.imageBuffer != nil else { return }
        lock.withLock { latest = sample }
        guard let observations, var frame = capturedImage(sample) else { return }
        frame.previousCapture = previousCapture
        previousCapture = frame.time
        observations.yield(frame)
    }

    private func capturedImage(_ sample: CMSampleBuffer) -> CapturedGameImage? {
        let age = CMClockGetTime(CMClockGetHostTimeClock()) - sample.presentationTimeStamp
        guard age.isNumeric, age.seconds.isFinite, age.seconds >= 0, age.seconds < 60,
              let buffer = sample.imageBuffer else { return nil }
        let time = ContinuousClock.now - .seconds(age.seconds)
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image else {
            return nil
        }
        return CapturedGameImage(image: image, time: time)
    }

    func nextImage() async throws -> CapturedGameImage? {
        let requested = CMClockGetTime(CMClockGetHostTimeClock())
        let deadline = ContinuousClock.now + .milliseconds(600)
        repeat {
            try Task.checkCancellation()
            let sample: CMSampleBuffer? = try lock.withLock {
                if let failure { throw failure }
                guard let latest, latest.presentationTimeStamp >= requested else { return nil }
                self.latest = nil
                return latest
            }
            if let sample { return capturedImage(sample) }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return nil
    }
}

enum TreasureAction: Equatable {
    case card(Int), pointer(CGPoint), reroll, confirm, cancel, unavailable

    static func key(_ code: Int64) -> TreasureAction? {
        switch code {
        case 18, 83: .card(1)
        case 19, 84: .card(2)
        case 20, 85: .card(3)
        case 15: .reroll
        case 36, 76: .confirm
        case 53: .cancel
        default: nil
        }
    }

    static func click(at point: CGPoint) -> TreasureAction? {
        if let slot = Recognition.treasureSlot(at: point) { return .card(slot) }
        if CGRect(x: 2020, y: 1735, width: 535, height: 149).contains(point) { return .reroll }
        return nil
    }
}

@MainActor
final class GameWindow: RunMovementInput {
    private let window: SCWindow
    private let filter: SCContentFilter
    private let config: SCStreamConfiguration
    private var capture: (stream: SCStream, frames: WindowFrames)?
    private var observations: AsyncStream<CapturedGameImage>.Continuation?
    private var heldMovement: Set<CGKeyCode> = []
    private var turnPlan: (direction: CircleDirection, interval: Duration, turnFor: Duration?)?
    private var movementTask: Task<Void, Never>?
    private var lastMovementFocus = false
    private var treasureTap: CFMachPort?
    private var onTreasureCard: ((TreasureAction) -> Void)?
    private var topFraction: CGFloat?

    private let application: NSRunningApplication
    private var focused: Bool { NSWorkspace.shared.frontmostApplication == application }
    private(set) var steering: Circle.Steering?

    var pid: pid_t { application.processIdentifier }
    var isRunning: Bool { !application.isTerminated }

    static func connect(pid preferredPID: pid_t? = nil) async throws -> GameWindow {
        let available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = available.windows.filter({ window in
            let app = nameKey(window.owningApplication?.applicationName ?? "")
            let title = nameKey(window.title ?? "")
            if let preferredPID, window.owningApplication?.processID != preferredPID { return false }
            return window.windowLayer == 0 && window.frame.width >= 800 && window.frame.height >= 480 &&
                (app == "azerothsurvivors" || title == "azerothsurvivors")
        }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            throw CompanionError.message("Open the Azeroth Survivors game window first.")
        }
        guard let pid = window.owningApplication?.processID,
              let application = NSRunningApplication(processIdentifier: pid) else {
            throw CompanionError.message("The game closed. Reopen it and try again.")
        }
        return GameWindow(window, application: application)
    }

    private init(_ window: SCWindow, application: NSRunningApplication) {
        self.window = window
        self.application = application
        filter = SCContentFilter(desktopIndependentWindow: window)
        config = SCStreamConfiguration()
        config.width = min(3360, Int(window.frame.width * CGFloat(filter.pointPixelScale)))
        config.height = Int(window.frame.height * CGFloat(config.width) / window.frame.width)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
    }

    func stopCapture() {
        observations?.finish()
        observations = nil
        capture?.stream.stopCapture(completionHandler: nil)
        capture = nil
    }

    func observeCapture() -> AsyncStream<CapturedGameImage> {
        let (stream, continuation) = AsyncStream.makeStream(of: CapturedGameImage.self, bufferingPolicy: .bufferingNewest(1))
        observations = continuation
        return stream
    }

    func runFrame() async throws -> GameFrame { try await timedRunFrame().frame }

    func timedRunFrame() async throws -> (frame: GameFrame, time: ContinuousClock.Instant) {
        if capture == nil {
            let frames = WindowFrames(observations: observations)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 8)
            let stream = SCStream(filter: filter, configuration: config, delegate: frames)
            try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: .init(label: "companion.frames"))
            capture = (stream, frames)
            try await stream.startCapture()
        }
        if let sample = try await capture?.frames.nextImage() {
            return (makeFrame(sample.image), sample.time)
        }
        // Static dialogs can generate only idle notifications. Take a fresh
        // snapshot rather than reusing the last frame from before the dialog.
        let start = ContinuousClock.now
        return (try await shot(), start)
    }

    func shot() async throws -> GameFrame {
        try Task.checkCancellation()
        let frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        return makeFrame(frame)
    }

    private func makeFrame(_ frame: CGImage) -> GameFrame {
        let result = GameFrame(frame)
        topFraction = CGFloat(result.top) / CGFloat(frame.height)
        return result
    }

    // Observe only Treasure actions for this game while an offer is open.
    func watchTreasure(_ selected: @escaping (TreasureAction) -> Void) -> Bool {
        stopWatchingTreasure()
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) |
                   (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
        guard let tap = CGEvent.tapCreateForPid(pid: pid, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    MainActor.assumeIsolated {
                        let window = Unmanaged<GameWindow>.fromOpaque(context).takeUnretainedValue()
                        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                            window.onTreasureCard?(.unavailable)
                        } else if type == .keyDown || type == .leftMouseDown {
                            window.observeTreasure(type, event)
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        onTreasureCard = selected
        treasureTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        return true
    }

    func stopWatchingTreasure() {
        if let treasureTap { CFMachPortInvalidate(treasureTap) }
        treasureTap = nil
        onTreasureCard = nil
    }

    private func observeTreasure(_ type: CGEventType, _ event: CGEvent) {
        guard focused, event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier),
              event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty else { return }
        if type == .keyDown {
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
            if let action = TreasureAction.key(event.getIntegerValueField(.keyboardEventKeycode)) {
                onTreasureCard?(action)
            }
        } else if let topFraction,
                  let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window.windowID) as? [[String: Any]],
                  let bounds = info.first?[kCGWindowBounds as String] as? [String: Any],
                  let live = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  live.contains(event.location) {
            let x = (event.location.x - live.minX) / live.width * GameFrame.scale.width
            let y = ((event.location.y - live.minY) / live.height - topFraction) /
                (1 - topFraction) * GameFrame.scale.height + GameFrame.chrome
            onTreasureCard?(.pointer(CGPoint(x: x, y: y)))
        }
    }

    func waitForFocus() async throws {
        try Task.checkCancellation()
        if !focused { application.activate() }
        for _ in 0..<60 {
            if focused { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw CompanionError.message("Switch to the game within 15 seconds and try again.")
    }

    private func checkInput() throws {
        try Task.checkCancellation()
        guard !application.isTerminated else { throw CompanionError.message("The game closed.") }
        guard CGPreflightPostEventAccess() else {
            throw CompanionError.message("macOS is blocking input events for the companion.")
        }
    }

    func tap(_ key: CGKeyCode) throws {
        try checkInput()
        send(key, down: true)
        send(key, down: false)
    }

    func steer(_ direction: CircleDirection, turnInterval: Duration, mode: Circle.Steering) throws {
        try steer(direction, turnInterval: turnInterval, mode: mode, onJump: nil)
    }

    func steer(_ direction: CircleDirection, turnInterval: Duration, mode: Circle.Steering,
               turnFor: Duration? = nil, onJump: (() -> Void)?) throws {
        try checkInput()
        // A game window can clear held keys when keyboard focus changes.
        let hasFocus = focused
        if lastMovementFocus != hasFocus {
            for key in heldMovement where key != CircleKey.jump.rawValue { send(key, down: true) }
        }
        lastMovementFocus = hasFocus
        guard steering != .quarterTurn else { return }
        let changed = turnPlan?.direction != direction || turnPlan?.interval != turnInterval || turnPlan?.turnFor != turnFor
        guard steering != mode || (mode == .circle && changed) else { return }
        movementTask?.cancel()
        movementTask = nil
        for key in [CircleKey.turnLeft, .turnRight] where heldMovement.contains(key.rawValue) {
            releaseMovement(key)
        }
        turnPlan = (direction, turnInterval, turnFor)
        if !heldMovement.contains(CircleKey.forward.rawValue) { pressMovement(.forward) }
        steering = mode
        if mode == .forward { return }
        if mode == .quarterTurn || turnFor != nil {
            pressMovement(direction.turnKey)
        }
        movementTask = Task {
            do {
                let clock = ContinuousClock()
                if mode == .quarterTurn || turnFor != nil {
                    try await clock.sleep(for: turnFor ?? Circle.quarterTurnDuration)
                    try checkInput()
                    releaseMovement(direction.turnKey)
                    if let onJump {
                        pressMovement(.jump)
                        onJump()
                        try await clock.sleep(for: .milliseconds(70))
                        try checkInput()
                        releaseMovement(.jump)
                    }
                    steering = .forward
                    movementTask = nil
                    return
                }
                var nextTurn = clock.now + turnInterval
                while true {
                    try await clock.sleep(until: nextTurn)
                    try checkInput()
                    pressMovement(direction.turnKey)
                    // Keep the key down long enough for the game's next input frame.
                    try await clock.sleep(for: .milliseconds(70))
                    try checkInput()
                    releaseMovement(direction.turnKey)
                    nextTurn += turnInterval
                    if nextTurn <= clock.now { nextTurn = clock.now + turnInterval }
                }
            } catch {
                if !Task.isCancelled { releaseMovement() }
            }
        }
    }

    func beginDodge(_ direction: CircleDirection) throws {
        try checkInput()
        releaseMovement()
        lastMovementFocus = focused
        pressMovement(.forward)
        pressMovement(direction.turnKey)
    }

    func straightenDodge(_ direction: CircleDirection) throws {
        try checkInput()
        releaseMovement(direction.turnKey)
    }

    func releaseMovement() {
        movementTask?.cancel()
        movementTask = nil
        steering = nil
        for key in heldMovement { send(key, down: false) }
        heldMovement.removeAll()
    }

    private func pressMovement(_ key: CircleKey) {
        heldMovement.insert(key.rawValue)
        send(key.rawValue, down: true)
    }

    private func releaseMovement(_ key: CircleKey) {
        heldMovement.remove(key.rawValue)
        send(key.rawValue, down: false)
    }

    private func send(_ key: CGKeyCode, down: Bool) {
        guard !application.isTerminated,
              let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return }
        event.flags = []
        event.postToPid(application.processIdentifier)
    }

    func mouse(_ point: CGPoint, in frame: GameFrame, click: Bool) throws {
        try checkInput()
        guard focused else { throw CompanionError.message("Game lost focus. Restart the catalog scan.") }
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window.windowID) as? [[String: Any]],
              let bounds = info.first?[kCGWindowBounds as String] as? [String: Any],
              let liveFrame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              abs(liveFrame.width - window.frame.width) < 2, abs(liveFrame.height - window.frame.height) < 2 else {
            throw CompanionError.message("Game window size changed. Restart the scan.")
        }
        let pixel = frame.pixel(point)
        let target = CGPoint(x: liveFrame.minX + pixel.x / CGFloat(frame.image.width) * liveFrame.width,
                             y: liveFrame.minY + pixel.y / CGFloat(frame.image.height) * liveFrame.height)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        if click {
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: target, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: target, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
    }
}
