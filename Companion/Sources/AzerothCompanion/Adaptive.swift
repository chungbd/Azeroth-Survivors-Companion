import Foundation

// Banners are replayed from the beginning of the attached game log, even
// when the user starts the bot part way through a run.
struct BossHistory {
    private var known = false
    private var bosses: [String: Int] = [:]
    private(set) var guardianDefeats = 0
    var active: Bool { !bosses.isEmpty }
    var clear: Bool { known && !active }

    mutating func read(_ event: GameEvent) {
        switch event.type {
        case "start", "ready", "roster":
            self = BossHistory()
            known = event.type == "start"
        case "banner":
            let key = nameKey(event.name ?? "")
            switch event.kind {
            case "boss", "finalboss":
                bosses[key, default: 0] += 1
            case "bossdown":
                guard !key.isEmpty, let count = bosses[key] else { return }
                bosses[key] = count > 1 ? count - 1 : nil
            case "guardian": guardianDefeats += 1
            default: break
            }
        case "choices" where event.why == "guardian": guardianDefeats += 1
        default: break
        }
    }
}

struct AdaptiveSettings {
    var hunt = false
    var cutoff = 30
    var escape = 45
    var pause = 30
    var useScene = false
    var guardianCircleInterval: Duration? = nil

    func shouldPause(_ health: Int) -> Bool { health <= pause }
}

struct MapTarget {
    let x: Double, y: Double  // from player in north-up map pixels, east and south positive
    var distance: Double { hypot(x, y) }
    func offset(from heading: Double) -> Double {
        let angle = atan2(y, x) - heading
        return atan2(sin(angle), cos(angle))
    }
}

struct Surroundings {
    var heading: Double?
    var flags: [MapTarget] = []
    var bossBar = false
    var pressure: CircleDirection? // turn toward the clearer side
    var pickup: CircleDirection?
    var crowded = false
}

struct AdaptiveMove {
    let mode: Circle.Steering
    let direction: CircleDirection
    let interval: Duration
    let reason: String
    var turnFor: Duration? = nil
}

struct Adaptive {
    enum Hunt { case idle, approach, fighting }
    private(set) var hunt = Hunt.idle
    private var target: MapTarget?
    private var missing = 0
    private var bestDistance = Double.infinity
    private var progress = ContinuousClock.now
    private var retryAfter: ContinuousClock.Instant?
    private var lastTimer: (seconds: Int, time: ContinuousClock.Instant)?
    private var lastSight: ContinuousClock.Instant?
    private var defeatCount = 0
    private var escaping = false

    mutating func interrupt() {
        lastTimer = nil
        lastSight = nil
        missing = 0
        if hunt == .approach { endHunt() }
    }

    private mutating func endHunt() {
        hunt = .idle
        target = nil
        bestDistance = .infinity
        missing = 0
    }

    mutating func decide(_ view: Surroundings, health: Int?, seconds: Int?, bosses: BossHistory,
                         settings: AdaptiveSettings, direction: CircleDirection,
                         now: ContinuousClock.Instant) -> AdaptiveMove {
        func arc(_ reason: String, _ turn: CircleDirection? = nil, _ ms: Int = 500) -> AdaptiveMove {
            AdaptiveMove(mode: .circle, direction: turn ?? direction, interval: .milliseconds(ms), reason: reason)
        }
        func straight(_ reason: String) -> AdaptiveMove {
            AdaptiveMove(mode: .forward, direction: direction, interval: .zero, reason: reason)
        }
        if let health { escaping = health < settings.escape }
        if let seconds { lastTimer = (seconds, now) }
        let preparing = lastTimer.map { $0.seconds <= settings.cutoff && now - $0.time < .seconds(2) } ?? false
        let safe = settings.useScene ? view.pressure : nil
        if defeatCount != bosses.guardianDefeats {
            defeatCount = bosses.guardianDefeats
            if hunt != .idle {
                endHunt()
                retryAfter = now + .seconds(2)
            }
        }
        if !settings.hunt || !bosses.clear { endHunt() }
        if escaping {
            if hunt == .approach { endHunt() }
            return arc("Escape", safe, safe == nil ? 660 : 150)
        }
        if bosses.active { return arc("Main boss", safe, safe == nil ? 540 : 160) }

        // Resolve arrival before the cutoff. One missed image or a hidden map
        // must never turn a distant or untracked marker into a fight.
        if hunt == .approach, let previous = target {
            if let flag = view.flags.min(by: { previous.gap($0) < previous.gap($1) }),
               previous.gap(flag) < 42 {
                target = flag
                missing = 0
                lastSight = now
            } else if view.heading != nil {
                missing += 1
                let fresh = lastSight.map { now - $0 < .seconds(2) } ?? false
                if fresh && ((previous.distance <= 36 && missing >= 2) || (previous.distance <= 60 && view.bossBar)) {
                    hunt = .fighting
                    target = nil
                } else if missing >= 2 || !fresh {
                    endHunt()
                }
            }
        }
        if hunt == .fighting {
            // The damage meter, effects or a reward can temporarily hide the
            // bar. Only a defeat, main boss, or loss of log certainty ends combat.
            if let interval = settings.guardianCircleInterval {
                return AdaptiveMove(mode: .circle, direction: direction, interval: interval,
                                    reason: "Circle at sub-boss")
            }
            return arc("Fighting guardian", safe, safe == nil ? 220 : 145)
        }
        if preparing {
            // Give a close marker that just vanished one more readable frame.
            // Steer for boss preparation immediately, without chasing it.
            if !(missing == 1 && (target?.distance ?? .infinity) <= 36 &&
                 (lastSight.map { now - $0 < .seconds(2) } ?? false)) { endHunt() }
            return arc("Preparing for boss", safe, safe == nil ? 680 : 165)
        }
        if let safe {
            return arc("Avoiding crowd", safe, 150)
        }
        if settings.hunt && bosses.clear, let seconds, seconds > settings.cutoff,
           let heading = view.heading, health != nil, !view.bossBar,
           !view.crowded, retryAfter.map({ now >= $0 }) ?? true {
            if hunt == .idle, let flag = view.flags.min(by: { $0.distance < $1.distance }) {
                target = flag
                hunt = .approach
                lastSight = now
            }
            if let target {
                if missing > 0 { return straight("Checking flag") }
                if target.distance + 3 < bestDistance {
                    bestDistance = target.distance
                    progress = now
                }
                if now - progress > .seconds(5) {
                    endHunt()
                    retryAfter = now + .seconds(5)
                    return arc("Flag path blocked")
                }
                let angle = target.offset(from: heading)
                if abs(angle) < 0.18 { return straight("Approaching flag") }
                // One bounded correction, then coast until a new image verifies
                // the heading. A repeating turn can overshoot during slow OCR.
                var move = arc("Turning to flag", angle < 0 ? .left : .right)
                let ms = Int(abs(angle) / .pi * 1000)
                move.turnFor = .milliseconds(min(400, max(65, ms)))
                return move
            }
        }
        if hunt == .approach && (lastSight.map { now - $0 > .seconds(2) } ?? true) { endHunt() }
        if settings.useScene, let pickup = view.pickup, !view.crowded, health != nil,
           hunt == .idle, !view.bossBar {
            return arc("Nearby XP", pickup, 300)
        }
        return arc("Wide circle")
    }
}

private extension MapTarget {
    func gap(_ other: MapTarget) -> Double { hypot(x - other.x, y - other.y) }
}
