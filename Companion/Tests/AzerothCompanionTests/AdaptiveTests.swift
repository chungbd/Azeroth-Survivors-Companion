import CoreGraphics
import XCTest
@testable import AzerothCompanion

final class AdaptiveTests: XCTestCase {
    private func event(_ json: String) throws -> GameEvent {
        try JSONDecoder().decode(GameEvent.self, from: Data(json.utf8))
    }

    func testBossHistoryAcrossOverlappingEncounters() throws {
        var history = BossHistory()
        XCTAssertFalse(history.clear)
        try history.read(event(#"{"type":"start"}"#))
        XCTAssertTrue(history.clear)
        try history.read(event(#"{"type":"banner","kind":"boss","name":"General Angerforge"}"#))
        try history.read(event(#"{"type":"banner","kind":"guardian","name":"Black Drake","boss":true}"#))
        XCTAssertTrue(history.active)
        try history.read(event(#"{"type":"banner","kind":"finalboss","name":"Final"}"#))
        try history.read(event(#"{"type":"banner","kind":"bossdown","name":"General Angerforge"}"#))
        XCTAssertFalse(history.clear)
        try history.read(event(#"{"type":"banner","kind":"bossdown","name":"Final"}"#))
        XCTAssertTrue(history.clear)
    }

    func testTimerAndHealthBoundaries() {
        XCTAssertEqual(Recognition.bossSeconds("Next boss in 00:30"), 30)
        XCTAssertEqual(Recognition.bossSeconds("Next boss in 03:08"), 188)
        XCTAssertNil(Recognition.bossSeconds("Next boss in 00:3"))
        XCTAssertNil(Recognition.bossSeconds("00:30"))
        let now = ContinuousClock.now
        var state = Adaptive()
        func action(_ health: Int, _ remaining: Int) -> String {
            if AdaptiveSettings().shouldPause(health) { return "Pause" }
            return state.decide(Surroundings(), health: health, seconds: remaining, bosses: BossHistory(),
                         settings: AdaptiveSettings(), direction: .right, now: now).reason
        }
        XCTAssertEqual(action(45,31), "Wide circle")
        XCTAssertEqual(action(60,30), "Preparing for boss")
        XCTAssertEqual(action(44,25), "Escape")
        XCTAssertEqual(action(30,25), "Pause")
        XCTAssertEqual(action(60,120), "Wide circle")
        XCTAssertEqual(action(25,120), "Pause")
    }

    func testArrivalCutoffAndDefeat() throws {
        var bosses = BossHistory(), state = Adaptive()
        var options = AdaptiveSettings(hunt: true)
        var now = ContinuousClock.now
        func step(_ distance: Double?, _ seconds: Int?, bar: Bool = false) -> AdaptiveMove {
            now += .milliseconds(400)
            let flags = distance.map { [MapTarget(x: 0, y: $0)] } ?? []
            return state.decide(Surroundings(heading: 0, flags: flags, bossBar: bar), health: 80,
                                seconds: seconds, bosses: bosses, settings: options, direction: .left, now: now)
        }
        XCTAssertEqual(step(50,80).reason, "Wide circle")
        try bosses.read(event(#"{"type":"start"}"#))
        XCTAssertEqual(step(50,nil).reason, "Wide circle")
        let turn = step(50,31)
        XCTAssertEqual(turn.direction, .right)
        XCTAssertEqual(turn.turnFor, .milliseconds(400))
        XCTAssertEqual(step(45,30).reason, "Preparing for boss")
        XCTAssertEqual(state.hunt, .idle)
        options.cutoff = 60
        XCTAssertEqual(step(30,60).reason, "Preparing for boss")
        XCTAssertEqual(step(30,61).reason, "Turning to flag")
        XCTAssertEqual(step(nil,60,bar: true).reason, "Fighting guardian")
        XCTAssertEqual(step(70,50).reason, "Fighting guardian")
        try bosses.read(event(#"{"type":"banner","kind":"guardian","name":"Core Hound"}"#))
        XCTAssertEqual(step(nil,46).reason, "Preparing for boss")
        XCTAssertEqual(state.hunt, .idle)
        now += .seconds(4)
        _ = step(30,100)
        XCTAssertEqual(step(nil,99).reason, "Checking flag")
        XCTAssertEqual(step(nil,98).reason, "Fighting guardian")
        try bosses.read(event(#"{"type":"banner","kind":"boss","name":"Boss"}"#))
        XCTAssertEqual(step(45,180).reason, "Main boss")
        XCTAssertEqual(state.hunt, .idle)
    }

    func testSubBossCircleStartsOnArrivalAndReturnsToAdaptive() throws {
        var state = Adaptive(), bosses = BossHistory()
        try bosses.read(event(#"{"type":"start"}"#))
        var settings = AdaptiveSettings(hunt: true, useScene: true, guardianCircleInterval: .milliseconds(350))
        var now = ContinuousClock.now
        func step(_ scene: Surroundings, hp: Int = 80) -> AdaptiveMove {
            now += .milliseconds(400)
            return state.decide(scene, health: hp, seconds: 90, bosses: bosses, settings: settings,
                                direction: .right, now: now)
        }
        let flag = Surroundings(heading: 0, flags: [MapTarget(x: 24, y: 0)])
        let clear = Surroundings(heading: 0)
        XCTAssertEqual(step(flag).mode, .forward)
        XCTAssertEqual(step(clear).reason, "Checking flag")
        let fight = step(Surroundings(heading: 0, pressure: .left))
        XCTAssertEqual(fight.mode, .circle)
        XCTAssertEqual(fight.direction, .right)
        XCTAssertEqual(fight.interval, .milliseconds(350))
        XCTAssertNil(fight.turnFor)
        var combat = CombatDetection()
        combat.receiveGameTime(90, at: now)
        for index in 1...33 {
            now += .milliseconds(125)
            combat.receiveGameTime(90 + Double(index) / 8, at: now)
            combat.observe(CombatFrame(time: now, blocker: nil, health: 80, score: true))
            XCTAssertEqual(combat.evidence(at: now)?.source, .gameLog)
        }
        // Partial confirmation keeps the current steering without passing an invented
        // boss countdown to Adaptive. Normal steering resumes after the hoard below.
        XCTAssertEqual(state.hunt, .fighting)
        XCTAssertEqual(step(clear, hp: 40).reason, "Escape")
        state.interrupt()
        XCTAssertEqual(step(clear).reason, "Circle at sub-boss")
        settings.guardianCircleInterval = nil
        XCTAssertEqual(step(clear).interval, .milliseconds(220))
        settings.guardianCircleInterval = .milliseconds(200)
        XCTAssertEqual(step(clear).interval, .milliseconds(200))
        try bosses.read(event(#"{"type":"choices","why":"guardian"}"#))
        XCTAssertEqual(step(clear).reason, "Wide circle")
        XCTAssertEqual(state.hunt, .idle)

        now += .seconds(3)
        _ = step(flag)
        XCTAssertEqual(step(Surroundings(heading: 0, bossBar: true)).reason, "Circle at sub-boss")
        try bosses.read(event(#"{"type":"banner","kind":"boss","name":"Boss"}"#))
        XCTAssertEqual(step(clear).reason, "Main boss")
        XCTAssertEqual(state.hunt, .idle)
    }

    func testNoFalseFightOnMapLossOrInterruption() throws {
        var state = Adaptive(), bosses = BossHistory()
        try bosses.read(event(#"{"type":"start"}"#))
        var now = ContinuousClock.now
        func step(_ distance: Double?, _ heading: Double? = 0) {
            now += .milliseconds(500)
            let flags = distance.map { [MapTarget(x: $0, y: 0)] } ?? []
            _ = state.decide(Surroundings(heading: heading, flags: flags), health: 60, seconds: 90,
                             bosses: bosses, settings: .init(hunt: true), direction: .left, now: now)
        }
        step(100)
        step(nil)
        step(nil)
        XCTAssertEqual(state.hunt, .idle)
        step(30)
        step(nil,nil)
        step(nil,nil)
        XCTAssertNotEqual(state.hunt, .fighting)
        state.interrupt()
        step(nil)
        XCTAssertEqual(state.hunt, .idle)
    }

    // Optional local regression fixtures. No screenshots are distributed with the app.
    func testLocalGameCaptures() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["COMPANION_CAPTURE_DIR"] else { throw XCTSkip("Local screenshots unavailable") }
        let dir = URL(fileURLWithPath: path)
        func load(_ name: String) throws -> CGImage {
            try GameFrame.load(dir.appendingPathComponent(name + ".png")).image
        }
        var map = Surroundings()
        map.readMap(try XCTUnwrap(try load("flag").cropping(to: CGRect(x: 94,y: 44,width: 280,height: 280))))
        XCTAssertEqual(map.flags.count, 1)
        XCTAssertLessThan(try XCTUnwrap(map.flags.first).x, 0)
        XCTAssertGreaterThan(try XCTUnwrap(map.flags.first).y, 0)
        XCTAssertEqual(try XCTUnwrap(map.heading), 2.35, accuracy: 0.35)
        let battle = try load("battle")
        let window = try XCTUnwrap(battle.cropping(to: CGRect(x: 80, y: 170, width: 3200, height: 1800)))
        for i in -1..<8 {
            let frame = GameFrame(try i < 0 ? window : load("frame-\(i)"))
            var seconds: Int?
            let result = Surroundings.inspect(frame, includeScene: true)
            XCTAssertEqual(result.bossBar, i < 0)
            XCTAssertTrue(result.flags.isEmpty)
            XCTAssertNotNil(result.heading)
            XCTAssertNil(result.pickup)
            if i >= 0 { XCTAssertNil(result.pressure) }
            if i > 0 { continue }
            _ = try Recognition.screenWithDiagnostics(frame) { seconds = $0 }
            XCTAssertEqual(seconds, i < 0 ? 188 : 240)
        }
    }
}

extension AdaptiveTests {
    func testPaladinOffers() {
        // The alternatives in offers 8, 10 and 12 were all selected favorites.
        func pick(_ primary: String, _ cards: [Offer]) -> Int? {
            let names = Set(cards.compactMap { $0.name.map(nameKey) })
            let reward = Reward(kind: .spell, offers: cards, reroll: .charges(3), heading: "Level-Up")
            let decision = decide(reward, preferred: names, freeChargesVerified: true,
                                  primarySpell: primary, preferNewSpells: true)
            guard case .choose(let winner) = decision else { return nil }
            return winner.id
        }
        let judgement = Offer(id: 1, name: "Judgement", rarity: .rare, rank: 4)
        XCTAssertEqual(pick("Hammer of Wrath", [
            Offer(id: 1, name: "Redemption", rarity: .rare, rank: 1, isNewSpell: true),
            Offer(id: 2, name: "Consecration", rarity: .common, rank: 2),
            Offer(id: 3, name: "Hammer of Wrath", rarity: .uncommon, rank: 2)]), 3)
        XCTAssertEqual(pick("Judgement", [
            judgement, Offer(id: 2, name: "Redemption", rarity: .legendary, rank: 2),
            Offer(id: 3, name: "Exorcism", rarity: .rare, rank: 2)]), 2)
        XCTAssertEqual(pick("Judgement", [
            Offer(id: 1, name: "Hammer of Justice", rarity: .common, rank: 4),
            Offer(id: 2, name: "Hammer of Wrath", rarity: .common, rank: 2),
            Offer(id: 3, name: "Judgement", rarity: .common, rank: 4)]), 3)
    }

    func testTreasurePriorityAfterSwapFilter() {
        func pick(_ cards: [Offer]) -> Int? {
            let priority = ["Talisman of Ephemeral Power","Star of Mystaria","Pristine Enchanted South Seas Kelp",
                            "Heavy Dark Iron Ring","Amulet of the Inferno: Consecration","Insignia of the Horde"]
            let reward = Reward(kind: .item, offers: cards, reroll: .charges(3), heading: "Treasure")
            let decision = decide(reward, itemPriority: priority.map(nameKey), freeChargesVerified: true,
                                  preferNewItems: true, autoReplaceLegendaryAmulets: true)
            guard case .choose(let winner) = decision else { return nil }
            return winner.id
        }
        XCTAssertEqual(pick([
            Offer(id: 1, name: "Star of Mystaria", rarity: .common, fillsEmptySlot: true),
            Offer(id: 2, name: "Heavy Dark Iron Ring", rarity: .common, fillsEmptySlot: true),
            Offer(id: 3, name: "Insignia of the Horde", rarity: .rare, fillsEmptySlot: true)]), 3)
        XCTAssertEqual(pick([
            Offer(id: 1, name: "Jeklik's Opaline Talisman", rarity: .rare, rank: 1, isAmulet: true),
            Offer(id: 2, name: "Talisman of Ephemeral Power", rarity: .rare, rank: 13),
            Offer(id: 3, name: "Insignia of the Horde", rarity: .epic, rank: 2)]), 2)
        XCTAssertEqual(pick([
            Offer(id: 1, name: "Talisman of Ephemeral Power", rarity: .common, rank: 13),
            Offer(id: 2, name: "Insignia of the Horde", rarity: .common, rank: 3),
            Offer(id: 3, name: "Amulet of the Inferno: Consecration", rarity: .legendary, rank: 1,
                  isAmulet: true, replaces: "Pristine Enchanted South Seas Kelp", replacesRank: 2)]), 1)
    }

    func testSceneSteeringAndInterruptions() throws {
        let clock = ContinuousClock()
        var state = Adaptive()
        var settings = AdaptiveSettings(useScene: true)
        func choose(_ scene: Surroundings, hp: Int = 90, time: Int = 80) -> AdaptiveMove {
            state.decide(scene, health: hp, seconds: time, bosses: BossHistory(), settings: settings,
                         direction: .left, now: clock.now)
        }
        let xp = Surroundings(pickup: .right)
        XCTAssertEqual(choose(xp).direction, .right)
        XCTAssertEqual(choose(Surroundings(pressure: .left, pickup: .right, crowded: true)).reason, "Avoiding crowd")
        XCTAssertEqual(choose(xp, hp: 40).reason, "Escape")
        XCTAssertEqual(choose(xp, time: 25).reason, "Preparing for boss")
        settings.useScene = false
        XCTAssertEqual(choose(xp).reason, "Wide circle")
        XCTAssertEqual(choose(Surroundings()).mode, .circle)
    }

    func testCloseFlagNeedsConfirmationAtCutoff() throws {
        var state = Adaptive(), bosses = BossHistory()
        try bosses.read(event(#"{"type":"start"}"#))
        var now = ContinuousClock.now
        func step(_ flags: [MapTarget], seconds: Int) -> String {
            now += .milliseconds(350)
            return state.decide(Surroundings(heading: 0, flags: flags), health: 60, seconds: seconds,
                                bosses: bosses, settings: .init(hunt: true), direction: .left, now: now).reason
        }
        XCTAssertEqual(step([MapTarget(x: 20, y: 0)], seconds: 31), "Approaching flag")
        XCTAssertEqual(step([], seconds: 30), "Preparing for boss")
        XCTAssertEqual(step([], seconds: 29), "Fighting guardian")
        state.interrupt()
        XCTAssertEqual(step([], seconds: 20), "Fighting guardian")
    }
}

extension AdaptiveTests {
    func testSceneIndicators() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1680, height: 987, bitsPerComponent: 8,
            bytesPerRow: 1680*4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        func inspect() throws -> Surroundings {
            Surroundings.inspect(GameFrame(try XCTUnwrap(context.makeImage())), includeScene: true)
        }
        context.setFillColor(red: 0.35, green: 0.35, blue: 0.35, alpha: 1)
        context.fill(CGRect(x: 0,y: 0,width: 1680,height: 987))
        XCTAssertNil(try inspect().pressure)
        context.setFillColor(red: 0.1, green: 0.8, blue: 1, alpha: 1)
        context.fill(CGRect(x: 1200, y: 420, width: 15, height: 15))
        XCTAssertEqual(try inspect().pickup, .right)
        context.setFillColor(red: 0.9, green: 0.1, blue: 0.08, alpha: 1)
        context.fill(CGRect(x: 1150, y: 500, width: 85, height: 10))
        let danger = try inspect()
        XCTAssertNil(danger.pickup)
        XCTAssertEqual(danger.pressure, .left)
        context.setFillColor(red: 1, green: 1, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 250, y: 330, width: 1050, height: 420))
        let obscured = try inspect()
        XCTAssertNil(obscured.pickup)
        XCTAssertNil(obscured.pressure)
        XCTAssertTrue(obscured.crowded)
    }

    func testSavedSessionCompatibility() throws {
        guard let path = ProcessInfo.processInfo.environment["COMPANION_CAPTURE_DIR"] else {
            throw XCTSkip("Local replay unavailable")
        }
        let dir = URL(fileURLWithPath: path)
        let saved = try JSONDecoder().decode(Library.self, from: Data(contentsOf: dir.appendingPathComponent("catalog.json")))
        let restored = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(saved.spellNames(for: saved.hero), restored.spellNames(for: saved.hero))
        XCTAssertEqual(saved.favoriteItems(for: saved.hero).map(\.id), restored.favoriteItems(for: saved.hero).map(\.id))
        var decoder = GameLogDecoder()
        var history = BossHistory()
        var starts = 0, guardians = 0, arrivals = 0
        let data = try Data(contentsOf: dir.appendingPathComponent("game.log"))
        for entry in decoder.consume(data, at: .now) {
            if case .malformed = entry { XCTFail("Undecodable saved event") }
            guard case let .event(event, _) = entry else { continue }
            history.read(event)
            if event.type == "start" { starts += 1; XCTAssertTrue(history.clear) }
            if event.type == "banner" && event.kind == "guardian" { guardians += 1 }
            if event.type == "banner" && event.kind == "boss" { arrivals += 1; XCTAssertTrue(history.active) }
        }
        XCTAssertGreaterThan(starts, 0)
        XCTAssertGreaterThan(guardians, 0)
        XCTAssertGreaterThan(arrivals, 0)
    }
}
