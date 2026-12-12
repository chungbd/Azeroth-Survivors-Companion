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
