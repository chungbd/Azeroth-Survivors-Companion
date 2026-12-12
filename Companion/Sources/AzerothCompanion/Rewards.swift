import Foundation

enum HeroClass: String, CaseIterable, Codable, Identifiable {
    case warrior = "Warrior", paladin = "Paladin", hunter = "Hunter"
    case rogue = "Rogue", priest = "Priest", shaman = "Shaman"
    case mage = "Mage", warlock = "Warlock", druid = "Druid"

    var id: Self { self }
    var spellCount: Int {
        switch self {
        case .shaman: 10
        case .mage: 13
        case .warlock, .druid: 12
        default: 11
        }
    }
}

enum Rarity: Int, CaseIterable {
    case common, uncommon, rare, epic, legendary

    var title: String { String(describing: self).capitalized }
}

enum RewardKind: String { case spell = "Level-Up", item = "Treasure" }

enum Reroll: Equatable {
    case charges(Int), paid, unavailable, unknown

    var label: String {
        switch self {
        case .charges(let count): "Reroll \(count)"
        case .paid: "Gold reroll"
        case .unavailable: "No rerolls"
        case .unknown: "Cost unverified"
        }
    }
}

struct Offer: Identifiable {
    let id: Int
    var name: String?
    var rarity: Rarity?
    var rank: Int?
    var isNewSpell = false
    var fillsEmptySlot = false
    var isAmulet = false
    var replaces: String?
    var replacementUnclear = false
    var lines: [String] = []
}

struct Reward {
    let kind: RewardKind
    var offers: [Offer]
    var reroll: Reroll
    var heading: String

    var fingerprint: String {
        let cards = offers.flatMap { offer in
            [offer.name.map(nameKey) ?? "", offer.rarity?.title ?? "", String(offer.rank ?? 0), String(offer.isNewSpell),
             String(offer.fillsEmptySlot), String(offer.isAmulet), offer.replaces.map(nameKey) ?? "", String(offer.replacementUnclear)]
        }
        return ([kind.rawValue, heading, reroll.label] + cards).joined(separator: "|")
    }
}

enum Decision {
    case choose(Offer), reroll, reviewAmulet(Offer), wait(String)

    var message: String {
        switch self {
        case .choose(let offer): "Pick \(offer.id) · \(offer.name ?? "Unknown")"
        case .reroll: "Use one free reroll"
        case .reviewAmulet(let offer):
            if let worn = offer.replaces {
                "Paused · Card \(offer.id) would replace \(worn) with a Legendary amulet. Choose in the game."
            } else {
                "Paused · Card \(offer.id) may replace your worn amulet. Choose in the game."
            }
        case .wait(let reason): reason
        }
    }
}

func nameKey(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
        .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
}

func decide(
    _ reward: Reward, preferred: Set<String> = [], itemPriority: [String] = [], freeChargesVerified: Bool,
    preferNewSpells: Bool = false, preferNewItems: Bool = false, autoReplaceLegendaryAmulets: Bool = false,
    chooseTie: ([Offer]) -> Offer = { $0.randomElement()! }
) -> Decision {
    // Treasure 1: any possible Legendary amulet replacement needs manual review unless explicitly enabled.
    if reward.kind == .item, !autoReplaceLegendaryAmulets,
       let replacement = reward.offers.first(where: {
           $0.isAmulet && $0.rarity == .legendary && ($0.replaces != nil || $0.replacementUnclear)
       }) {
        return .reviewAmulet(replacement)
    }
    // Treasure 2: require the hero's favorites and three readable names before choosing or rerolling.
    let priority = reward.kind == .item ? itemPriority : []
    let preferred = priority.isEmpty ? preferred : Set(priority)
    guard !preferred.isEmpty else { return .wait("No preferences set. Choose in the game.") }
    guard reward.offers.count == 3, reward.offers.allSatisfy({ $0.name != nil }) else {
        return .wait("Some card names are unreadable. Choose in the game.")
    }
    // Treasure 3: consider only favorites; with no match, use a verified free reroll or pause.
    var matches = reward.offers.filter { offer in
        offer.name.map { preferred.contains(nameKey($0)) } ?? false
    }
    guard !matches.isEmpty else {
        if case let .charges(count) = reward.reroll, count > 0 {
            return freeChargesVerified ? .reroll : .wait("Confirm a free reroll before enabling automatic rerolls.")
        }
        return .wait("No preferred offer or free reroll. Choose in the game.")
    }
    if reward.kind == .spell && preferNewSpells {
        let newSpells = matches.filter(\.isNewSpell)
        if !newSpells.isEmpty { matches = newSpells }
    }
    // Treasure 4: when enabled, favorites filling empty slots take precedence over other favorites.
    if reward.kind == .item && preferNewItems {
        let newItems = matches.filter(\.fillsEmptySlot)
        if !newItems.isEmpty { matches = newItems }
    }
    guard matches.allSatisfy({ $0.rarity != nil }),
          let best = matches.compactMap(\.rarity).max(by: { $0.rawValue < $1.rawValue }) else {
        return .wait("A preferred card’s rarity is unreadable. Choose in the game.")
    }
    var finalists = matches.filter { $0.rarity == best }
    if finalists.count > 1 && !priority.isEmpty {
        let offered = Set(finalists.compactMap { $0.name.map(nameKey) })
        if let first = priority.first(where: offered.contains) {
            finalists = finalists.filter { $0.name.map(nameKey) == first }
        }
    }
    if finalists.count > 1 {
        guard finalists.allSatisfy({ $0.rank != nil }), let rank = finalists.compactMap(\.rank).min() else {
            return .wait("A rank tie is unreadable. Choose in the game.")
        }
        finalists = finalists.filter { $0.rank == rank }
    }
    let winner = chooseTie(finalists)
    // Treasure 7: pause for unclear replacements or replacing the same/higher favorite; do not try the next candidate.
    if reward.kind == .item {
        if winner.replacementUnclear {
            return .wait("Could not verify which worn item would be replaced.")
        }
        if let replaces = winner.replaces {
            let worn = nameKey(replaces)
            let winnerKey = winner.name.map(nameKey)
            let favoritesAboveWinner = priority.prefix { $0 != winnerKey }
            if priority.isEmpty ? preferred.contains(worn) : favoritesAboveWinner.contains(worn) || worn == winnerKey {
                return .wait("Pick \(winner.id) would replace preferred gear · \(replaces). Choose in the game.")
            }
        }
    }
    return .choose(winner)
}

