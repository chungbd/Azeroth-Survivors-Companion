import Foundation

struct ItemDetails: Codable, Equatable {
    let rank: Int?
    let rarity: Rarity?

    init(rank: Int?, rarity: Rarity?) {
        self.rank = rank.flatMap { $0 > 0 ? $0 : nil }
        self.rarity = rarity
    }

    var label: String {
        let level = rank.map { "Rank \($0)" } ?? "Rank unknown"
        return "\(level) · \(rarity?.title ?? "Rarity unknown")"
    }
}

struct TreasurePick: Codable, Identifiable {
    enum Source: String, Codable { case bot, player, reviewed, unknown, excluded }
    let id: UUID
    let cards: [String]
    var slot: Int?
    var source: Source
    // Optional for build 6 history. Keep all three slots so a correction changes the stats too.
    var details: [ItemDetails]?
    var offerID: Int?
    var rerolled: Bool?

    init(cards: [String], slot: Int?, source: Source, details: [ItemDetails]? = nil,
         offerID: Int? = nil, rerolled: Bool = false) {
        id = UUID()
        self.cards = cards
        self.slot = slot
        self.source = source
        self.details = details
        self.offerID = offerID
        self.rerolled = rerolled
        if name == nil {
            self.slot = nil
            self.source = .unknown
        }
    }

    var name: String? {
        guard let slot, slot > 0, slot <= cards.count, !nameKey(cards[slot - 1]).isEmpty else { return nil }
        return cards[slot - 1]
    }

    func stats(at slot: Int) -> ItemDetails {
        guard let details, details.count == cards.count, slot > 0, slot <= details.count else {
            return ItemDetails(rank: nil, rarity: nil)
        }
        return details[slot - 1]
    }

    mutating func review(_ slot: Int?) {
        if let slot, !(slot > 0 && slot <= cards.count && !nameKey(cards[slot - 1]).isEmpty) { return }
        self.slot = slot
        source = slot == nil ? .excluded : .reviewed
    }
}

struct TreasureRun: Codable, Identifiable {
    let id: UUID
    let hero: HeroClass
    let finished: Date
    let outcome: String
    var picks: [TreasurePick]

    var names: [String] { picks.compactMap(\.name) }
    var priority: [String] {
        var seen = Set<String>()
        return names.filter { seen.insert(nameKey($0)).inserted }
    }

    struct Suggestion {
        let slot: Int
        let name: String
        let rank: Int
        let nextOffer: Int
    }

    func suggestion(at index: Int) -> Suggestion? {
        guard picks.indices.contains(index), picks.indices.contains(index + 1) else { return nil }
        let before = picks[index], after = picks[index + 1]
        guard before.source == .unknown, before.slot == nil,
              before.rerolled == false, after.rerolled == false,
              let id = before.offerID, let next = after.offerID, next > 1, id == next - 1 else { return nil }
        let first = before.cards.map(nameKey), second = after.cards.map(nameKey)
        guard first.count == 3, second.count == 3, !first.contains(""), !second.contains(""),
              Set(first).count == 3, Set(second).count == 3 else { return nil }
        var suggestion: Suggestion?
        for (i, key) in first.enumerated() {
            guard let j = second.firstIndex(of: key) else { continue }
            guard let rank = before.stats(at: i + 1).rank, let later = after.stats(at: j + 1).rank else { return nil }
            if rank == later { continue }
            guard rank == later - 1, suggestion == nil else { return nil }
            suggestion = Suggestion(slot: i + 1, name: before.cards[i], rank: rank, nextOffer: next)
        }
        return suggestion
    }

    var suggestionCount: Int { picks.indices.filter { suggestion(at: $0) != nil }.count }
}

struct ItemHistory: Codable {
    enum Selection: Codable, Equatable {
        case recommendations
        case run(UUID)
    }

    enum RecommendationPriority: String, CaseIterable, Codable {
        case runsChosen, highestRank, bestRarity, mostRecent

        var title: String {
            switch self {
            case .runsChosen: "Runs chosen"
            case .highestRank: "Highest rank"
            case .bestRarity: "Best rarity"
            case .mostRecent: "Most recent pick"
            }
        }

        var tieBreakers: [Self] {
            // Each item has a unique position in the reverse pick history.
            self == .mostRecent ? [] : Self.allCases.filter { $0 != self }
        }

