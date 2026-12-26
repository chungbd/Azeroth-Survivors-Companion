import Foundation
import CoreGraphics

enum Assertions {
    static func run(_ paths: [String]) throws {
        guard (4...11).contains(paths.count) else {
            throw CompanionError.message("Pass the four reference screenshots in order.")
        }
        let frames = try paths.map { try GameFrame.load(URL(fileURLWithPath: $0)) }
        try checkPlayerHealth()
        try checkItemLoadouts()
        try checkNewItemPriority()
        try require(Recognition.character(frames[0]) == .mage, "Character screen and Mage")
        guard case .unknown(let reason) = try Recognition.screen(frames[0]) else {
            throw CompanionError.message("Assertion failed: Character menu is not gameplay.")
        }
        try require(reason.contains("Elapsed timer unreadable"), "Unrecognized frames report the missing gameplay cue")
        try checkGameplayText()
        try require(Recognition.isCodex(frames[3]), "Armory Codex")
        if frames.count >= 5 {
            try require(Recognition.character(frames[4]) == .priest, "Live Priest layout with a dark title bar")
        }
        if frames.count >= 6 {
            let tooltip = try Recognition.spellTooltip(frames[5], at: CGPoint(x: 915, y: 1577))
            try require(tooltip.first == "Devouring Plague", "Read title inside the live spell tooltip")
            try require(tooltip.dropFirst().contains { nameKey($0).contains("shadow84seccooldown") },
                        "Read spell information from the tooltip")
        }
        if frames.count >= 7 {
            guard case .gameplay = try Recognition.screen(frames[6]) else {
                throw CompanionError.message("Assertion failed: live gameplay after level-up.")
            }
        }
        for frame in frames.dropFirst(8).prefix(2) {
            guard case .gameplay = try Recognition.screen(frame) else {
                throw CompanionError.message("Assertion failed: live boss countdown confirms gameplay when elapsed time is unreadable.")
            }
        }
        let level = try read(frames[1], expected: .spell)
        let chest = try read(frames[2], expected: .item)
        try checkLegendaryAmulets()
        if frames.count == 11 {
            let banish = try read(frames[10], expected: .spell)
            try require(banish.offers.map(\.name) == ["Hunter's Mark", "Frost Trap", "Arcane Shot"],
                        "Spell names on a Level-Up screen with Banish")
            try require(banish.offers.map(\.rarity) == [.epic, .common, .uncommon],
                        "Rarities on the raised spell cards")
            try require(banish.offers.map(\.rank) == [1, 1, 2] && banish.reroll == .charges(3),
                        "Spell ranks and lowered reroll controls on the Banish screen")
        }
        try require(level.offers.map(\.name) == ["Frostbolt", "Flamestrike", "Arcane Explosion"], "Spell names")
        try require(chest.offers.map { $0.name.map(nameKey) } == [
            "markofthechosen", "archimtirosringofreckoning", "masterdragonslayersring"
        ], "Wrapped treasure names")
        try require(level.offers.map(\.rank) == [1, 2, 1], "Offered spell ranks")
        try require(level.offers.map(\.isNewSpell) == [true, false, true], "New spell labels")
        try require(chest.offers.map(\.rank) == [2, 1, 1], "Offered item ranks")
        try require(level.reroll == .charges(2) && chest.reroll == .paid, "Reroll charges and gold cost")
        try require(pick(level, ["Frostbolt", "Flamestrike", "Arcane Explosion"]) == 1, "Highest preferred rarity")
        try require(pick(level, ["Flamestrike"]) == 2, "Preferred Common beats off-list Uncommon")
        try require(pick(level, ["Flamestrike", "Arcane Explosion"]) == 3, "Lowest offered rank")
        var rarerUpgrade = level
        rarerUpgrade.offers[1].rarity = .legendary
        let favorites = ["Frostbolt", "Flamestrike", "Arcane Explosion"]
        try require(pick(rarerUpgrade, favorites) == 2, "Rarity wins when new spell priority is off")
        try require(pick(rarerUpgrade, favorites, preferNewSpells: true) == 1, "New favorites beat a rarer upgrade and still compare rarity")
        try require(pick(rarerUpgrade, ["Flamestrike"], preferNewSpells: true) == 2, "Upgrade a favorite when all new spells are off-list")
        try require(pick(chest, ["Mark of the Chosen", "Master Dragonslayer's Ring"]) == 3, "Open ring slot beats rank 2")
        if case .reroll = decide(level, preferred: ["fireball"], freeChargesVerified: true) {} else {
            throw CompanionError.message("Assertion failed: available free reroll.")
        }
        if case .wait = decide(chest, preferred: ["bandofaccuria"], freeChargesVerified: true) {} else {
            throw CompanionError.message("Assertion failed: paid reroll must wait.")
        }
        var comparison = chest
        comparison.offers[2].replaces = "Band of Accuria"
        if case .wait = decide(comparison, preferred: ["bandofaccuria", "masterdragonslayersring"], freeChargesVerified: true) {} else {
            throw CompanionError.message("Assertion failed: protect preferred worn item.")
        }
        var rankedChest = chest
        rankedChest.offers[0].rarity = .common
        rankedChest.offers[2].rarity = .rare
        try require(decide(rankedChest, itemPriority: ["bandofaccuria", "markofthechosen", "masterdragonslayersring"],
                           freeChargesVerified: true).message.hasPrefix("Pick 3"),
                    "Pick the rarer favorite ahead of a higher-ranked card")
        try require(decide(comparison, itemPriority: ["masterdragonslayersring", "bandofaccuria"],
                           freeChargesVerified: true).message.hasPrefix("Pick 3"),
                    "Allow a higher-priority item to replace a backup")
        if case .choose = decide(comparison, itemPriority: ["bandofaccuria", "masterdragonslayersring"], freeChargesVerified: true) {
            throw CompanionError.message("Assertion failed: a backup cannot replace a higher-priority item.")
        }
        var tied = level
        tied.offers[1].rank = 1
        try require(pick(tied, ["Flamestrike", "Arcane Explosion"], last: true) == 3, "Second exact tie is eligible")
        try require(pick(tied, ["Flamestrike", "Arcane Explosion"]) == 2, "First exact tie is eligible")

        try checkCircle()
        if frames.count >= 8, let map = MapImage(frames[7].crop(Recognition.minimap)) {
            try require(map.motion(from: map) == .zero, "Live low-contrast minimap is trackable")
        }
        try checkLog()
        print("Reference screenshots, ranked item favorites, reward decisions, amulet replacements, minimap, and log checks passed.")
    }

