import Foundation

@MainActor
protocol RunMovementInput: AnyObject {
    var pid: pid_t { get }
    var steering: Circle.Steering? { get }
    func tap(_ key: UInt16) throws
    func beginDodge(_ direction: CircleDirection) throws
    func straightenDodge(_ direction: CircleDirection) throws
    func steer(_ direction: CircleDirection, turnInterval: Duration, mode: Circle.Steering) throws
    func releaseMovement()
}

struct RewardLogState {
    struct Pending {
        let event: GameEvent
        let received: ContinuousClock.Instant
        var retriedSlots = false

        // The next offer can arrive while the previous dialog is still fading out.
        func waitingForTransition(from visible: RewardKind, at captured: ContinuousClock.Instant) -> Bool {
            guard let expected = event.rewardKind else { return false }
            if visible != expected { return captured - received < .milliseconds(1500) }
            // Even when the log gives complete slot information, wait for the
            // opening animation before sending a choice to either reward screen.
            return captured - received < .milliseconds(600)
        }
    }

    enum Input: Equatable { case choice, reroll(Int) }
    struct Submission: Equatable {
        let input: Input
        let offer: Int
        let slot: Int?
        let revision: Int?
        let firstSent: ContinuousClock.Instant
        var at: ContinuousClock.Instant
        var attempts = 1
        var amuletConfirmed = false
    }

    var pending: Pending?
    var submission: Submission?
    private var seen: Set<GameEvent> = []
    private var highestOffer: Int?
    private var missingSince: (kind: RewardKind, at: ContinuousClock.Instant)?
    private(set) var manual = false
    private(set) var manualSince: ContinuousClock.Instant?
    private(set) var submitted = false

    // An unconfirmed closing animation should not delay movement once gameplay is visible.
    var needsExitConfirmation: Bool { pending != nil || submitted || manual }

    var pendingAmuletSwap: Offer? {
        guard submitted, let submission, !submission.amuletConfirmed, submission.input == .choice,
              let slot = submission.slot, let event = pending?.event, event.offer == submission.offer,
              event.rewardKind == .item, let cards = event.choices, cards.count == 3, (1...3).contains(slot),
              let card = cards[slot - 1].card(slot, kind: .item), card.canReplaceAmulet else { return nil }
        return card
    }

    mutating func retryItemSlots(at now: ContinuousClock.Instant) -> Bool {
        guard !manual, !submitted, let pending, pending.event.rewardKind == .item,
              !pending.retriedSlots, now - pending.received < .seconds(3) else { return false }
        self.pending?.retriedSlots = true
        return true
    }

    mutating func offer(_ event: GameEvent, at time: ContinuousClock.Instant, afterItemReroll: Bool = false) -> Bool {
        guard let id = event.offer, id > 0 else { return false }
        let previousCount: Int?
        switch submission?.input {
        case .reroll(let count):
            previousCount = min(count, pending?.event.rerolls ?? count)
        case .choice where submitted:
            previousCount = nil
        default:
            previousCount = pending?.event.rerolls
        }
        let receivedReroll: Bool
        if afterItemReroll, event.rewardKind == .item, pending?.event.rewardKind == .item,
           pending?.event.offer == id, event.choices != nil, pending?.event.choices != event.choices {
            receivedReroll = true
        } else if let previousCount, let count = event.rerolls {
            receivedReroll = count >= 0 && count < previousCount && event.rewardKind == pending?.event.rewardKind
        } else {
            receivedReroll = false
        }
        if let highestOffer, id <= highestOffer {
            guard receivedReroll, id == highestOffer else { return false }
        }
        guard seen.insert(event).inserted else { return false }
        highestOffer = id
        missingSince = nil
        pending = Pending(event: event, received: time)
        if let submission, id > submission.offer || receivedReroll {
            submitted = false
        }
        return true
    }

