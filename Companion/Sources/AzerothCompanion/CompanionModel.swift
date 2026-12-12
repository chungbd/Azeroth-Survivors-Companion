import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class CompanionModel: ObservableObject {
    @Published var library: Library {
        didSet {
            save()
            if !busy, let reward, reward.kind == .item {
                feedback = decision(reward).message
            }
        }
    }
    @Published var status = "Ready" {
        didSet { if status != oldValue { record("status", status) } }
    }
    @Published var feedback = "Open a reference screenshot to preview a reward."
    @Published var reward: Reward?
    @Published var minimap: CGImage?
    @Published var busy = false
    @Published var gameplayTimeoutSeconds = (UserDefaults.standard.object(forKey: "gameplayTimeoutSeconds") as? Int)
        .flatMap { GameplayTimeout.secondsRange.contains($0) ? $0 : nil } ?? GameplayTimeout.defaultSeconds {
        didSet { UserDefaults.standard.set(gameplayTimeoutSeconds, forKey: "gameplayTimeoutSeconds") }
    }
    @Published var tab: CompanionTab = .spells
    @Published var selectedItem: String?
    @Published var verifiedRerolls = false
    @Published var pauseAtLowHealth = UserDefaults.standard.bool(forKey: "pauseAtLowHealth") {
        didSet { UserDefaults.standard.set(pauseAtLowHealth, forKey: "pauseAtLowHealth") }
    }
    @Published var healthThreshold = (UserDefaults.standard.object(forKey: "healthThreshold") as? Int)
        .flatMap { (1...100).contains($0) ? $0 : nil } ?? 30 {
        didSet { UserDefaults.standard.set(healthThreshold, forKey: "healthThreshold") }
    }
    @Published var preferNewItems = UserDefaults.standard.bool(forKey: "preferNewItems") {
        didSet {
            UserDefaults.standard.set(preferNewItems, forKey: "preferNewItems")
            if let reward, reward.kind == .item {
                feedback = decision(reward).message
            }
        }
    }
    @Published var autoReplaceLegendaryAmulets = UserDefaults.standard.bool(forKey: "autoReplaceLegendaryAmulets") {
        didSet {
            UserDefaults.standard.set(autoReplaceLegendaryAmulets, forKey: "autoReplaceLegendaryAmulets")
            if let reward, reward.kind == .item {
                feedback = decision(reward).message
            }
        }
    }
    @Published var circleDirection = CircleDirection(rawValue: UserDefaults.standard.string(forKey: "circleDirection") ?? "") ?? .left {
        didSet { UserDefaults.standard.set(circleDirection.rawValue, forKey: "circleDirection") }
    }
    @Published var obstacleRecovery = ObstacleRecovery(rawValue: UserDefaults.standard.string(forKey: "obstacleRecovery") ?? "") ?? .untilClear {
        didSet { UserDefaults.standard.set(obstacleRecovery.rawValue, forKey: "obstacleRecovery") }
    }
    @Published var circleTurnMilliseconds = UserDefaults.standard.object(forKey: "circleTurnMilliseconds")
        .flatMap { $0 as? Int }
        .flatMap { Circle.turnRange.contains($0) ? $0 : nil } ?? Circle.defaultTurnMilliseconds {
        didSet { UserDefaults.standard.set(circleTurnMilliseconds, forKey: "circleTurnMilliseconds") }
    }
    @Published var preferNewSpells = UserDefaults.standard.bool(forKey: "preferNewSpells") {
        didSet {
            UserDefaults.standard.set(preferNewSpells, forKey: "preferNewSpells")
            if let reward, reward.kind == .spell {
                feedback = decision(reward).message
            }
        }
    }
    private var task: Task<Void, Never>?
    private var game: GameWindow?
    private var stopMonitor: Any?
    private let file: URL
    private let log = BotLog.standard

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AzerothCompanion", isDirectory: true)
        file = folder.appendingPathComponent("catalog.json")
        do {
            library = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
        } catch {
            library = Library()
            if FileManager.default.fileExists(atPath: file.path) {
                status = "Saved catalog could not be read. Scan the game to restore it."
            }
        }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        record("app", "Opened companion build \(build).")
    }

    private func record(_ category: String, _ message: String) {
        do {
            try log.append(category, message)
        } catch {
            NSLog("Could not write companion log: %@", error.localizedDescription)
        }
    }

    func openLog() {
        do {
            try log.prepare()
            NSWorkspace.shared.activateFileViewerSelecting([log.url])
        } catch {
            status = "Could not open the bot log: \(error.localizedDescription)"
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(library).write(to: file, options: [.atomic])
        } catch {
            status = "Could not save the catalog or preferences."
        }
    }

    var selectedSpells: Set<String> { library.favorites[library.hero.rawValue] ?? [] }

    func toggleSpell(_ entry: CatalogEntry) {
        var favorites = selectedSpells
        if favorites.contains(entry.id) {
            favorites.remove(entry.id)
        } else if favorites.count < 6 {
            favorites.insert(entry.id)
        } else {
            status = "Remove one favorite before choosing another."
            return
        }
        library.favorites[library.hero.rawValue] = favorites
    }

    func permission() {
        if CGPreflightScreenCaptureAccess() && CGPreflightPostEventAccess() {
            status = "Screen Recording and input events are enabled."
            return
        }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        if !CGPreflightPostEventAccess() { CGRequestPostEventAccess() }
        status = "Allow Screen Recording and input events for Azeroth Companion, then reopen it if macOS asks."
    }

    func refreshSpells(currentClassOnly: Bool = false) {
        start { game in
            let entries = try await CatalogScan.spells(game, currentClassOnly: currentClassOnly) { self.status = $0 }
            var updated = self.library
            let refreshed = Set(entries.map(\.group))
            updated.spells.removeAll { refreshed.contains($0.group) }
            updated.spells.append(contentsOf: entries)
            if currentClassOnly, let group = entries.first?.group, let hero = HeroClass(rawValue: group) {
                updated.hero = hero
            }
            let ids = Set(updated.spells.map(\.id))
            updated.favorites = updated.favorites.mapValues { $0.intersection(ids) }
            self.library = updated
            self.status = "Cached \(entries.count) spells."
        }
    }

    func refreshItems() {
        start { game in
            let entries = try await CatalogScan.items(game, previous: self.library.items) { self.status = $0 }
            self.library.items = entries
            self.status = "Cached \(entries.filter { $0.name != nil }.count) of \(entries.count) Codex entries."
        }
    }

    func preview(_ url: URL) {
        guard !busy else { return }
        Task {
            busy = true
            defer { busy = false }
            do {
                let frame = try GameFrame.load(url)
                let state = try await Task.detached { try Recognition.screen(frame) }.value
                if case let .reward(kind, heading) = state {
                    reward = try await Task.detached { try Recognition.reward(frame, kind: kind, heading: heading) }.value
                    tab = kind == .spell ? .level : .treasure
                    if let reward { feedback = decision(reward).message }
                    status = "Screenshot preview"
                } else if let hero = try Recognition.character(frame) {
                    library.hero = hero
                    tab = .spells
                    status = "Detected \(hero.rawValue) Character screen."
                } else if try Recognition.isCodex(frame) {
                    tab = .codex
                    status = "Detected Item Codex."
                } else {
                    status = "Could not identify this game screen."
                }
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func previewMinimap() {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "Allow Screen Recording to preview the minimap."
            return
        }
        busy = true
        task = Task {
            defer {
                busy = false
                task = nil
            }
            do {
                let window = try await GameWindow.connect()
                let frame = try await window.shot()
                guard case .gameplay = try await Task.detached(operation: { try Recognition.screen(frame) }).value else {
                    throw CompanionError.message("Capture the minimap during gameplay with reward dialogs closed.")
                }
                minimap = frame.crop(Recognition.minimap)
                status = "Minimap captured"
            } catch is CancellationError {
                status = "Stopped"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func startRun() {
        guard library.spellNames(for: library.hero).count == 6 else {
            status = "Choose six spells for \(library.hero.rawValue) first."
            return
        }
        var movement = library.mode.rawValue
        if library.mode == .circle {
            movement += " \(circleDirection.rawValue) · turn every \(circleTurnMilliseconds) ms"
        }
        if library.mode != .standing {
            movement += " · Obstacle recovery: \(obstacleRecovery.rawValue)"
        }
        record("run", "Start requested. Class: \(library.hero.rawValue). Mode: \(movement).")
        start(requiresFocus: false) { game in try await self.run(game) }
    }

    func monitorStop() {
        guard stopMonitor == nil else { return }
        stopMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 && event.modifierFlags.contains([.command, .shift]) {
                Task { @MainActor in self?.stop() }
            }
        }
    }

    func removeStopMonitor() {
        stop()
        if let stopMonitor { NSEvent.removeMonitor(stopMonitor) }
        stopMonitor = nil
    }

    func stop() {
        task?.cancel()
        game?.releaseMovement()
        status = "Stopped"
    }

    private func start(requiresFocus: Bool = true, _ operation: @escaping (GameWindow) async throws -> Void) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "Use macOS Permissions to allow Screen Recording."
            return
        }
        guard CGPreflightPostEventAccess() else {
            status = "Use macOS Permissions to allow input events for Azeroth Companion."
            return
        }
        status = requiresFocus ? "Switch to Azeroth Survivors" : "Connecting to Azeroth Survivors"
        busy = true
        task = Task {
            defer {
                game?.releaseMovement()
                game = nil
                busy = false
                task = nil
            }
            do {
                let window = try await GameWindow.connect()
                game = window
                if requiresFocus { try await window.waitForFocus() }
                try await operation(window)
            } catch is CancellationError {
                status = "Stopped"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func decision(_ reward: Reward) -> Decision {
        let hero = library.hero
        if reward.kind == .item {
            let priority = library.favoriteItems(for: hero).compactMap { $0.itemName.map(nameKey) }
            return decide(reward, itemPriority: priority, freeChargesVerified: verifiedRerolls,
                          preferNewItems: preferNewItems, autoReplaceLegendaryAmulets: autoReplaceLegendaryAmulets)
        }
        return decide(reward, preferred: library.spellNames(for: hero), freeChargesVerified: verifiedRerolls,
                      preferNewSpells: preferNewSpells)
    }

    private func run(_ game: GameWindow) async throws {
        let clock = ContinuousClock()
        let turnInterval = Duration.milliseconds(circleTurnMilliseconds)
        let movement = library.mode
        var circle = Circle(normalSteering: movement == .circle ? .circle : .forward, recovery: obstacleRecovery)
        var candidate: String?
        var handled: String?
        var deadline: Date?
        var spentCharge: Int?
        var unknownFrames = 0
        var gameplayTimeout = GameplayTimeout()
        var startedRun = false
        var waitingForAmuletChoice = false
        status = "Armed. Start or resume the run in the game."
        while true {
            let wasTurning = game.steering == .quarterTurn
            let frame = try await game.shot()
            let capturedAt = clock.now
            let observedAt = Date()
            switch try await Task.detached(operation: { try Recognition.screen(frame) }).value {
            case let .reward(kind, heading):
                gameplayTimeout = GameplayTimeout()
                game.releaseMovement()
                circle.interruption()
                if waitingForAmuletChoice && kind == .item { break }
                waitingForAmuletChoice = false
                if candidate == nil { record("screen", "Detected \(kind.rawValue) · \(heading). Movement released.") }
                unknownFrames = 0
                let read = try await Task.detached { try Recognition.reward(frame, kind: kind, heading: heading) }.value
                reward = read
                tab = kind == .spell ? .level : .treasure
                let fingerprint = read.fingerprint
                if let previousCount = spentCharge {
                    switch read.reroll {
                    case .charges(let count) where count < previousCount:
                        spentCharge = nil
                    case .paid where previousCount == 1, .unavailable where previousCount == 1:
                        spentCharge = nil
                    default:
                        break
                    }
                }
                if fingerprint == candidate && fingerprint != handled && spentCharge == nil {
                    let chosen = decision(read)
                    let cards = read.offers.map { card in
                        let rank = card.isNewSpell ? "new" : card.rank.map(String.init) ?? "unknown rank"
                        return "\(card.id) \(card.name ?? "(unreadable)") [\(card.rarity?.title ?? "unknown rarity"), \(rank)]"
                    }.joined(separator: ", ")
                    record("reward", "\(kind.rawValue) · \(heading) · \(cards) · \(read.reroll.label) · \(chosen.message)")
                    feedback = chosen.message
                    status = chosen.message
                    switch chosen {
                    case .choose(let offer):
                        try game.tap([18, 19, 20][offer.id - 1])
                        record("input", "Sent card key \(offer.id). Waiting for the game to respond.")
                        deadline = Date().addingTimeInterval(5)
                    case .reroll:
                        if case .charges(let count) = read.reroll { spentCharge = count }
                        try game.tap(15)
                        record("input", "Sent the reroll key. Waiting for the game to respond.")
                        deadline = Date().addingTimeInterval(5)
                    case .reviewAmulet:
                        waitingForAmuletChoice = true
                        deadline = nil
                    case .wait:
                        deadline = nil
                    }
                    handled = fingerprint
                } else if let deadline, deadline < observedAt, fingerprint == handled || spentCharge != nil {
                    throw CompanionError.message("The reward did not change after the input. Check it in the game.")
                } else if deadline != nil, fingerprint != handled, candidate != fingerprint, spentCharge == nil {
                    record("screen", "A different reward is visible after the input. Waiting for a second matching read.")
                    status = "Confirming the new reward"
                }
                candidate = fingerprint

            case .gameplay:
                gameplayTimeout = GameplayTimeout()
                let health = pauseAtLowHealth ? Recognition.playerHealthPercent(frame) : nil
                if let health, health <= healthThreshold {
                    game.releaseMovement()
                    try game.tap(53) // Escape
                    status = "Health \(health)% · sent Esc and stopped the bot."
                    return
                }
                if deadline != nil || unknownFrames > 0 {
                    record("screen", "Gameplay HUD recognized after \(unknownFrames) unrecognized frame(s).")
                }
                startedRun = true
                waitingForAmuletChoice = false
                candidate = nil
                handled = nil
                deadline = nil
                spentCharge = nil
                unknownFrames = 0
                let mapCrop = frame.crop(Recognition.minimap)
                minimap = mapCrop
                let movementStatus: String
                if movement != .standing {
                    let checkingEscape = circle.checkingEscape
                    let direction = circleDirection.rawValue.lowercased()
                    let map = obstacleRecovery == .off ? nil : MapImage(mapCrop)
                    let steering = wasTurning ? .forward : circle.steer(on: map, at: capturedAt)
                    try game.steer(circleDirection, turnInterval: turnInterval, mode: steering)
                    if checkingEscape && !circle.checkingEscape {
                        record("circle", "Minimap confirmed movement after obstacle turn.")
                    }
                    switch game.steering {
                    case .quarterTurn:
                        if steering == .quarterTurn {
                            let reason = checkingEscape ? "Still blocked after obstacle turn." : "Minimap showed almost no progress."
                            record("circle", "\(reason) Turning 90° \(direction) with forward held.")
                        }
                        movementStatus = "\(movement.rawValue) · turning 90° \(direction)"
                    case .forward:
                        movementStatus = circle.checkingEscape && obstacleRecovery == .untilClear
                            ? "\(movement.rawValue) · checking for an escape"
                            : "\(movement.rawValue) · moving straight"
                    default:
                        movementStatus = "Circle · moving and turning \(direction)"
                    }
                } else {
                    movementStatus = "Standing · watching for rewards"
                }
                status = pauseAtLowHealth && health == nil ? "\(movementStatus) · player health unreadable" : movementStatus

            case .unknown(let reason):
                candidate = nil
                if waitingForAmuletChoice { break }
                unknownFrames += 1
                let keepMoving = unknownFrames == 1 && game.steering != nil
                if keepMoving {
                    if !wasTurning { _ = circle.steer(on: nil, at: capturedAt) }
                } else {
                    game.releaseMovement()
                    circle.interruption()
                }
                if unknownFrames == 1 {
                    record("screen", reason)
                }
                if unknownFrames <= 2 {
                    if startedRun, movement != .standing {
                        status = keepMoving ? "\(movement.rawValue) · checking the gameplay HUD while moving" :
                            "\(movement.rawValue) paused · waiting for the gameplay HUD"
                    }
                }
                if let deadline, deadline < observedAt, unknownFrames >= 2 {
                    let waiting = "Reward sent · waiting for gameplay or the next reward"
                    if status != waiting {
                        record("screen", "Still waiting after the reward input and \(unknownFrames) unrecognized frames. \(reason)")
                        status = waiting
                    }
                }
                if unknownFrames == 3, !startedRun, let hero = try Recognition.character(frame), hero != library.hero {
                    throw CompanionError.message("The game selected \(hero.rawValue). Choose that class in the companion before starting.")
                }
                if startedRun, deadline == nil,
                   gameplayTimeout.expired(at: capturedAt, after: .seconds(gameplayTimeoutSeconds)) {
                    record("screen", "Gameplay lost for \(gameplayTimeoutSeconds) seconds across \(unknownFrames) unrecognized frames. \(reason)")
                    throw CompanionError.message("Gameplay screen lost. Restart the bot when the run is visible.")
                }
            }
            try await Task.sleep(for: .milliseconds(160))
        }
    }
}

enum CompanionTab: String, CaseIterable, Identifiable {
    case spells = "Spell Loadout", movement = "Movement", level = "Level-Up", treasure = "Treasure", codex = "Item Codex"
    var id: Self { self }

    var icon: String {
        switch self {
        case .spells: "sparkles"
        case .movement: "figure.run"
        case .level: "arrow.up.circle"
        case .treasure: "shippingbox"
        case .codex: "book.closed"
        }
    }
}