    static func checkGameplayText() throws {
        for score in ["kills 164. gold 72 cache 20", "kills95 gold 40 cache 20",
                      "kilis 183 gold 73 cache 20 .", "kills 112 gold =. cache 720)",
                      "kills oa gold 71 cache 20", "Kills O Gold O cache)20 eee"] {
            try require(Recognition.hasGameplayScore(score), "Recognize score from bot.log: \(score)")
        }
        for score in ["", "Kills 12", "Gold 72", "Kills 12 gold cache"] {
            try require(!Recognition.hasGameplayScore(score), "Require two readable counters: \(score)")
        }
        try require(Recognition.hasElapsedTime(["00:0", "2"]), "Recognize a timer split by OCR")
        try require(!Recognition.hasElapsedTime(["00:0", "next boss in"]), "Require a complete timer")
        try require(Recognition.hasElapsedTime(["00:4", "."], bossLabelVisible: true),
                    "Use a truncated timer when the boss label is visible")
        try require(!Recognition.hasElapsedTime(["00:4", "."]), "A truncated timer needs the boss label")
        try require(!Recognition.hasElapsedTime([], bossLabelVisible: true), "The boss label alone is insufficient")
        for countdown in ["next boss in 01:36", "boss in 01:36", "Doss in 04:33", "next boss in 00: 12"] {
            try require(Recognition.hasBossCountdown(countdown), "Recognize boss countdown from bot.log: \(countdown)")
        }
        for countdown in ["01:36", "next boss in 0.", "Boss in 01:96", "boss in 00: 96"] {
            try require(!Recognition.hasBossCountdown(countdown), "Require a label and a complete countdown")
        }
    }