    mutating func reserveInput(_ input: Input, for event: GameEvent, at time: ContinuousClock.Instant,
                               slot: Int? = nil, revision: Int? = nil) -> Bool {
        guard !submitted, pending?.event == event, let id = event.offer else { return false }
        send(input, offer: id, at: time, slot: slot, revision: revision)
        return true
    }

    mutating func send(_ input: Input, offer: Int, at time: ContinuousClock.Instant,
                       slot: Int? = nil, revision: Int? = nil) {
        submission = Submission(input: input, offer: offer, slot: slot, revision: revision, firstSent: time, at: time)
        submitted = true
    }

    func canRetry(_ previous: Submission, event: GameEvent) -> Bool {
        submitted && !manual && submission == previous && pending?.event == event &&
            event.rewardKind == .spell && previous.input == .choice && previous.slot != nil && previous.attempts == 1
    }

    mutating func recordRetry(at time: ContinuousClock.Instant) {
        submission?.attempts += 1
        submission?.at = time
    }

    // A completed OCR pass may describe the last frame of a dismissed reward.
    // Count time between observed frames, excluding the time spent decoding them.
    mutating func missingLogConfirmed(for kind: RewardKind, at captured: ContinuousClock.Instant) -> Bool {
        guard pending == nil, !submitted, !manual else { return false }
        guard let first = missingSince, first.kind == kind else {
            missingSince = (kind, captured)
            return false
        }
        return captured - first.at >= .milliseconds(750)
    }

    mutating func hideReward() { missingSince = nil }

    mutating func requireManual(at time: ContinuousClock.Instant = ContinuousClock().now) {
        manual = true
        manualSince = time
    }

    mutating func finishManual() {
        manual = false
        manualSince = nil
    }

    @discardableResult
    mutating func clearDialog() -> Submission? {
        let previous = submission
        submission = nil
        pending = nil
        missingSince = nil
        finishManual()
        submitted = false
        return previous
    }

    mutating func reset() { self = RewardLogState() }
}

struct HazardTracker {
    struct Warning {
        let event: GameEvent
        let received: ContinuousClock.Instant
        var expires: ContinuousClock.Instant
        var position: SIMD3<Double>?
    }

    private(set) var active: [Int: Warning] = [:]
    private var seen: Set<Int> = []
    private var latestTime: Double?
    private(set) var maneuverUsed = false

    mutating func add(_ event: GameEvent, at time: ContinuousClock.Instant) -> Bool {
        guard let id = event.id, event.kind == "danger",
              let shape = event.shape, ["circle", "line", "cone"].contains(shape),
              let impact = event.t1, let gameTime = event.t, impact > gameTime,
              impact > latestTime ?? gameTime, seen.insert(id).inserted else { return false }
        expire(at: time)
        let remaining = impact - max(gameTime, latestTime ?? gameTime)
        active[id] = Warning(event: event, received: time,
                             expires: time + .milliseconds(Int(min(remaining, 10) * 1000)))
        return true
    }

    mutating func tick(_ gameTime: Double, positions: [[Double]] = [], at time: ContinuousClock.Instant) {
        guard gameTime >= latestTime ?? gameTime else { return }
        latestTime = gameTime
        for row in positions where row.count >= 4 && row[0] >= 1 && row[0] < Double(Int.max) {
            guard let id = Int(exactly: row[0]) else { continue }
            active[id]?.position = SIMD3(row[1], row[2], row[3])
        }
        for (id, warning) in active {
            guard let impact = warning.event.t1 else { continue }
            if impact <= gameTime {
                remove(id)
            } else {
                let remaining = min(impact - gameTime, 10)
                active[id]?.expires = min(warning.expires, time + .milliseconds(Int(remaining * 1000)))
            }
        }
    }

    mutating func expire(at time: ContinuousClock.Instant) {
        active = active.filter { $0.value.expires > time }
        if active.isEmpty { maneuverUsed = false }
    }

