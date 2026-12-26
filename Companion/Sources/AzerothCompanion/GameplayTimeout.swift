import Foundation

struct GameplayTimeout {
    static let secondsRange = 1...60
    static let defaultSeconds = 15
    private var lostAt: ContinuousClock.Instant?

    mutating func expired(at now: ContinuousClock.Instant, after delay: Duration) -> Bool {
        if lostAt == nil { lostAt = now }
        return now - lostAt! >= delay
    }
}

struct ScreenRecovery {
    let started: ContinuousClock.Instant
    var verifiedFrames = 0
    var attempts = 0
    private(set) var captureFailures = 0
    private var captureRestored: ContinuousClock.Instant?

    init(started: ContinuousClock.Instant) { self.started = started }

    mutating func captureFailed() {
        verifiedFrames = 0
        captureFailures += 1
    }

    var retryDelay: Duration {
        .milliseconds(350 << min(3, max(0, captureFailures - 1)))
    }

    mutating func captured(at now: ContinuousClock.Instant) {
        guard captureFailures > 0 else { return }
        captureFailures = 0
        captureRestored = now
    }

    func expired(at now: ContinuousClock.Instant) -> Bool {
        // A missing stream is different from a working stream with an unreadable HUD.
        // Give a late first good frame time for the required second confirmation.
        let budget: Duration = verifiedFrames == 1 ? .seconds(7) : .seconds(5)
        return captureFailures == 0 && now - (captureRestored ?? started) >= budget
    }
}