    static func checkCircle() throws {
        let side = MapImage.side
        let reference = (0..<(side * side)).map { index in
            UInt8(truncatingIfNeeded: (index &* 97) ^ ((index &* index) >> 5))
        }
        func map(atX dx: Int, y dy: Int) -> MapImage {
            MapImage(pixels: (0..<(side * side)).map { index in
                let x = index % side + dx
                let y = index / side + dy
                guard (0..<side).contains(x), (0..<side).contains(y) else { return 0 }
                return reference[y * side + x]
            })
        }
        let initialMap = map(atX: 0, y: 0)
        try require(map(atX: -3, y: 2).motion(from: initialMap) == SIMD2(-3, 2), "Minimap translation direction")
        try require(CircleDirection.left.turnKey.rawValue == 0 && CircleDirection.right.turnKey.rawValue == 2,
                    "Circle turns with A or D")
        try require(Circle.defaultTurnMilliseconds == 250 && Circle.turnRange.contains(Circle.defaultTurnMilliseconds)
                    && Circle.quarterTurnDuration == .milliseconds(500), "Normal steering interval and obstacle quarter-turn duration")
        let blank = MapImage(pixels: Array(repeating: 0, count: side * side))
        try require(blank.motion(from: blank) == nil, "Untrackable minimap frame")
        let jitter = map(atX: 1, y: 1)
        let progress = map(atX: 2, y: 0)
        var circle = Circle()
        let start = ContinuousClock.now
        func steer(_ map: MapImage?, _ milliseconds: Int) -> Circle.Steering {
            circle.steer(on: map, at: start + .milliseconds(milliseconds))
        }
        try require(steer(initialMap, 0) == .circle, "First minimap frame sets a baseline")
        try require(steer(jitter, 250) == .circle, "Wait before reacting to a small shift")
        try require(steer(nil, 600) == .circle, "Allow one missing frame")
        try require(steer(jitter, 800) == .circle, "Allow another comparison for small movement")
        try require(steer(jitter, 950) == .quarterTurn, "Persistent jitter and one missing frame preserve the stall")
        try require(steer(initialMap, 1_400) == .forward, "After turning, drive straight for a fresh measurement")
        try require(steer(blank, 1_900) == .forward, "Allow an unreadable minimap while checking for escape")
        try require(steer(jitter, 2_200) == .forward, "One small step after a missed reading needs confirmation")
        try require(steer(jitter, 2_280) == .forward, "Confirm small movement after a recovery turn")
        try require(steer(jitter, 2_400) == .quarterTurn, "Turn again when forward progress is still blocked")
        try require(steer(initialMap, 2_800) == .forward, "Check progress after the second turn")
        try require(steer(progress, 3_100) == .circle, "Resume regular steering after confirmed progress")
        try require(steer(nil, 3_500) == .circle && steer(nil, 3_800) == .circle, "Missing frames alone cannot trigger a turn")
        try require(steer(progress, 4_100) == .circle, "Use a fresh baseline after consecutive missing frames")

        circle.interruption()
        try require(steer(initialMap, 5_000) == .circle, "Start fresh after an interruption")
        try require(steer(map(atX: 1, y: 0), 5_450) == .circle, "Track small steps")
        try require(steer(progress, 5_900) == .circle, "Small steps add up to progress")

        circle = Circle(normalSteering: .forward, recovery: .off)
        try require(steer(initialMap, 6_000) == .forward && steer(initialMap, 7_000) == .forward,
                    "Forward with recovery off holds its heading through a stall")

        circle = Circle(recovery: .turnOnce)
        try require(steer(initialMap, 8_000) == .circle && steer(initialMap, 9_000) == .quarterTurn,
                    "Single-turn recovery reacts to a stall")
        try require(steer(initialMap, 10_000) == .circle && steer(jitter, 11_000) == .circle,
                    "Single-turn recovery resumes Circle without retrying the same stall")
        try require(steer(progress, 11_500) == .circle && steer(progress, 12_500) == .quarterTurn,
                    "Confirmed progress rearms single-turn recovery")

        circle = Circle(normalSteering: .forward, recovery: .untilClear)
        try require(steer(initialMap, 13_500) == .forward && steer(initialMap, 14_500) == .quarterTurn,
                    "Forward also supports repeat-turn recovery")
        try require(steer(initialMap, 15_500) == .forward && steer(progress, 16_000) == .forward && !circle.checkingEscape,
                    "Forward resumes its selected mode after progress")
    }

    static func checkPlayerHealth() throws {
        let height = Int(GameFrame.scale.height)
        guard let context = CGContext(data: nil, width: Int(GameFrame.scale.width), height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CompanionError.message("Could not create the health bar fixture.")
        }
        let bar = CGRect(x: 198, y: CGFloat(height) - (239 - GameFrame.chrome), width: 250, height: 5)
        for percent in [0, 1, 29, 30, 31, 100] {
            context.setFillColor(gray: 0.15, alpha: 1)
            context.fill(bar)
            context.setFillColor(red: 0, green: 0.8, blue: 0, alpha: 1)
            context.fill(CGRect(origin: bar.origin, size: CGSize(width: bar.width * CGFloat(percent) / 100, height: bar.height)))
            guard let image = context.makeImage() else { throw CompanionError.message("Missing health bar fixture.") }
            try require(Recognition.playerHealthPercent(GameFrame(image)) == (percent == 0 ? nil : percent),
                        "Read player health at \(percent)%")
        }
    }