    mutating func remove(_ id: Int) {
        active.removeValue(forKey: id)
        if active.isEmpty { maneuverUsed = false }
    }

    mutating func markManeuver() { maneuverUsed = true }
    mutating func clear() {
        active.removeAll()
        maneuverUsed = false
    }
}

@MainActor
final class HybridRun {
    private(set) var game: any RunMovementInput
    let pid: pid_t
    let diagnostics: RunDiagnostics?
    private(set) var movement: MovementMode
    private(set) var direction: CircleDirection
    private(set) var turnInterval: Duration
    var adaptive = Adaptive()
    var circle: Circle
    private(set) var primarySpell: String?
    private(set) var skillNames: Set<String> = []
    let expectedClass: HeroClass

    var avoid: Bool {
        didSet { if !avoid && oldValue { stopDodge("disabled") } }
    }
    private(set) var connected: Bool
    private(set) var paused = false
    private(set) var revision = 0
    private(set) var resumeCount = 0
    private(set) var endReason: String?
    private(set) var returnedToRoster = false
    private var enteredCombat = false
    private(set) var classMismatch: String?
    var reward = RewardLogState()
    private(set) var treasurePicks: [TreasurePick] = []
    private(set) var pendingTreasure: TreasurePick?
    private var dismissedTreasure: [String]?
    private var rerolledCards: [String]?
    var waitingForTreasureCards: Bool { rerolledCards != nil }
    var onTreasureStatus: ((String?) -> Void)?
    private var playerChoice: (slot: Int, at: ContinuousClock.Instant)?
    private var hazards = HazardTracker()
    private var lastGameplay: ContinuousClock.Instant?
    private var unreadableHealthFrames = 0
    private var movementSuspendedAt: ContinuousClock.Instant?
    private var nextDirection: CircleDirection
    private var dodgeTask: Task<Void, Never>?
    private var dodgeStart: ContinuousClock.Instant?
    private var dodgeID: Int?
    private var stopped = false
    private let clock = ContinuousClock()
    private var lastHazardSample: ContinuousClock.Instant?
    private let minimumEventTime: ContinuousClock.Instant

    var dodging: Bool { dodgeStart != nil }

    init(game: any RunMovementInput, connected: Bool, movement: MovementMode, direction: CircleDirection,
         turnInterval: Duration, avoid: Bool, expectedClass: HeroClass, diagnostics: RunDiagnostics?,
         recovery: ObstacleRecovery = .untilClear) {
        self.game = game
        pid = game.pid
        self.connected = connected
        self.movement = movement
        self.direction = direction
        nextDirection = direction
        self.turnInterval = turnInterval
        circle = Circle(normalSteering: movement == .circle ? .circle : .forward, recovery: recovery)
        self.avoid = avoid
        self.expectedClass = expectedClass
        self.diagnostics = diagnostics
        minimumEventTime = clock.now
    }

    func restorePause(_ value: Bool) { paused = value }

    func restoreOffer(_ pending: RewardLogState.Pending) {
        receive(pending.event, at: pending.received)
    }

    func updateSkills(from library: Library) {
        let names = library.spellNames(for: expectedClass)
        if names.count == 6 {
            skillNames = names
            primarySpell = library.primaryName
        }
    }

    func updateMovement(_ mode: MovementMode, direction: CircleDirection,
                        turnInterval: Duration, recovery: ObstacleRecovery) {
        guard !stopped, movement != mode || self.direction != direction ||
                self.turnInterval != turnInterval || circle.recovery != recovery else { return }
        if self.direction != direction { nextDirection = direction }
        // Editing Circle controls during a guardian fight must preserve the hunt.
        if self.movement != mode { adaptive = Adaptive() }
        movement = mode
        self.direction = direction
        self.turnInterval = turnInterval
        circle = Circle(normalSteering: mode == .circle ? .circle : .forward, recovery: recovery)
        // Cancel the old key timer now. A fresh gameplay frame starts the new steering.
        if mode == .standing {
            suspendMovement("standing_selected")
        } else if !dodging {
            game.releaseMovement()
        }
    }