struct CatalogEntry: Codable, Identifiable {
    let id: String
    var name: String?
    let group: String
    var details: [String]
    var icon: Data?

    var itemName: String? {
        guard group == "Amulets", let name else { return name }
        // shortcut: repair two confirmed split titles; read wrapped Codex headings if more appear.
        switch nameKey(name) {
        case "pristineenchantedsouthseas": return "Pristine Enchanted South Seas Kelp"
        case "prestorstalismanof": return "Prestor's Talisman of Connivery"
        default: return name
        }
    }

    var title: String { itemName ?? "Undiscovered item" }
}

enum MovementMode: String, CaseIterable, Codable, Identifiable {
    case standing = "Standing", forward = "Forward", circle = "Circle"
    var id: Self { self }
}

enum ItemSlot: String, CaseIterable, Codable {
    case ring1 = "Ring 1", ring2 = "Ring 2"
    case trinket1 = "Trinket 1", trinket2 = "Trinket 2"
    case amulet = "Amulet"

    func accepts(_ entry: CatalogEntry, for hero: HeroClass) -> Bool {
        guard entry.name != nil else { return false }
        switch self {
        case .ring1, .ring2: return entry.group == "Rings"
        case .trinket1, .trinket2: return entry.group == "Trinkets"
        case .amulet: return entry.group == "Amulets" || entry.group == hero.rawValue
        }
    }
}

struct Library: Codable {
    var spells: [CatalogEntry] = []
    var items: [CatalogEntry] = []
    var favorites: [String: Set<String>] = [:]
    private(set) var rankedItems: [String: [String]] = [:]
    var hero: HeroClass = .mage
    var mode: MovementMode = .standing

    func spellNames(for hero: HeroClass) -> Set<String> {
        let selected = favorites[hero.rawValue] ?? []
        return Set(spells.filter { selected.contains($0.id) }.compactMap { $0.name.map(nameKey) })
    }

    func favoriteItems(for hero: HeroClass) -> [CatalogEntry] {
        let available = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (rankedItems[hero.rawValue] ?? []).compactMap { id in
            guard let entry = available[id], canFavorite(entry, for: hero) else { return nil }
            return entry
        }
    }

    func canFavorite(_ entry: CatalogEntry, for hero: HeroClass) -> Bool {
        ItemSlot.allCases.contains { $0.accepts(entry, for: hero) }
    }

    func itemSlots(for hero: HeroClass) -> [ItemSlot: CatalogEntry] {
        var remaining = favoriteItems(for: hero)
        var slots: [ItemSlot: CatalogEntry] = [:]
        for slot in ItemSlot.allCases {
            if let index = remaining.firstIndex(where: { slot.accepts($0, for: hero) }) {
                slots[slot] = remaining.remove(at: index)
            }
        }
        return slots
    }

    mutating func toggleItem(_ entry: CatalogEntry, for hero: HeroClass) {
        guard canFavorite(entry, for: hero) else { return }
        if let index = rankedItems[hero.rawValue]?.firstIndex(of: entry.id) {
            rankedItems[hero.rawValue]?.remove(at: index)
        } else {
            rankedItems[hero.rawValue, default: []].append(entry.id)
        }
    }

    mutating func swapItemPriority(_ id: String, with neighbor: String, for hero: HeroClass) {
        guard let index = rankedItems[hero.rawValue]?.firstIndex(of: id),
              let other = rankedItems[hero.rawValue]?.firstIndex(of: neighbor) else { return }
        rankedItems[hero.rawValue]?.swapAt(index, other)
    }
}

extension Library {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        spells = try data.decode([CatalogEntry].self, forKey: .spells)
        items = try data.decode([CatalogEntry].self, forKey: .items)
        favorites = try data.decode([String: Set<String>].self, forKey: .favorites)
        hero = try data.decode(HeroClass.self, forKey: .hero)
        mode = try data.decode(MovementMode.self, forKey: .mode)
        if let saved = try data.decodeIfPresent([String: [String]].self, forKey: .rankedItems) {
            rankedItems = saved
        } else {
            enum LegacyKey: String, CodingKey { case itemLoadouts, preferredItems }
            let legacy = try decoder.container(keyedBy: LegacyKey.self)
            if let slots = try legacy.decodeIfPresent([String: [ItemSlot: String]].self, forKey: .itemLoadouts) {
                rankedItems = slots.mapValues { loadout in ItemSlot.allCases.compactMap { loadout[$0] } }
            } else {
                let selected = try legacy.decodeIfPresent(Set<String>.self, forKey: .preferredItems) ?? []
                for hero in HeroClass.allCases {
                    rankedItems[hero.rawValue] = items.filter { selected.contains($0.id) && canFavorite($0, for: hero) }.map(\.id)
                }
            }
        }
    }
}

enum CompanionError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}