        func score(_ item: Recommendation) -> Int {
            switch self {
            case .runsChosen: item.count
            case .highestRank: item.rank ?? 0
            case .bestRarity: item.rarity?.rawValue ?? -1
            case .mostRecent: -item.order
            }
        }
    }

    var runs: [TreasureRun] = []
    var selection: [String: Selection] = [:]
    private(set) var recommendationPriorities: [String: RecommendationPriority]?
    // Optional for histories saved before Build 10. Keep display names for the Restore menu.
    private(set) var removedRecommendations: [String: [String]]?

    func recommendationPriority(for hero: HeroClass) -> RecommendationPriority {
        recommendationPriorities?[hero.rawValue] ?? .runsChosen
    }

    mutating func setRecommendationPriority(_ priority: RecommendationPriority, for hero: HeroClass) {
        if recommendationPriorities == nil { recommendationPriorities = [:] }
        recommendationPriorities?[hero.rawValue] = priority
    }

    func removedItems(for hero: HeroClass) -> [String] {
        removedRecommendations?[hero.rawValue] ?? []
    }

    mutating func setRemoved(_ removed: Bool, name: String, for hero: HeroClass) {
        let key = nameKey(name)
        guard !key.isEmpty else { return }
        var names = removedItems(for: hero).filter { nameKey($0) != key }
        if removed { names.append(name) }
        var all = removedRecommendations ?? [:]
        all[hero.rawValue] = names.isEmpty ? nil : names
        removedRecommendations = all.isEmpty ? nil : all
    }

    func runs(for hero: HeroClass) -> [TreasureRun] { runs.filter { $0.hero == hero } }

    struct Recommendation {
        let name: String
        let order: Int
        var count = 0
        var rank: Int?
        var rarity: Rarity?

        mutating func include(_ details: ItemDetails) {
            if let value = details.rank, value > (rank ?? 0) { rank = value }
            if let value = details.rarity, value.rawValue > (rarity?.rawValue ?? -1) { rarity = value }
        }
    }

    func recommendations(for hero: HeroClass) -> [Recommendation] {
        var totals: [String: Recommendation] = [:]
        let removed = Set(removedItems(for: hero).map(nameKey))
        // Every upgrade can improve the peak stats, but contributes only one vote per run.
        for run in runs(for: hero).sorted(by: { $0.finished > $1.finished }) {
            var counted = Set<String>()
            for pick in run.picks.reversed() {
                guard let name = pick.name, let slot = pick.slot else { continue }
                let key = nameKey(name)
                guard !removed.contains(key) else { continue }
                var entry = totals[key] ?? Recommendation(name: name, order: totals.count)
                if counted.insert(key).inserted { entry.count += 1 }
                entry.include(pick.stats(at: slot))
                totals[key] = entry
            }
        }
        let primary = recommendationPriority(for: hero)
        let criteria = [primary] + primary.tieBreakers
        return totals.values.sorted { left, right in
            for criterion in criteria {
                let a = criterion.score(left), b = criterion.score(right)
                if a != b { return a > b }
            }
            return false
        }
    }

    func priority(for hero: HeroClass) -> [String]? {
        switch selection[hero.rawValue] {
        case .recommendations: return recommendations(for: hero).map(\.name)
        case .run(let id): return runs.first { $0.hero == hero && $0.id == id }?.priority ?? []
        case nil: return nil
        }
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    // Match within a run, never by row number. A missing log or a repeated hand
    // leaves the original names and any player review intact.
    mutating func restoreDetails(from folders: [URL]) -> Bool {
        var changed = false
        for folder in folders {
            guard let suffix = folder.lastPathComponent.split(separator: "_").last,
                  let id = UUID(uuidString: String(suffix)), let index = runs.firstIndex(where: { $0.id == id }),
                  runs[index].picks.contains(where: { $0.details == nil }),
                  let log = HistoryLog(in: folder), log.id == id, log.hero == runs[index].hero else { continue }
            let logged = Dictionary(grouping: log.hands, by: \.cards)
            let saved = Dictionary(grouping: runs[index].picks, by: \.cards)
            for row in runs[index].picks.indices {
                let pick = runs[index].picks[row]
                guard pick.details == nil, saved[pick.cards]?.count == 1,
                      let matches = logged[pick.cards], matches.count == 1, let match = matches.first else { continue }
                runs[index].picks[row].details = match.details
                runs[index].picks[row].offerID = match.offerID
                runs[index].picks[row].rerolled = match.rerolled
                changed = true
            }
        }
        return changed
    }

    static func previousRun(in folder: URL) -> TreasureRun? {
        guard let log = HistoryLog(in: folder), !log.picks.isEmpty else { return nil }
        return TreasureRun(id: log.id, hero: log.hero, finished: log.finished, outcome: log.outcome, picks: log.picks)
    }
}

private struct HistoryLog {
    let id: UUID
    let hero: HeroClass
    let finished: Date
    let outcome: String
    var hands: [TreasurePick] = []
    var picks: [TreasurePick] = []