    func gameplaySeen(at time: ContinuousClock.Instant) {
        enteredCombat = true
        dismissedTreasure = nil
        lastGameplay = time
        // A fresh HUD check may arrive while a warning is still active.
        if !dodging, !hazards.active.isEmpty { startDodge(resumingGameplay: true) }
    }

    func gameplayUncertain() { lastGameplay = nil }

    // Only confirmed gameplay frames count. A missing reading is not zero HP.
    func pauseIfHealthUnreadable(_ unreadable: Bool) throws -> Bool {
        guard unreadable, !stopped, !paused, reward.pending == nil, !reward.manual else {
            unreadableHealthFrames = 0
            return false
        }
        unreadableHealthFrames += 1
        guard unreadableHealthFrames >= 3 else { return false }
        halt("health_unreadable")
        try game.tap(53)
        diagnostics?.event(.events, "health_read_timeout")
        return true
    }

    func suspendMovement(_ reason: String) {
        unreadableHealthFrames = 0
        if game.steering != nil && movementSuspendedAt == nil {
            movementSuspendedAt = clock.now
            diagnostics?.event(.movement, "movement_suspended", ["reason": .text(reason)])
        }
        lastGameplay = nil
        adaptive.interrupt()
        hazards.clear()
        stopDodge(reason, restore: false)
        game.releaseMovement()
        circle.interruption()
    }

    func closeMovementInterruption(_ outcome: String) {
        guard let start = movementSuspendedAt else { return }
        movementSuspendedAt = nil
        diagnostics?.event(.movement, "movement_interruption_ended",
                           ["outcome": .text(outcome), "durationMs": .number(elapsedMilliseconds(clock.now - start))])
    }

    func reconnect(_ replacement: any RunMovementInput) {
        precondition(replacement.pid == pid)
        (game as? GameWindow)?.stopWatchingTreasure()
        suspendMovement("capture_reconnect")
        game = replacement
        if pendingTreasure != nil, !paused { watchTreasure() }
    }

    func beginVisibleTreasure(_ visible: Reward) {
        guard visible.kind == .item, visible.offers.count == 3 else { return }
        let names = visible.offers.map { $0.name ?? "" }
        // A fading Guardian hoard can still be visible after the game logged resume.
        // Only a complete, different hand can start an unlogged Treasure in hybrid mode.
        if connected {
            let keys = names.map(nameKey)
            guard !keys.contains(""), keys != dismissedTreasure else { return }
        }
        if let old = rerolledCards {
            guard names.allSatisfy({ !nameKey($0).isEmpty }), names.map(nameKey) != old.map(nameKey) else { return }
        }
        let stats = visible.offers.map { card in
            // OCR supplies a default rank for some cards with no readable badge.
            ItemDetails(rank: card.rank == 1 ? nil : card.rank, rarity: card.rarity)
        }
        beginTreasure(TreasurePick(cards: names, slot: nil, source: .unknown, details: stats,
                                   rerolled: rerolledCards != nil))
    }

    private func beginTreasure(_ hand: TreasurePick) {
        cancelTreasure()
        guard hand.cards.count == 3 else { return }
        pendingTreasure = hand
        if !paused { watchTreasure() }
    }

    private func watchTreasure() {
        guard let window = game as? GameWindow else { return }
        let listening = window.watchTreasure { [weak self] action in
            self?.observeTreasureAction(action)
        }
        if listening {
            onTreasureStatus?("Treasure input ready · 1, 2, 3 or click a card")
        } else { observeTreasureAction(.unavailable) }
    }