    static func checkNewItemPriority() throws {
        func card(_ id: Int, _ name: String, rarity: String, footer: String) -> Offer {
            let lines = [rarity, name, "Ring", footer].enumerated().map { index, text in
                TextLine(text: text, center: CGPoint(x: 958, y: 1000 + index * 55))
            }
            return Recognition.card(lines, id: id, kind: .item)
        }
        let upgrade = card(1, "Band of Accuria", rarity: "Epic", footer: "Upgrades your worn ring")
        let newRing = card(2, "Quick Strike Ring", rarity: "Common", footer: "Takes a ring slot")
        let otherRing = card(3, "Heavy Dark Iron Ring", rarity: "Rare", footer: "Takes a ring slot")
        let chest = Reward(kind: .item, offers: [upgrade, newRing, otherRing], reroll: .unavailable, heading: "Treasure")
        let order = [upgrade, newRing, otherRing].compactMap { $0.name.map(nameKey) }

        func pickID(_ priorities: [String], preferNewItems: Bool) -> Int? {
            if case .choose(let offer) = decide(chest, itemPriority: priorities, freeChargesVerified: false,
                                                preferNewItems: preferNewItems) {
                return offer.id
            }
            return nil
        }
        try require(!upgrade.fillsEmptySlot && newRing.fillsEmptySlot, "Read the empty-slot marker from the offer")
        try require(pickID(order, preferNewItems: false) == 1, "Prefer the highest rarity by default")
        try require(pickID(order, preferNewItems: true) == 3, "Prefer empty-slot favorites, then compare their rarity")
        try require(pickID(Array(order.prefix(1)), preferNewItems: true) == 1, "Upgrade when new items are off-list")
    }

    static func checkLegendaryAmulets() throws {
        let lines = ["LEGENDARY", "Amulet of the Ancients", "Amulet", "Worn now", "Mark of Fordring"]
            .enumerated().map { index, title in TextLine(text: title, center: CGPoint(x: 958, y: 1000 + index * 55)) }
        let amulet = Recognition.card(lines, id: 1, kind: .item)
        try require(amulet.isAmulet && amulet.rarity == .legendary && amulet.replaces == "Mark of Fordring",
                    "Recognize a Legendary amulet and its worn replacement")
        let ring = Offer(id: 2, name: "Silver Ring", rarity: .rare, rank: 1, fillsEmptySlot: true)
        let trinket = Offer(id: 3, name: "Iron Trinket", rarity: .common, rank: 1)
        var chest = Reward(kind: .item, offers: [amulet, ring, trinket], reroll: .charges(2), heading: "Treasure")
        let priorities = ["amuletoftheancients", "markoffordring"]
        guard case .reviewAmulet = decide(chest, freeChargesVerified: true),
              case .reviewAmulet = decide(chest, itemPriority: ["silverring"], freeChargesVerified: true,
                                          preferNewItems: true)
        else {
            throw CompanionError.message("Assertion failed: pause for Legendary amulet replacements before choosing or rerolling.")
        }
        chest.offers[0].rank = 1
        chest.offers[0].replacesRank = 1
        guard case .choose(let pick) = decide(chest, itemPriority: priorities, freeChargesVerified: true,
                                              autoReplaceLegendaryAmulets: true), pick.id == amulet.id,
              case .wait = decide(chest, itemPriority: Array(priorities.reversed()), freeChargesVerified: true,
                                  autoReplaceLegendaryAmulets: true)
        else {
            throw CompanionError.message("Assertion failed: automatic Legendary amulet replacement follows Treasure priority.")
        }
        chest.offers[0] = Recognition.card(Array(lines.dropLast()), id: 1, kind: .item)
        guard case .reviewAmulet = decide(chest, itemPriority: priorities, freeChargesVerified: true),
              case .wait = decide(chest, itemPriority: priorities, freeChargesVerified: true,
                                  autoReplaceLegendaryAmulets: true)
        else {
            throw CompanionError.message("Assertion failed: unreadable worn amulet requires manual choice.")
        }
        let openSlot = TextLine(text: "Takes an amulet slot", center: CGPoint(x: 958, y: 1540))
        chest.offers[0] = Recognition.card(Array(lines.prefix(3)) + [openSlot], id: 1, kind: .item)
        guard case .choose = decide(chest, itemPriority: priorities, freeChargesVerified: true) else {
            throw CompanionError.message("Assertion failed: equipping a Legendary amulet in an empty slot follows Treasure priority.")
        }
    }

