import AppKit
import Foundation

struct LoggedChoice: Decodable, Hashable {
    let name, title, kind, rarityName, lines, text, replaces, replacesName: String?
    let rarity, rank, toRank, replacesRank: Int?

    private var copy: String { [title, lines, text].compactMap { $0 }.joined(separator: "\n") }

    var itemDetails: ItemDetails {
        let label = copy.firstMatch(of: /(?i)\brank\s*(\d+)(?:\s*(?:→|->)\s*(\d+))?/)
        let displayed = label.flatMap { Int($0.2 ?? $0.1) }
        let grade = rarity.flatMap(Rarity.init(rawValue:))
        return ItemDetails(rank: toRank ?? displayed ?? rank,
                           rarity: rarityName == nil || grade?.title == rarityName ? grade : nil)
    }

    func card(_ id: Int, kind rewardKind: RewardKind) -> Offer? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nonempty,
              let rarity, let grade = Rarity(rawValue: rarity),
              rarityName == nil || rarityName == grade.title else { return nil }
        var offer = Offer(id: id, name: name, rarity: grade, rank: toRank ?? rank ?? itemDetails.rank,
                          lines: (lines ?? text ?? "").split(whereSeparator: \.isNewline).map(String.init))
        if rewardKind == .spell {
            guard kind == "new" || kind == "upgrade" else { return nil }
            offer.isNewSpell = kind == "new"
            if offer.isNewSpell { offer.rank = 1 }
        } else {
            guard let kind, ["ring", "trinket", "amulet"].contains(kind) else { return nil }
            offer.isAmulet = kind == "amulet"
            offer.replacesRank = replacesRank
            offer.replaces = replacesName?.nonempty ?? replaces?.nonempty ??
                copy.firstMatch(of: /(?im)^\s*Replaces\s+([^\r\n]+)/).map { String($0.1).trimmingCharacters(in: .whitespaces) }
            let label = nameKey(copy)
            offer.fillsEmptySlot = label.contains("takesa\(kind)slot") || label.contains("takestheamuletslot")
            // Ranked upgrades can omit the slot footer. Require both the structured
            // rank and a numeric before/after stat, never the rank alone.
            let rankedUpgrade = (toRank ?? rank ?? 0) > 1 && replacesRank == nil &&
                copy.contains(/\d%?\s*»\s*[+-]?\d/)
            let upgrades = rankedUpgrade || label.contains("upgradesa\(kind)youwear") || label.contains("empowersyouramulet")
            offer.replacementUnclear = offer.replaces == nil && !offer.fillsEmptySlot && !upgrades
            if offer.fillsEmptySlot || offer.replaces != nil { offer.rank = offer.rank ?? 1 }
        }
        return offer
    }
}

struct GameEvent: Decodable, Hashable {
    let type: String
    let offer, level, gold, rerolls, rerollCost, id: Int?
    let why, kind, shape, heroClass, bg, name: String?
    let x, y, z, a, t, t0, t1, len, w, r: Double?
    let positions: [[Double]]?
    let choices: [LoggedChoice]?

    enum CodingKeys: String, CodingKey {
        case type, offer, level, gold, rerolls, rerollCost, id, why, kind, shape, bg, name, x, y, z, a, t, t0, t1, len, w, r, choices
        case positions = "m"
        case heroClass = "class"
    }

    var rewardKind: RewardKind? {
        switch why {
        case "levelup": .spell
        case "cache", "guardian": .item
        default: nil
        }
    }

    func reward(heading: String) -> Reward? {
        guard type == "choices", let rewardKind, let choices, choices.count == 3 else { return nil }
        let cards = choices.enumerated().compactMap { $0.element.card($0.offset + 1, kind: rewardKind) }
        guard cards.count == 3 else { return nil }
        let reroll: Reroll
        switch (rerolls, rerollCost) {
        case let (count?, 0) where count > 0: reroll = .charges(count)
        case let (_, cost?) where cost > 0: reroll = .paid
        case (0, 0): reroll = .unavailable
        default: reroll = .unknown
        }
        return Reward(kind: rewardKind, offers: cards, reroll: reroll, heading: heading)
    }