    private struct Settings: Decodable {
        let runID: UUID
        let companionBuild: String?
        let `class`: HeroClass
    }

    private struct Record: Decodable {
        struct Details: Decodable {
            struct Card: Decodable {
                let slot: Int
                let name: String
                let rank: Int?
                let rarity: String?
                let emptySlot: Bool?
                let replaces: String?

                var stats: ItemDetails {
                    // Older builds assigned rank 1 to a replacement or new item when rank was missing.
                    let assumed = rank == 1 && (emptySlot == true || replaces != nil)
                    return ItemDetails(rank: assumed ? nil : rank, rarity: Rarity.allCases.first { $0.title == rarity })
                }
            }
            let kind: String?
            let offerId, slot: Int?
            let cards: [Card]?
            let reason: String?
        }
        let event: String
        let details: Details
        let timestamp: String
    }

    init?(in folder: URL) {
        let decoder = JSONDecoder()
        guard let settings = try? decoder.decode(Settings.self, from: Data(contentsOf: folder.appendingPathComponent("settings.json"))),
              (Int(settings.companionBuild ?? "0") ?? 0) <= 6,
              let events = try? Data(contentsOf: folder.appendingPathComponent("events.jsonl")),
              let last = events.split(separator: 10).last,
              let end = try? decoder.decode(Record.self, from: last), end.event == "run_finished",
              let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(end.timestamp),
              let records = try? Data(contentsOf: folder.appendingPathComponent("rewards.jsonl")) else { return nil }
        id = settings.runID
        hero = settings.class
        finished = date
        outcome = end.details.reason ?? "finished"
        var pending: TreasurePick?
        var slot: Int?
        var manual = false
        var rerolled = Set<Int>()
        var seen = Set<Int>()
        for line in records.split(separator: 10) {
            // Build 6 treasure_result has a different cards format. Decisions carry the metadata.
            guard let record = try? decoder.decode(Record.self, from: line) else { continue }
            let details = record.details
            switch record.event {
            case "reward_offer":
                if let id = details.offerId, !seen.insert(id).inserted { rerolled.insert(id) }
            case "reward_decision":
                pending = nil
                manual = false
                slot = nil
                if details.kind == RewardKind.item.rawValue, let id = details.offerId, let cards = details.cards {
                    let ordered = cards.sorted { $0.slot < $1.slot }
                    guard ordered.map(\.slot) == [1, 2, 3] else { continue }
                    let hand = TreasurePick(cards: ordered.map(\.name), slot: nil, source: .unknown,
                                            details: ordered.map(\.stats), offerID: id)
                    hands.append(hand)
                    pending = hand
                }
            case "choice_input" where pending?.offerID == details.offerId:
                slot = details.slot
            case "manual_reward":
                if pending?.offerID == details.offerId { manual = true } else { pending = nil }
            case "manual_reward_closed":
                if let hand = pending, manual { picks.append(hand) }
                pending = nil
            case "choice_response":
                if var hand = pending, !manual, hand.offerID == details.offerId, let slot,
                   slot > 0, slot <= hand.cards.count {
                    hand.slot = slot
                    hand.source = .bot
                    picks.append(hand)
                    pending = nil
                }
            case "reroll_input":
                if let id = details.offerId { rerolled.insert(id) }
                pending = nil
            default: break
            }
        }
        for i in hands.indices where rerolled.contains(hands[i].offerID ?? -1) { hands[i].rerolled = true }
        let grouped = Dictionary(grouping: hands, by: \.cards)
        for i in picks.indices {
            if let id = picks[i].offerID, rerolled.contains(id) || grouped[picks[i].cards]?.count != 1 {
                picks[i].rerolled = true
            }
        }
    }
}
