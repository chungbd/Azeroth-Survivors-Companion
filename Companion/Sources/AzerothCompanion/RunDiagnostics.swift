import CoreGraphics
import Foundation

struct RunLogRecord: Encodable {
    let schemaVersion = 1
    let runID: String
    let sequence: Int
    let timestamp: String
    let elapsedMs: Double
    let event: String
    let details: [String: LogValue]
}

enum LogValue: Encodable {
    case text(String), number(Double), integer(Int), flag(Bool), strings([String]), objects([[String: LogValue]])

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let data): try value.encode(data)
        case .number(let data): try value.encode(data)
        case .integer(let data): try value.encode(data)
        case .flag(let data): try value.encode(data)
        case .strings(let data): try value.encode(data)
        case .objects(let data): try value.encode(data)
        }
    }
}

final class RunDiagnostics {
    enum Category: String, CaseIterable {
        case events, rewards, hazards, movement, recognition, errors
    }

    static let directory = BotLog.standard.url.deletingLastPathComponent().appendingPathComponent("Runs", isDirectory: true)
    private static let retentionLock = NSLock()
    private static let storageLimit = 1_000_000_000
    private static let screenshotLimit = 100
    private static let perRunLimit = 32_000_000
    let folder: URL
    let id = UUID()
    private var chosenItems: [String] = []
    private let clock = ContinuousClock()
    private let started = ContinuousClock().now
    private let startedWall = Date()
    private let queue = DispatchQueue(label: "local.azerothsurvivors.run-log", qos: .utility)
    private let warn: (String) -> Void
    private let settings: [String: LogValue]
    private let encoder = JSONEncoder()
    private var handles: [Category: FileHandle] = [:]
    private var buffer: [Category: Data] = [:]
    private var sequence = 0
    private var screenshots = 0
    private var bytes = 0
    private var sizeLimited = false
    private var screenshotLimited = false
    private let cropLock = NSLock()
    private var lastCrop: [String: ContinuousClock.Instant] = [:]
    private var counts: [String: Int] = [:]
    private var timing: [String: (count: Int, sum: Double)] = [:]
    private var reactionHistogram = Array(repeating: 0, count: 1_502)
    private var lastOCRSample: ContinuousClock.Instant?
    private var lastOCRState: String?
    private var lastHealth: Int?
    private var healthUnreadable = false
    private var combatHealthUnreadable = false
    private var lastCombatTiming: ContinuousClock.Instant?
    private var level: Int?
    private var gameBuild: String?
    private var connectionMode: String?
    private var failed = false
    private var finished = false
    private let owner: FileHandle
    private let timer: DispatchSourceTimer
    private var lastCheckpoint: ContinuousClock.Instant

    init(root: URL = RunDiagnostics.directory, settings: [String: LogValue],
         warning: @escaping (String) -> Void) throws {
        self.settings = settings
        self.warn = warning
        let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
        folder = root.appendingPathComponent("\(stamp)_\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockURL = folder.appendingPathComponent(".lock")
        let fd = open(lockURL.path, O_WRONLY | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        owner = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EIO) }
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(settings.merging(["schemaVersion": .integer(1), "runID": .text(id.uuidString)]) { first, _ in first })
            .write(to: folder.appendingPathComponent("settings.json"), options: .atomic)
        timer = DispatchSource.makeTimerSource(queue: queue)
        lastCheckpoint = started
        timer.setEventHandler { [weak self] in self?.checkpoint() }
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.resume()
        queue.async {
            self.write(.events, "run_started", [:], at: self.started)
            self.flush()
            self.summary("In progress")
            Self.prune(root: root)
        }
    }

    func event(_ category: Category, _ event: String, _ data: [String: LogValue] = [:],
               latency: (String, Double)? = nil) {
        let now = clock.now
        queue.async {
            guard !self.finished else { return }
            if let latency { self.recordTiming(latency.0, latency.1) }
            if case .integer(let level)? = data["level"] { self.level = level }
            if case .text(let build)? = data["gameBuild"] { self.gameBuild = build }
            if event == "game_connected", case .text(let mode)? = data["mode"] { self.connectionMode = mode }
            if event == "log_disconnected" { self.connectionMode = "Log disconnected" }
            if event == "treasure_result", case .text(let item)? = data["name"] { self.chosenItems.append(item) }
            self.write(category, event, data, at: now)
        }
    }

