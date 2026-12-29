import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class CompanionModel: ObservableObject {
    @Published private var savedLibrary: Library
    var library: Library {
        get { savedLibrary }
        set {
            if let hybrid, newValue.hero != hybrid.expectedClass { return }
            do { try save(newValue) }
            catch { status = "Could not save the catalog or preferences." }
            updateLibrary(newValue)
        }
    }

    private func updateLibrary(_ updated: Library) {
        savedLibrary = updated
        hybrid?.updateSkills(from: updated)
        applyMovementSettings()
        refreshPreview()
    }

    var configurationLocked: Bool { busy && hybrid == nil }
    var editingIncompleteSkills: Bool { hybrid != nil && !canStartRun }

    private func refreshPreview() {
        if !busy, let reward { feedback = decision(reward).message }
    }

    private func applyMovementSettings() {
        hybrid?.updateMovement(library.mode, direction: circleDirection,
                               turnInterval: .milliseconds(circleTurnMilliseconds), recovery: obstacleRecovery)
        logSettingsChange()
    }

    private func logSettingsChange() {
        hybrid?.diagnostics?.event(.events, "settings_changed", runSettings)
    }

    @Published var status = "Ready" {
        didSet { if status != oldValue, !suppressStatusLog { record("status", status) } }
    }
    @Published var feedback = "Open a reference screenshot to preview a reward."
    @Published var reward: Reward?
    @Published var minimap: CGImage?
    @Published var busy = false
    @Published var gameplayTimeoutSeconds = (UserDefaults.standard.object(forKey: "gameplayTimeoutSeconds") as? Int)
        .flatMap { GameplayTimeout.secondsRange.contains($0) ? $0 : nil } ?? GameplayTimeout.defaultSeconds {
        didSet {
            UserDefaults.standard.set(gameplayTimeoutSeconds, forKey: "gameplayTimeoutSeconds")
            logSettingsChange()
        }
    }
    @Published var tab: CompanionTab = .spells
    @Published var selectedItem: String?
    @Published private(set) var itemHistory = ItemHistory()
    @Published private(set) var historyWarning: String?
    @Published private(set) var treasureCaptureStatus: String?
    private var historyReadable = true
    private var historyFile: URL { file.deletingLastPathComponent().appendingPathComponent("item-history.json") }

    var treasurePriority: [String] {
        itemHistory.priority(for: library.hero) ?? library.favoriteItems(for: library.hero).compactMap(\.itemName)
    }

    var recommendationPriority: ItemHistory.RecommendationPriority {
        get { itemHistory.recommendationPriority(for: library.hero) }
        set {
            itemHistory.setRecommendationPriority(newValue, for: library.hero)
            applyHistoryChange()
        }
    }

    func selectHistory(_ selection: ItemHistory.Selection?) {
        itemHistory.selection[library.hero.rawValue] = selection
        applyHistoryChange()
    }

    func setRecommendationRemoved(_ removed: Bool, name: String) {
        itemHistory.setRemoved(removed, name: name, for: library.hero)
        applyHistoryChange()
    }

    func reviewPick(runID: UUID, pickID: UUID, slot: Int?) {
        guard let index = itemHistory.runs.firstIndex(where: { $0.id == runID && $0.hero == library.hero }),
              let row = itemHistory.runs[index].picks.firstIndex(where: { $0.id == pickID }) else { return }
        itemHistory.runs[index].picks[row].review(slot)
        if itemHistory.priority(for: library.hero)?.isEmpty == true {
            itemHistory.selection[library.hero.rawValue] = nil
        }
        applyHistoryChange()
    }

    private func applyHistoryChange() {
        saveHistory()
        refreshPreview()
        logSettingsChange()
    }

    private func saveHistory() {
        guard historyReadable else { return }
        do {
            try itemHistory.save(to: historyFile)
            historyWarning = nil
        } catch {
            historyWarning = "Could not save item history. \(error.localizedDescription)"
        }
    }
    @Published var verifiedRerolls = false {
        didSet {
            refreshPreview()
            logSettingsChange()
        }
    }
    private var bossHistory = BossHistory()
    @Published var huntFlags = UserDefaults.standard.bool(forKey: "huntFlags") {
        didSet {
            UserDefaults.standard.set(huntFlags, forKey: "huntFlags")
            if !huntFlags { hybrid?.adaptive = Adaptive() }
            logSettingsChange()
        }
    }
    @Published var circleAtSubBoss = UserDefaults.standard.bool(forKey: "circleAtSubBoss") {
        didSet {
            UserDefaults.standard.set(circleAtSubBoss, forKey: "circleAtSubBoss")
            logSettingsChange()
        }
    }
    @Published var observeScene = UserDefaults.standard.bool(forKey: "useAdaptiveScene") {
        didSet {
            UserDefaults.standard.set(observeScene, forKey: "useAdaptiveScene")
            logSettingsChange()
        }
    }
    @Published var bossCutoff = (UserDefaults.standard.object(forKey: "bossCutoff") as? Int)
        .flatMap { (1...300).contains($0) ? $0 : nil } ?? 30 {
        didSet {
            UserDefaults.standard.set(bossCutoff, forKey: "bossCutoff")
            logSettingsChange()
        }
    }
    @Published var escapeThreshold = (UserDefaults.standard.object(forKey: "escapeThreshold") as? Int)
        .flatMap { (2...100).contains($0) ? $0 : nil } ?? 45 {
        didSet {
            UserDefaults.standard.set(escapeThreshold, forKey: "escapeThreshold")
            logSettingsChange()
        }
    }
    var adaptiveSettings: AdaptiveSettings {
        AdaptiveSettings(hunt: huntFlags, cutoff: bossCutoff, escape: max(escapeThreshold, min(100, healthThreshold + 1)),
                         pause: min(99, healthThreshold), useScene: observeScene,
                         guardianCircleInterval: circleAtSubBoss ? .milliseconds(circleTurnMilliseconds) : nil)
    }
    @Published var pauseAtLowHealth = UserDefaults.standard.bool(forKey: "pauseAtLowHealth") {
        didSet {
            UserDefaults.standard.set(pauseAtLowHealth, forKey: "pauseAtLowHealth")
            logSettingsChange()
        }
    }
    @Published var healthThreshold = (UserDefaults.standard.object(forKey: "healthThreshold") as? Int)
        .flatMap { (1...100).contains($0) ? $0 : nil } ?? 30 {
        didSet {
            UserDefaults.standard.set(healthThreshold, forKey: "healthThreshold")
            logSettingsChange()
        }
    }
    @Published var preferNewItems = UserDefaults.standard.bool(forKey: "preferNewItems") {
        didSet {
            UserDefaults.standard.set(preferNewItems, forKey: "preferNewItems")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var preferOverAmuletUpgrade = Rarity(rawValue:
        UserDefaults.standard.object(forKey: "preferOverAmuletUpgrade") as? Int ?? Rarity.epic.rawValue) {
        didSet {
            UserDefaults.standard.set(preferOverAmuletUpgrade?.rawValue ?? -1, forKey: "preferOverAmuletUpgrade")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var askBeforeAmuletUpgrade = UserDefaults.standard.object(forKey: "askBeforeAmuletUpgrade") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(askBeforeAmuletUpgrade, forKey: "askBeforeAmuletUpgrade")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var autoReplaceLegendaryAmulets = UserDefaults.standard.bool(forKey: "autoReplaceLegendaryAmulets") {
        didSet {
            UserDefaults.standard.set(autoReplaceLegendaryAmulets, forKey: "autoReplaceLegendaryAmulets")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var autoConfirmAmuletSwaps = UserDefaults.standard.object(forKey: "autoConfirmAmuletSwaps") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoConfirmAmuletSwaps, forKey: "autoConfirmAmuletSwaps")
            logSettingsChange()
            if !autoConfirmAmuletSwaps, let hybrid, hybrid.reward.pendingAmuletSwap != nil {
                manualReward(hybrid, reason: "Confirm or cancel the amulet swap in the game.")
            }
        }
    }
    @Published var waitForUnlistedAmulet = UserDefaults.standard.bool(forKey: "waitForUnlistedLegendaryAmulet") {
        didSet {
            UserDefaults.standard.set(waitForUnlistedAmulet, forKey: "waitForUnlistedLegendaryAmulet")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var unlistedAmuletMinimumRarity = UserDefaults.standard.object(forKey: "unlistedAmuletMinimumRarity")
        .flatMap { $0 as? Int }
        .flatMap { Rarity(rawValue: $0) } ?? .legendary {
        didSet {
            UserDefaults.standard.set(unlistedAmuletMinimumRarity.rawValue, forKey: "unlistedAmuletMinimumRarity")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var circleDirection = CircleDirection(rawValue: UserDefaults.standard.string(forKey: "circleDirection") ?? "") ?? .left {
        didSet {
            UserDefaults.standard.set(circleDirection.rawValue, forKey: "circleDirection")
            applyMovementSettings()
        }
    }
    @Published var obstacleRecovery = CompanionModel.loadObstacleRecovery() {
        didSet {
            UserDefaults.standard.set(obstacleRecovery.rawValue, forKey: "obstacleRecovery")
            applyMovementSettings()
        }
    }

    // Apply the requested starting mode once. Subsequent changes are saved normally.
    private static func loadObstacleRecovery() -> ObstacleRecovery {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "turnOnceJumpConfigured") {
            defaults.set(ObstacleRecovery.turnOnce.rawValue, forKey: "obstacleRecovery")
            defaults.set(true, forKey: "turnOnceJumpConfigured")
        }
        return ObstacleRecovery(rawValue: defaults.string(forKey: "obstacleRecovery") ?? "") ?? .turnOnce
    }
    @Published var circleTurnMilliseconds = UserDefaults.standard.object(forKey: "circleTurnMilliseconds")
        .flatMap { $0 as? Int }
        .flatMap { Circle.turnRange.contains($0) ? $0 : nil } ?? Circle.defaultTurnMilliseconds {
        didSet {
            UserDefaults.standard.set(circleTurnMilliseconds, forKey: "circleTurnMilliseconds")
            applyMovementSettings()
        }
    }
    @Published var preferNewSpells = UserDefaults.standard.bool(forKey: "preferNewSpells") {
        didSet {
            UserDefaults.standard.set(preferNewSpells, forKey: "preferNewSpells")
            refreshPreview()
            logSettingsChange()
        }
    }
    @Published var avoidDangerousAttacks = UserDefaults.standard.object(forKey: "avoidDangerousAttacks") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(avoidDangerousAttacks, forKey: "avoidDangerousAttacks")
            hybrid?.avoid = avoidDangerousAttacks
            hybrid?.diagnostics?.event(.events, "avoidance_changed", ["enabled": .flag(avoidDangerousAttacks)])
        }
    }
    @Published private(set) var gameConnection = "OCR only"
    @Published private(set) var diagnosticsWarning: String?
    private var monitor: GameLogMonitor?
    @Published private var hybrid: HybridRun?
    private var gameBuild: String?
    private var gamePaused = false
    private var waitingForStart = false
    private var readyClass: String?
    // Track the outstanding offer across bot stops while the game log connection stays active.
    private var sessionRewards = RewardLogState()
    private var offerOpenAtReconnect: GameEvent?
    private var gameLogFolder: URL { file.deletingLastPathComponent().appendingPathComponent("Game Output") }
    private var suppressStatusLog = false
    private let logQueue = DispatchQueue(label: "local.azerothsurvivors.bot-log", qos: .utility)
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
            savedLibrary = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
        } catch {
            savedLibrary = Library()
            if FileManager.default.fileExists(atPath: file.path) {
                status = "Saved catalog could not be read. Scan the game to restore it."
            }
        }
        if FileManager.default.fileExists(atPath: historyFile.path) {
            do {
                itemHistory = try JSONDecoder().decode(ItemHistory.self, from: Data(contentsOf: historyFile))
                if itemHistory.restoreDetails(from: RunDiagnostics.runFolders()) { saveHistory() }
            } catch {
                historyReadable = false
                historyWarning = "Could not read item-history.json. New picks are available only for this session."
            }
        } else {
            itemHistory.runs = RunDiagnostics.runFolders().compactMap(ItemHistory.previousRun(in:))
            saveHistory()
        }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        record("app", "Opened companion build \(build).")
    }

    private func record(_ category: String, _ message: String) {
        logQueue.async { [log] in
            do { try log.append(category, message) }
            catch { NSLog("Could not write companion log: %@", error.localizedDescription) }
        }
    }

    func openRunLogs() {
        if let folder = RunDiagnostics.runFolders().first {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            status = "Start the bot to create a run log."
        }
    }

    func launchGame() {
        guard !busy, monitor?.isRunning != true,
              !NSWorkspace.shared.runningApplications.contains(where: {
                  nameKey($0.executableURL?.lastPathComponent ?? $0.localizedName ?? "") == "azerothsurvivors"
              }) else {
            status = "Azeroth Survivors is already open. Close it before launching from Companion."
            return
        }
        let defaults = UserDefaults.standard
        let bundled = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AzerothSurvivors")
        let saved = defaults.url(forKey: "gameExecutable")
        let executable = [saved, bundled].compactMap { $0 }.first(where: validGameExecutable)
        if let executable {
            launch(executable)
            return
        }
        let picker = NSOpenPanel()
        picker.message = "Select the AzerothSurvivors executable beside the Data folder."
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url {
            guard validGameExecutable(url) else {
                status = "Select the AzerothSurvivors executable beside the Data folder."
                return
            }
            launch(url)
        }
    }

    private func validGameExecutable(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return url.lastPathComponent == "AzerothSurvivors" && FileManager.default.isExecutableFile(atPath: url.path) &&
            FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("Data").path,
                                           isDirectory: &directory) && directory.boolValue
    }

    private func launch(_ executable: URL) {
        gameBuild = nil
        bossHistory = BossHistory()
        gamePaused = false
        waitingForStart = false
        readyClass = nil
        sessionRewards.reset()
        offerOpenAtReconnect = nil
        let generation = UUID()
        do {
            monitor = try GameLogMonitor(executable: executable, folder: gameLogFolder,
                                         receive: gameLogReceiver(generation))
            launchGeneration = generation
            UserDefaults.standard.set(executable, forKey: "gameExecutable")
            gameConnection = "Hybrid active"
            status = "Game launched. Click Start Bot when the game window is ready."
        } catch {
            status = "Could not launch Azeroth Survivors: \(error.localizedDescription)"
        }
    }

    private var launchGeneration: UUID?

    private func gameLogReceiver(_ generation: UUID) -> ([GameLogEntry]) -> Void {
        { [weak self] entries in
            DispatchQueue.main.async {
                guard let self, self.launchGeneration == generation else { return }
                self.receiveGameLog(entries)
            }
        }
    }

    private func reconnectGameLog(pid: pid_t) async throws {
        guard monitor?.pid != pid || gameConnection != "Hybrid active" || monitor?.isRunning != true else { return }
        let folder = gameLogFolder
        let restored: (GameLogMonitor, [GameLogEntry])?
        do {
            restored = try await Task.detached { try GameLogMonitor.reopen(pid: pid, folder: folder) }.value
        } catch {
            record("run", "Could not reopen game output: \(error.localizedDescription)")
            return
        }
        try Task.checkCancellation()
        guard let (source, history) = restored else { return }
        let generation = UUID()
        launchGeneration = generation
        monitor = source
        gameBuild = nil
        bossHistory = BossHistory()
        readyClass = nil
        gamePaused = false
        waitingForStart = false
        sessionRewards.reset()
        receiveGameLog(history)
        // Prior input may have been sent by the previous Companion process.
        offerOpenAtReconnect = sessionRewards.pending?.event
        gameConnection = "Hybrid active"
        source.start(receive: gameLogReceiver(generation))
        record("run", "Reopened the running game's output.")
    }

    private func receiveGameLog(_ entries: [GameLogEntry]) {
        for entry in entries {
            switch entry {
            case .persistenceFailed:
                record("run", "Game output is available now, but the log location could not be saved for a Companion restart.")
            case .build(let build): gameBuild = build
            case .disconnected:
                gameConnection = "Log disconnected"
                offerOpenAtReconnect = nil
                sessionRewards.clearDialog()
            case .event(let event, let received):
                bossHistory.read(event)
                if event.type == "roster" || event.type == "ready" { waitingForStart = true }
                if event.type == "start" { waitingForStart = false }
                switch event.type {
                case "roster", "ready", "start":
                    if event.type != "start" || event.heroClass != nil { readyClass = event.heroClass }
                    gamePaused = false
                    offerOpenAtReconnect = nil
                    sessionRewards.reset()
                case "resume", "defeat", "victory":
                    offerOpenAtReconnect = nil
                    sessionRewards.clearDialog()
                case "choices":
                    if let id = event.offer, id > 0 {
                        let rerolling: Bool
                        if case .reroll = sessionRewards.submission?.input { rerolling = sessionRewards.submitted }
                        else { rerolling = false }
                        if sessionRewards.offer(event, at: received, afterItemReroll: rerolling) {
                            offerOpenAtReconnect = nil
                        }
                    } else {
                        sessionRewards.clearDialog()
                    }
                case "paused": gamePaused = true
                case "unpaused": gamePaused = false
                default: break
                }
            case .malformed:
                bossHistory = BossHistory()
                offerOpenAtReconnect = nil
                sessionRewards.clearDialog()
            }
        }
        if let hybrid, hybrid.pid == monitor?.pid {
            let wasRunning = hybrid.endReason == nil
            hybrid.receive(entries)
            if wasRunning, let result = hybrid.endReason, result == "defeat" || result == "victory" {
                status = result == "defeat" ? "Defeat. Bot stopped." : "Victory. Bot stopped."
            }
        }
    }

    func openLog() {
        do {
            try logQueue.sync { try log.prepare() }
            NSWorkspace.shared.activateFileViewerSelecting([log.url])
        } catch {
            status = "Could not open the bot log: \(error.localizedDescription)"
        }
    }

    private func save(_ updated: Library) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
    }

    func clear(_ action: CleanupAction) {
        guard !busy else { return }
        do {
            switch action {
            case .botLogs:
                try logQueue.sync { try log.clear() }
                suppressStatusLog = true
                status = "Bot logs cleared."
                suppressStatusLog = false
            case .runLogs:
                let result = try RunDiagnostics.clearCompleted()
                status = "Cleared \(result.removed) run log folders."
                if result.locked > 0 { status += " Kept \(result.locked) in use." }
            case .cache:
                var updated = library
                updated.clearScannedData()
                try save(updated)
                selectedItem = nil
                updateLibrary(updated)
                status = "Cache cleared. Scan skills and items again to restore your saved choices."
            }
        } catch {
            status = "\(action.title) did not finish. \(error.localizedDescription)"
        }
    }

    var selectedSpells: Set<String> { library.selectedSpells(for: library.hero) }
    var canStartRun: Bool { library.spellNames(for: library.hero).count == 6 }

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
        library.setSpells(favorites, for: library.hero)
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
            updated.reconcileSpells(in: refreshed)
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
                    if kind == .item { tab = .treasure }
                    if let reward { feedback = decision(reward).message }
                    status = "Screenshot preview"
                } else if case .gameplay = state {
                    tab = .movement
                    showMap(frame)
                } else if case .menu = state {
                    status = "Game menu detected."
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

    private func showMap(_ frame: GameFrame) {
        minimap = frame.crop(Surroundings.mapRect(frame))
        status = Surroundings.inspect(frame, includeScene: true).summary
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
                showMap(frame)
            } catch is CancellationError {
                status = "Stopped"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func startRun() {
        guard canStartRun else {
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
        start(requiresFocus: false, isBot: true) { game, diagnostics in
            try await self.run(game, diagnostics: diagnostics)
        }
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
        hybrid?.halt("user_stop")
        task?.cancel()
        game?.releaseMovement()
        status = "Stopped"
    }

    private func start(_ operation: @escaping (GameWindow) async throws -> Void) {
        start(requiresFocus: true, isBot: false) { game, _ in try await operation(game) }
    }

    private func start(requiresFocus: Bool, isBot: Bool,
                       _ operation: @escaping (GameWindow, RunDiagnostics?) async throws -> Void) {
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
        let diagnostics = isBot ? createDiagnostics() : nil
        task = Task {
            var outcome = "finished"
            defer {
                outcome = hybrid?.endReason ?? outcome
                hybrid?.halt(outcome)
                if let hybrid, !hybrid.treasurePicks.isEmpty {
                    let history = TreasureRun(id: diagnostics?.id ?? UUID(), hero: hybrid.expectedClass,
                                              finished: Date(), outcome: outcome, picks: hybrid.treasurePicks)
                    itemHistory.runs.insert(history, at: 0)
                    saveHistory()
                }
                hybrid = nil
                treasureCaptureStatus = nil
                diagnostics?.finish(outcome)
                game?.releaseMovement()
                game = nil
                busy = false
                task = nil
            }
            do {
                let preferredPID = monitor?.isRunning == true ? monitor?.pid : nil
                let window = try await GameWindow.connect(pid: preferredPID)
                game = window
                if isBot { try await reconnectGameLog(pid: window.pid) }
                if requiresFocus { try await window.waitForFocus() }
                try await operation(window, diagnostics)
            } catch is CancellationError {
                outcome = "user_stop"
                status = "Stopped"
            } catch {
                outcome = game?.isRunning == false ? "game_closed" : "error"
                diagnostics?.event(.errors, outcome, ["reason": .text(error.localizedDescription)])
                status = error.localizedDescription
            }
        }
    }

    private var runSettings: [String: LogValue] {
        let hero = library.hero
        var settings: [String: LogValue] = [
            "companionVersion": .text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"),
            "companionBuild": .text(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "development"),
            "class": .text(hero.rawValue), "movement": .text(library.mode.rawValue),
            "primarySpell": .text(library.primaryName ?? "None"),
            "huntFlags": .flag(huntFlags), "bossCutoff": .integer(bossCutoff),
            "circleAtSubBoss": .flag(circleAtSubBoss),
            "escapeThreshold": .integer(adaptiveSettings.escape), "adaptiveScene": .flag(observeScene),
            "skillSet": .integer(library.activeSkillSet.rawValue), "itemSet": .integer(library.activeItemSet.rawValue),
            "favoriteSpells": .strings(library.spells.filter { selectedSpells.contains($0.id) }.compactMap(\.name).sorted()),
            "favoriteItems": .strings(library.favoriteItems(for: hero).compactMap(\.itemName)),
            "treasurePriority": .strings(treasurePriority),
            "recommendationPriority": .text(recommendationPriority.rawValue),
            "usingItemHistory": .flag(itemHistory.selection[hero.rawValue] != nil),
            "circleDirection": .text(circleDirection.rawValue), "circleTurnMs": .integer(circleTurnMilliseconds),
            "obstacleRecovery": .text(obstacleRecovery.rawValue), "avoidDangerousAttacks": .flag(avoidDangerousAttacks),
            "gameplayTimeoutSeconds": .integer(gameplayTimeoutSeconds), "pauseAtLowHealth": .flag(library.mode == .adaptive || pauseAtLowHealth),
            "healthThreshold": .integer(library.mode == .adaptive ? adaptiveSettings.pause : healthThreshold), "preferNewItems": .flag(preferNewItems),
            "preferOverAmuletUpgrade": .text(preferOverAmuletUpgrade?.title ?? "Off"),
            "askBeforeAmuletUpgrade": .flag(askBeforeAmuletUpgrade),
            "preferNewSpells": .flag(preferNewSpells), "verifiedFreeRerolls": .flag(verifiedRerolls),
            "autoReplaceLegendaryAmulets": .flag(autoReplaceLegendaryAmulets),
            "autoConfirmAmuletSwaps": .flag(autoConfirmAmuletSwaps),
            "waitForUnlistedAmulet": .flag(waitForUnlistedAmulet),
            "unlistedAmuletMinimumRarity": .text(unlistedAmuletMinimumRarity.title)
        ]
        if let gameBuild { settings["gameBuild"] = .text(gameBuild) }
        if let hybrid, editingIncompleteSkills {
            settings["usingPreviousSkills"] = .strings(hybrid.skillNames.sorted())
        }
        return settings
    }

    private func createDiagnostics() -> RunDiagnostics? {
        diagnosticsWarning = nil
        do {
            return try RunDiagnostics(settings: runSettings) { [weak self] warning in
                DispatchQueue.main.async { self?.diagnosticsWarning = warning }
            }
        } catch {
            diagnosticsWarning = "Run logs unavailable: \(error.localizedDescription)"
            return nil
        }
    }

    private func decision(_ reward: Reward, retrySlot: Int? = nil) -> Decision {
        let hero = library.hero
        if reward.kind == .item {
            let priority = treasurePriority.map(nameKey)
            return decide(reward, itemPriority: priority, freeChargesVerified: verifiedRerolls,
                          preferNewItems: preferNewItems, autoReplaceLegendaryAmulets: autoReplaceLegendaryAmulets,
                          preferOverAmuletUpgrade: preferOverAmuletUpgrade,
                          askBeforeAmuletUpgrade: askBeforeAmuletUpgrade,
                          unlistedAmuletMinimumRarity: waitForUnlistedAmulet ? unlistedAmuletMinimumRarity : nil)
        }
        return decide(reward, preferred: hybrid?.skillNames ?? library.spellNames(for: hero), freeChargesVerified: verifiedRerolls,
                      primarySpell: hybrid == nil ? library.primaryName : hybrid?.primarySpell,
                      preferNewSpells: preferNewSpells, retrySlot: retrySlot)
    }

    private func run(_ window: GameWindow, diagnostics: RunDiagnostics?) async throws {
        let clock = ContinuousClock()
        var game = window
        let attached = monitor?.pid == game.pid
        let live = attached && gameConnection == "Hybrid active"
        let run = HybridRun(game: game, connected: live, movement: library.mode, direction: circleDirection,
                            turnInterval: .milliseconds(circleTurnMilliseconds), avoid: avoidDangerousAttacks,
                            expectedClass: library.hero, diagnostics: diagnostics, recovery: obstacleRecovery)
        run.monitorCombat()
        run.updateSkills(from: library)
        run.onTreasureStatus = { [weak self] message in self?.treasureCaptureStatus = message }
        hybrid = run
        gameConnection = live ? "Hybrid active" : attached ? "Log disconnected" : "OCR only"
        record("run", "Game connection: \(gameConnection).")
        if live {
            run.restorePause(gamePaused)
            if let readyClass { run.checkClass(readyClass) }
        }
        diagnostics?.event(.events, "game_connected", ["mode": .text(gameConnection), "pid": .integer(Int(game.pid))])
        if live, let gameBuild { diagnostics?.event(.events, "game_build", ["gameBuild": .text(gameBuild)]) }
        var unknownFrames = 0
        var confirmedGameplay = 0
        var gameplayTimeout = GameplayTimeout()
        var startedRun = false
        var lastMovement: (label: String, from: ContinuousClock.Instant)?
        var lastResume = run.resumeCount
        var recheckedSwap: RewardLogState.Submission?
        var heldForReward = false
        var checkingStartup = live
        var recovery: ScreenRecovery?
        var reconnect = false
        var lastScreenError: String?
        func syncRewardResume() {
            if lastResume != run.resumeCount {
                lastResume = run.resumeCount
                heldForReward = false
                run.reward.hideReward()
                confirmedGameplay = 0
            }
        }
        func watchCapture(_ window: GameWindow) -> Task<Void, Never> {
            let captures = window.observeCapture()
            let accept: @MainActor (CombatFrame) -> Void = { [weak self, weak run] sample in
                guard let self, let run, self.hybrid === run, run.game === window else { return }
                syncRewardResume()
                guard !heldForReward else { return }
                let threshold = run.movement == .adaptive ? self.adaptiveSettings.pause :
                    (self.pauseAtLowHealth ? self.healthThreshold : nil)
                do {
                    if let message = try run.observeCombat(sample, threshold: threshold, at: clock.now) {
                        self.status = message
                        return
                    }
                    if recovery == nil, try run.resumeMovementFromCombat(at: clock.now, adaptiveMove: {
                        var adaptive = run.adaptive
                        return adaptive.decide(Surroundings(), health: run.latestHealth, seconds: nil,
                                               bosses: run.connected ? self.bossHistory : BossHistory(),
                                               settings: self.adaptiveSettings, direction: run.direction, now: clock.now)
                    }) {
                        startedRun = true
                        self.status = "\(run.movement.rawValue) · moving"
                    }
                } catch {
                    run.halt("combat_input_failed")
                    diagnostics?.event(.errors, "combat_input_failed", ["reason": .text(error.localizedDescription)])
                    self.status = "Bot stopped. \(error.localizedDescription)"
                }
            }
            return Task.detached { [weak run] in
                for await capture in captures {
                    guard !Task.isCancelled else { break }
                    guard clock.now - capture.time < CombatDetection.captureLimit else { continue }
                    let maySkipRetries = await run?.hasRecentGameTime(at: clock.now + .milliseconds(125)) ?? false
                    let sample = Recognition.combatFrame(GameFrame(capture.image), at: capture.time,
                                                         retryHUD: !maySkipRetries)
                    diagnostics?.combatTiming(frameAge: elapsedMilliseconds(clock.now - capture.time),
                                              captureGap: capture.previousCapture.map { elapsedMilliseconds(capture.time - $0) })
                    if !Task.isCancelled { await accept(sample) }
                }
            }
        }
        var captureTask = watchCapture(window)
        func beginRecovery(_ cause: String) {
            guard recovery == nil else { return }
            recovery = ScreenRecovery(started: clock.now)
            diagnostics?.event(.recognition, "screen_recovery_started", ["cause": .text(cause)])
        }
        func endRecovery(_ outcome: String) {
            guard let active = recovery else { return }
            let duration = elapsedMilliseconds(clock.now - active.started)
            diagnostics?.event(.recognition, "screen_recovery_ended",
                               ["outcome": .text(outcome), "durationMs": .number(duration),
                                "attempts": .integer(active.attempts)], latency: ("Screen recovery", duration))
            recovery = nil
            lastScreenError = nil
        }
        defer {
            captureTask.cancel()
            game.stopCapture()
            endRecovery(Task.isCancelled ? "user_stop" : run.endReason ?? "run_ended")
        }
        status = "Armed. Start or resume the run in the game."

        while true {
            try Task.checkCancellation()
            if run.endReason != nil && !run.returnedToRoster { return }
            if let hero = run.classMismatch {
                throw CompanionError.message("The game selected \(hero). Choose that class in Companion before starting.")
            }
            if run.returnedToRoster {
                status = "Back at character selection. Start the bot for the next run."
                return
            }
            guard game.isRunning else { throw CompanionError.message("The game closed.") }
            if let recovery, recovery.expired(at: clock.now) {
                let reason = lastScreenError ?? "Make the game window visible and start the bot again."
                endRecovery("timed_out")
                run.halt("screen_recovery_timeout")
                throw CompanionError.message("Could not recover the gameplay screen. \(reason)")
            }
            recovery?.attempts += 1
            let revision = run.revision
            let frame: GameFrame
            let capturedAt: ContinuousClock.Instant
            let read: (screen: GameScreen, retried: Bool)
            let timer: Int?
            let surroundings: Surroundings?
            let adaptiveFrame = run.movement == .adaptive
            let useScene = observeScene || huntFlags
            var stage = "capture"
            let inputRevision: Int
            do {
                if reconnect {
                    stage = "reconnect"
                    let replacement = try await GameWindow.connect(pid: run.pid)
                    try Task.checkCancellation()
                    run.reconnect(replacement)
                    game = replacement
                    self.game = replacement
                    captureTask.cancel()
                    captureTask = watchCapture(replacement)
                    reconnect = false
                    stage = "capture"
                }
                inputRevision = run.inputRevision
                (frame, capturedAt) = try await game.timedRunFrame()
                if let failures = recovery?.captureFailures, failures > 0 {
                    recovery?.captured(at: capturedAt)
                    lastScreenError = nil
                    diagnostics?.event(.recognition, "capture_restored", ["failures": .integer(failures)])
                }
                stage = "recognition"
                // Analyze the same immutable capture in parallel with OCR. The
                // revision gate below drops observations across screen changes.
                async let vision: Surroundings? = Task.detached {
                    adaptiveFrame ? Surroundings.inspect(frame, includeScene: useScene) : nil
                }.value
                (read, timer) = try await Task.detached {
                    var seconds: Int?
                    let screen = try Recognition.screenWithDiagnostics(frame) { seconds = $0 }
                    return (screen, seconds)
                }.value
                surroundings = await vision
            } catch {
                try Task.checkCancellation()
                guard game.isRunning else { throw CompanionError.message("The game closed.") }
                guard CGPreflightScreenCaptureAccess() else {
                    throw CompanionError.message("Allow Screen Recording for Azeroth Companion in macOS settings.")
                }
                run.suspendMovement("screen_\(stage)_failed")
                lastMovement = nil
                confirmedGameplay = 0
                beginRecovery(stage)
                recovery?.verifiedFrames = 0
                lastScreenError = error.localizedDescription
                diagnostics?.event(.errors, "screen_recovery_error", ["stage": .text(stage), "reason": .text(error.localizedDescription)])
                reconnect = stage != "recognition"
                if reconnect {
                    captureTask.cancel()
                    game.stopCapture()
                    recovery?.captureFailed()
                }
                status = reconnect ? "Reconnecting to the game window · movement paused" :
                    "Recovering the game screen · movement paused"
                try await Task.sleep(for: recovery?.retryDelay ?? .milliseconds(350))
                continue
            }
            try Task.checkCancellation()
            if run.endReason != nil && !run.returnedToRoster { return }
            // OCR can finish after a reward, resume, or pause changed the screen.
            guard revision == run.revision, run.classMismatch == nil, !run.returnedToRoster else {
                recovery?.verifiedFrames = 0
                continue
            }
            let duration = elapsedMilliseconds(clock.now - capturedAt)
            syncRewardResume()

            if !run.reward.manual, let swap = run.reward.pendingAmuletSwap, !run.paused, run.connected,
               let submission = run.reward.submission, capturedAt - submission.at < .seconds(5) {
                let dialog = await Task.detached { try? Recognition.amuletDialog(frame) }.value
                try Task.checkCancellation()
                guard revision == run.revision else { continue }
                if let dialog {
                    run.suspendMovement("amulet_confirmation")
                    if !dialog.matches(swap), autoConfirmAmuletSwaps, recheckedSwap != submission,
                       clock.now - submission.at < .seconds(3) {
                        recheckedSwap = submission
                        status = "Rechecking both amulet names"
                        diagnostics?.event(.rewards, "amulet_names_retry", ["offerId": .integer(submission.offer)])
                        try await Task.sleep(for: .milliseconds(160))
                        continue
                    }
                    if let reward, reward.kind == .item, case .choose(let winner) = decision(reward, retrySlot: swap.id),
                       winner.id == swap.id,
                       try run.confirmAmulet(dialog, session: sessionRewards, enabled: autoConfirmAmuletSwaps) {
                        status = "Sent Enter to confirm \(swap.name ?? "amulet swap")"
                        feedback = status
                    } else {
                        let reason = dialog.matches(swap) ? "Check the amulet swap in the game." :
                            "Could not verify both amulet names and ranks. Confirm or cancel in the game."
                        manualReward(run, reason: reason)
                    }
                    try await Task.sleep(for: .milliseconds(160))
                    continue
                }
            }

            switch read.screen {
            case let .reward(kind, heading):
                endRecovery("reward_visible")
                diagnostics?.recognition(state: "reward", duration: duration, retried: read.retried, health: nil,
                                         readingHealth: false, unknownFrames: unknownFrames, reason: nil)
                run.suspendMovement("reward_screen")
                gameplayTimeout = GameplayTimeout()
                confirmedGameplay = 0
                unknownFrames = 0
                if !run.reward.manual, !run.reward.submitted,
                   run.reward.pending?.waitingForTransition(from: kind, at: capturedAt) == true {
                    heldForReward = true
                    status = "Waiting for the next reward screen"
                    break
                }
                var verifiedStartupOffer: Reward?
                var visibleItems: Reward?
                // Wait for a second frame before spending time on an unlogged hand.
                // A slow read of the closing animation could otherwise block the next offer.
                let missingLog = run.connected && !run.paused && run.reward.missingLogConfirmed(for: kind, at: capturedAt)
                let readingManualCards = run.pendingTreasure == nil && run.reward.pending == nil &&
                    (!run.connected || missingLog || run.reward.manual)
                let verifySlots = !run.reward.submitted && !run.reward.manual &&
                    run.reward.pending?.event.reward(heading: heading)?.offers.contains(where: \.replacementUnclear) == true
                if kind == .item, readingManualCards || verifySlots, !run.paused {
                    visibleItems = await Task.detached {
                        try? Recognition.reward(frame, kind: .item, heading: heading)
                    }.value
                    try Task.checkCancellation()
                    guard revision == run.revision else { continue }
                    if readingManualCards, let visible = visibleItems {
                        run.beginVisibleTreasure(visible)
                    }
                }
                if checkingStartup, run.connected, !run.paused, !run.reward.manual, !run.reward.submitted,
                   run.reward.pending == nil || run.reward.pending.map({ clock.now - $0.received >= .seconds(5) }) == true,
                   let candidate = sessionRewards.pending, candidate.event.rewardKind == kind {
                    guard candidate.received <= capturedAt else { continue }
                    if candidate.event == offerOpenAtReconnect || sessionRewards.submitted {
                        manualReward(run, reason: "This reward was open before the bot reconnected and may already have received input.")
                    } else {
                        let visible = await Task.detached {
                            try? Recognition.reward(frame, kind: kind, heading: heading)
                        }.value
                        try Task.checkCancellation()
                        guard revision == run.revision, sessionRewards.pending?.event == candidate.event else { continue }
                        if let visible, candidate.event.matchesVisibleReward(visible),
                           kind != .spell || candidate.event.retryClassMismatch(readyClass: readyClass, library: library) == nil {
                            if run.reward.pending == nil { run.restoreOffer(candidate) }
                            if run.reward.pending?.event == candidate.event { verifiedStartupOffer = visible }
                            if kind == .item { visibleItems = visible }
                        } else {
                            diagnostics?.crop("startup_offer_mismatch", frame: frame, regions: [Recognition.rewardHeading])
                            manualReward(run, reason: "The visible reward could not be verified against the game log.")
                        }
                    }
                    // A known offer that is too young will be checked again on a fresh frame.
                    if run.reward.pending?.waitingForTransition(from: kind, at: capturedAt) == true {
                        heldForReward = true
                        break
                    }
                    checkingStartup = false
                }
                if missingLog, run.reward.pending == nil, !run.reward.manual {
                    if kind == .item, run.pendingTreasure == nil {
                        status = "Waiting for new Treasure cards or gameplay"
                        break
                    }
                    manualReward(run, reason: "No matching reward arrived in the game log.")
                }
                if let submission = run.reward.submission, !run.reward.manual, !run.paused,
                   capturedAt - submission.at >= .seconds(5) {
                    try await retryReward(run, submission: submission, frame: frame, kind: kind, heading: heading,
                                          revision: revision)
                } else {
                    try handleReward(run, kind: kind, heading: heading, verifiedStartupOffer: verifiedStartupOffer,
                                     visibleItems: visibleItems)
                }
                if run.reward.manual || run.reward.submitted { checkingStartup = false }
                heldForReward = run.reward.needsExitConfirmation

            case .gameplay:
                checkingStartup = false
                run.reward.hideReward()
                let adaptive = run.movement == .adaptive
                let readingHealth = adaptive || pauseAtLowHealth
                let health = run.hasCombatEvidence(at: clock.now) ? run.latestHealth : nil
                diagnostics?.recognition(state: "gameplay", duration: duration, retried: read.retried, health: health,
                                         readingHealth: false, unknownFrames: unknownFrames, reason: nil)
                if run.paused {
                    endRecovery("game_paused")
                    run.suspendMovement("game_paused")
                    gameplayTimeout = GameplayTimeout()
                    status = "Game paused. Resume in Azeroth Survivors."
                    break
                }
                if recovery != nil {
                    recovery?.verifiedFrames += 1
                    guard recovery?.verifiedFrames == 2 else { break }
                    endRecovery("gameplay_verified")
                }
                // An in-flight offer can precede the visible dialog. Require a confirmed exit
                // after an observed dialog for OCR-only recovery from a missing resume message.
                if run.reward.pending != nil || run.reward.manual || heldForReward {
                    confirmedGameplay += 1
                    if !heldForReward, run.reward.pending != nil {
                        if let pending = run.reward.pending, clock.now - pending.received >= .seconds(5) {
                            manualReward(run, reason: "The logged reward could not be confirmed on screen.")
                            heldForReward = true
                            confirmedGameplay = 0
                        }
                        break
                    }
                    guard confirmedGameplay >= 2 else { break }
                    if let event = run.reward.pending?.event ?? offerOpenAtReconnect,
                       sessionRewards.pending?.event == event {
                        sessionRewards.clearDialog()
                        offerOpenAtReconnect = nil
                    }
                    run.confirmResponse("gameplay_screen")
                    heldForReward = false
                }
                confirmedGameplay = 0
                gameplayTimeout = GameplayTimeout()
                startedRun = true
                unknownFrames = 0
                // A delayed full read must pass the current combat and health checks
                // before it changes steering or considers a new hunt.
                guard inputRevision == run.inputRevision, run.hasCombatEvidence(at: clock.now) else {
                    status = "Waiting for fresh combat and health readings"
                    break
                }
                guard run.canSteer(revision: inputRevision, at: clock.now) else {
                    status = readingHealth && health == nil ? "Health unreadable · retrying" : "Waiting for safe movement"
                    break
                }
                if adaptive && (clock.now - capturedAt > .milliseconds(1200) || !adaptiveFrame) {
                    status = "Adaptive · waiting for a fresh steering image"
                    break
                }
                run.gameplaySeen(at: capturedAt)
                let mapCrop = frame.crop(Recognition.minimap)
                minimap = adaptive ? frame.crop(Surroundings.mapRect(frame)) : mapCrop
                if run.dodging {
                    status = "Avoiding dangerous attack"
                } else if run.movement != .standing {
                    let movement = run.movement
                    var direction = run.direction
                    var turnFor: Duration?
                    var interval = run.turnInterval
                    var reason: String?
                    let checkingEscape = run.circle.checkingEscape
                    let turning = game.steering == .quarterTurn
                    var steering = turning ? .forward : run.circle.steer(on: MapImage(mapCrop), at: capturedAt)
                    if adaptive, let surroundings, !turning, steering != .quarterTurn, !run.circle.checkingEscape {
                        let move = run.adaptive.decide(surroundings, health: health, seconds: timer,
                            bosses: run.connected ? bossHistory : BossHistory(), settings: adaptiveSettings,
                            direction: direction, now: capturedAt)
                        steering = move.mode
                        direction = move.direction
                        interval = move.interval
                        turnFor = move.turnFor
                        reason = move.reason
                    }
                    let jump: (() -> Void)? = steering == .quarterTurn && run.circle.recovery == .turnOnce ? {
                        diagnostics?.event(.movement, "obstacle_jump", ["key": .text("Spacebar")])
                    } : nil
                    guard run.canSteer(revision: inputRevision, at: clock.now) else { break }
                    try game.steer(direction, turnInterval: interval, mode: steering, turnFor: turnFor, onJump: jump)
                    run.closeMovementInterruption("movement_resumed")
                    if !turning, run.circle.measurementFailed {
                        diagnostics?.crop("minimap_failed", frame: frame, regions: [Recognition.minimap])
                    }
                    if !turning, run.circle.stallDetected {
                        diagnostics?.event(.movement, "obstacle_suspected", run.circle.measurement.merging(
                            ["mode": .text(run.circle.recovery.rawValue)]) { previous, _ in previous })
                    }
                    if !turning, run.circle.escapeFailed {
                        diagnostics?.event(.movement, "obstacle_still_blocked", run.circle.measurement)
                    }
                    if checkingEscape && !run.circle.checkingEscape {
                        diagnostics?.event(.movement, "obstacle_recovered", run.circle.measurement)
                    }
                    if steering == .quarterTurn {
                        diagnostics?.event(.movement, "obstacle_turn",
                                           run.circle.measurement.merging(["direction": .text(direction.rawValue)]) { a, _ in a })
                    }
                    let ordinary = switch game.steering {
                    case .quarterTurn: "\(movement.rawValue) · turning 90° \(direction.rawValue.lowercased())"
                    case .forward: "\(movement.rawValue) · moving straight"
                    default: "Circle · moving and turning \(direction.rawValue.lowercased())"
                    }
                    let label = reason.map { "Adaptive · \($0)" + (steering == .circle ? " · \(direction.rawValue)" : "") } ?? ordinary
                    if label != lastMovement?.label {
                        var transition: [String: LogValue] = ["state": .text(label)]
                        if adaptive, let surroundings {
                            transition["scene"] = .text(surroundings.summary)
                            transition["frameAgeMs"] = .number(elapsedMilliseconds(clock.now - capturedAt))
                            transition["hunt"] = .text(String(describing: run.adaptive.hunt))
                            if let timer { transition["bossSeconds"] = .integer(timer) }
                        }
                        if let previous = lastMovement {
                            transition["previousState"] = .text(previous.label)
                            transition["previousDurationMs"] = .number(elapsedMilliseconds(clock.now - previous.from))
                        }
                        diagnostics?.event(.movement, "steering_changed", transition)
                        lastMovement = (label, clock.now)
                    }
                    status = readingHealth && health == nil ? label + " · player health unreadable" : label
                } else {
                    lastMovement = nil
                    run.closeMovementInterruption("standing_selected")
                    status = "Standing · watching for rewards"
                }

            case .menu:
                endRecovery("menu_visible")
                diagnostics?.recognition(state: "menu", duration: duration, retried: read.retried, health: nil,
                                         readingHealth: false, unknownFrames: 0, reason: nil)
                if startedRun || heldForReward {
                    run.halt("returned_to_menu")
                    sessionRewards.clearDialog()
                    status = "Back at the game menu. Start the bot for the next run."
                    return
                }
                run.suspendMovement("game_menu")
                unknownFrames = 0
                confirmedGameplay = 0
                status = "Game menu detected. Waiting for a run."

            case .obscured(let reason), .unknown(let reason):
                recovery?.verifiedFrames = 0
                run.reward.hideReward()
                confirmedGameplay = 0
                unknownFrames += 1
                // Menus have no combat HUD. Keep them out of HUD accuracy and the failure crop budget.
                let waiting = run.connected && waitingForStart && !startedRun && !heldForReward && run.reward.pending == nil
                let state: String
                if run.paused { state = "paused" }
                else if waiting { state = "waiting" }
                else if case .obscured = read.screen { state = "obscured" }
                else { state = "unknown" }
                diagnostics?.recognition(state: state, duration: duration, retried: read.retried, health: nil,
                                         readingHealth: false, unknownFrames: unknownFrames, reason: reason)
                if state == "unknown" {
                    diagnostics?.crop("hud_unreadable", frame: frame, regions: Recognition.hudRegions, enhanced: read.retried)
                }
                if !run.paused && run.reward.pending != nil {
                    diagnostics?.crop("reward_heading_unreadable", frame: frame, regions: [Recognition.rewardHeading])
                    if let submission = run.reward.submission, !run.reward.manual,
                       capturedAt - submission.at >= .seconds(5) {
                        rewardTimedOut(run, submission: submission, reason: "No game response to the reward input. The reward screen could not be verified.")
                    } else if run.reward.submission == nil, let pending = run.reward.pending,
                              capturedAt - pending.received >= .seconds(5) {
                        manualReward(run, reason: "The logged reward could not be confirmed on screen.")
                    }
                }
                if case .unknown = read.screen, !heldForReward, recovery == nil,
                   run.hasCombatEvidence(at: clock.now) {
                    run.gameplayUncertain()
                    gameplayTimeout = GameplayTimeout()
                    if game.steering != nil || run.dodging {
                        status = "Moving · combat confirmed without the full HUD"
                        run.continueThroughHUDMiss(at: capturedAt)
                    }
                    break
                }
                run.suspendMovement("hud_unreadable")
                lastMovement = nil
                if unknownFrames == 3, !startedRun, run.reward.pending == nil {
                    let read = try await Task.detached { try Recognition.characterWithDiagnostics(frame) }.value
                    if let hero = read.hero { run.checkClass(hero.rawValue) }
                    if read.visible, read.hero == nil {
                        diagnostics?.crop("character_unreadable", frame: frame, regions: [Recognition.characterHeading])
                    }
                }
                if run.paused {
                    endRecovery("game_paused")
                    status = "Game paused. Resume in Azeroth Survivors."
                    gameplayTimeout = GameplayTimeout()
                } else if !run.reward.manual, run.reward.pending == nil, !heldForReward, startedRun {
                    status = state == "obscured" ? "Gameplay HUD dimmed · movement paused" : "Waiting for the gameplay HUD"
                    if recovery != nil {
                        status = "Recovering the game screen · movement paused"
                    } else if gameplayTimeout.expired(at: capturedAt, after: .seconds(gameplayTimeoutSeconds)) {
                        diagnostics?.event(.errors, "hud_timeout", ["unknownFrames": .integer(unknownFrames)])
                        beginRecovery("hud_timeout")
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(160))
        }
    }

    private func manualReward(_ run: HybridRun, reason: String) {
        guard !run.reward.manual else { return }
        run.reward.requireManual()
        run.suspendMovement("manual_reward")
        var data: [String: LogValue] = ["reason": .text(reason)]
        if let offer = run.reward.pending?.event.offer { data["offerId"] = .integer(offer) }
        run.diagnostics?.event(.rewards, "manual_reward", data)
        status = reason.hasSuffix("in the game.") ? reason : reason + " Choose the reward in the game."
        feedback = status
    }

    private func retryReward(_ run: HybridRun, submission: RewardLogState.Submission,
                             frame: GameFrame, kind: RewardKind, heading: String, revision: Int) async throws {
        let clock = ContinuousClock()
        func stopRetry(_ reason: String) {
            rewardTimedOut(run, submission: submission, reason: "No game response. " + reason)
        }
        guard kind == .spell, submission.input == .choice else { return stopRetry("Only Level-Up picks can be retried.") }
        guard submission.attempts == 1 else { return stopRetry("The single retry was already sent.") }
        guard run.connected else { return stopRetry("Game log disconnected.") }
        guard let pending = run.reward.pending, let slot = submission.slot, (1...3).contains(slot),
              submission.revision == revision, run.reward.canRetry(submission, event: pending.event),
              sessionRewards.canRetry(submission, event: pending.event) else {
            return stopRetry("The original offer or input reservation changed.")
        }
        let visible = await Task.detached { try? Recognition.reward(frame, kind: .spell, heading: heading) }.value
        try Task.checkCancellation()
        guard revision == run.revision, run.connected, !run.paused,
              run.reward.canRetry(submission, event: pending.event),
              sessionRewards.canRetry(submission, event: pending.event) else { return }
        guard let visible else { return stopRetry("Could not read the Level-Up cards.") }
        if let reason = pending.event.skillMismatch(visible) { return stopRetry(reason) }
        guard library.hero == run.expectedClass else { return stopRetry("The selected class changed.") }
        if let reason = pending.event.retryClassMismatch(readyClass: readyClass, library: library) {
            return stopRetry(reason)
        }
        guard let logged = pending.event.reward(heading: heading),
              case .choose(let choice) = decision(logged, retrySlot: slot), choice.id == slot else {
            return stopRetry("The original slot no longer matches the spell preferences.")
        }
        let sentAt = clock.now
        try run.game.tap([18, 19, 20][slot - 1])
        run.reward.recordRetry(at: sentAt)
        sessionRewards.recordRetry(at: sentAt)
        run.diagnostics?.event(.rewards, "choice_input",
                               ["offerId": .integer(submission.offer), "slot": .integer(slot), "attempt": .integer(2)])
        run.diagnostics?.event(.rewards, "choice_retry", ["offerId": .integer(submission.offer), "slot": .integer(slot)])
        status = "Retried verified Level-Up choice · \(choice.name ?? "slot \(slot)")"
    }

    private func rewardTimedOut(_ run: HybridRun, submission: RewardLogState.Submission, reason: String) {
        run.diagnostics?.event(.errors, "reward_timeout",
                               ["offerId": .integer(submission.offer), "attempts": .integer(submission.attempts),
                                "reason": .text(reason),
                                "durationMs": .number(elapsedMilliseconds(ContinuousClock().now - submission.firstSent))])
        manualReward(run, reason: reason)
    }

    private func handleReward(_ run: HybridRun, kind: RewardKind, heading: String,
                              verifiedStartupOffer: Reward?, visibleItems: Reward?) throws {
        guard !run.paused, !run.reward.manual, !run.reward.submitted, !run.waitingForTreasureCards else { return }
        let clock = ContinuousClock()
        guard run.connected, let pending = run.reward.pending else {
            if !run.connected {
                manualReward(run, reason: "Live reward logs are unavailable. For automatic picks, reopen the game using Launch Game in Companion.")
            }
            // Let a freshly opened dialog rendezvous with the next log poll before locking manual.
            return
        }
        if pending.waitingForTransition(from: kind, at: clock.now) { return }
        guard verifiedStartupOffer != nil || clock.now - pending.received < .seconds(5) else {
            manualReward(run, reason: "The matching game log offer is too old.")
            return
        }
        guard pending.event.rewardKind == kind else {
            manualReward(run, reason: "The logged reward type (\(pending.event.why ?? "unknown")) does not match the visible \(kind.rawValue) screen.")
            return
        }
        guard let offerID = pending.event.offer, var read = pending.event.reward(heading: heading) else {
            let choices = pending.event.choices ?? []
            let invalidSlots = choices.enumerated().filter { $0.element.card($0.offset + 1, kind: kind) == nil }
                .map { String($0.offset + 1) }
            let reason = invalidSlots.isEmpty
                ? "The game log reported \(choices.count) of 3 expected reward cards."
                : "The game log could not verify reward cards in slots \(invalidSlots.joined(separator: ", "))."
            manualReward(run, reason: reason)
            return
        }
        if kind == .spell, let level = pending.event.level, heading.hasPrefix("level"),
           let displayed = Int(heading.dropFirst(5)), displayed != level {
            manualReward(run, reason: "The logged level does not match the visible reward.")
            return
        }
        if let visibleItems {
            read.verifyItemSlots(with: visibleItems)
        }
        reward = read
        if kind == .item { tab = .treasure }
        let chosen = decision(read)
        switch chosen {
        case .wait, .reviewAmulet:
            if kind == .item, read.offers.contains(where: \.replacementUnclear),
               run.reward.retryItemSlots(at: clock.now) {
                run.diagnostics?.event(.rewards, "item_slots_retry", ["offerId": .integer(offerID)])
                status = "Rechecking Treasure cards"
                return
            }
        case .choose, .reroll: break
        }
        feedback = chosen.message
        status = chosen.message
        let duration = elapsedMilliseconds(clock.now - pending.received)
        let recovered = verifiedStartupOffer != nil
        let source = recovered ? "verified_startup_offer" : "game_log"
        var details: [String: LogValue] = ["offerId": .integer(offerID), "source": .text(source),
                                             "kind": .text(kind.rawValue), "decision": .text(chosen.message),
                                             "reroll": .text(read.reroll.label)]
        details[recovered ? "offerAgeMs" : "decisionMs"] = .number(duration)
        details["cards"] = .objects(read.offers.map { card in
            var values: [String: LogValue] = ["slot": .integer(card.id), "name": .text(card.name ?? ""),
                                               "rarity": .text(card.rarity?.title ?? ""), "newSpell": .flag(card.isNewSpell),
                                               "emptySlot": .flag(card.fillsEmptySlot),
                                               "replacementUnclear": .flag(card.replacementUnclear)]
            if let rank = card.rank { values["rank"] = .integer(rank) }
            if let replaces = card.replaces { values["replaces"] = .text(replaces) }
            if let rank = card.replacesRank { values["replacesRank"] = .integer(rank) }
            return values
        })
        run.diagnostics?.event(.rewards, "reward_decision", details,
                               latency: recovered ? nil : ("Reward decision", duration))
        let origin = recovered ? "Verified startup offer" : "Game log offer"
        record("reward", "\(origin) \(offerID) · \(chosen.message)")
        switch chosen {
        case .choose(let offer):
            let sentAt = clock.now
            guard reserveRewardInput(.choice, event: pending.event, run: run, at: sentAt,
                                                       slot: offer.id) else { return }
            try run.game.tap([18, 19, 20][offer.id - 1])
            run.reward.send(.choice, offer: offerID, at: sentAt, slot: offer.id, revision: run.revision)
            run.diagnostics?.event(.rewards, "choice_input",
                                   ["offerId": .integer(offerID), "slot": .integer(offer.id), "attempt": .integer(1)])
            if offer.canReplaceAmulet && !autoConfirmAmuletSwaps {
                manualReward(run, reason: "Confirm or cancel the amulet swap in the game.")
            }
        case .reroll:
            guard case .charges(let count) = read.reroll else { return }
            if let verifiedStartupOffer, verifiedStartupOffer.reroll != .charges(count) {
                manualReward(run, reason: "The visible free reroll count does not match the game log.")
                return
            }
            guard reserveRewardInput(.reroll(count), event: pending.event, run: run, at: clock.now) else { return }
            try run.game.tap(15)
            run.reward.send(.reroll(count), offer: offerID, at: clock.now)
            if kind == .item { run.invalidateTreasureForReroll() }
            run.diagnostics?.event(.rewards, "reroll_input", ["offerId": .integer(offerID), "freeCharges": .integer(count)])
        case .reviewAmulet, .wait:
            manualReward(run, reason: chosen.message)
        }
    }

    private func reserveRewardInput(_ input: RewardLogState.Input, event: GameEvent, run: HybridRun,
                                   at time: ContinuousClock.Instant, slot: Int? = nil) -> Bool {
        guard sessionRewards.reserveInput(input, for: event, at: time, slot: slot, revision: run.revision) else {
            manualReward(run, reason: "This reward already received input or is no longer current.")
            return false
        }
        return true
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

enum CleanupAction: String, CaseIterable, Identifiable {
    case botLogs = "Clear Bot Logs"
    case runLogs = "Clear Run Logs"
    case cache = "Clear Cache"

    var id: Self { self }
    var title: String { rawValue }

    var message: String {
        switch self {
        case .botLogs:
            "Delete the current and previous Companion bot logs?"
        case .runLogs:
            "Delete completed run logs, including summaries and diagnostic screenshots?"
        case .cache:
            "Remove scanned skills, items, descriptions and icons? Your saved sets and settings will be kept. Scan again to restore your choices."
        }
    }
}
