import XCTest
@testable import AzerothCompanion

final class ItemHistoryTests: XCTestCase {
    private func hand(_ id: Int, name: String, rank: Int?, rarity: Rarity?, picked: Bool = false) -> TreasurePick {
        TreasurePick(cards: [name, "Amulet", "Trinket"], slot: picked ? 1 : nil,
                     source: picked ? .player : .unknown,
                     details: [ItemDetails(rank: rank, rarity: rarity),
                               ItemDetails(rank: 2, rarity: .epic), ItemDetails(rank: 1, rarity: .common)],
                     offerID: id)
    }

    private func run(_ picks: [TreasurePick], time: Double = 0) -> TreasureRun {
        TreasureRun(id: UUID(), hero: .paladin, finished: Date(timeIntervalSince1970: time),
                    outcome: "returned_to_roster", picks: picks)
    }

    func testOrderUsesRunsThenPeakRankThenBestRarityThenRecency() throws {
        let older = run([hand(1, name: "Frequent", rank: 1, rarity: .common, picked: true),
                         hand(2, name: "Rare", rank: 4, rarity: .rare, picked: true)])
        let newer = run([hand(1, name: "Frequent", rank: 1, rarity: .common, picked: true),
                         hand(2, name: "Best", rank: 2, rarity: .legendary, picked: true),
                         hand(3, name: "Best", rank: 4, rarity: .common, picked: true),
                         hand(4, name: "Best", rank: 4, rarity: .uncommon, picked: true),
                         hand(5, name: "Recent", rank: 4, rarity: .rare, picked: true),
                         hand(6, name: "High", rank: 5, rarity: .common, picked: true),
                         hand(7, name: "Missing", rank: nil, rarity: .legendary, picked: true)], time: 100)
        let history = ItemHistory(runs: [older, newer])
        let list = history.recommendations(for: .paladin)
        XCTAssertEqual(list.map(\.name), ["Frequent", "High", "Best", "Recent", "Rare", "Missing"])
        let best = try XCTUnwrap(list.first { $0.name == "Best" })
        XCTAssertEqual(best.count, 1)
        XCTAssertEqual(best.rank, 4)
        XCTAssertEqual(best.rarity, .legendary)
        XCTAssertTrue(history.recommendations(for: .druid).isEmpty)
    }

    func testRecommendationPriorityChangesTheListAndTreasureChoice() throws {
        let frequent = hand(1, name: "Band", rank: 2, rarity: .common, picked: true)
        let latest = run([frequent,
                          hand(2, name: "Gem", rank: 6, rarity: .rare, picked: true),
                          hand(3, name: "Horn", rank: 2, rarity: .legendary, picked: true),
                          hand(4, name: "Ring", rank: nil, rarity: nil, picked: true)], time: 100)
        var history = ItemHistory(runs: [run([frequent]), latest], selection: ["Paladin": .recommendations])
        let reward = Reward(kind: .item, offers: [
            Offer(id: 1, name: "Band", rarity: .rare, rank: 1),
            Offer(id: 2, name: "Gem", rarity: .rare, rank: 1),
            Offer(id: 3, name: "Horn", rarity: .rare, rank: 1)
        ], reroll: .unavailable, heading: "Treasure")
        let cases: [(ItemHistory.RecommendationPriority, [String], Int)] = [
            (.runsChosen, ["Band", "Gem", "Horn", "Ring"], 1),
            (.highestRank, ["Gem", "Band", "Horn", "Ring"], 2),
            (.bestRarity, ["Horn", "Gem", "Band", "Ring"], 3),
            (.mostRecent, ["Ring", "Horn", "Gem", "Band"], 3)
        ]
        for (criterion, expected, slot) in cases {
            history.setRecommendationPriority(criterion, for: .paladin)
            XCTAssertEqual(history.recommendations(for: .paladin).map(\.name), expected)
            let priority = try XCTUnwrap(history.priority(for: .paladin))
            XCTAssertEqual(priority, expected)
            let decision = decide(reward, itemPriority: priority.map(nameKey), freeChargesVerified: false)
            guard case .choose(let winner) = decision else { return XCTFail(decision.message) }
            XCTAssertEqual(winner.id, slot)
        }
    }

