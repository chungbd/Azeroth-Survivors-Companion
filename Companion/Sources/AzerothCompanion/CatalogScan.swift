import AppKit

@MainActor
enum CatalogScan {
    private static let classesX = [413.0, 583, 755]
    private static let classesY = [624.0, 820, 1009]
    private static let poolArea = CGRect(x: 5, y: 850, width: 1695, height: 1050)
    private static let detailsArea = CGRect(x: 2605, y: 492, width: 649, height: 1180)

    static func spells(_ game: GameWindow, currentClassOnly: Bool, progress: (String) -> Void) async throws -> [CatalogEntry] {
        var frame = try await game.shot()
        guard let original = try Recognition.character(frame) else {
            throw CompanionError.message("Open the game’s Character screen before scanning spells.")
        }
        var entries: [CatalogEntry] = []
        let order = currentClassOnly ? [original] : HeroClass.allCases.filter { $0 != original } + [original]
        for hero in order {
            let index = HeroClass.allCases.firstIndex(of: hero)!
            if !currentClassOnly {
                try game.mouse(CGPoint(x: classesX[index % 3], y: classesY[index / 3]), in: frame, click: true)
                try await Task.sleep(for: .milliseconds(300))
                frame = try await game.shot()
            }
            guard try Recognition.character(frame) == hero else {
                throw CompanionError.message("Could not verify the \(hero.rawValue) Spell Pool. Match the reference window layout and try again.")
            }
            let base = frame
            let baseline = try base.lines(poolArea)
            guard let pool = baseline.first(where: { nameKey($0.text) == "spellpool" }) else {
                throw CompanionError.message("Could not locate the Spell Pool label.")
            }
            for slot in 0..<hero.spellCount {
                progress("Reading \(hero.rawValue) spell \(slot + 1) of \(hero.spellCount)")
                let center = CGPoint(x: CGFloat(177 + 82 * (slot % 10)), y: pool.center.y + (slot < 10 ? 74 : 156))
                try game.mouse(center, in: frame, click: false)
                var tooltip: [String] = []
                for delay in [360, 230, 230] {
                    try await Task.sleep(for: .milliseconds(delay))
                    frame = try await game.shot()
                    let read = try Recognition.spellTooltip(frame, at: center)
                    if let title = read.first?.nonempty, read.count >= 2,
                       !entries.contains(where: { $0.id == "\(hero.rawValue)/\(nameKey(title))" }) {
                        tooltip = read
                        break
                    }
                }
                guard let title = tooltip.first?.nonempty else {
                    throw CompanionError.message("The tooltip for \(hero.rawValue) spell \(slot + 1) was unreadable. The previous catalog is still available.")
                }
                let key = "\(hero.rawValue)/\(nameKey(title))"
                entries.append(CatalogEntry(id: key, name: title, group: hero.rawValue,
                                            details: Array(tooltip.dropFirst()),
                                            icon: png(base.crop(iconBox(center, size: 64)))))
            }
        }
        return entries
    }

    static func items(
        _ game: GameWindow, previous: [CatalogEntry], progress: (String) -> Void
    ) async throws -> [CatalogEntry] {
        let initial = try await game.shot()
        guard try Recognition.isCodex(initial) else {
            throw CompanionError.message("Open Armory → Codex in the game before scanning items.")
        }
        let groups = HeroClass.allCases.map { ($0.rawValue, $0.spellCount) } + [
            ("Rings", 9), ("Trinkets", 14), ("Amulets", 16)
        ]
        var entries: [CatalogEntry] = []
        try game.mouse(CGPoint(x: 792, y: 1507), in: initial, click: true)
        try await Task.sleep(for: .milliseconds(180))
        var lastDetails = try (await game.shot()).lines(detailsArea).map(\.text)
        for (row, group) in groups.enumerated() {
            for slot in 0..<group.1 {
                progress("Reading \(group.0) · \(slot + 1) of \(group.1)")
                let center = CGPoint(x: 691 + Double(slot) * 100.8,
                                     y: 548 + Double(row) * 101.0 + (row >= 9 ? 50 : 0))
                let id = "\(group.0)/\(slot + 1)"
                let icon = png(initial.crop(iconBox(center, size: 75)))
                try game.mouse(center, in: initial, click: true)
                try await Task.sleep(for: .milliseconds(140))
                let frame = try await game.shot()
                let lines = try frame.lines(detailsArea)
                let details = lines.map(\.text)
                let title = lines.first { $0.center.x > 2760 && $0.center.y < 585 }?.text.nonempty
                let undiscovered = details.contains { text in
                    let key = nameKey(text)
                    return key.contains("undiscovered") || key.contains("notseenyet") || key.contains("unknown")
                }
                if details != lastDetails && !undiscovered, let title, details.count >= 3 {
                    entries.append(CatalogEntry(id: id, name: title, group: group.0,
                                                details: details.filter { $0 != title }, icon: icon))
                } else if let known = previous.first(where: { $0.id == id && $0.name != nil }) {
                    entries.append(known)
                } else if row < 9 {
                    entries.append(CatalogEntry(id: id, name: nil, group: group.0, details: [], icon: nil))
                } else {
                    throw CompanionError.message("Could not read \(group.0) entry \(slot + 1). The previous catalog is still available.")
                }
                lastDetails = details
            }
        }
        return entries
    }

    private static func iconBox(_ center: CGPoint, size: CGFloat) -> CGRect {
        CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
    }
}