    func confirmAmulet(_ dialog: AmuletDialog, session: RewardLogState, enabled: Bool) throws -> Bool {
        guard enabled, connected, !paused, !stopped, !reward.manual, let swap = reward.pendingAmuletSwap,
              let input = reward.submission, input.revision == revision,
              session.submitted, session.submission == input, session.pending?.event == reward.pending?.event,
              clock.now - input.at < .seconds(5), dialog.matches(swap) else { return false }
        try game.tap(36) // Return
        reward.submission?.amuletConfirmed = true
        reward.submission?.at = clock.now
        diagnostics?.event(.rewards, "amulet_confirm_input",
                           ["offerId": .integer(input.offer), "slot": .integer(swap.id)])
        return true
    }

    func observeTreasureAction(_ action: TreasureAction) {
        guard !paused, !stopped, pendingTreasure != nil else { return }
        switch action {
        case .pointer(let point):
            // The modal buttons overlap the underlying card hit regions.
            if reward.submission?.revision == revision, reward.pendingAmuletSwap != nil {
                if AmuletDialog.cancelButton.contains(point) { observeTreasureAction(.cancel) }
                if AmuletDialog.confirmButton.contains(point) { observeTreasureAction(.confirm) }
            } else if let hit = TreasureAction.click(at: point) {
                observeTreasureAction(hit)
            }
        case .confirm:
            if reward.submission?.revision == revision, let swap = reward.pendingAmuletSwap {
                observeTreasureAction(.card(swap.id))
            }
        case .card(let slot):
            playerChoice = (slot, clock.now)
            revision += 1
            if !reward.manual { reward.requireManual() }
        case .cancel:
            playerChoice = nil
            if reward.pendingAmuletSwap != nil {
                revision += 1
                if !reward.manual { reward.requireManual() }
            }
        case .reroll:
            invalidateTreasureForReroll()
        case .unavailable:
            playerChoice = nil
            onTreasureStatus?("Manual pick capture unavailable. Review this offer in Item history after the run.")
            diagnostics?.event(.errors, "treasure_capture_unavailable")
        }
    }

    func invalidateTreasureForReroll() {
        guard let hand = pendingTreasure else { return }
        revision += 1
        cancelTreasure()
        rerolledCards = hand.cards
        diagnostics?.event(.rewards, "treasure_reroll_wait")
        onTreasureStatus?("Rerolled · waiting for fresh Treasure cards")
    }

    private func cancelTreasure() {
        (game as? GameWindow)?.stopWatchingTreasure()
        onTreasureStatus?(nil)
        pendingTreasure = nil
        rerolledCards = nil
        playerChoice = nil
    }

    private func finishTreasure(_ response: String) {
        guard let hand = pendingTreasure else {
            if rerolledCards != nil {
                cancelTreasure()
                diagnostics?.event(.rewards, "treasure_unresolved", ["reason": .text("no_fresh_cards")])
                onTreasureStatus?("Missed a Treasure choice after a reroll. Fresh cards were unavailable.")
            }
            return
        }
        var pick = hand
        if let playerChoice, clock.now - playerChoice.at <= .seconds(3) {
            pick.slot = playerChoice.slot
            pick.source = .player
        } else if let input = reward.submission, reward.manualSince == nil {
            guard input.input == .choice else { cancelTreasure(); return }
            pick.slot = input.slot
            pick.source = .bot
        }
        cancelTreasure()
        if pick.name == nil {
            pick.slot = nil
            pick.source = .unknown
            onTreasureStatus?("Treasure choice missed. Review the cards in Item history after the run.")
        }
        treasurePicks.append(pick)
        var details: [String: LogValue] = ["source": .text(pick.source.rawValue), "response": .text(response),
                                           "cards": .strings(pick.cards)]
        if let id = pick.offerID { details["offerId"] = .integer(id) }
        if let name = pick.name, let slot = pick.slot {
            details["name"] = .text(name)
            details["slot"] = .integer(slot)
            let stats = pick.stats(at: slot)
            if let rank = stats.rank { details["rank"] = .integer(rank) }
            if let rarity = stats.rarity { details["rarity"] = .text(rarity.title) }
        }
        diagnostics?.event(.rewards, "treasure_result", details)
    }

