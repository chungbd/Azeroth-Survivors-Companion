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

enum Rarity: Int, CaseIterable, Codable {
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
    var replacesRank: Int?
    var replacementUnclear = false
    var lines: [String] = []

    var upgradesWornLegendaryAmulet: Bool {
        isAmulet && rarity == .legendary && !fillsEmptySlot && replaces == nil && !replacementUnclear
    }

    var canReplaceAmulet: Bool {
        guard isAmulet, replaces != nil, !replacementUnclear, !fillsEmptySlot,
              let rank, let replacesRank, replacesRank > 0 else { return false }
        return rank >= replacesRank
    }
}

struct Reward {
    let kind: RewardKind
    var offers: [Offer]
    var reroll: Reroll
    var heading: String

    // Only supplement missing slot information when the entire hand agrees.
    // Replacement names must come from the game log.
    mutating func verifyItemSlots(with visible: Reward) {
        guard kind == .item, visible.kind == .item, offers.count == 3, visible.offers.count == 3,
              zip(offers, visible.offers).allSatisfy({ logged, card in
                  guard let name = logged.name, let shown = card.name, let rarity = logged.rarity else { return false }
                  return logged.id == card.id && nameKey(name) == nameKey(shown) && rarity == card.rarity
              }) else { return }
        for index in offers.indices where offers[index].replacementUnclear {
            let card = visible.offers[index]
            guard !card.replacementUnclear, card.replaces == nil else { continue }
            let footer = nameKey(card.lines.suffix(3).joined())
            guard card.fillsEmptySlot || footer.contains("upgrades") || footer.contains("empowersyouramulet") else { continue }
            offers[index].fillsEmptySlot = card.fillsEmptySlot
            offers[index].replacementUnclear = false
        }
    }