    func recognition(state: String, duration: Double, retried: Bool, health: Int?, readingHealth: Bool,
                     unknownFrames: Int, reason: String?) {
        let now = clock.now
        queue.async {
            guard !self.finished else { return }
            self.counts["frames", default: 0] += 1
            self.counts["frames_\(state)", default: 0] += 1
            self.recordTiming("OCR", duration)
            if retried { self.counts["ocr_retries", default: 0] += 1 }
            let unreadable = readingHealth && health == nil
            if unreadable { self.counts["health_unreadable", default: 0] += 1 }
            if let health { self.lastHealth = health }
            let due = self.lastOCRSample.map { now - $0 >= .seconds(5) } ?? true
            guard due || state != self.lastOCRState || unreadable != self.healthUnreadable else { return }
            self.lastOCRSample = now
            self.lastOCRState = state
            self.healthUnreadable = unreadable
            var data: [String: LogValue] = ["screen": .text(state), "durationMs": .number(duration),
                                             "retried": .flag(retried), "unknownFrames": .integer(unknownFrames)]
            if let health { data["healthPercent"] = .integer(health) }
            if let reason { data["reason"] = .text(reason) }
            self.write(.recognition, "screen_sample", data, at: now)
        }
    }

    func combatTiming(frameAge: Double, captureGap: Double?) {
        let now = clock.now
        queue.async {
            guard !self.finished else { return }
            self.recordTiming("Combat check frame age", frameAge)
            if let captureGap { self.recordTiming("Capture gap", captureGap) }
            let missedDeadline = frameAge >= 250 || (captureGap ?? 0) >= 250
            guard missedDeadline || self.lastCombatTiming.map({ now - $0 >= .seconds(5) }) ?? true else { return }
            self.lastCombatTiming = now
            var timing: [String: LogValue] = ["frameAgeMs": .number(frameAge)]
            if let captureGap { timing["captureGapMs"] = .number(captureGap) }
            self.write(.recognition, "combat_frame_timing", timing, at: now)
        }
    }

    func combatHealth(_ percent: Int?, confirmed: Bool, protecting: Bool) {
        guard confirmed else { return }
        let now = clock.now
        queue.async {
            guard !self.finished else { return }
            self.counts["combat_health_checks", default: 0] += 1
            if let percent { self.lastHealth = percent }
            let unreadable = protecting && percent == nil
            if unreadable { self.counts["combat_health_unreadable", default: 0] += 1 }
            guard unreadable != self.combatHealthUnreadable else { return }
            self.combatHealthUnreadable = unreadable
            self.write(.recognition, unreadable ? "combat_health_unreadable_started" : "combat_health_readable",
                       percent.map { ["healthPercent": .integer($0)] } ?? [:], at: now)
        }
    }

    func crop(_ category: String, frame: GameFrame, regions: [CGRect], enhanced: Bool = false) {
        let now = clock.now
        let scheduled = cropLock.withLock {
            if let last = lastCrop[category], now - last < .seconds(5) { return false }
            lastCrop[category] = now
            return true
        }
        guard scheduled else { return }
        queue.async {
            guard !self.finished, !self.failed, !self.sizeLimited else { return }
            let variants = enhanced ? [false, true] : [false]
            for rect in regions {
                guard let crop = frame.crop(rect) else { continue }
                for contrast in variants {
                    guard self.screenshots < Self.screenshotLimit else {
                        if !self.screenshotLimited {
                            self.screenshotLimited = true
                            self.write(.recognition, "screenshot_limit_reached", [:], at: now)
                        }
                        return
                    }
                    let image = contrast ? try? GameFrame.enhanced(crop) : crop
                    guard let data = png(image), self.reserve(data.count) else { continue }
                    let dir = self.folder.appendingPathComponent("screenshots", isDirectory: true)
                    let file = String(format: "%04d", self.screenshots + 1) + "_\(category)" +
                        (contrast ? "_enhanced.png" : ".png")
                    do {
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try data.write(to: dir.appendingPathComponent(file), options: .atomic)
                        self.screenshots += 1
                        self.write(.recognition, "failure_crop",
                                   ["reason": .text(category), "path": .text("screenshots/\(file)"),
                                    "enhanced": .flag(contrast)], at: now)
                    } catch { self.report(error) }
                }
            }
        }
    }

