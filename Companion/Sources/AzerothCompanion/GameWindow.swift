import AppKit
import ApplicationServices
import ScreenCaptureKit

@MainActor
final class GameWindow {
    private let window: SCWindow
    private let filter: SCContentFilter
    private let config: SCStreamConfiguration
    private var heldMovement: Set<CGKeyCode> = []
    private var movementTask: Task<Void, Never>?
    private var lastMovementFocus = false

    private let application: NSRunningApplication
    private var focused: Bool { NSWorkspace.shared.frontmostApplication == application }
    private(set) var steering: Circle.Steering?

    static func connect() async throws -> GameWindow {
        let available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = available.windows.filter({ window in
            let app = nameKey(window.owningApplication?.applicationName ?? "")
            let title = nameKey(window.title ?? "")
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

    func shot() async throws -> GameFrame {
        try Task.checkCancellation()
        let frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        return GameFrame(frame)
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
        try checkInput()
        // A game window can clear held keys when keyboard focus changes.
        let hasFocus = focused
        if lastMovementFocus != hasFocus {
            for key in heldMovement { send(key, down: true) }
        }
        lastMovementFocus = hasFocus
        guard steering != .quarterTurn, steering != mode else { return }
        movementTask?.cancel()
        movementTask = nil
        if !heldMovement.contains(CircleKey.forward.rawValue) { pressMovement(.forward) }
        steering = mode
        if mode == .forward {
            if heldMovement.contains(direction.turnKey.rawValue) { releaseMovement(direction.turnKey) }
            return
        }
        if mode == .quarterTurn && !heldMovement.contains(direction.turnKey.rawValue) {
            pressMovement(direction.turnKey)
        }
        movementTask = Task {
            do {
                let clock = ContinuousClock()
                if mode == .quarterTurn {
                    try await clock.sleep(for: Circle.quarterTurnDuration)
                    try checkInput()
                    releaseMovement(direction.turnKey)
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