    func matchesVisibleReward(_ visible: Reward) -> Bool {
        if visible.kind == .spell { return matchesVisibleSkillOffer(visible) }
        guard rewardKind == .item, let logged = reward(heading: visible.heading),
              visible.offers.count == logged.offers.count else { return false }
        return zip(logged.offers, visible.offers).allSatisfy { expected, actual in
            expected.id == actual.id && expected.name.map(nameKey) == actual.name.map(nameKey) &&
                expected.rarity == actual.rarity
        }
    }

    func matchesVisibleSkillOffer(_ visible: Reward) -> Bool {
        skillMismatch(visible) == nil
    }

    func skillMismatch(_ visible: Reward) -> String? {
        guard visible.kind == .spell, rewardKind == .spell,
              let logged = reward(heading: visible.heading), visible.offers.count == 3 else {
            return "Expected three Level-Up cards."
        }
        if let displayed = Int(nameKey(visible.heading).dropFirst("level".count)), displayed != level {
            return "The displayed level changed."
        }
        for (expected, actual) in zip(logged.offers, visible.offers) {
            guard expected.id == actual.id, let name = actual.name,
                  expected.name.map(nameKey) == nameKey(name) else {
                return "Card \(expected.id) name or slot could not be verified."
            }
            guard expected.rarity == actual.rarity else {
                return "Card \(expected.id) rarity could not be verified."
            }
        }
        return nil
    }

    // Only for an already submitted choice, after the visible cards match this exact offer.
    func retryClassMismatch(readyClass: String?, library: Library) -> String? {
        if let hero = heroClass ?? readyClass {
            return nameKey(hero) == nameKey(library.hero.rawValue) ? nil : "The game class changed."
        }
        let names = Set(library.spells.filter { $0.group == library.hero.rawValue }.compactMap { $0.name.map(nameKey) })
        guard let choices, choices.count == 3, choices.allSatisfy({
            guard let name = $0.name else { return false }
            return names.contains(nameKey(name))
        }) else { return "Missing game class and no matching three-card spell catalog entry." }
        return nil
    }
}

enum GameLogEntry {
    case event(GameEvent, ContinuousClock.Instant)
    case build(String)
    case malformed
    case disconnected
    case persistenceFailed
}

struct GameLogDecoder {
    private var pending = Data()
    private var discardingLine = false
    private let decoder = JSONDecoder()
    private let maxLine = 128 * 1024