    func finish(_ reason: String, completion: (() -> Void)? = nil) {
        queue.async {
            defer { completion?() }
            guard !self.finished else { return }
            self.finished = true
            self.timer.cancel()
            self.write(.events, "run_finished", ["reason": .text(reason)], at: self.clock.now)
            self.flush()
            self.summary(reason)
            for handle in self.handles.values { try? handle.close() }
            self.handles.removeAll()
            try? self.owner.close()
            Self.prune(root: self.folder.deletingLastPathComponent())
        }
    }

    private func recordTiming(_ key: String, _ value: Double) {
        let old = timing[key] ?? (0, 0)
        timing[key] = (old.count + 1, old.sum + value)
        if key == "Dodge reaction" {
            reactionHistogram[min(reactionHistogram.count - 1, max(0, Int(value.rounded(.up))))] += 1
        }
    }

    private func report(_ error: Error) {
        guard !failed else { return }
        failed = true
        warn("Run logs unavailable: \(error.localizedDescription)")
    }

    private func reserve(_ count: Int) -> Bool {
        guard bytes + count <= Self.perRunLimit else {
            if !sizeLimited { warn("Run log size limit reached. The summary will keep updating.") }
            sizeLimited = true
            return false
        }
        bytes += count
        return true
    }

    private func write(_ category: Category, _ event: String, _ details: [String: LogValue],
                       at time: ContinuousClock.Instant) {
        counts[event, default: 0] += 1
        guard !failed, !sizeLimited else { return }
        sequence += 1
        let elapsed = elapsedMilliseconds(time - started)
        let wall = startedWall.addingTimeInterval(elapsed / 1_000)
        let entry = RunLogRecord(runID: id.uuidString, sequence: sequence,
                                 timestamp: wall.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                                 elapsedMs: elapsed, event: event, details: details)
        do {
            var data = try encoder.encode(entry)
            data.append(10)
            if reserve(data.count) { buffer[category, default: Data()].append(data) }
        } catch { report(error) }
    }

    private func checkpoint() {
        guard !finished else { return }
        flush()
        if clock.now - lastCheckpoint >= .seconds(30) {
            lastCheckpoint = clock.now
            summary("In progress")
        }
    }

    private func flush() {
        guard !failed else { buffer.removeAll(); return }
        do {
            for (category, data) in buffer {
                if handles[category] == nil {
                    let url = folder.appendingPathComponent(category.rawValue + ".jsonl")
                    try Data().write(to: url)
                    handles[category] = try FileHandle(forWritingTo: url)
                }
                try handles[category]?.write(contentsOf: data)
            }
            buffer.removeAll(keepingCapacity: true)
        } catch { report(error) }
    }