    var fingerprint: String {
        let cards = offers.flatMap { offer in
            [offer.name.map(nameKey) ?? "", offer.rarity?.title ?? "", String(offer.rank ?? 0), String(offer.isNewSpell),
             String(offer.fillsEmptySlot), String(offer.isAmulet), offer.replaces.map(nameKey) ?? "",
             String(offer.replacesRank ?? 0), String(offer.replacementUnclear)]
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
    primarySpell: String? = nil, preferNewSpells: Bool = false, preferNewItems: Bool = false, autoReplaceLegendaryAmulets: Bool = false,
    preferOverAmuletUpgrade: Rarity? = .epic, askBeforeAmuletUpgrade: Bool = true,
    unlistedAmuletMinimumRarity: Rarity? = nil, retrySlot: Int? = nil,
    chooseTie: ([Offer]) -> Offer = { $0.randomElement()! }
) -> Decision {
    let priority = reward.kind == .item ? itemPriority : []
    let preferred = priority.isEmpty ? preferred : Set(priority)
    if reward.kind == .item, let minimum = unlistedAmuletMinimumRarity,
       let amulet = reward.offers.first(where: { card in
           guard card.isAmulet, !card.upgradesWornLegendaryAmulet,
                 let rarity = card.rarity, rarity.rawValue >= minimum.rawValue else { return false }
           return card.name.map { !preferred.contains(nameKey($0)) } ?? true
       }) {
        return .wait("Unlisted amulet · \(amulet.name ?? "Unknown amulet"). Choose in the game.")
    }
    // Any possible Legendary amulet replacement needs review unless explicitly enabled.
    if reward.kind == .item, !autoReplaceLegendaryAmulets,
       let replacement = reward.offers.first(where: {
           $0.isAmulet && $0.rarity == .legendary && ($0.replaces != nil || $0.replacementUnclear)
       }) {
        return .reviewAmulet(replacement)
    }
    guard !preferred.isEmpty else { return .wait("No preferences set. Choose in the game.") }
    guard reward.offers.count == 3, reward.offers.allSatisfy({ $0.name != nil }) else {
        return .wait("Some card names are unreadable. Choose in the game.")
    }
    // A manually equipped Legendary amulet can be upgraded before it enters item history.
    // This exception never adds its name to the list for a future swap.
    var matches = reward.offers.filter { offer in
        (reward.kind == .item && offer.upgradesWornLegendaryAmulet) ||
            (offer.name.map { preferred.contains(nameKey($0)) } ?? false)
    }
    guard !matches.isEmpty else {
        if case let .charges(count) = reward.reroll, count > 0 {
            return freeChargesVerified ? .reroll : .wait("Confirm a free reroll before enabling automatic rerolls.")
        }
        return .wait("No preferred offer or free reroll. Choose in the game.")
    }
    if reward.kind == .spell {
        var focusApplied = false
        if let primarySpell, let primary = matches.first(where: { $0.name.map(nameKey) == nameKey(primarySpell) }) {
            guard let rank = primary.isNewSpell ? 1 : primary.rank, rank > 0 else {
                return .wait("Could not verify the primary spell rank.")
            }
            if rank <= 5 {
                guard let grade = primary.rarity, matches.allSatisfy({ $0.rarity != nil }) else {
                    return .wait("Could not compare the primary spell rarity.")
                }
                if !matches.contains(where: { ($0.rarity?.rawValue ?? 0) >= grade.rawValue + 2 }) {
                    matches = [primary]
                }
                // Otherwise the normal highest-rarity comparison selects the override.
                focusApplied = true
            }
        }
        if !focusApplied && preferNewSpells {
            let newSpells = matches.filter(\.isNewSpell)
            if !newSpells.isEmpty { matches = newSpells }
        }
    }
    // Exclude protected swaps before ranking. A blocked favorite must never trigger a reroll.
    if reward.kind == .item {
        let eligible = matches.filter { card in
            guard let replaces = card.replaces, let name = card.name else { return true }
            if card.isAmulet && !card.canReplaceAmulet { return false }
            let worn = nameKey(replaces)
            guard preferred.contains(worn) else { return true }
            guard let candidate = priority.firstIndex(of: nameKey(name)),
                  let existing = priority.firstIndex(of: worn) else { return false }
            return candidate < existing
        }
        // A blocked Legendary swap needs a player decision before any fallback pick.
        if let blocked = matches.first(where: { card in
            card.isAmulet && card.rarity == .legendary &&
                (card.replacementUnclear || !eligible.contains { $0.id == card.id })
        }) {
            let reason: String
            if blocked.replacementUnclear {
                reason = "Could not verify the amulet slot."
            } else if !blocked.canReplaceAmulet {
                reason = "The replacement rank is lower or unverified."
            } else {
                reason = "Your worn amulet has equal or higher priority."
            }
            return .wait("Legendary amulet (card \(blocked.id)) · \(reason) Choose in the game.")
        }
        guard !eligible.isEmpty else {
            if matches.contains(where: { $0.isAmulet && $0.replaces != nil && !$0.canReplaceAmulet }) {
                return .wait("No safe favorite. The replacement amulet has a lower or unverified rank. Choose in the game.")
            }
            return .wait("All matching items would replace preferred gear. Choose in the game.")
        }
        matches = eligible
    }
    // Treasure 4: when enabled, favorites filling empty slots take precedence over other favorites.
    if reward.kind == .item && preferNewItems {
        // Unknown cards can only lose to a verified empty-slot pick if they lose
        // even when counted as new. Never select an unknown card (Treasure 7).
        if matches.contains(where: \.fillsEmptySlot) {
            matches = matches.filter { $0.fillsEmptySlot || $0.replacementUnclear }
        } else if matches.contains(where: \.replacementUnclear) {
            return .wait("Could not verify which favorite items fill an empty slot.")
        }
    }
    guard matches.allSatisfy({ $0.rarity != nil }) else {
        return .wait("A preferred card’s rarity is unreadable. Choose in the game.")
    }
    // Keep the amulet upgrade as a fallback when no other favorite meets the threshold.
    if reward.kind == .item, let minimum = preferOverAmuletUpgrade,
       let amulet = matches.first(where: \.upgradesWornLegendaryAmulet) {
        let alternatives = matches.filter { card in
            guard !card.isAmulet, let rarity = card.rarity else { return false }
            return rarity.rawValue >= minimum.rawValue
        }
        if !alternatives.isEmpty {
            if askBeforeAmuletUpgrade {
                let slots = alternatives.map { String($0.id) }.joined(separator: " or ")
                return .wait("Choose in the game between the Legendary amulet upgrade (card \(amulet.id)) and your preferred gear (card \(slots)).")
            }
            matches = alternatives
        } else {
            // Keep the configured minimum even when a listed Epic outranks the amulet.
            matches = matches.filter { $0.isAmulet }
        }
    }
    guard let best = matches.compactMap(\.rarity).max(by: { $0.rawValue < $1.rawValue }) else {
        return .wait("A preferred card’s rarity is unreadable. Choose in the game.")
    }
    // Compute the window once across eligible items. Pairwise comparisons
    // can otherwise produce different winners when the hand is reordered.
    let floor = best.rawValue - (priority.isEmpty ? 0 : 1)
    var finalists = matches.filter { ($0.rarity?.rawValue ?? -1) >= floor }
    if finalists.count > 1 && !priority.isEmpty {
        let offered = Set(finalists.compactMap { $0.name.map(nameKey) })
        // An unlisted worn Legendary upgrade is governed by the amulet
        // settings above. Do not let a lower-tier ring bypass those rules.
        if !offered.isSubset(of: Set(priority)) {
            finalists = finalists.filter { $0.rarity == best }
        }
        if let first = priority.first(where: { key in finalists.contains { $0.name.map(nameKey) == key } }) {
            finalists = finalists.filter { $0.name.map(nameKey) == first }
        }
    }
    if finalists.count > 1 {
        guard finalists.allSatisfy({ $0.rank != nil }), let rank = finalists.compactMap(\.rank).min() else {
            return .wait("A rank tie is unreadable. Choose in the game.")
        }
        finalists = finalists.filter { $0.rank == rank }
    }
    let winner = finalists.first { $0.id == retrySlot } ?? chooseTie(finalists)
    if reward.kind == .item && winner.replacementUnclear {
        return .wait("Could not verify which worn item would be replaced.")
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
    case standing = "Standing", forward = "Forward", circle = "Circle", adaptive = "Adaptive"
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

enum PreferenceSet: Int, CaseIterable, Codable, Identifiable {
    case one = 1, two, three

    var id: Self { self }
}

struct PreferenceSets<Choices: Codable>: Codable {
    var active: PreferenceSet = .one
    var choices: [PreferenceSet: Choices] = [:]

    var current: Choices? {
        get { choices[active] }
        set { choices[active] = newValue }
    }
}

struct Library: Codable {
    var spells: [CatalogEntry] = []
    var items: [CatalogEntry] = []
    var primaryIDs: [String: [PreferenceSet: String]] = [:]
    var primaryID: String? {
        get {
            guard let id = primaryIDs[hero.rawValue]?[activeSkillSet],
                  selectedSpells(for: hero).contains(id) else { return nil }
            return id
        }
        set { primaryIDs[hero.rawValue, default: [:]][activeSkillSet] = newValue }
    }

    var primaryName: String? {
        guard let id = primaryID else { return nil }
        return spells.first { $0.group == hero.rawValue && $0.id == id }?.name
    }

    var skillSets: [String: PreferenceSets<Set<String>>] = [:]
    var itemSets: [String: PreferenceSets<[String]>] = [:]
    var hero: HeroClass = .mage
    var mode: MovementMode = .standing

    func historyItem(named name: String) -> CatalogEntry? {
        // The game appends the affected spell to class amulets, e.g. "Charm: Redemption".
        let key = nameKey(name)
        let base = name.split(separator: ":", maxSplits: 1).first.map { nameKey(String($0)) }
        return items.first { entry in
            guard let title = entry.itemName else { return false }
            if entry.group == hero.rawValue { return nameKey(title) == key || nameKey(title) == base }
            return ["Rings", "Trinkets", "Amulets"].contains(entry.group) && nameKey(title) == key
        }
    }

    var activeSkillSet: PreferenceSet {
        get { skillSets[hero.rawValue]?.active ?? .one }
        set { skillSets[hero.rawValue, default: PreferenceSets()].active = newValue }
    }

    var activeItemSet: PreferenceSet {
        get { itemSets[hero.rawValue]?.active ?? .one }
        set { itemSets[hero.rawValue, default: PreferenceSets()].active = newValue }
    }

    func selectedSpells(for hero: HeroClass) -> Set<String> {
        skillSets[hero.rawValue]?.current ?? []
    }

    mutating func setSpells(_ selected: Set<String>, for hero: HeroClass) {
        let key = hero.rawValue
        let set = skillSets[key]?.active ?? .one
        if let id = primaryIDs[key]?[set], !selected.contains(id) { primaryIDs[key]?[set] = nil }
        skillSets[key, default: PreferenceSets()].current = selected
    }

    mutating func reconcileSpells(in refreshedGroups: Set<String>) {
        for group in refreshedGroups {
            guard var sets = skillSets[group] else { continue }
            let ids = Set(spells.filter { $0.group == group }.map(\.id))
            sets.choices = sets.choices.mapValues { $0.intersection(ids) }
            skillSets[group] = sets
            primaryIDs[group] = primaryIDs[group]?.filter { ids.contains($0.value) }
        }
    }

    mutating func clearScannedData() {
        spells.removeAll()
        items.removeAll()
    }

    func spellNames(for hero: HeroClass) -> Set<String> {
        let selected = selectedSpells(for: hero)
        return Set(spells.filter { $0.group == hero.rawValue && selected.contains($0.id) }.compactMap { $0.name.map(nameKey) })
    }

    func favoriteItems(for hero: HeroClass) -> [CatalogEntry] {
        let available = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (itemSets[hero.rawValue]?.current ?? []).compactMap { id in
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
        var order = itemSets[hero.rawValue]?.current ?? []
        if let index = order.firstIndex(of: entry.id) {
            order.remove(at: index)
        } else {
            order.append(entry.id)
        }
        itemSets[hero.rawValue, default: PreferenceSets()].current = order
    }

    mutating func swapItemPriority(_ id: String, with neighbor: String, for hero: HeroClass) {
        guard var order = itemSets[hero.rawValue]?.current,
              let index = order.firstIndex(of: id),
              let other = order.firstIndex(of: neighbor) else { return }
        order.swapAt(index, other)
        itemSets[hero.rawValue]?.current = order
    }
}

extension Library {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        primaryIDs = try data.decodeIfPresent([String: [PreferenceSet: String]].self, forKey: .primaryIDs) ?? [:]
        spells = try data.decode([CatalogEntry].self, forKey: .spells)
        items = try data.decode([CatalogEntry].self, forKey: .items)
        hero = try data.decode(HeroClass.self, forKey: .hero)
        mode = try data.decode(MovementMode.self, forKey: .mode)
        enum LegacyKey: String, CodingKey { case favorites, rankedItems, itemLoadouts, preferredItems }
        let legacy = try decoder.container(keyedBy: LegacyKey.self)
        if let saved = try data.decodeIfPresent([String: PreferenceSets<Set<String>>].self, forKey: .skillSets) {
            skillSets = saved
        } else {
            let favorites = try legacy.decodeIfPresent([String: Set<String>].self, forKey: .favorites) ?? [:]
            skillSets = favorites.mapValues { PreferenceSets(choices: [.one: $0]) }
        }

        if let saved = try data.decodeIfPresent([String: PreferenceSets<[String]>].self, forKey: .itemSets) {
            itemSets = saved
        } else {
            let ranked: [String: [String]]
            if let saved = try legacy.decodeIfPresent([String: [String]].self, forKey: .rankedItems) {
                ranked = saved
            } else if let slots = try legacy.decodeIfPresent([String: [ItemSlot: String]].self, forKey: .itemLoadouts) {
                ranked = slots.mapValues { loadout in ItemSlot.allCases.compactMap { loadout[$0] } }
            } else {
                let selected = try legacy.decodeIfPresent(Set<String>.self, forKey: .preferredItems) ?? []
                ranked = Dictionary(uniqueKeysWithValues: HeroClass.allCases.map { hero in
                    (hero.rawValue, items.filter { selected.contains($0.id) && canFavorite($0, for: hero) }.map(\.id))
                })
            }
            itemSets = ranked.mapValues { PreferenceSets(choices: [.one: $0]) }
        }
    }
}

enum CompanionError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}