    static func checkItemLoadouts() throws {
        let groups = ["Rings", "Rings", "Rings", "Trinkets", "Trinkets", "Trinkets", "Mage", "Amulets", "Priest"]
        let items = groups.enumerated().map { index, group in
            CatalogEntry(id: String(index), name: "Item \(index)", group: group, details: [])
        }
        var original = Library()
        original.items = items
        original.setSpells(["Frostbolt"], for: .mage)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        guard var legacy = try JSONSerialization.jsonObject(with: encoder.encode(original)) as? [String: Any] else {
            throw CompanionError.message("Could not create the legacy loadout fixture.")
        }
        legacy.removeValue(forKey: "skillSets")
        legacy.removeValue(forKey: "itemSets")
        legacy["favorites"] = ["Mage": ["Frostbolt"]]
        legacy["preferredItems"] = items.map(\.id)
        let shared = try decoder.decode(Library.self, from: JSONSerialization.data(withJSONObject: legacy))
        try require(shared.favoriteItems(for: .mage).map(\.id) == ["0", "1", "2", "3", "4", "5", "6", "7"],
                    "Keep all eligible items from shared favorites")
        legacy["itemLoadouts"] = [
            "Mage": ["Ring 2", "1", "Trinket 1", "3", "Ring 1", "0", "Trinket 2", "4", "Amulet", "6"],
            "Warrior": ["Amulet", "7"]
        ]
        var library = try decoder.decode(Library.self, from: JSONSerialization.data(withJSONObject: legacy))
        try require(library.favoriteItems(for: .mage).map(\.id) == ["0", "1", "3", "4", "6"],
                    "Migrate per-class favorites in slot order")
        for index in [2, 5, 7] { library.toggleItem(items[index], for: .mage) }
        library.swapItemPriority("2", with: "0", for: .mage)
        library.toggleItem(items[4], for: .mage)
        library.toggleItem(items[8], for: .mage)
        var unknown = items[6]
        unknown.name = nil
        library.toggleItem(unknown, for: .mage)
        let restored = try decoder.decode(Library.self, from: encoder.encode(library))
        try require(restored.favoriteItems(for: .mage).map(\.id) == ["2", "1", "3", "6", "0", "5", "7"],
                    "Persist added backups, priorities and removals while filtering ineligible items")
        let slots = restored.itemSlots(for: .mage)
        try require(ItemSlot.allCases.compactMap { slots[$0]?.id } == ["2", "1", "3", "5", "6"],
                    "Show the best two rings, two trinkets and one amulet")
        try require(restored.favoriteItems(for: .warrior).map(\.id) == ["7"]
                    && restored.selectedSpells(for: .mage) == original.selectedSpells(for: .mage), "Preserve other class loadouts and spell favorites")
    }

    static func checkLog() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("azeroth-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = BotLog(url: directory.appendingPathComponent("bot.log"))
        try log.append("reward", "Pick 1 · Mind Flay\nWaiting for the game.")
        try BotLog(url: log.url).append("screen", "Elapsed timer unreadable.")
        let written = try String(contentsOf: log.url, encoding: .utf8)
        try require(written.firstMatch(of: /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z/) != nil,
                    "Log timestamps include the date and UTC time")
        try require(written.contains("[reward] Pick 1 · Mind Flay | Waiting for the game.")
            && written.contains("[screen] Elapsed timer unreadable."), "Log appends readable entries across launches")

        try Data(repeating: 65, count: BotLog.maxBytes).write(to: log.url)
        try log.append("status", "Stopped")
        let previous = try Data(contentsOf: log.previousURL)
        let current = try String(contentsOf: log.url, encoding: .utf8)
        try require(previous.count == BotLog.maxBytes && current.contains("[status] Stopped"),
                    "Log rotates and keeps the previous file")
    }

    static func read(_ frame: GameFrame, expected: RewardKind) throws -> Reward {
        guard case let .reward(kind, heading) = try Recognition.screen(frame), kind == expected else {
            throw CompanionError.message("Could not identify \(expected.rawValue) in screenshot.")
        }
        let reward = try Recognition.reward(frame, kind: kind, heading: heading)
        for offer in reward.offers {
            print("\(kind.rawValue) \(offer.id) · \(offer.name ?? "?") · \(offer.rarity?.title ?? "?") · \(offer.rank ?? 0)")
            if offer.name == nil || offer.rank == nil { print(offer.lines) }
        }
        return reward
    }

    private static func pick(_ reward: Reward, _ names: [String], last: Bool = false, preferNewSpells: Bool = false) -> Int? {
        if case .choose(let winner) = decide(reward, preferred: Set(names.map(nameKey)),
                                             freeChargesVerified: true, preferNewSpells: preferNewSpells,
                                             chooseTie: { last ? $0.last! : $0[0] }) {
            return winner.id
        }
        return nil
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        guard condition else { throw CompanionError.message("Assertion failed: \(description).") }
    }
}