    private func summary(_ outcome: String) {
        var heading = ["Azeroth Companion — Run summary", "Run \(id)",
                       "Status: \(outcome)", "Elapsed: \(Int(elapsedMilliseconds(clock.now - started) / 1000)) s"]
        if case .text(let hero)? = settings["class"] { heading.append("Class: \(hero)") }
        if case .text(let movement)? = settings["movement"] { heading.append("Movement: \(movement)") }
        if case .text(let build)? = settings["companionBuild"] { heading.append("Companion build: \(build)") }
        if let gameBuild { heading.append("Game build: \(gameBuild)") }
        if let connectionMode { heading.append("Game connection: \(connectionMode)") }
        if !chosenItems.isEmpty { heading.append("Items chosen: " + chosenItems.joined(separator: " → ")) }
        if let level { heading.append("Last observed level: \(level)") }
        if let lastHealth { heading.append("Last observed health: \(lastHealth)%") }
        let frames = counts["frames", default: 0]
        if frames > 0 {
            let hud = counts["frames_gameplay", default: 0]
            let unknown = counts["frames_unknown", default: 0]
            if hud + unknown > 0 {
                heading.append(String(format: "HUD recognized: %.1f%% of gameplay or unknown frames",
                                      Double(hud) * 100 / Double(hud + unknown)))
            }
        }
        let rows: [(String, String)] = [
            ("Reward offers seen", "reward_offer"), ("Choice inputs sent", "choice_input"),
            ("Choices followed by a game response", "choice_response"), ("Free reroll inputs sent", "reroll_input"),
            ("Manual reward interventions", "manual_reward"), ("Manual dialogs closed", "manual_reward_closed"),
            ("Hazards seen", "hazard"),
            ("Dodge maneuvers attempted", "dodge_started"), ("Overlapping hazards", "hazard_overlap"),
            ("Obstacle recovery attempts", "obstacle_turn"), ("Confirmed obstacle recoveries", "obstacle_recovered"),
            ("Suspected obstacles", "obstacle_suspected"), ("Obstacle jumps", "obstacle_jump"),
            ("Obstacle checks still blocked", "obstacle_still_blocked"),
            ("Movement interruptions", "movement_suspended"), ("Movement interruptions ended", "movement_interruption_ended"),
            ("Level-Up retries", "choice_retry"), ("Screen recovery windows", "screen_recovery_started"),
            ("Screen recovery windows ended", "screen_recovery_ended"), ("Screen recovery errors", "screen_recovery_error"),
            ("OCR frames analyzed", "frames"), ("OCR retries", "ocr_retries"),
            ("Waiting for combat", "frames_waiting"), ("Paused frames", "frames_paused"),
            ("Menu frames", "frames_menu"), ("Dimmed HUD frames", "frames_obscured"),
            ("Unrecognized frames", "frames_unknown"),
            ("Combat health checks", "combat_health_checks"), ("Unreadable combat health checks", "combat_health_unreadable"),
            ("HUD gaps with continuous movement", "hud_miss_movement_continued"), ("Capture deadlines exceeded", "capture_expired"),
            ("Malformed events", "malformed_game_event"),
            ("Reward inputs without confirmation", "reward_timeout"), ("HUD timeouts", "hud_timeout")
        ]
        heading.append("")
        heading += rows.map { "\($0): \(counts[$1, default: 0])" }
        heading.append("Failure screenshots: \(screenshots)")
        for (name, total) in timing.sorted(by: { $0.key < $1.key }) {
            heading.append(String(format: "%@ mean: %.1f ms", name, total.sum / Double(total.count)))
        }
        if let dodge = timing["Dodge reaction"] {
            var seen = 0
            if let p95 = reactionHistogram.firstIndex(where: { seen += $0; return seen >= Int(ceil(Double(dodge.count) * 0.95)) }) {
                heading.append("Dodge reaction p95: \(p95) ms")
            }
        }
        if sizeLimited { heading.append("Structured log reached the per-run size limit.") }
        do {
            try (heading.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("summary.txt"),
                                                                 atomically: true, encoding: .utf8)
        } catch { report(error) }
    }

    static func runFolders(root: URL = directory) -> [URL] {
        let fs = FileManager.default
        return ((try? fs.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { folder in
                (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
                    folder.lastPathComponent.split(separator: "_").last.flatMap { UUID(uuidString: String($0)) } != nil
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func clearCompleted(root: URL = directory) throws -> (removed: Int, locked: Int) {
        retentionLock.lock()
        defer { retentionLock.unlock() }
        var removed = 0
        var locked = 0
        for folder in runFolders(root: root) {
            let values = try folder.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { continue }
            let fd = open(folder.appendingPathComponent(".lock").path, O_WRONLY | O_NOFOLLOW)
            guard fd >= 0 else {
                if errno == ENOENT { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                if errno == EWOULDBLOCK {
                    locked += 1
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try FileManager.default.removeItem(at: folder)
            removed += 1
        }
        return (removed, locked)
    }

    static func prune(root: URL) {
        retentionLock.lock()
        defer { retentionLock.unlock() }
        let fs = FileManager.default
        var retained = 0
        var used = 0
        for folder in runFolders(root: root) {
            let fd = open(folder.appendingPathComponent(".lock").path, O_WRONLY)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }
            let summaryURL = folder.appendingPathComponent("summary.txt")
            if let summary = try? String(contentsOf: summaryURL, encoding: .utf8), summary.contains("Status: In progress\n") {
                try? summary.replacingOccurrences(of: "Status: In progress\n", with: "Status: Interrupted\n")
                    .write(to: summaryURL, atomically: true, encoding: .utf8)
            } else if !fs.fileExists(atPath: summaryURL.path) {
                try? "Azeroth Companion — Run summary\nStatus: Interrupted\n"
                    .write(to: summaryURL, atomically: true, encoding: .utf8)
            }
            let files = fs.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            var size = 0
            while let file = files?.nextObject() as? URL {
                size += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            }
            if retained >= 30 || used + size > storageLimit {
                try? fs.removeItem(at: folder)
            } else {
                retained += 1
                used += size
            }
        }
    }
}