    func halt(_ reason: String) {
        guard !stopped else { return }
        cancelTreasure()
        stopped = true
        endReason = reason
        suspendMovement(reason)
        closeMovementInterruption(reason)
    }

    func receive(_ entries: [GameLogEntry]) {
        guard !stopped else { return }
        for entry in entries {
            guard !stopped else { break }
            switch entry {
            case .build(let build):
                diagnostics?.event(.events, "game_build", ["gameBuild": .text(build)])
            case .malformed:
                cancelTreasure()
                diagnostics?.event(.errors, "malformed_game_event")
                if reward.pending != nil {
                    revision += 1
                    reward.pending = nil
                    suspendMovement("malformed_reward_log")
                }
            case .persistenceFailed: break
            case .disconnected:
                cancelTreasure()
                connected = false
                revision += 1
                paused = false
                reward.pending = nil
                suspendMovement("log_disconnected")
                diagnostics?.event(.errors, "log_disconnected")
            case .event(let event, let time):
                guard time >= minimumEventTime else { continue }
                receive(event, at: time)
            }
        }
        if dodging, hazards.active.isEmpty {
            stopDodge("hazard_ended")
        } else if !dodging {
            startDodge()
        }
    }

    private func receive(_ event: GameEvent, at time: ContinuousClock.Instant) {
        switch event.type {
        case "roster" where enteredCombat:
            returnedToRoster = true
            revision += 1
            diagnostics?.event(.events, "roster")
            halt("returned_to_roster")
        case "roster", "ready", "start":
            cancelTreasure()
            dismissedTreasure = nil
            adaptive = Adaptive()
            if event.type == "start" { enteredCombat = true }
            if let hero = event.heroClass { checkClass(hero) }
            revision += 1
            paused = false
            hazards = HazardTracker()
            lastHazardSample = nil
            resumeCount += 1
            reward.reset()
            suspendMovement(event.type)
            var details: [String: LogValue] = [:]
            if let heroClass = event.heroClass { details["class"] = .text(heroClass) }
            if let map = event.bg { details["map"] = .text(map) }
            diagnostics?.event(.events, event.type, details)
        case "choices":
            let previousOffer = reward.pending?.event.offer
            let rerolled = rerolledCards != nil || previousOffer == event.offer
            guard reward.offer(event, at: time, afterItemReroll: rerolledCards != nil) else { return }
            dismissedTreasure = nil
            if rerolled { cancelTreasure() }
            else { finishTreasure("game_log_next_offer") }
            if event.rewardKind == .item, let choices = event.choices,
               choices.allSatisfy({ ["ring", "amulet", "trinket"].contains($0.kind ?? "") }) {
                let names = choices.map { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
                beginTreasure(TreasurePick(cards: names, slot: nil, source: .unknown,
                                           details: choices.map(\.itemDetails), offerID: event.offer, rerolled: rerolled))
            }
            revision += 1
            suspendMovement("reward")
            var details: [String: LogValue] = ["offerId": .integer(event.offer ?? 0)]
            if let level = event.level { details["level"] = .integer(level) }
            if let gold = event.gold { details["gold"] = .integer(gold) }
            if let why = event.why { details["reason"] = .text(why) }
            diagnostics?.event(.rewards, "reward_offer", details)
            if !reward.submitted, let id = event.offer,
               reward.submission != nil || (previousOffer != nil && previousOffer != id) {
                confirmResponse("game_log_next_offer", nextOffer: id)
            }
        case "resume":
            revision += 1
            resumeCount += 1
            if let hand = pendingTreasure { dismissedTreasure = hand.cards.map(nameKey) }
            confirmResponse("game_log_resume")
            suspendMovement("reward_resume")
        case "paused", "unpaused":
            revision += 1
            paused = event.type == "paused"
            if paused {
                playerChoice = nil
                (game as? GameWindow)?.stopWatchingTreasure()
            } else if pendingTreasure != nil {
                watchTreasure()
            }
            suspendMovement(event.type)
            diagnostics?.event(.events, event.type)
        case "hz":
            guard !paused, reward.pending == nil, !reward.manual, hazards.add(event, at: time) else { return }
            var details: [String: LogValue] = [:]
            if let id = event.id { details["hazardId"] = .integer(id) }
            if let shape = event.shape { details["shape"] = .text(shape) }
            for (key, value) in [("x", event.x), ("y", event.y), ("z", event.z), ("angle", event.a),
                                 ("gameTime", event.t), ("startTime", event.t0), ("impactTime", event.t1),
                                 ("length", event.len), ("width", event.w), ("radius", event.r)] {
                if let value { details[key] = .number(value) }
            }
            if !avoid {
                details["avoidance"] = .text("disabled")
            } else if movement == .standing {
                details["avoidance"] = .text("standing")
            } else if dodging || hazards.maneuverUsed {
                details["avoidance"] = .text("existing_maneuver")
            } else if game.steering == nil {
                details["avoidance"] = .text("movement_suspended")
            } else if lastGameplay.map({ time - $0 <= .milliseconds(1500) }) != true {
                details["avoidance"] = .text("awaiting_hud")
            } else {
                details["avoidance"] = .text("eligible")
            }
            diagnostics?.event(.hazards, "hazard", details)
            if hazards.active.count > 1 { diagnostics?.event(.hazards, "hazard_overlap", details) }
        case "hzt":
            guard let t = event.t else { return }
            hazards.tick(t, positions: event.positions ?? [], at: time)
            if !hazards.active.isEmpty, lastHazardSample.map({ time - $0 >= .milliseconds(500) }) ?? true {
                lastHazardSample = time
                let positions: [[String: LogValue]] = hazards.active.sorted { $0.key < $1.key }.compactMap { id, warning in
                    guard let p = warning.position else { return nil }
                    return ["hazardId": .integer(id), "x": .number(p.x), "y": .number(p.y), "z": .number(p.z)]
                }
                diagnostics?.event(.hazards, "hazard_tick", ["gameTime": .number(t), "positions": .objects(positions)])
            }
        case "hzend":
            if let id = event.id, hazards.active[id] != nil {
                hazards.remove(id)
                diagnostics?.event(.hazards, "hazard_ended", ["hazardId": .integer(id)])
            }
        case "banner", "drop":
            var details: [String: LogValue] = [:]
            if let kind = event.kind { details["kind"] = .text(kind) }
            if let name = event.name { details["name"] = .text(name) }
            if movement == .adaptive && event.type == "banner" &&
                ["boss","finalboss","guardian","bossdown"].contains(event.kind ?? "") {
                revision += 1
                suspendMovement("boss_event")
            }
            diagnostics?.event(.events, event.type, details)
        default: break
        }
    }

    func confirmResponse(_ source: String, nextOffer: Int? = nil) {
        if nextOffer == nil { finishTreasure(source) }
        let previous: RewardLogState.Submission?
        let manualSince = reward.manualSince
        if let manualSince {
            diagnostics?.event(.rewards, "manual_reward_closed",
                               ["source": .text(source), "durationMs": .number(elapsedMilliseconds(clock.now - manualSince))])
        }
        if nextOffer != nil {
            previous = reward.submission
            reward.submission = nil
            reward.finishManual()
        } else {
            previous = reward.clearDialog()
        }
        if let previous {
            let name: String
            switch previous.input {
            case .choice: name = "choice_response"
            case .reroll: name = "reroll_response"
            }
            var data: [String: LogValue] = ["offerId": .integer(previous.offer), "source": .text(source),
                                           "attempts": .integer(previous.attempts),
                                           "responseMs": .number(elapsedMilliseconds(clock.now - previous.at)),
                                           "sinceFirstInputMs": .number(elapsedMilliseconds(clock.now - previous.firstSent))]
            if let nextOffer { data["nextOfferId"] = .integer(nextOffer) }
            diagnostics?.event(.rewards, manualSince == nil ? name : "reward_closed_after_manual", data)
        }
    }

    func checkClass(_ hero: String) {
        guard nameKey(hero) != nameKey(expectedClass.rawValue) else { return }
        classMismatch = hero
        halt("class_mismatch")
    }

    private func startDodge(resumingGameplay: Bool = false) {
        let now = clock.now
        hazards.expire(at: now)
        guard !stopped, connected, avoid, movement != .standing, !paused, !hazards.maneuverUsed,
              reward.pending == nil, !reward.manual, let lastGameplay, now - lastGameplay <= .milliseconds(1500),
              game.steering != nil || resumingGameplay,
              let warning = hazards.active.values.filter({ $0.expires - now >= .milliseconds(150) })
                  .min(by: { $0.expires < $1.expires }) else { return }
        let direction = nextDirection
        do {
            try game.beginDodge(direction)
        } catch {
            diagnostics?.event(.errors, "dodge_input_failed", ["reason": .text(error.localizedDescription)])
            game.releaseMovement()
            hazards.markManeuver()
            return
        }
        nextDirection = direction == .left ? .right : .left
        dodgeStart = now
        dodgeID = warning.event.id
        hazards.markManeuver()
        circle.interruption()
        adaptive.interrupt()
        let latency = elapsedMilliseconds(clock.now - warning.received)
        diagnostics?.event(.hazards, "dodge_started",
                           ["hazardId": .integer(warning.event.id ?? 0), "direction": .text(direction.rawValue),
                            "shape": .text(warning.event.shape ?? ""), "reactionMs": .number(latency)],
                           latency: ("Dodge reaction", latency))
        dodgeTask = Task {
            do {
                let straightenAt = now + .milliseconds(350)
                let stopAt = now + .milliseconds(1500)
                var turning = true
                while clock.now < stopAt {
                    try Task.checkCancellation()
                    hazards.expire(at: clock.now)
                    guard let nextExpiry = hazards.active.values.map(\.expires).min() else { break }
                    if turning, clock.now >= straightenAt {
                        try game.straightenDodge(direction)
                        turning = false
                    }
                    try await clock.sleep(until: min(nextExpiry, turning ? straightenAt : stopAt, stopAt))
                }
                try Task.checkCancellation()
                stopDodge(hazards.active.isEmpty ? "hazard_ended" : "time_limit")
            } catch {
                if !Task.isCancelled { stopDodge("dodge_input_failed", restore: false) }
            }
        }
    }

    private func stopDodge(_ reason: String, restore: Bool = true) {
        guard let started = dodgeStart else { return }
        let task = dodgeTask
        dodgeTask = nil
        dodgeStart = nil
        let id = dodgeID
        dodgeID = nil
        game.releaseMovement()
        if restore, movement != .adaptive, !stopped, !paused, reward.pending == nil, !reward.manual,
           let lastGameplay, clock.now - lastGameplay <= .milliseconds(1500) {
            // Restore before cancelling the current task so its cancellation does not forbid input.
            do {
                try game.steer(direction, turnInterval: turnInterval, mode: movement == .circle ? .circle : .forward)
            } catch {
                diagnostics?.event(.errors, "dodge_restore_failed", ["reason": .text(error.localizedDescription)])
            }
        }
        task?.cancel()
        circle.interruption()
        diagnostics?.event(.hazards, "dodge_finished",
                           ["hazardId": .integer(id ?? 0), "reason": .text(reason),
                            "movementRestored": .flag(game.steering != nil),
                            "durationMs": .number(elapsedMilliseconds(clock.now - started))])
    }
}
