import CoreGraphics

struct CombatScene {
    private static let width = 16
    private static let height = 16
    let pixels: [UInt8]

    static func read(_ frame: GameFrame) -> CombatScene? {
        let regions = [CGRect(x: 400, y: 735, width: 760, height: 920),
                       CGRect(x: 2200, y: 735, width: 760, height: 920)]
        var result: [UInt8] = []
        for region in regions {
            guard let image = frame.crop(region),
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                  let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            result.append(contentsOf: UnsafeBufferPointer(start: pixels, count: width * height))
        }
        return CombatScene(pixels: result)
    }

    func moved(from previous: CombatScene) -> Bool {
        guard pixels.count == previous.pixels.count, !pixels.isEmpty else { return false }
        // Ignore an overall brightness shift. Movement changes the pattern of
        // terrain and actors across the playfield.
        var deltas = zip(pixels, previous.pixels).map { Int($0) - Int($1) }
        let shift = deltas.reduce(0, +) / deltas.count
        let count = deltas.count
        deltas.removeAll { abs($0 - shift) < 8 }
        return deltas.count * 8 >= count
    }
}

struct CombatFrame {
    let time: ContinuousClock.Instant
    var blocker: String? = "hud_unreadable"
    var health: Int?
    var elapsed: Int?
    var score = false
    var countdown = false
    var map: MapImage?
    var scene: CombatScene?
}

struct CombatDetection {
    enum Source: String {
        case hud, gameLog = "game_log", clock, minimap
    }

    static let captureLimit: Duration = .milliseconds(250)
    private static let logLimit: Duration = .milliseconds(250)
    private static let clockLimit: Duration = .milliseconds(1500)
    private static let mapWindow: Duration = .milliseconds(500)

    private(set) var frame: CombatFrame?
    private var lastClock: (value: Int, time: ContinuousClock.Instant)?
    private var clockAdvanced: ContinuousClock.Instant?
    private var lastScore: ContinuousClock.Instant?
    private var maps: [(time: ContinuousClock.Instant, image: MapImage)] = []
    private var progressOnMap = false
    private var scenes: [(time: ContinuousClock.Instant, image: CombatScene)] = []
    private var sceneMoving = false
    private var logTime: (seconds: Double, received: ContinuousClock.Instant)?
    private var logAdvanced: ContinuousClock.Instant?
    private var logInCombat = false
    private var unreadableSince: ContinuousClock.Instant?

    var hasFullHUD: Bool {
        guard let frame, frame.blocker == nil else { return false }
        return frame.countdown || (frame.elapsed != nil && frame.score)
    }

    func hasRecentGameTime(at now: ContinuousClock.Instant) -> Bool {
        guard let logAdvanced else { return false }
        return now >= logAdvanced && now < logAdvanced + Self.logLimit
    }

    mutating func logCombat(_ active: Bool, at time: ContinuousClock.Instant) {
        logInCombat = active
        logTime = nil
        logAdvanced = active ? time : nil
    }

    mutating func receiveGameTime(_ seconds: Double, at received: ContinuousClock.Instant) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if let previous = logTime {
            guard received > previous.received else { return }
            if seconds > previous.seconds {
                logAdvanced = received
                logInCombat = true
            }
            else if seconds == previous.seconds { return }
            else {
                logAdvanced = nil
                logInCombat = false
            }
        }
        logTime = (seconds, received)
    }

    mutating func observe(_ sample: CombatFrame) {
        guard frame.map({ sample.time > $0.time }) ?? true else { return }
        if sample.blocker != nil {
            lastClock = nil
            clockAdvanced = nil
            lastScore = nil
        } else {
            if let elapsed = sample.elapsed {
                if let previous = lastClock, sample.time - previous.time < Self.clockLimit,
                   (1...2).contains(elapsed - previous.value) {
                    clockAdvanced = sample.time
                } else if lastClock?.value != elapsed {
                    clockAdvanced = nil
                }
                lastClock = (elapsed, sample.time)
            }
            if sample.score { lastScore = sample.time }
        }
        frame = sample
        maps.removeAll { sample.time - $0.time > Self.mapWindow }
        progressOnMap = false
        if let map = sample.map, sample.blocker == nil {
            let scoreRecent = lastScore.map { sample.time - $0 < Self.mapWindow } ?? false
            if (logInCombat || scoreRecent && !hasFullHUD), let previous = maps.first,
               let delta = map.motion(from: previous.image) {
                progressOnMap = abs(delta.x) + abs(delta.y) >= 2
            }
            maps.append((sample.time, map))
        } else {
            maps.removeAll()
        }
        scenes.removeAll { sample.time - $0.time > Self.mapWindow }
        sceneMoving = false
        if let scene = sample.scene, sample.blocker == nil {
            if logInCombat, let previous = scenes.first {
                sceneMoving = scene.moved(from: previous.image)
            }
            scenes.append((sample.time, scene))
        } else {
            scenes.removeAll()
        }
    }

    func evidence(at now: ContinuousClock.Instant) -> (source: Source, expires: ContinuousClock.Instant)? {
        guard let frame, frame.blocker == nil else { return nil }
        let captureExpires = frame.time + Self.captureLimit
        guard now < captureExpires else { return nil }
        if let logAdvanced, hasRecentGameTime(at: now) {
            return (.gameLog, min(captureExpires, logAdvanced + Self.logLimit))
        }
        // The log reports phase changes, but hazard ticks are intermittent.
        // Fresh playfield or minimap motion corroborates the phase between ticks.
        if logInCombat, progressOnMap || sceneMoving { return (.gameLog, captureExpires) }
        if hasFullHUD { return (.hud, captureExpires) }
        if progressOnMap, let lastScore, now < lastScore + Self.mapWindow {
            return (.minimap, min(captureExpires, lastScore + Self.mapWindow))
        }
        if let clockAdvanced, frame.elapsed != nil, now < clockAdvanced + Self.clockLimit {
            return (.clock, min(captureExpires, clockAdvanced + Self.clockLimit))
        }
        return nil
    }

    mutating func resetScreen() {
        frame = nil
        lastClock = nil
        clockAdvanced = nil
        lastScore = nil
        maps.removeAll()
        progressOnMap = false
        scenes.removeAll()
        sceneMoving = false
        unreadableSince = nil
    }

    // Time spent without evidence of play or without fresh frames never counts toward Esc.
    mutating func retryHealth(protecting: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard protecting, evidence(at: now) != nil, let frame, frame.health == nil else {
            unreadableSince = nil
            return false
        }
        if unreadableSince == nil { unreadableSince = frame.time }
        return unreadableSince.map { frame.time - $0 >= .seconds(1) } ?? false
    }

    mutating func cancelHealthRetry() { unreadableSince = nil }
}