    func testRecommendationPriorityPersistsPerClassWithoutSwitchingSources() throws {
        let legacy = Data(#"{"runs":[],"selection":{}}"#.utf8)
        var history = try JSONDecoder().decode(ItemHistory.self, from: legacy)
        XCTAssertEqual(history.recommendationPriority(for: .paladin), .runsChosen)
        let past = run([hand(1, name: "Band", rank: 1, rarity: .common, picked: true),
                        hand(2, name: "Gem", rank: 4, rarity: .epic, picked: true)])
        history.runs = [past]
        history.selection["Paladin"] = .run(past.id)
        history.setRecommendationPriority(.highestRank, for: .paladin)
        history.setRecommendationPriority(.mostRecent, for: .mage)
        let saved = try JSONDecoder().decode(ItemHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(saved.recommendationPriority(for: .paladin), .highestRank)
        XCTAssertEqual(saved.recommendationPriority(for: .mage), .mostRecent)
        XCTAssertEqual(saved.recommendationPriority(for: .druid), .runsChosen)
        XCTAssertEqual(saved.priority(for: .paladin), ["Band", "Gem"])
        XCTAssertNil(saved.priority(for: .mage))
    }

    func testReviewChangesOnlyTheSelectedOfferAndPersistsDismissal() throws {
        let a = hand(47, name: "Ring", rank: 4, rarity: .uncommon)
        let b = hand(48, name: "Ring", rank: 5, rarity: .common)
        var history = ItemHistory(runs: [run([a, b])])
        let suggestion = try XCTUnwrap(history.runs[0].suggestion(at: 0))
        XCTAssertEqual(suggestion.slot, 1)
        XCTAssertTrue(history.runs[0].priority.isEmpty)
        XCTAssertTrue(history.recommendations(for: .paladin).isEmpty)
        history.runs[0].picks[0].review(suggestion.slot)
        XCTAssertEqual(history.recommendations(for: .paladin).first?.rank, 4)
        XCTAssertEqual(history.recommendations(for: .paladin).first?.rarity, .uncommon)
        XCTAssertEqual(history.runs[0].suggestionCount, 0)
        history.runs[0].picks[0].review(2)
        XCTAssertEqual(history.runs[0].priority, ["Amulet"])
        XCTAssertEqual(history.recommendations(for: .paladin).first?.rank, 2)
        XCTAssertEqual(history.recommendations(for: .paladin).first?.rarity, .epic)
        history.runs[0].picks[0].review(nil)
        let restored = try JSONDecoder().decode(ItemHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(restored.runs[0].suggestionCount, 0)
        XCTAssertTrue(restored.recommendations(for: .paladin).isEmpty)
    }

    func testRemovalPersistsByClassWithoutChangingPastRunsOrRarityRules() throws {
        let horn = "Horn of the Warchief", talisman = "Talisman of Ephemeral Power"
        let picks = [hand(1, name: horn, rank: 1, rarity: .epic, picked: true),
                     hand(2, name: talisman, rank: 1, rarity: .uncommon, picked: true)]
        let original = run(picks)
        let other = TreasureRun(id: UUID(), hero: .mage, finished: Date(), outcome: "user_stop", picks: picks)
        var history = ItemHistory(runs: [original, other], selection: ["Paladin": .recommendations])
        let offer = Reward(kind: .item, offers: [
            Offer(id: 1, name: horn, rarity: .epic, fillsEmptySlot: true),
            Offer(id: 2, name: "Master Dragonslayer's Ring", rarity: .common, fillsEmptySlot: true),
            Offer(id: 3, name: talisman, rarity: .uncommon, fillsEmptySlot: true)
        ], reroll: .charges(3), heading: "Guardian hoard")
        func choice() -> Int? {
            let result = decide(offer, itemPriority: (history.priority(for: .paladin) ?? []).map(nameKey),
                                freeChargesVerified: false, preferNewItems: true)
            guard case .choose(let winner) = result else { return nil }
            return winner.id
        }
        XCTAssertEqual(choice(), 1)
        history.setRemoved(true, name: horn, for: .paladin)
        history = try JSONDecoder().decode(ItemHistory.self, from: JSONEncoder().encode(history))
        history.runs.append(run(picks))
        XCTAssertEqual(history.removedItems(for: .paladin), [horn])
        XCTAssertEqual(history.priority(for: .paladin), [talisman])
        XCTAssertEqual(choice(), 3)
        XCTAssertTrue(history.recommendations(for: .mage).contains { $0.name == horn })
        history.selection["Paladin"] = .run(original.id)
        XCTAssertEqual(history.priority(for: .paladin), [horn, talisman])
        history.selection["Paladin"] = .recommendations
        history.setRemoved(false, name: horn.lowercased(), for: .paladin)
        XCTAssertEqual(history.removedItems(for: .paladin), [])
        XCTAssertEqual(history.recommendations(for: .paladin).first?.count, 2)
        XCTAssertEqual(choice(), 1)
    }

    func testHistoryHelpFindsSharedItemsAndOnlyTheCurrentClassAmulet() {
        let library = Library(items: [
            CatalogEntry(id: "mage", name: "Charm", group: "Mage", details: ["Frostbolt"]),
            CatalogEntry(id: "paladin", name: "Charm", group: "Paladin", details: ["Redemption"]),
            CatalogEntry(id: "trinket", name: "Horn of the Warchief", group: "Trinkets", details: ["Buff power"])
        ], hero: .paladin)
        XCTAssertEqual(library.historyItem(named: "Charm: Redemption")?.id, "paladin")
        XCTAssertEqual(library.historyItem(named: "Horn of the Warchief")?.details, ["Buff power"])
        XCTAssertNil(library.historyItem(named: "Unscanned"))
    }

    func testNoGuessForGapsUnknownRanksRerollsOrMultipleUpgrades() {
        let first = hand(1, name: "Ring", rank: 2, rarity: .epic)
        var next = hand(2, name: "Ring", rank: 3, rarity: .rare)
        next.details?[1] = ItemDetails(rank: 3, rarity: .common)
        XCTAssertNil(run([first, next]).suggestion(at: 0))
        next = hand(2, name: "Ring", rank: 3, rarity: .rare)
        next.rerolled = true
        XCTAssertNil(run([first, next]).suggestion(at: 0))
        next.rerolled = false
        next.offerID = 3
        XCTAssertNil(run([first, next]).suggestion(at: 0))
        XCTAssertNil(run([first, hand(2, name: "Ring", rank: nil, rarity: .rare)]).suggestion(at: 0))
    }

    func testImportPreservesLegacyIDsReviewAndSelectedSource() throws {
        let id = UUID(), pickID = UUID()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("run_\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ text: String, _ file: String) throws {
            try Data(text.utf8).write(to: folder.appendingPathComponent(file))
        }
        let legacy = """
        {"id":"\(id)","hero":"Paladin","finished":0,"outcome":"user_stop","picks":[
          {"id":"\(pickID)","cards":["A","B","C"],"slot":2,"source":"reviewed"}]}
        """
        let old = try JSONDecoder().decode(TreasureRun.self, from: Data(legacy.utf8))
        var history = ItemHistory(runs: [old], selection: ["Paladin": .run(id)])
        try write("""
        {"runID":"\(id)","class":"Paladin","companionBuild":"6"}
        """, "settings.json")
        try write(#"{"event":"run_finished","timestamp":"2026-12-20T07:00:00.000Z","details":{"reason":"user_stop"}}"#, "events.jsonl")
        let row = """
        {"event":"reward_decision","timestamp":"2026-12-20T06:59:59.000Z","details":{"kind":"Treasure","offerId":47,"cards":[{"slot":1,"name":"A","rank":1,"replaces":"X"},{"slot":2,"name":"B","rarity":"Rare","rank":4},{"slot":3,"name":"C"}]}}
        """
        try write(row + "\n" + row, "rewards.jsonl")
        XCTAssertFalse(history.restoreDetails(from: [folder]))
        try write(row, "rewards.jsonl")
        XCTAssertTrue(history.restoreDetails(from: [folder]))
        XCTAssertFalse(history.restoreDetails(from: [folder]))
        let pick = history.runs[0].picks[0]
        XCTAssertEqual(pick.id, pickID)
        XCTAssertEqual(pick.source, .reviewed)
        XCTAssertNil(pick.stats(at: 1).rank)
        XCTAssertEqual(pick.stats(at: 2), ItemDetails(rank: 4, rarity: .rare))
        XCTAssertEqual(history.priority(for: .paladin), ["B"])
    }

    func testTreasureControlsAndCardBoundaries() {
        for (index, code) in [18, 19, 20, 83, 84, 85].enumerated() {
            XCTAssertEqual(TreasureAction.key(Int64(code)), .card(index % 3 + 1))
        }
        for (index, x) in Recognition.cardCenters.enumerated() {
            XCTAssertEqual(TreasureAction.click(at: CGPoint(x: x, y: 910)), .card(index + 1))
        }
        XCTAssertEqual(TreasureAction.key(15), .reroll)
        XCTAssertEqual(TreasureAction.click(at: CGPoint(x: 2300, y: 1800)), .reroll)
        XCTAssertNil(TreasureAction.key(13))
        XCTAssertNil(TreasureAction.click(at: .zero))
    }

    @MainActor
    func testPaidRerollWaitsForFreshCardsAndRecordsTargetRank() throws {
        let bot = HybridRun(game: HistoryInput(), connected: true, movement: .standing, direction: .left,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        func offer(_ name: String) throws {
            let data = """
            {"type":"choices","why":"cache","offer":12,"rerolls":0,"rerollCost":50,"choices":[
             {"kind":"ring","name":"Ring","rarity":2},{"kind":"trinket","name":"\(name)","rank":3,"toRank":4,"rarity":3},
             {"kind":"amulet","name":"Pendant","rarity":1,"replaces":"Chain"}]}
            """
            bot.receive([.event(try JSONDecoder().decode(GameEvent.self, from: Data(data.utf8)), .now)])
        }
        try offer("First")
        bot.observeTreasureAction(.reroll)
        bot.observeTreasureAction(.card(1))
        try offer("First")
        XCTAssertTrue(bot.waitingForTreasureCards)
        XCTAssertNil(bot.pendingTreasure)
        try offer("Second")
        XCTAssertFalse(bot.waitingForTreasureCards)
        bot.observeTreasureAction(.card(2))
        bot.confirmResponse("game_log_resume")
        XCTAssertEqual(bot.treasurePicks.count, 1)
        let pick = try XCTUnwrap(bot.treasurePicks.first)
        XCTAssertEqual(pick.name, "Second")
        XCTAssertEqual(pick.stats(at: 2), ItemDetails(rank: 4, rarity: .epic))
        XCTAssertNil(pick.stats(at: 3).rank)
        XCTAssertEqual(pick.rerolled, true)
    }

    @MainActor
    func testScreenOnlyRerollCannotReuseOldHandAndFailedCaptureStaysUnknown() {
        let bot = HybridRun(game: HistoryInput(), connected: false, movement: .standing, direction: .left,
                            turnInterval: .milliseconds(200), avoid: false, expectedClass: .paladin, diagnostics: nil)
        var status = ""
        bot.onTreasureStatus = { status = $0 ?? "" }
        var hand = Reward(kind: .item, offers: (1...3).map { Offer(id: $0, name: "Card \($0)") },
                          reroll: .paid, heading: "Treasure")
        bot.beginVisibleTreasure(hand)
        bot.observeTreasureAction(.reroll)
        bot.beginVisibleTreasure(hand)
        XCTAssertNil(bot.pendingTreasure)
        hand.offers[0].name = "New"
        bot.beginVisibleTreasure(hand)
        bot.observeTreasureAction(.unavailable)
        XCTAssertTrue(status.contains("unavailable"))
        bot.confirmResponse("gameplay_screen")
        XCTAssertTrue(status.contains("missed"))
        XCTAssertEqual(bot.treasurePicks.first?.source, .unknown)
    }
}

@MainActor
private final class HistoryInput: RunMovementInput {
    let pid: pid_t = 1
    var steering: Circle.Steering?
    func tap(_ key: UInt16) throws {}
    func beginDodge(_ direction: CircleDirection) throws {}
    func straightenDodge(_ direction: CircleDirection) throws {}
    func steer(_ direction: CircleDirection, turnInterval: Duration, mode: Circle.Steering) throws {}
    func releaseMovement() {}
}