    mutating func consume(_ chunk: Data, at time: ContinuousClock.Instant) -> [GameLogEntry] {
        var entries: [GameLogEntry] = []
        var start = chunk.startIndex
        while start < chunk.endIndex {
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
            if !discardingLine, pending.count + end - start <= maxLine {
                pending.append(contentsOf: chunk[start..<end])
            } else if !discardingLine {
                if pending.starts(with: Data("rogue:".utf8)) ||
                    chunk[start..<end].starts(with: Data("rogue:".utf8)) { entries.append(.malformed) }
                pending.removeAll(keepingCapacity: true)
                discardingLine = true
            }
            guard end < chunk.endIndex else { break }
            if !discardingLine {
                if pending.starts(with: Data("rogue:".utf8)) {
                    if let event = try? decoder.decode(GameEvent.self, from: pending.dropFirst(6)) {
                        entries.append(.event(event, time))
                    } else {
                        entries.append(.malformed)
                    }
                } else if let marker = pending.range(of: Data("benilla build ".utf8)),
                          let line = String(data: pending[marker.upperBound...], encoding: .utf8) {
                    entries.append(.build(line.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            pending.removeAll(keepingCapacity: true)
            discardingLine = false
            start = end + 1
        }
        return entries
    }
}

final class GameLogMonitor {
    private struct Session: Codable {
        let pid: pid_t
        let startedSeconds: UInt64
        let startedMicroseconds: UInt64
        let token: UUID

        init?(pid: pid_t, token: UUID) {
            guard let info = Self.processInfo(pid) else { return nil }
            self.pid = pid
            startedSeconds = info.pbi_start_tvsec
            startedMicroseconds = info.pbi_start_tvusec
            self.token = token
        }

        var isRunning: Bool {
            guard let info = Self.processInfo(pid) else { return false }
            return info.pbi_start_tvsec == startedSeconds && info.pbi_start_tvusec == startedMicroseconds
        }

        private static func processInfo(_ pid: pid_t) -> proc_bsdinfo? {
            guard pid > 0 else { return nil }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return info
        }

        func output(in folder: URL) -> URL {
            folder.appendingPathComponent(token.uuidString + ".log")
        }
    }

    let pid: pid_t
    private let process: Process?
    private let session: Session?
    private let reader: FileHandle
    private let queue = DispatchQueue(label: "local.azerothsurvivors.game-log", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var decoder = GameLogDecoder()

    var isRunning: Bool { process?.isRunning ?? session?.isRunning ?? false }

    private static func sessionFile(in folder: URL) -> URL {
        folder.appendingPathComponent("active-game.json")
    }

    private static func loadSession(in folder: URL) throws -> Session {
        try JSONDecoder().decode(Session.self, from: Data(contentsOf: sessionFile(in: folder)))
    }

    convenience init(executable: URL, folder: URL, receive: @escaping ([GameLogEntry]) -> Void) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let previous = try? Self.loadSession(in: folder)
        let token = UUID()
        let output = folder.appendingPathComponent(token.uuidString + ".log")
        guard FileManager.default.createFile(atPath: output.path, contents: nil,
                                              attributes: [.posixPermissions: 0o600]) else { throw POSIXError(.EIO) }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        let reader = try FileHandle(forReadingFrom: output)
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = executable.deletingLastPathComponent()
        process.standardOutput = writer
        process.standardError = writer
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        let session = Session(pid: process.processIdentifier, token: token)
        self.init(reader: reader, process: process, session: session)
        if let session {
            do {
                try JSONEncoder().encode(session).write(to: Self.sessionFile(in: folder), options: .atomic)
                if let previous, !previous.isRunning {
                    try? FileManager.default.removeItem(at: previous.output(in: folder))
                }
            } catch {
                receive([.persistenceFailed])
            }
        }
        start(receive: receive)
    }

    private init(reader: FileHandle, process: Process?, session: Session?) {
        self.reader = reader
        self.process = process
        self.session = session
        pid = process?.processIdentifier ?? session?.pid ?? 0
    }

    static func reopen(pid: pid_t, folder: URL) throws -> (GameLogMonitor, [GameLogEntry])? {
        guard let session = try? loadSession(in: folder), session.pid == pid, session.isRunning else { return nil }
        let reader = try FileHandle(forReadingFrom: session.output(in: folder))
        let monitor = GameLogMonitor(reader: reader, process: nil, session: session)
        let end = try reader.seekToEnd()
        try reader.seek(toOffset: 0)
        let clock = ContinuousClock()
        // Read only to the attachment point. The same decoder and file offset
        // then continue into new output, including a line split at the boundary.
        var remaining = end
        var entries: [GameLogEntry] = []
        while remaining > 0, let chunk = try reader.read(upToCount: Int(min(remaining, 128 * 1024))), !chunk.isEmpty {
            remaining -= UInt64(chunk.count)
            for entry in monitor.decoder.consume(chunk, at: clock.now) {
                switch entry {
                case .event(let event, _):
                    if ["roster", "ready", "start", "resume", "choices", "paused", "unpaused", "banner"].contains(event.type) {
                        entries.append(entry)
                    }
                case .build, .malformed: entries.append(entry)
                case .disconnected, .persistenceFailed: break
                }
            }
        }
        guard session.isRunning else { return nil }
        return (monitor, entries)
    }

    func start(receive: @escaping ([GameLogEntry]) -> Void) {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        self.timer = timer
        let clock = ContinuousClock()
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                let chunk = try self.reader.read(upToCount: 128 * 1024) ?? Data()
                if !chunk.isEmpty {
                    let entries = self.decoder.consume(chunk, at: clock.now)
                    if !entries.isEmpty { receive(entries) }
                } else if !self.isRunning {
                    self.timer?.cancel()
                    receive([.disconnected])
                }
            } catch {
                self.timer?.cancel()
                receive([.disconnected])
            }
        }
        timer.schedule(deadline: .now(), repeating: .milliseconds(25), leeway: .milliseconds(2))
        timer.resume()
    }

    deinit { timer?.cancel() }
}

func elapsedMilliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
}
