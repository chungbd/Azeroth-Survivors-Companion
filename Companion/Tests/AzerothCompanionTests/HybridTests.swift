import AppKit
import XCTest
@testable import AzerothCompanion

final class HybridTests: XCTestCase {
    private let now = ContinuousClock().now

    private func event(_ json: String) throws -> GameEvent {
        try JSONDecoder().decode(GameEvent.self, from: Data(json.utf8))
    }

    func testEachLevelUpWaitsForItsOwnFreshFrame() throws {
        var state = RewardLogState()
        let first = try event(#"{"type":"choices","offer":1,"why":"levelup"}"#)
        let second = try event(#"{"type":"choices","offer":2,"why":"levelup"}"#)
        for (offset, offer) in [first, second].enumerated() {
            let arrival = now + .seconds(offset)
            XCTAssertTrue(state.offer(offer, at: arrival))
            let pending = try XCTUnwrap(state.pending)
            XCTAssertTrue(pending.waitingForTransition(from: .spell, at: arrival + .milliseconds(599)))
            XCTAssertFalse(pending.waitingForTransition(from: .spell, at: arrival + .milliseconds(600)))
        }
    }

    func testRetryCanVerifyClassFromCatalogOnlyWhenAllCardsMatch() throws {
        let offer = try event("""
        {"type":"choices","offer":8,"why":"levelup","level":8,"choices":[
          {"kind":"new","name":"Exorcism","rarity":0},
          {"kind":"upgrade","name":"Holy Wrath","rarity":0,"rank":3},
          {"kind":"upgrade","name":"Redemption","rarity":0,"rank":3}]}
        """)
        var library = Library()
        library.hero = .paladin
        library.spells = ["Exorcism", "Holy Wrath", "Redemption"].map {
            CatalogEntry(id: nameKey($0), name: $0, group: "Paladin", details: [])
        }
        XCTAssertNil(offer.retryClassMismatch(readyClass: nil, library: library))
        XCTAssertNotNil(offer.retryClassMismatch(readyClass: "Mage", library: library))
        library.spells.removeLast()
        XCTAssertNotNil(offer.retryClassMismatch(readyClass: nil, library: library))
        var cards = try XCTUnwrap(offer.reward(heading: "Level 8"))
        XCTAssertNil(offer.skillMismatch(cards))
        cards.offers[2].rarity = .epic
        XCTAssertTrue(offer.skillMismatch(cards)?.contains("Card 3 rarity") == true)
        cards.offers[1].name = nil
        XCTAssertTrue(offer.skillMismatch(cards)?.contains("Card 2 name") == true)
    }

    func testGuardianWaitsForLevelUpToDisappearAndBoundsSlotRetryPerOffer() throws {
        var state = RewardLogState()
        let level = try event(#"{"type":"choices","offer":20,"why":"levelup"}"#)
        let guardian = try event(#"{"type":"choices","offer":21,"why":"guardian"}"#)
        XCTAssertTrue(state.offer(level, at: now))
        state.send(.choice, offer: 20, at: now)
        let arrival = now + .milliseconds(110)
        XCTAssertTrue(state.offer(guardian, at: arrival))
        let pending = try XCTUnwrap(state.pending)
        XCTAssertTrue(pending.waitingForTransition(from: .spell, at: arrival + .milliseconds(500)))
        XCTAssertTrue(pending.waitingForTransition(from: .item, at: arrival + .milliseconds(599)))
        XCTAssertFalse(pending.waitingForTransition(from: .item, at: arrival + .milliseconds(700)))
        XCTAssertFalse(pending.waitingForTransition(from: .spell, at: arrival + .milliseconds(1500)))
        XCTAssertTrue(state.retryItemSlots(at: arrival + .seconds(2)))
        XCTAssertFalse(state.retryItemSlots(at: arrival + .milliseconds(2300)))
        XCTAssertTrue(state.reserveInput(.choice, for: guardian, at: arrival + .seconds(3), slot: 3))
        XCTAssertFalse(state.reserveInput(.choice, for: guardian, at: arrival + .seconds(4), slot: 3))
        let cache = try event(#"{"type":"choices","offer":22,"why":"cache"}"#)
        XCTAssertTrue(state.offer(cache, at: arrival + .seconds(5)))
        XCTAssertTrue(state.retryItemSlots(at: arrival + .seconds(6)))
        state.requireManual()
        XCTAssertFalse(state.retryItemSlots(at: arrival + .seconds(7)))
    }

    @MainActor
    func testTreasureHistoryRecordsOnlyResolvedHandsAndKeepsRepeatedPicks() throws {
        let run = HybridRun(game: FakeMovementInput(), connected: true, movement: .standing, direction: .left,
                            turnInterval: .milliseconds(250), avoid: false, expectedClass: .paladin, diagnostics: nil)
        func offer(_ id: Int) throws {
            let hand = try event("""
            {"type":"choices","why":"cache","offer":\(id),"choices":[
              {"kind":"ring","name":"Ring"},{"kind":"trinket","name":"Gem"},{"kind":"amulet","name":"Charm"}]}
            """)
            run.receive([.event(hand, .now)])
        }
        try offer(1)
        run.reward.send(.choice, offer: 1, at: .now, slot: 2)
        XCTAssertTrue(run.treasurePicks.isEmpty)
        try offer(2)
        run.reward.requireManual()
        run.observeTreasureAction(.card(2))
        let resume = try event(#"{"type":"resume"}"#)
        run.receive([.event(resume, .now), .event(resume, .now)])
        try offer(3)
        run.reward.send(.reroll(1), offer: 3, at: .now)
        try offer(4)
        run.reward.requireManual()
        run.receive([.event(resume, .now)])
        try offer(5)
        run.reward.send(.choice, offer: 5, at: .now, slot: 1)
        run.halt("user_stop")
        XCTAssertEqual(run.treasurePicks.map(\.source), [.bot, .player, .unknown])
        XCTAssertEqual(run.treasurePicks.compactMap(\.name), ["Gem", "Gem"])
    }

    func testHistorySelectionPersistsByClassAndKeepsRunOrder() throws {
        func run(_ hero: HeroClass, _ names: [String]) -> TreasureRun {
            TreasureRun(id: UUID(), hero: hero, finished: Date(), outcome: "returned_to_roster",
                        picks: names.map { TreasurePick(cards: [$0], slot: 1, source: .player) })
        }
        let first = run(.paladin, ["Charm", "Band", "Charm", "Gem"])
        let older = run(.paladin, ["Band", "Band"])
        let other = run(.druid, ["Charm", "Charm"])
        var history = ItemHistory(runs: [first, older, other])
        XCTAssertNil(history.priority(for: .paladin))
        history.selection["Paladin"] = .recommendations
        XCTAssertEqual(history.priority(for: .paladin), ["Band", "Gem", "Charm"])
        XCTAssertEqual(history.recommendations(for: .paladin).map(\.count), [2, 1, 1])
        history.selection["Paladin"] = .run(first.id)
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.json")
        try history.save(to: file)
        let restored = try JSONDecoder().decode(ItemHistory.self, from: Data(contentsOf: file))
        XCTAssertEqual(restored.priority(for: .paladin), ["Charm", "Band", "Gem"])
        XCTAssertNil(restored.priority(for: .druid))
        XCTAssertEqual(restored.runs.first?.names, ["Charm", "Band", "Charm", "Gem"])
    }

    func testHistorySlotEvidenceRequiresMatchingCardsAndKeepsReplacementGuard() {
        let cards = ["Ring", "Gem", "Charm"].enumerated().map {
            Offer(id: $0.offset + 1, name: $0.element, rarity: .rare, replacementUnclear: true)
        }
        var logged = Reward(kind: .item, offers: cards, reroll: .unknown, heading: "Treasure")
        var visible = logged
        visible.offers[0].replacementUnclear = false
        visible.offers[0].fillsEmptySlot = true
        visible.offers[1].replacementUnclear = false
        visible.offers[1].replaces = "Worn ring"
        visible.offers[2].name = "Wrong"
        logged.verifyItemSlots(with: visible)
        XCTAssertTrue(logged.offers[0].replacementUnclear)
        visible.offers[2].name = "Charm"
        logged.verifyItemSlots(with: visible)
        XCTAssertTrue(logged.offers[0].fillsEmptySlot)
        XCTAssertTrue(logged.offers[1].replacementUnclear)
        guard case .choose(let winner) = decide(logged, itemPriority: ["ring"], freeChargesVerified: false)
        else { return XCTFail("A verified empty slot should allow the historical pick") }
        XCTAssertEqual(winner.name, "Ring")
        XCTAssertEqual(Recognition.treasureSlot(at: CGPoint(x: 1680, y: 950)), 2)
        XCTAssertNil(Recognition.treasureSlot(at: CGPoint(x: 2300, y: 1800)))
    }

    func testDecoderJoinsFragmentsSkipsOrdinaryOutputAndRecoversFromMalformedLines() throws {
        var decoder = GameLogDecoder()
        let first = decoder.consume(Data("INFO benilla build 0.2.0+1383\r\nrogue: {\"ty".utf8), at: now)
        XCTAssertEqual(first.count, 1)
        guard case .build(let build) = first[0] else { return XCTFail("Expected a build line") }
        XCTAssertEqual(build, "0.2.0+1383")
        let next = decoder.consume(Data("pe\":\"start\"}\nrogue: broken\nrogue: {\"type\":\"paused\"}\n".utf8), at: now)
        XCTAssertEqual(next.count, 3)
        guard case .event(let start, _) = next[0], case .malformed = next[1],
              case .event(let pause, _) = next[2] else { return XCTFail("Expected start, malformed, and pause") }
        XCTAssertEqual(start.type, "start")
        XCTAssertEqual(pause.type, "paused")
    }

    func testLogSpellOffersKeepCardOrderRanksAndFreeRerollSafeguard() throws {
        let log = try event("""
        {"type":"choices","offer":1,"why":"levelup","level":2,"rerolls":4,"rerollCost":0,"choices":[
          {"kind":"new","title":"New: Corruption","name":"Corruption","rarity":0,"rarityName":"Common"},
          {"kind":"upgrade","title":"Rank 2 → 3","name":"Fear","rarity":2,"rarityName":"Rare"},
          {"kind":"upgrade","name":"Drain Life","rank":2,"rarity":2,"rarityName":"Rare"}
        ]}
        """)
        let reward = try XCTUnwrap(log.reward(heading: "level2"))
        XCTAssertEqual(reward.offers.map(\.id), [1, 2, 3])
        XCTAssertEqual(reward.offers.map(\.rank), [1, 3, 2])
        XCTAssertEqual(reward.reroll, .charges(4))
        guard case .choose(let preferred) = decide(reward, preferred: ["corruption", "fear", "drainlife"],
                                                   freeChargesVerified: false) else { return XCTFail() }
        XCTAssertEqual(preferred.id, 3)
        guard case .wait = decide(reward, preferred: ["mindflay"], freeChargesVerified: false),
              case .reroll = decide(reward, preferred: ["mindflay"], freeChargesVerified: true) else { return XCTFail() }
        let paid = try event("""
        {"type":"choices","offer":1,"why":"levelup","rerolls":1,"rerollCost":50,"choices":[
          {"kind":"new","name":"Corruption","rarity":0},{"kind":"new","name":"Fear","rarity":1},
          {"kind":"new","name":"Drain Life","rarity":2}]}
        """)
        XCTAssertEqual(paid.reward(heading: "Level Up")?.reroll, .paid)
    }

    func testPaladinTreasurePausesOnlyForCompetingFavoriteAndNewUnlistedAmulet() throws {
        let priority = ["Archimtiros' Ring of Reckoning", "Master Dragonslayer's Ring", "Star of Mystaria",
                        "Pristine Enchanted South Seas Kelp", "Amulet of the Inferno: Consecration",
                        "Insignia of the Horde"].map(nameKey)
        func pick(_ id: Int, _ cards: String, ask: Bool = true) throws -> Decision {
            let why = [53, 68].contains(id) ? "guardian" : "cache"
            let log = try event("""
            {"type":"choices","why":"\(why)","offer":\(id),"rerolls":3,"rerollCost":0,"choices":[\(cards)]}
            """)
            let hand = try XCTUnwrap(log.reward(heading: "Treasure"))
            XCTAssertFalse(hand.offers.contains(where: \.replacementUnclear))
            return decide(hand, itemPriority: priority, freeChargesVerified: true, preferNewItems: true,
                          autoReplaceLegendaryAmulets: true, preferOverAmuletUpgrade: .epic,
                          askBeforeAmuletUpgrade: ask, unlistedAmuletMinimumRarity: .legendary)
        }
        let competing = """
        {"kind":"trinket","name":"Star of Mystaria","rank":3,"rarity":3,"lines":"+42% » +53% max health"},
        {"kind":"amulet","name":"Amulet of the Inferno: Consecration","rank":2,"rarity":4,"lines":"+50% » +60% area"},
        {"kind":"ring","name":"Master Dragonslayer's Ring","rank":3,"rarity":1,"lines":"+14% » +18% critical strike"}
        """
        guard case .wait(let reason) = try pick(36, competing),
              case .choose(let star) = try pick(36, competing, ask: false) else { return XCTFail() }
        XCTAssertTrue(reason.contains("Legendary amulet upgrade"))
        XCTAssertEqual(star.id, 1)

        let commonGear = """
        {"kind":"ring","name":"Archimtiros' Ring of Reckoning","rank":3,"rarity":0,"lines":"+9.5% » +10.5% damage reduction"},
        {"kind":"trinket","name":"Insignia of the Horde","rank":2,"rarity":0,"lines":"+18% » +26% experience"}
        """
        guard case .choose(let inferno) = try pick(39, """
        \(commonGear),
        {"kind":"amulet","name":"Amulet of the Inferno: Consecration","rank":3,"rarity":4,"lines":"+60% » +69% area"}
        """) else { return XCTFail("The listed Legendary upgrade should win") }
        XCTAssertEqual(inferno.id, 3)

        let eye = "Eye of the Splitting Sky: Judgement"
        guard case .choose(let middle) = try pick(53, """
        {"kind":"amulet","name":"Pristine Enchanted South Seas Kelp","rarity":0,"replaces":"\(eye)","replacesRank":2},
        {"kind":"amulet","name":"\(eye)","rank":3,"rarity":4,"lines":"Judgement: +24% » +28% damage"},
        {"kind":"ring","name":"Master Dragonslayer's Ring","rank":3,"rarity":0,"lines":"+14% » +17% critical strike"}
        """), case .choose(let right) = try pick(68, """
        \(commonGear),
        {"kind":"amulet","name":"\(eye)","rank":5,"rarity":4,"lines":"Judgement: +31% » +34% damage"}
        """) else { return XCTFail("The worn Eye should be eligible even before it enters item history") }
        XCTAssertEqual([middle.id, right.id], [2, 3])
        XCTAssertEqual([middle.name, right.name], [eye, eye])

        guard case .wait(let review) = try pick(70, """
        {"kind":"trinket","name":"Insignia of the Horde","rank":4,"rarity":3,"lines":"+38% » +49% experience"},
        {"kind":"amulet","name":"Choker of the Fire Lord","rarity":4,"replaces":"\(eye)","replacesRank":5},
        {"kind":"ring","name":"Master Dragonslayer's Ring","rank":5,"rarity":0,"lines":"+23% » +26% critical strike"}
        """) else { return XCTFail("A new unlisted Legendary amulet still needs review") }
        XCTAssertTrue(review.contains("Choker of the Fire Lord"))
    }

    func testRankedStatsDoNotOverrideAmbiguousSlotsOrExplicitSwaps() throws {
        let log = try event("""
        {"type":"choices","offer":1,"why":"cache","choices":[
          {"kind":"amulet","name":"Charm","rank":2,"rarity":4,"lines":"+20% damage"},
          {"kind":"ring","name":"Band","rank":1,"rarity":3,"lines":"+10% » +20% damage"},
          {"kind":"amulet","name":"Pendant","rank":2,"rarity":4,"lines":"+10% » +20% damage",
           "replaces":"Charm","replacesRank":4}]}
        """)
        let hand = try XCTUnwrap(log.reward(heading: "Treasure"))
        XCTAssertEqual(hand.offers.map(\.replacementUnclear), [true, true, false])
        XCTAssertFalse(hand.offers.contains(where: \.upgradesWornLegendaryAmulet))
        XCTAssertFalse(hand.offers[2].canReplaceAmulet)
    }

    func testGuardianOffer43SkipsRankOneMedallionOverRankFivePendant() throws {
        let log = try event("""
        {"type":"choices","offer":43,"why":"guardian","rerolls":2,"rerollCost":0,"choices":[
          {"kind":"ring","name":"Ring of Spell Power","rank":2,"rarity":1},
          {"kind":"ring","name":"Archimtiros' Ring of Reckoning","rank":2,"rarity":0},
          {"kind":"amulet","name":"Medallion of Steadfast Might","rarity":2,
           "replaces":"Malice Stone Pendant","replacesRank":5,"replacesRarity":3}
        ]}
        """)
        var hand = try XCTUnwrap(log.reward(heading: "Guardian hoard"))
        XCTAssertEqual(hand.offers[2].rank, 1)
        XCTAssertEqual(hand.offers[2].replacesRank, 5)
        // The game shows both ring upgrades on the visible cards.
        for index in 0...1 { hand.offers[index].replacementUnclear = false }
        let priorities = [2, 1, 0].map { nameKey(hand.offers[$0].name!) }
        func pick(_ list: [String]) -> Decision {
            decide(hand, itemPriority: list, freeChargesVerified: true, preferNewItems: true,
                   autoReplaceLegendaryAmulets: true)
        }
        guard case .choose(let ring) = pick(priorities + ["malicestonependant"]),
              case .wait = pick([priorities[0]]) else { return XCTFail("Skip the swap without rerolling") }
        XCTAssertEqual(ring.id, 2, "Higher-priority ring wins a one-tier gap after the unsafe swap is excluded")
        hand.offers[2].replacesRank = nil
        guard case .wait = pick([priorities[0]]) else { return XCTFail("Missing worn rank must block replacement") }
        hand.offers[2].replacesRank = 1
        guard case .choose(let medallion) = pick(priorities) else { return XCTFail("Equal rank is eligible") }
        XCTAssertEqual(medallion.id, 3)
        hand.offers[2].rank = 2
        guard case .choose(let upgrade) = pick(priorities) else { return XCTFail("Higher rank is eligible") }
        XCTAssertEqual(upgrade.id, 3)
    }

    @MainActor
    func testAmuletEnterRequiresMatchingCurrentBotPickAndCanOnlyFireOnce() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .standing, direction: .left,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        let dialog = AmuletDialog(worn: "Old Pendant", replacement: "Medallion of Steadfast\nMight")
        func select(_ id: Int, age: Duration = .zero, wornRank: Int = 1) throws -> RewardLogState {
            let hand = try event("""
            {"type":"choices","offer":\(id),"why":"cache","choices":[
              {"kind":"ring","name":"Ring","rarity":1},{"kind":"ring","name":"Band","rarity":1},
              {"kind":"amulet","name":"Medallion of Steadfast Might","rarity":2,
               "replaces":"Old Pendant","replacesRank":\(wornRank)}]}
            """)
            run.receive([.event(hand, .now)])
            run.reward.send(.choice, offer: id, at: .now - age, slot: 3, revision: run.revision)
            return run.reward
        }
        let session = try select(1)
        XCTAssertFalse(try run.confirmAmulet(dialog, session: session, enabled: false))
        XCTAssertFalse(try run.confirmAmulet(.init(worn: "Old Pendant Rank 5", replacement: dialog.replacement),
                                             session: session, enabled: true))
        XCTAssertFalse(try run.confirmAmulet(.init(worn: dialog.worn, replacement: "Other"),
                                             session: session, enabled: true))
        XCTAssertTrue(game.taps.isEmpty)
        XCTAssertTrue(try run.confirmAmulet(dialog, session: session, enabled: true))
        XCTAssertFalse(try run.confirmAmulet(dialog, session: session, enabled: true))
        let stale = try select(2, age: .seconds(6))
        XCTAssertFalse(try run.confirmAmulet(dialog, session: stale, enabled: true))
        let downgrade = try select(3, wornRank: 5)
        XCTAssertFalse(try run.confirmAmulet(dialog, session: downgrade, enabled: true))
        let cancelled = try select(4)
        XCTAssertFalse(try run.confirmAmulet(dialog, session: session, enabled: true))
        run.observeTreasureAction(.cancel)
        XCTAssertFalse(try run.confirmAmulet(dialog, session: cancelled, enabled: true))
        let manual = try select(5)
        run.reward.requireManual()
        XCTAssertFalse(try run.confirmAmulet(dialog, session: manual, enabled: true))
        run.observeTreasureAction(.pointer(CGPoint(x: 1840, y: 1650)))
        run.confirmResponse("game_log_resume")
        XCTAssertEqual(run.treasurePicks.last?.slot, 3)
        XCTAssertEqual(run.treasurePicks.last?.source, .player)
        XCTAssertEqual(game.taps, [36])
    }

    func testTreasureReplacementAndIncompleteOffersStayManual() throws {
        let log = try event("""
        {"type":"choices","offer":3,"why":"guardian","rerolls":0,"rerollCost":0,"choices":[
          {"kind":"amulet","name":"Doomstone","rarity":4,"replaces":"Worn Charm"},
          {"kind":"ring","name":"Silver Ring","rarity":1,"lines":"Takes a ring slot · 1/2"},
          {"kind":"trinket","name":"Iron Trinket","rarity":3}
        ]}
        """)
        let reward = try XCTUnwrap(log.reward(heading: "Guardian hoard"))
        XCTAssertEqual(reward.offers[0].replaces, "Worn Charm")
        XCTAssertTrue(reward.offers[1].fillsEmptySlot)
        XCTAssertTrue(reward.offers[2].replacementUnclear)
        guard case .reviewAmulet = decide(reward, itemPriority: ["doomstone"], freeChargesVerified: false),
              case .wait = decide(reward, itemPriority: ["irontrinket"], freeChargesVerified: false,
                                  autoReplaceLegendaryAmulets: true) else { return XCTFail() }
        let incomplete = try event(#"{"type":"choices","offer":4,"why":"cache","choices":[{"kind":"ring","name":"Silver Ring"}]}"#)
        XCTAssertNil(incomplete.reward(heading: "Treasure"))
    }

    func testRewardGateDeduplicatesAndKeepsManualDecisionLatchedAcrossLateEvents() throws {
        var gate = RewardLogState()
        let offer = try event(#"{"type":"choices","offer":2,"rerolls":4}"#)
        let reroll = try event(#"{"type":"choices","offer":2,"rerolls":3}"#)
        let next = try event(#"{"type":"choices","offer":3,"rerolls":3}"#)
        XCTAssertTrue(gate.offer(offer, at: now))
        gate.send(.reroll(4), offer: 2, at: now)
        XCTAssertFalse(gate.offer(offer, at: now))
        XCTAssertTrue(gate.submitted)
        XCTAssertTrue(gate.offer(reroll, at: now))
        XCTAssertFalse(gate.submitted)
        gate.send(.choice, offer: 2, at: now)
        XCTAssertTrue(gate.offer(next, at: now))
        XCTAssertFalse(gate.submitted)
        gate.requireManual()
        XCTAssertTrue(gate.offer(try event(#"{"type":"choices","offer":4}"#), at: now))
        XCTAssertTrue(gate.manual)
        gate.clearDialog()
        XCTAssertFalse(gate.manual)
        XCTAssertFalse(gate.offer(next, at: now))
        gate.reset()
        XCTAssertTrue(gate.offer(offer, at: now))
    }

    func testStartupSkillOfferRequiresMatchingCardsAndCannotSubmitTwice() throws {
        let offer = try event("""
        {"type":"choices","offer":4,"why":"levelup","level":2,"rerolls":4,"rerollCost":0,"choices":[
          {"kind":"new","name":"Corruption","rarity":0},
          {"kind":"new","name":"Fear","rarity":1},
          {"kind":"new","name":"Drain Life","rarity":2}]}
        """)
        let screen = try XCTUnwrap(offer.reward(heading: "Level 2"))
        XCTAssertTrue(offer.matchesVisibleSkillOffer(screen))
        XCTAssertFalse(offer.matchesVisibleSkillOffer(Reward(
            kind: .spell, offers: Array(screen.offers.reversed()), reroll: screen.reroll, heading: "Level 2"
        )))
        XCTAssertFalse(offer.matchesVisibleSkillOffer(Reward(
            kind: .spell, offers: screen.offers, reroll: screen.reroll, heading: "Level 3"
        )))

        var session = RewardLogState()
        let opened = now - .seconds(180)
        XCTAssertTrue(session.offer(offer, at: opened))
        XCTAssertEqual(session.pending?.received, opened)
        XCTAssertTrue(session.reserveInput(.reroll(4), for: offer, at: now))
        XCTAssertFalse(session.reserveInput(.choice, for: offer, at: now))
        let rerolled = try event(#"{"type":"choices","offer":4,"why":"levelup","level":2,"rerolls":3}"#)
        XCTAssertTrue(session.offer(rerolled, at: now))
        XCTAssertFalse(session.offer(offer, at: now))
        XCTAssertTrue(session.reserveInput(.choice, for: rerolled, at: now))
        XCTAssertFalse(session.reserveInput(.choice, for: rerolled, at: now))
        session.clearDialog()
        XCTAssertFalse(session.offer(offer, at: now))
        XCTAssertFalse(session.reserveInput(.choice, for: offer, at: now))
    }

    func testChoiceCanRetryOnceWhileOriginalReservationIsLive() throws {
        let offer = try event(#"{"type":"choices","offer":2,"why":"levelup"}"#)
        let next = try event(#"{"type":"choices","offer":3,"why":"levelup"}"#)
        let item = try event(#"{"type":"choices","offer":4,"why":"cache"}"#)
        var gate = RewardLogState()
        XCTAssertTrue(gate.offer(offer, at: now))
        XCTAssertTrue(gate.reserveInput(.choice, for: offer, at: now, slot: 2, revision: 1))
        let original = try XCTUnwrap(gate.submission)
        XCTAssertTrue(gate.canRetry(original, event: offer))
        XCTAssertFalse(gate.canRetry(original, event: next))
        var acknowledged = gate
        _ = acknowledged.clearDialog()
        XCTAssertFalse(acknowledged.canRetry(original, event: offer))
        var changed = gate
        XCTAssertTrue(changed.offer(next, at: now))
        XCTAssertFalse(changed.canRetry(original, event: offer))
        gate.recordRetry(at: now + .seconds(5))
        let retry = try XCTUnwrap(gate.submission)
        XCTAssertEqual(retry.attempts, 2)
        XCTAssertEqual(retry.firstSent, now)
        XCTAssertFalse(gate.canRetry(retry, event: offer))
        _ = gate.clearDialog()
        XCTAssertTrue(gate.offer(item, at: now))
        XCTAssertTrue(gate.reserveInput(.choice, for: item, at: now, slot: 2))
        XCTAssertFalse(gate.canRetry(try XCTUnwrap(gate.submission), event: item))
    }

    @MainActor
    func testClosingHoardDoesNotRecordAnotherPickOrBlockNextLoggedReward() throws {
        for kind in ["cache", "levelup"] {
            let run = HybridRun(game: FakeMovementInput(), connected: true, movement: .standing, direction: .left,
                                turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
            let hoard = try event("""
            {"type":"choices","offer":52,"why":"guardian","choices":[
              {"kind":"trinket","name":"Insignia of the Horde","rarity":1},
              {"kind":"ring","name":"Band of Accuria","rarity":1},
              {"kind":"trinket","name":"Talisman of Ephemeral Power","rarity":3}]}
            """)
            let start = ContinuousClock.now
            run.receive([.event(hoard, start)])
            run.reward.send(.choice, offer: 52, at: start, slot: 3)
            run.receive([.event(try event(#"{"type":"resume"}"#), start)])
            XCTAssertFalse(run.reward.missingLogConfirmed(for: .item, at: start))
            XCTAssertTrue(run.reward.missingLogConfirmed(for: .item, at: start + .seconds(1)))
            let hand = try XCTUnwrap(hoard.reward(heading: "Guardian hoard"))
            for unreadable in [0, 2, 3] {
                var fading = hand
                for i in 0..<unreadable { fading.offers[i].name = nil }
                run.beginVisibleTreasure(fading)
                XCTAssertNil(run.pendingTreasure)
            }
            let next = try event("""
            {"type":"choices","offer":53,"why":"\(kind)"}
            """)
            run.receive([.event(next, start + .seconds(2))])
            XCTAssertEqual(run.treasurePicks.count, 1)
            XCTAssertEqual(run.reward.pending?.event, next)
            XCTAssertFalse(run.reward.manual)
            XCTAssertFalse(run.reward.submitted)
        }
    }

    @MainActor
    func testManualWaitSurvivesLateOfferButDoesNotCarryIntoNextOffer() throws {
        let run = HybridRun(game: FakeMovementInput(), connected: true, movement: .circle, direction: .left,
                            turnInterval: .milliseconds(200), avoid: true, expectedClass: .druid, diagnostics: nil)
        run.reward.requireManual()
        let first = try event(#"{"type":"choices","offer":1,"why":"levelup"}"#)
        let second = try event(#"{"type":"choices","offer":2,"why":"levelup"}"#)
        run.receive([.event(first, ContinuousClock().now)])
        XCTAssertTrue(run.reward.manual)
        run.receive([.event(second, ContinuousClock().now)])
        XCTAssertFalse(run.reward.manual)
        XCTAssertEqual(run.reward.pending?.event, second)
    }

    func testCleanupSeparatesBotLogsFromRunLogsAndKeepsActiveRun() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let botLog = BotLog(url: root.appendingPathComponent("bot.log"))
        try botLog.append("status", "Running")
        try Data("Previously running".utf8).write(to: botLog.previousURL)
        let active = try RunDiagnostics(root: root, settings: [:]) { XCTFail($0) }
        let finished = try RunDiagnostics(root: root, settings: [:]) { XCTFail($0) }
        let completed = expectation(description: "Completed run log")
        finished.finish("user_stop") { completed.fulfill() }
        wait(for: [completed], timeout: 3)

        let result = try RunDiagnostics.clearCompleted(root: root)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(result.locked, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finished.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: botLog.url.path))
        try botLog.clear()
        try botLog.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: botLog.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: botLog.previousURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.folder.path))

        let flushed = expectation(description: "Active run log flushed")
        active.finish("user_stop") { flushed.fulfill() }
        wait(for: [flushed], timeout: 3)
    }

    func testHazardTrackerCoalescesAndExpiresHazardsAndTracksMotion() throws {
        var tracker = HazardTracker()
        for (id, shape) in ["circle", "line", "cone"].enumerated() {
            let warning = try event("""
            {"type":"hz","id":\(id + 1),"kind":"danger","shape":"\(shape)","t":10,"t1":11}
            """)
            XCTAssertTrue(tracker.add(warning, at: now))
            XCTAssertFalse(tracker.add(warning, at: now))
            tracker.markManeuver()
        }
        XCTAssertTrue(tracker.maneuverUsed)
        tracker.tick(10.5, positions: [[2, 10, 20, 30, 0]], at: now + .milliseconds(500))
        XCTAssertEqual(tracker.active[2]?.position, SIMD3(10, 20, 30))
        tracker.remove(2)
        XCTAssertNil(tracker.active[2])
        XCTAssertTrue(tracker.maneuverUsed)
        tracker.expire(at: now + .seconds(1))
        XCTAssertTrue(tracker.active.isEmpty)
        XCTAssertFalse(tracker.maneuverUsed)
        tracker.tick(12, at: now + .seconds(2))
        let late = try event(#"{"type":"hz","id":5,"kind":"danger","shape":"circle","t":10,"t1":11}"#)
        XCTAssertFalse(tracker.add(late, at: now + .seconds(2)))
    }

    func testProcessMonitorConsumesBothStreamsAndSignalsExit() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("game")
        try Data("""
        #!/bin/sh
        printf 'rogue: {"type":"start"}\n'
        printf 'rogue: {"type":"resume"}\n' >&2

        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let exit = expectation(description: "Output received before the exit signal")
        var events: [String] = []
        let monitor = try GameLogMonitor(executable: script, folder: root) { entries in
            for entry in entries {
                switch entry {
                case .event(let event, _): events.append(event.type)
                case .disconnected: exit.fulfill()
                default: break
                }
            }
        }
        wait(for: [exit], timeout: 3)
        XCTAssertFalse(monitor.isRunning)
        XCTAssertEqual(events, ["start", "resume"])
    }

    func testReopenLiveGameOutputReplaysStateAndContinuesPartialLine() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("game")
        let proceed = root.appendingPathComponent("proceed")
        defer { _ = FileManager.default.createFile(atPath: proceed.path, contents: nil) }
        try Data("""
        #!/bin/sh
        printf 'rogue: {"type":"start"}\n'
        printf 'rogue: {"type":"banner","kind":"boss","name":"Overlord"}\n'
        printf 'rogue: {"type":"choices","offer":8,"why":"levelup"}\n'
        printf 'rogue: {"type":"paused"}\n'
        printf 'rogue: {"type":"unpaused"' >&2
        touch written
        for i in $(seq 1 400); do
          if [ -f proceed ]; then
            printf '}\nrogue: {"type":"resume"}\n' >&2
            exit
          fi
          sleep .01
        done
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var first: GameLogMonitor? = try GameLogMonitor(executable: script, folder: root) { _ in }
        let pid = try XCTUnwrap(first?.pid)
        let written = root.appendingPathComponent("written")
        let deadline = ContinuousClock.now + .seconds(2)
        while !FileManager.default.fileExists(atPath: written.path), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
        first = nil
        XCTAssertNil(try GameLogMonitor.reopen(pid: pid + 1, folder: root))
        let (second, history) = try XCTUnwrap(GameLogMonitor.reopen(pid: pid, folder: root))
        func types(_ entries: [GameLogEntry]) -> [String] {
            entries.compactMap { if case .event(let event, _) = $0 { return event.type }; return nil }
        }
        XCTAssertEqual(types(history), ["start", "banner", "choices", "paused"])
        let exit = expectation(description: "The new reader follows the same game through to exit")
        var live: [String] = []
        second.start { entries in
            live += types(entries)
            if entries.contains(where: { if case .disconnected = $0 { return true }; return false }) {
                exit.fulfill()
            }
        }
        XCTAssertTrue(FileManager.default.createFile(atPath: proceed.path, contents: nil))
        wait(for: [exit], timeout: 3)
        XCTAssertEqual(live, ["unpaused", "resume"])
    }

    func testRunLogsFlushCorrelatedRecordsAndCroppedPNG() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let run = try RunDiagnostics(root: root, settings: ["class": .text("Warlock")]) { XCTFail($0) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 336, height: 210, bitsPerComponent: 8,
                                             bytesPerRow: 336, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let frame = GameFrame(try XCTUnwrap(context.makeImage()))
        run.event(.rewards, "choice_input", ["offerId": .integer(1)])
        run.recognition(state: "unknown", duration: 17, retried: true, health: nil, readingHealth: false,
                        unknownFrames: 1, reason: "HUD unreadable")
        run.crop("hud", frame: frame, regions: [Recognition.hudRegions[0]], enhanced: true)
        run.crop("hud", frame: frame, regions: [Recognition.hudRegions[0]], enhanced: true)
        let flushed = expectation(description: "Log flushed")
        run.finish("user_stop") { flushed.fulfill() }
        wait(for: [flushed], timeout: 3)
        let summary = try String(contentsOf: run.folder.appendingPathComponent("summary.txt"), encoding: .utf8)
        XCTAssertTrue(summary.contains("Status: user_stop"))
        XCTAssertTrue(summary.contains("Choice inputs sent: 1"))
        XCTAssertTrue(summary.contains("Failure screenshots: 2"))
        let path = run.folder.appendingPathComponent("recognition.jsonl")
        let records = try String(contentsOf: path, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        XCTAssertEqual(records.count, 3)
        let timestamp = try XCTUnwrap(records[0]["timestamp"] as? String)
        XCTAssertNotNil(try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
        XCTAssertTrue(timestamp.hasSuffix("Z"))
        XCTAssertEqual(Set(records.compactMap { $0["runID"] as? String }).count, 1)
        let details = try XCTUnwrap(records.last?["details"] as? [String: Any])
        let file = run.folder.appendingPathComponent(try XCTUnwrap(details["path"] as? String))
        let image = try GameFrame.load(file).image
        XCTAssertLessThan(image.width, frame.image.width)
        XCTAssertLessThan(image.height, frame.image.height)
    }

    func testRetentionKeepsActiveRunAndMarksUnfinishedSummaryInterrupted() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let active = try RunDiagnostics(root: root, settings: [:]) { XCTFail($0) }
        for index in 0..<35 {
            let dir = root.appendingPathComponent(String(format: "2026-11-01T00-00-%02dZ_", index) + UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            try Data().write(to: dir.appendingPathComponent(".lock"))
            try "Status: In progress\n".write(to: dir.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        }
        RunDiagnostics.prune(root: root)
        let folders = RunDiagnostics.runFolders(root: root)
        XCTAssertEqual(folders.count, 31)
        XCTAssertTrue(folders.contains { $0.lastPathComponent == active.folder.lastPathComponent })
        let summary = try String(contentsOf: folders[1].appendingPathComponent("summary.txt"), encoding: .utf8)
        XCTAssertEqual(summary, "Status: Interrupted\n")
        let flushed = expectation(description: "Log flushed")
        active.finish("user_stop") { flushed.fulfill() }
        wait(for: [flushed], timeout: 3)
    }

    @MainActor
    func testLiveCircleEditsKeepTheCurrentGuardianUntilModeChanges() throws {
        let run = HybridRun(game: FakeMovementInput(), connected: true, movement: .adaptive, direction: .left,
                            turnInterval: .milliseconds(250), avoid: true, expectedClass: .paladin, diagnostics: nil)
        var bosses = BossHistory()
        try bosses.read(event(#"{"type":"start"}"#))
        let start = ContinuousClock.now
        for (i, scene) in [Surroundings(heading: 0, flags: [MapTarget(x: 25, y: 0)]),
                           Surroundings(heading: 0, bossBar: true)].enumerated() {
            _ = run.adaptive.decide(scene, health: 90, seconds: 90, bosses: bosses,
                                    settings: .init(hunt: true, guardianCircleInterval: run.turnInterval),
                                    direction: run.direction, now: start + .milliseconds(i * 500))
        }
        XCTAssertEqual(run.adaptive.hunt, .fighting)
        run.updateMovement(.adaptive, direction: .right, turnInterval: .milliseconds(200), recovery: .turnOnce)
        XCTAssertEqual(run.adaptive.hunt, .fighting)
        run.updateMovement(.forward, direction: .right, turnInterval: .milliseconds(200), recovery: .turnOnce)
        XCTAssertEqual(run.adaptive.hunt, .idle)
    }

    @MainActor
    func testLiveMovementChangesReleaseKeysAndRestoreLatestSteeringAfterDodge() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .forward, direction: .left,
                            turnInterval: .milliseconds(250), avoid: true, expectedClass: .mage, diagnostics: nil)
        let clock = ContinuousClock()
        run.gameplaySeen(at: clock.now)
        let warning = try event(#"{"type":"hz","id":41,"kind":"danger","shape":"line","t":1,"t1":2}"#)
        run.receive([.event(warning, clock.now)])
        XCTAssertTrue(run.dodging)
        run.updateMovement(.circle, direction: .right, turnInterval: .milliseconds(800), recovery: .off)
        XCTAssertTrue(run.dodging)
        run.receive([.event(try event(#"{"type":"hzend","id":41}"#), clock.now)])
        XCTAssertEqual(game.steering, .circle)
        XCTAssertEqual(game.steeringDirection, .right)
        XCTAssertEqual(game.steeringInterval, .milliseconds(800))
        XCTAssertEqual(run.circle.recovery, .off)

        run.updateMovement(.circle, direction: .left, turnInterval: .milliseconds(400), recovery: .turnOnce)
        XCTAssertNil(game.steering)
        XCTAssertEqual(run.circle.normalSteering, .circle)
        XCTAssertEqual(run.circle.recovery, .turnOnce)
        try game.steer(run.direction, turnInterval: run.turnInterval, mode: run.circle.normalSteering)
        let next = try event(#"{"type":"hz","id":42,"kind":"danger","shape":"line","t":2,"t1":3}"#)
        run.receive([.event(next, clock.now)])
        XCTAssertTrue(game.dodgeKeysDown)
        run.updateMovement(.standing, direction: .left, turnInterval: .milliseconds(400), recovery: .turnOnce)
        XCTAssertFalse(run.dodging)
        XCTAssertFalse(game.dodgeKeysDown)
        XCTAssertNil(game.steering)
        XCTAssertNil(run.endReason)
    }

    @MainActor
    func testSkillEditsApplyWhenCompleteAndPreservePendingReward() throws {
        let run = HybridRun(game: FakeMovementInput(), connected: true, movement: .standing, direction: .left,
                            turnInterval: .milliseconds(250), avoid: true, expectedClass: .mage, diagnostics: nil)
        var library = Library()
        library.spells = (1...7).map {
            CatalogEntry(id: String($0), name: "Spell \($0)", group: "Mage", details: [])
        }
        library.setSpells(Set(library.spells.prefix(6).map(\.id)), for: .mage)
        run.updateSkills(from: library)
        library.primaryID = "1"
        run.updateSkills(from: library)
        XCTAssertEqual(run.primarySpell, "Spell 1")
        let original = run.skillNames
        XCTAssertEqual(original.count, 6)
        let offer = try event(#"{"type":"choices","offer":5,"why":"levelup"}"#)
        run.receive([.event(offer, ContinuousClock.now)])
        library.activeSkillSet = .two
        run.updateSkills(from: library)
        XCTAssertEqual(run.skillNames, original)
        XCTAssertEqual(run.primarySpell, "Spell 1")
        library.setSpells(Set(library.spells.suffix(5).map(\.id)), for: .mage)
        run.updateSkills(from: library)
        XCTAssertEqual(run.skillNames, original)
        XCTAssertEqual(run.primarySpell, "Spell 1")
        library.setSpells(Set(library.spells.suffix(6).map(\.id)), for: .mage)
        run.updateSkills(from: library)
        XCTAssertNil(run.primarySpell)
        library.primaryID = "7"
        let saved = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(saved.primaryName, "Spell 7")
        XCTAssertTrue(run.skillNames.contains("spell7"))
        XCTAssertFalse(run.skillNames.contains("spell1"))
        XCTAssertEqual(run.reward.pending?.event, offer)
        library.activeSkillSet = .one
        run.updateSkills(from: library)
        XCTAssertEqual(run.skillNames, original)
        XCTAssertEqual(run.primarySpell, "Spell 1")
    }

    @MainActor
    func testUnreadableHealthReleasesMovementAndPausesAfterOneSecond() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .adaptive, direction: .right,
                            turnInterval: .milliseconds(200), avoid: true, expectedClass: .paladin, diagnostics: nil)
        let start = ContinuousClock.now
        for index in 0..<8 {
            let time = start + .milliseconds(125 * index)
            let sample = CombatFrame(time: time, blocker: nil, elapsed: 40, score: true)
            XCTAssertNil(try run.observeCombat(sample, threshold: 30, at: time, schedule: false))
            XCTAssertNil(game.steering)
            XCTAssertTrue(game.taps.isEmpty)
        }
        let time = start + .seconds(1)
        let sample = CombatFrame(time: time, blocker: nil, elapsed: 41, score: true)
        XCTAssertNotNil(try run.observeCombat(sample, threshold: 30, at: time, schedule: false))
        XCTAssertEqual(run.endReason, "health_unreadable")
        XCTAssertNil(try run.observeCombat(sample, threshold: 30, at: time, schedule: false))
        XCTAssertEqual(game.taps, [53])
    }

    @MainActor
    func testIndependentLowHealthCheckHonorsThresholdAndManualStop() throws {
        for manuallyStopped in [false, true] {
            let game = FakeMovementInput()
            let run = HybridRun(game: game, connected: false, movement: .circle, direction: .right,
                                turnInterval: .milliseconds(200), avoid: false,
                                expectedClass: .paladin, diagnostics: nil)
            let time = ContinuousClock.now
            if manuallyStopped { run.halt("user_stop") }
            let sample = CombatFrame(time: time, blocker: nil, health: 30, elapsed: 40, score: true)
            _ = try run.observeCombat(sample, threshold: 30, at: time, schedule: false)
            XCTAssertNil(game.steering)
            XCTAssertEqual(run.endReason, manuallyStopped ? "user_stop" : "low_health")
            XCTAssertEqual(game.taps, manuallyStopped ? [] : [53])
        }
    }

    @MainActor
    func testCaptureDeadlineReleasesInputAndRejectsLateFrame() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .right,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        let start = ContinuousClock.now
        let revision = run.inputRevision
        let first = CombatFrame(time: start, blocker: nil, health: 80, elapsed: 40, score: true)
        _ = try run.observeCombat(first, threshold: 30, at: start, schedule: false)
        _ = try run.observeCombat(first, threshold: 30, at: start + .milliseconds(200), schedule: false)
        run.checkCombatDeadline(at: start + .milliseconds(249), schedule: false)
        XCTAssertNotNil(game.steering)
        run.checkCombatDeadline(at: start + .milliseconds(250), schedule: false)
        XCTAssertNil(game.steering)
        let late = CombatFrame(time: start + .milliseconds(200), blocker: nil, health: 80, elapsed: 40, score: true)
        _ = try run.observeCombat(late, threshold: 30, at: start + .milliseconds(260), schedule: false)
        XCTAssertFalse(run.canSteer(revision: revision, at: start + .milliseconds(260)))
        XCTAssertFalse(run.hasCombatEvidence(at: start + .milliseconds(260)))
        XCTAssertTrue(game.taps.isEmpty)
    }

    @MainActor
    func testCaptureWatchdogReleasesKeysWithoutAnotherScreenRead() async throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: false, movement: .forward, direction: .right,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        let released = expectation(description: "Capture watchdog released movement")
        let start = ContinuousClock.now
        game.onReleaseMovement = {
            XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(250))
            released.fulfill()
        }
        let sample = CombatFrame(time: start, blocker: nil, health: 80, elapsed: 40, score: true)
        _ = try run.observeCombat(sample, threshold: 30, at: start)
        await fulfillment(of: [released], timeout: 2)
        XCTAssertNil(game.steering)
        XCTAssertTrue(game.taps.isEmpty)
    }

    @MainActor
    func testHealthRetryCancelsOnRecoveryOverlayOrMissingFrames() throws {
        for interruption in ["healthy", "reward_visible", "capture_stale", "disabled"] {
            let game = FakeMovementInput()
            let run = HybridRun(game: game, connected: false, movement: .forward, direction: .right,
                                turnInterval: .milliseconds(200), avoid: false,
                                expectedClass: .paladin, diagnostics: nil)
            let start = ContinuousClock.now
            for index in 0..<8 {
                let time = start + .milliseconds(125 * index)
                _ = try run.observeCombat(CombatFrame(time: time, blocker: nil, elapsed: 40, score: true),
                                          threshold: 30, at: time, schedule: false)
            }
            let time = start + .seconds(1)
            if interruption == "capture_stale" {
                run.checkCombatDeadline(at: time + .milliseconds(125), schedule: false)
            } else {
                let sample = CombatFrame(time: time, blocker: interruption == "reward_visible" ? interruption : nil,
                                         health: interruption == "healthy" ? 90 : nil, elapsed: 41, score: true)
                _ = try run.observeCombat(sample, threshold: interruption == "disabled" ? nil : 30,
                                          at: time, schedule: false)
            }
            XCTAssertNil(run.endReason, interruption)
            XCTAssertTrue(game.taps.isEmpty, interruption)
        }
    }

    @MainActor
    func testHybridCanResumeWithoutHUDAndPauseStillWins() throws {
        let game = FakeMovementInput()
        game.steering = nil
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .right,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        func fallback() -> AdaptiveMove {
            XCTFail("Circle should use its own steering")
            return AdaptiveMove(mode: .forward, direction: .right, interval: .zero, reason: "Test")
        }
        let start = ContinuousClock.now
        run.receive([.event(try event(#"{"type":"start"}"#), start)])
        let fresh = start + .milliseconds(25)
        _ = try run.observeCombat(CombatFrame(time: fresh, blocker: nil, health: 80),
                                  threshold: 30, at: fresh, schedule: false)
        XCTAssertTrue(try run.resumeMovementFromCombat(at: fresh, adaptiveMove: fallback))
        XCTAssertEqual(game.steering, .circle)

        let paused = fresh + .milliseconds(75)
        run.receive([.event(try event(#"{"type":"paused"}"#), paused)])
        let next = paused + .milliseconds(25)
        _ = try run.observeCombat(CombatFrame(time: next, blocker: nil, health: 10, elapsed: 40, score: true),
                                  threshold: 30, at: next, schedule: false)
        XCTAssertFalse(try run.resumeMovementFromCombat(at: next, adaptiveMove: fallback))
        XCTAssertNil(game.steering)
        XCTAssertTrue(game.taps.isEmpty)
    }

    @MainActor
    func testTimerGapKeepsExistingMovementAcrossAllMovingModes() throws {
        for mode in [MovementMode.forward, .circle, .adaptive] {
            let game = FakeMovementInput()
            game.steering = mode == .forward ? .forward : .circle
            let run = HybridRun(game: game, connected: true, movement: mode, direction: .right,
                                turnInterval: .milliseconds(200), avoid: false,
                                expectedClass: .paladin, diagnostics: nil)
            let start = ContinuousClock.now
            let first = CombatFrame(time: start, blocker: nil, health: 80, elapsed: 40, score: true)
            _ = try run.observeCombat(first, threshold: 30, at: start, schedule: false)
            run.receive([.event(try event(#"{"type":"hzt","t":40}"#), start)])
            for offset in Array(stride(from: 125, through: 4000, by: 125)) + [4020] {
                let time = start + .milliseconds(offset)
                run.receive([.event(try event(#"{"type":"hzt","t":\#(40 + Double(offset) / 1000)}"#), time)])
                _ = try run.observeCombat(CombatFrame(time: time, blocker: nil, health: 80, score: true),
                                          threshold: 30, at: time, schedule: false)
                XCTAssertNotNil(game.steering, "\(mode) at \(offset)")
            }
            let stale = start + .milliseconds(4270)
            run.checkCombatDeadline(at: stale, schedule: false)
            XCTAssertNil(game.steering)
            XCTAssertTrue(game.taps.isEmpty)
        }
    }

    @MainActor
    func testDodgeStartsWithoutOCRAndPauseReleasesInput() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .left,
                            turnInterval: .milliseconds(250), avoid: true, expectedClass: .warlock, diagnostics: nil)
        let warning = try event(#"{"type":"hz","id":1,"kind":"danger","shape":"circle","t":10,"t1":11}"#)
        let pause = try event(#"{"type":"paused"}"#)
        run.gameplaySeen(at: ContinuousClock().now)
        run.receive([.event(warning, ContinuousClock().now)])
        XCTAssertTrue(run.dodging)
        XCTAssertEqual(game.directions, [.left])
        XCTAssertTrue(game.dodgeKeysDown)
        run.receive([.event(pause, ContinuousClock().now)])
        XCTAssertFalse(run.dodging)
        XCTAssertFalse(game.dodgeKeysDown)
        XCTAssertNil(game.steering)
        XCTAssertTrue(run.paused)
    }

    @MainActor
    func testAvoidanceSettingAndStandingPreventOverride() throws {
        let warning = try event(#"{"type":"hz","id":1,"kind":"danger","shape":"line","t":10,"t1":11}"#)
        for (movement, avoid) in [(MovementMode.standing, true), (.forward, false)] {
            let game = FakeMovementInput()
            let run = HybridRun(game: game, connected: true, movement: movement, direction: .left,
                                turnInterval: .milliseconds(250), avoid: avoid, expectedClass: .warlock, diagnostics: nil)
            run.gameplaySeen(at: ContinuousClock().now)
            run.receive([.event(warning, ContinuousClock().now)])
            XCTAssertTrue(game.directions.isEmpty)
        }
    }

    func testWideHUDIgnoresPortraitBorderAndScenery() throws {
        // The live 3200 × 1864 game has 64 pixels of title bar, and the
        // health frame ends near x=412. The previous strip reached x=427.
        let context = try XCTUnwrap(CGContext(data: nil, width: 3200, height: 1864,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 1800, width: 3200, height: 64))
        context.setFillColor(gray: 0.55, alpha: 1)
        context.fill(CGRect(x: 412, y: 1695, width: 4, height: 9))
        for (width, expected) in [(229, 100), (68, 30)] {
            context.setFillColor(gray: 0.04, alpha: 1)
            context.fill(CGRect(x: 180, y: 1695, width: 231, height: 9))
            context.setFillColor(red: 0, green: 0.8, blue: 0, alpha: 1)
            context.fill(CGRect(x: 180, y: 1695, width: width, height: 9))
            let frame = GameFrame(try XCTUnwrap(context.makeImage()))
            XCTAssertEqual(frame.top, 64)
            XCTAssertEqual(Recognition.playerHealthPercent(frame), expected)
        }
        XCTAssertTrue(Recognition.hasBossCountdown("nextboss in 02:44"))
        XCTAssertFalse(Recognition.hasBossCountdown("nextboss in 02:88"))
    }

    func testScoreWithKillsCoveredByDamageMeterStillNeedsTwoCounters() {
        XCTAssertTrue(Recognition.hasGameplayScore("Reset x 58. Gold 5 cathe: 20 AT, 65%)"))
        XCTAssertFalse(Recognition.hasGameplayScore("Reset x 58. Gold 5"))
        XCTAssertFalse(Recognition.hasGameplayScore("Gold cathe: 20"))
    }

    @MainActor
    func testTerminalGameEventReleasesMovementWithoutHUDTimeout() throws {
        for result in ["defeat", "victory"] {
            let game = FakeMovementInput()
            let run = HybridRun(game: game, connected: true, movement: .circle, direction: .right,
                                turnInterval: .milliseconds(200), avoid: false,
                                expectedClass: .paladin, diagnostics: nil)
            let time = ContinuousClock.now
            run.receive([.event(try event(#"{"type":"\#(result)"}"#), time)])
            XCTAssertEqual(run.endReason, result)
            XCTAssertNil(game.steering)
            let sample = CombatFrame(time: time, blocker: nil, health: 80, elapsed: 30, score: true)
            XCTAssertNil(try run.observeCombat(sample, threshold: 30, at: time, schedule: false))
            XCTAssertTrue(game.taps.isEmpty)
        }
    }

    @MainActor
    func testReturningToRosterStopsMovementWithoutHUDTimeout() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .left,
                            turnInterval: .milliseconds(200), avoid: true, expectedClass: .druid, diagnostics: nil)
        let roster = try event(#"{"type":"roster"}"#)
        run.receive([.event(roster, ContinuousClock().now)])
        XCTAssertFalse(run.returnedToRoster)
        run.gameplaySeen(at: ContinuousClock().now)
        game.steering = .circle
        run.receive([.event(roster, ContinuousClock().now)])
        XCTAssertTrue(run.returnedToRoster)
        XCTAssertEqual(run.endReason, "returned_to_roster")
        XCTAssertNil(game.steering)
    }

    func testSlowOCRofDismissedRewardDoesNotTriggerManualSelection() throws {
        var gate = RewardLogState()
        XCTAssertTrue(gate.offer(try event(#"{"type":"choices","offer":1}"#), at: now))
        gate.send(.choice, offer: 1, at: now)
        XCTAssertTrue(gate.needsExitConfirmation)
        gate.clearDialog()
        XCTAssertFalse(gate.missingLogConfirmed(for: .item, at: now + .seconds(2)))
        XCTAssertFalse(gate.needsExitConfirmation)
        gate.hideReward()
        XCTAssertFalse(gate.missingLogConfirmed(for: .item, at: now + .seconds(4)))
        XCTAssertFalse(gate.missingLogConfirmed(for: .spell, at: now + .seconds(5)))
        XCTAssertTrue(gate.missingLogConfirmed(for: .spell, at: now + .milliseconds(5800)))
        gate.requireManual()
        XCTAssertTrue(gate.needsExitConfirmation)
    }

    @MainActor
    func testWarningAfterRewardCanDodgeOnFirstConfirmedGameplayFrame() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .left,
                            turnInterval: .milliseconds(200), avoid: true, expectedClass: .druid, diagnostics: nil)
        let clock = ContinuousClock()
        run.receive([.event(try event(#"{"type":"resume"}"#), clock.now)])
        let warning = try event(#"{"type":"hz","id":2,"kind":"danger","shape":"cone","t":1,"t1":2}"#)
        run.receive([.event(warning, clock.now)])
        XCTAssertNil(game.steering)
        XCTAssertFalse(run.dodging)
        run.gameplaySeen(at: clock.now)
        XCTAssertTrue(run.dodging)
        run.halt("user_stop")
        XCTAssertFalse(game.dodgeKeysDown)
    }

    @MainActor
    func testLiveWarningRetriesOnFreshHUDAndResumesAfterEnd() throws {
        let game = FakeMovementInput()
        let run = HybridRun(game: game, connected: true, movement: .circle, direction: .left,
                            turnInterval: .milliseconds(200), avoid: true, expectedClass: .druid, diagnostics: nil)
        let clock = ContinuousClock()
        let warning = try event(#"{"type":"hz","id":7,"kind":"danger","shape":"line","t":1,"t1":2}"#)
        run.gameplaySeen(at: clock.now - .seconds(2))
        run.receive([.event(warning, clock.now)])
        XCTAssertFalse(run.dodging)
        run.gameplaySeen(at: clock.now)
        XCTAssertTrue(run.dodging)
        run.receive([.event(try event(#"{"type":"hzend","id":7}"#), clock.now)])
        XCTAssertFalse(run.dodging)
        XCTAssertTrue(game.steering == .circle)
        run.gameplayUncertain()
        run.receive([.event(try event(#"{"type":"hz","id":8,"kind":"danger","shape":"cone","t":2,"t1":3}"#), clock.now)])
        run.receive([.event(try event(#"{"type":"hzt","t":3.1}"#), clock.now)])
        run.gameplaySeen(at: clock.now)
        XCTAssertEqual(game.directions, [.left])
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}


@MainActor
private final class FakeMovementInput: RunMovementInput {
    let pid: pid_t = 42
    var steering: Circle.Steering? = .forward
    var steeringDirection: CircleDirection?
    var steeringInterval: Duration?
    var directions: [CircleDirection] = []
    var dodgeKeysDown = false
    var onReleaseMovement: (() -> Void)?

    var taps: [UInt16] = []
    func tap(_ key: UInt16) throws { taps.append(key) }
    func beginDodge(_ direction: CircleDirection) throws {
        directions.append(direction)
        dodgeKeysDown = true
    }
    func straightenDodge(_ direction: CircleDirection) throws {}
    func steer(_ direction: CircleDirection, turnInterval: Duration, mode: Circle.Steering) throws {
        steering = mode
        steeringDirection = direction
        steeringInterval = turnInterval
    }
    func releaseMovement() {
        steering = nil
        dodgeKeysDown = false
        onReleaseMovement?()
    }
}
