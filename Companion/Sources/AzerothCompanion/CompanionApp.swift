import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum CompanionMain {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--check" {
            do {
                try Assertions.run(Array(arguments.dropFirst()))
                exit(EXIT_SUCCESS)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
        if arguments.first == "--game-status" {
            let game = NSWorkspace.shared.runningApplications.first {
                nameKey($0.localizedName ?? "") == "azerothsurvivors"
            }
            print("Game process: \(game?.processIdentifier.description ?? "not detected")")
            print("Screen Recording: \(CGPreflightScreenCaptureAccess())")
            print("Accessibility: \(AXIsProcessTrusted())")
            print("Input events: \(CGPreflightPostEventAccess())")
            exit(EXIT_SUCCESS)
        }
        if arguments.first == "--inspect-game" || arguments.first == "--observe-game" {
            Task { @MainActor in
                do {
                    let window = try await GameWindow.connect()
                    if arguments.first == "--observe-game" {
                        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Companion-observe-" + UUID().uuidString)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                               attributes: [.posixPermissions: 0o700])
                        print(folder.path)
                        for index in 0..<8 {
                            let sample = try await window.runFrame()
                            guard let data = png(sample.image) else { throw CompanionError.message("Cannot encode game frame.") }
                            try data.write(to: folder.appendingPathComponent("frame-\(index).png"))
                            try await Task.sleep(for: .milliseconds(300))
                        }
                        window.stopCapture()
                        exit(EXIT_SUCCESS)
                    }
                    let frame = try await window.shot()
                    if let hero = try Recognition.character(frame) {
                        print("Live Character screen · \(hero.rawValue)")
                    } else if try Recognition.isCodex(frame) {
                        print("Live Item Codex")
                    } else {
                        switch try Recognition.screen(frame) {
                        case let .reward(kind, heading):
                            let reward = try Recognition.reward(frame, kind: kind, heading: heading)
                            print("Live \(kind.rawValue) · \(reward.offers.compactMap(\.name).joined(separator: ", "))")
                        case .gameplay:
                            let health = Recognition.playerHealthPercent(frame).map { "\($0)%" } ?? "unreadable"
                            print("Live gameplay HUD recognized. Health \(health).")
                            print(Surroundings.inspect(frame, includeScene: true).summary)
                        case .menu:
                            print("Game menu detected.")
                        case .obscured(let reason):
                            print(reason)
                        case .unknown(let reason):
                            print("Live screen unrecognized. \(reason)")
                        }
                    }
                    exit(EXIT_SUCCESS)
                } catch {
                    fputs("\(error.localizedDescription)\n", stderr)
                    exit(EXIT_FAILURE)
                }
            }
            NSApplication.shared.run()
            return
        }
        NSApplication.shared.setActivationPolicy(.regular)
        CompanionApp.main()
    }

}

struct CompanionApp: App {
    @StateObject private var model = CompanionModel()
    @State private var cleanup: CleanupAction?
    @State private var showingItemHistory = false

    var body: some Scene {
        WindowGroup("Azeroth Companion") {
            NavigationSplitView {
                List(CompanionTab.allCases, selection: Binding(
                    get: { model.tab as CompanionTab? },
                    set: { if let tab = $0 { model.tab = tab } }
                )) { tab in
                    Label(tab.rawValue, systemImage: tab.icon).tag(tab)
                }
                .navigationSplitViewColumnWidth(175)
            } detail: {
                VStack(spacing: 0) {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    Text(model.gameConnection)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.top, 8)
                    if let capture = model.treasureCaptureStatus {
                        Text(capture).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                    }
                    if model.editingIncompleteSkills {
                        Text("The bot will use the last complete skill set until you select six spells.")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18).padding(.top, 4)
                    }
                    if let warning = model.diagnosticsWarning {
                        Text(warning)
                            .textSelection(.enabled)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                    }
                    HStack {
                        Text(model.status)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Copy status message", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.status, forType: .string)
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .help("Copy status message")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                }
                .toolbar {
                    ToolbarItemGroup {
                        Button("Open Screenshot", systemImage: "photo") { openScreenshot() }
                            .disabled(model.busy)
                        Button("Launch Game", systemImage: "gamecontroller") { model.launchGame() }
                            .disabled(model.busy)
                        Menu("Logs & Cache", systemImage: "doc.text") {
                            Button("Open Log") { model.openLog() }
                            Button("Open Run Logs") { model.openRunLogs() }
                            Divider()
                            ForEach(CleanupAction.allCases) { action in
                                Button(action.title + "…", role: .destructive) { cleanup = action }
                                    .disabled(model.busy)
                            }
                        }
                        Button("macOS Permissions", systemImage: "lock.shield") { model.permission() }
                        if model.busy {
                            Button("Stop", systemImage: "stop.fill") { model.stop() }
                                .keyboardShortcut(.escape, modifiers: [.command, .shift])
                        } else {
                            Button("Start Bot", systemImage: "play.fill") { model.startRun() }
                                .disabled(!model.canStartRun)
                        }
                    }
                }
            }
            .alert(cleanup?.title ?? "Clear Data", isPresented: Binding(
                get: { cleanup != nil },
                set: { if !$0 { cleanup = nil } }
            ), presenting: cleanup) { action in
                Button(action.title, role: .destructive) { model.clear(action) }
                Button("Cancel", role: .cancel) {}
            } message: { action in
                Text(action.message)
            }
            .frame(minWidth: 780, minHeight: 560)
            .sheet(isPresented: $showingItemHistory) {
                ItemHistoryView(model: model)
            }
            .onAppear { model.monitorStop() }
            .onDisappear { model.removeStopMonitor() }
        }
        .defaultSize(width: 960, height: 675)
    }

    private func openScreenshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        let open: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url { model.preview(url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: open)
        } else {
            panel.begin(completionHandler: open)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .spells: spells
        case .movement: movement
        case .level: reward(.spell)
        case .treasure: reward(.item)
        case .codex: codex
        }
    }

    private var spells: some View {
        let entries = model.library.spells.filter { $0.group == model.library.hero.rawValue }
        let chosen = entries.filter { model.selectedSpells.contains($0.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    classPicker
                    setPicker("Skill Set", selection: $model.library.activeSkillSet)
                    Spacer()
                    Button("Scan current class") { model.refreshSpells(currentClassOnly: true) }.disabled(model.busy)
                    Button("Scan all classes") { model.refreshSpells() }.disabled(model.busy)
                }
                HStack(spacing: 8) {
                    ForEach(0..<6) { slot in
                        if slot < chosen.count {
                            let entry = chosen[slot]
                            Button { model.toggleSpell(entry) } label: {
                                icon(entry, size: 44)
                            }.buttonStyle(.plain).help(tooltip(entry)).accessibilityLabel(entry.title)
                        } else {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary, style: StrokeStyle(dash: [4]))
                                .frame(width: 44, height: 44)
                                .accessibilityLabel("Empty spell slot")
                        }
                    }
                    Text("\(chosen.count) of 6 favorites").foregroundStyle(.secondary).padding(.leading, 6)
                }
                HStack {
                    Picker("Primary spell", selection: $model.library.primaryID) {
                        Text("None").tag(String?.none)
                        ForEach(chosen) { entry in Text(entry.title).tag(Optional(entry.id)) }
                    }.fixedSize().disabled(chosen.isEmpty)
                    Text("Through rank 5, only a favorite two or more tiers rarer wins.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if entries.isEmpty {
                    Text("Open Character in Azeroth Survivors, scan the current class or all classes, then switch back to the game.")
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 10)], spacing: 10) {
                    ForEach(entries) { entry in
                        Button { model.toggleSpell(entry) } label: {
                            VStack(spacing: 6) {
                                icon(entry, size: 42)
                                Text(entry.title).font(.callout).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 83)
                            .padding(6)
                            .background(model.selectedSpells.contains(entry.id) ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.09),
                                        in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .help(tooltip(entry))
                    }
                }
            }.padding(22).disabled(model.configurationLocked)
        }
    }

    private var movement: some View {
        let mode = model.library.mode
        let recovery = model.obstacleRecovery
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("Movement", selection: $model.library.mode) {
                    ForEach(MovementMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if mode != .standing {
                    Toggle("Avoid dangerous attacks", isOn: $model.avoidDangerousAttacks)
                    Text("Uses live attack warnings from games launched by Companion.")
                        .font(.callout).foregroundStyle(.secondary)
                    Picker("Obstacle recovery", selection: $model.obstacleRecovery) {
                        ForEach(ObstacleRecovery.allCases) { mode in
                            Text(mode == .turnOnce ? "Turn once + jump" : mode.rawValue).tag(mode)
                        }
                    }.pickerStyle(.segmented)
                }
                if mode == .adaptive {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Hunt flagged sub-bosses", isOn: $model.huntFlags)
                        Toggle("Switch to Circle at sub-bosses", isOn: $model.circleAtSubBoss)
                            .disabled(!model.huntFlags)
                        Text("After reaching a flag, use your Circle direction and turn interval until the fight ends. Adaptive then resumes.")
                            .font(.callout).foregroundStyle(.secondary)
                        Stepper("Stop starting hunts \(model.bossCutoff) seconds before a boss",
                                value: $model.bossCutoff, in: 1...300)
                        Text("Use a north-up map and launch the game from Companion. The cutoff starts boss preparation. Active hunts continue until the guardian dies or the main boss arrives.")
                            .font(.callout).foregroundStyle(.secondary)
                        Toggle("Experimental crowd and XP steering", isOn: $model.observeScene)
                        Text("Uses contrast, red bars and blue glows. Spell effects can cause false turns. Leave off for wide loops with health and boss awareness.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if mode == .circle || mode == .adaptive || (mode == .forward && recovery != .off) {
                    HStack(spacing: 20) {
                        ZStack {
                            CircleShape().fill(.secondary.opacity(0.12))
                            if let map = model.minimap {
                                Image(decorative: map, scale: 1).resizable().clipShape(CircleShape())
                            }
                            CircleShape().fill(.white).frame(width: 6, height: 6)
                        }.frame(width: 148, height: 148).accessibilityLabel("Minimap preview")
                        VStack(alignment: .leading) {
                            Picker("Turn direction", selection: $model.circleDirection) {
                                ForEach(CircleDirection.allCases) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented)
                            if mode == .circle || (mode == .adaptive && model.huntFlags && model.circleAtSubBoss) {
                                Stepper(value: $model.circleTurnMilliseconds, in: Circle.turnRange, step: 50) {
                                    let seconds = Double(model.circleTurnMilliseconds) / 1_000
                                    Text("Turn every \(seconds, format: .number.precision(.fractionLength(2))) seconds")
                                }
                            }
                            Button("Capture minimap") { model.previewMinimap() }.disabled(model.busy)
                        }
                    }
                }
                if mode != .standing && recovery != .off {
                    Text(recovery == .turnOnce
                         ? "Keeps forward held and turns about 90° once per stall. Use a north-up minimap."
                         : "Keeps forward held and repeats 90° turns until the north-up minimap confirms progress.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                Stepper("Gameplay detection timeout: \(model.gameplayTimeoutSeconds) seconds",
                        value: $model.gameplayTimeoutSeconds, in: GameplayTimeout.secondsRange)
                Text("Pauses movement while the gameplay HUD is unreadable. Resumes if it returns before the timeout; otherwise stops the bot.")
                    .font(.callout).foregroundStyle(.secondary)
                if mode == .adaptive {
                    let settings = model.adaptiveSettings
                    HStack(spacing: 20) {
                        Stepper("Escape below \(settings.escape)%", value: Binding(
                            get: { model.adaptiveSettings.escape }, set: { model.escapeThreshold = $0 }),
                            in: (settings.pause + 1)...100)
                        Stepper("Pause and stop at \(settings.pause)%", value: Binding(
                            get: { model.adaptiveSettings.pause }, set: { model.healthThreshold = $0 }),
                            in: 1...(settings.escape - 1))
                    }
                } else {
                    HStack(spacing: 20) {
                        Toggle("Press Esc at low health", isOn: $model.pauseAtLowHealth)
                        Stepper("Health threshold \(model.healthThreshold)%", value: $model.healthThreshold, in: 1...100)
                            .fixedSize().disabled(!model.pauseAtLowHealth)
                    }
                }
                if mode == .adaptive || model.pauseAtLowHealth {
                    Text("If three consecutive gameplay checks can’t read health, the bot sends Esc and stops.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(22).disabled(model.configurationLocked)
        }
    }

    private var classPicker: some View {
        Picker("Class", selection: $model.library.hero) {
            ForEach(HeroClass.allCases) { Text($0.rawValue).tag($0) }
        }.fixedSize().disabled(model.busy)
            .help("The class must match the character in the current run.")
    }

    private func setPicker(_ label: String, selection: Binding<PreferenceSet>) -> some View {
        Picker(label, selection: selection) {
            ForEach(PreferenceSet.allCases) { set in
                Text(String(set.rawValue)).tag(set)
            }
        }
        .fixedSize()
        .disabled(model.configurationLocked)
    }

    private var codex: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Item Codex").font(.title2.bold())
                classPicker
                Spacer()
                Button("Item history…", systemImage: "clock.arrow.circlepath") { showingItemHistory = true }
            }
            if let warning = model.historyWarning { Text(warning).foregroundStyle(.orange).textSelection(.enabled) }
            Toggle("Prefer new items", isOn: $model.preferNewItems)
                .disabled(model.configurationLocked)
                .help("Choose items that fill an empty slot before upgrades, then apply balanced priority.")
            if let source = model.itemHistory.selection[model.library.hero.rawValue] {
                HStack {
                    Text(source == .recommendations ? "Recommended priority" : "Past run priority").font(.headline)
                    Spacer()
                    Button("Use Item Set \(model.library.activeItemSet.rawValue)") { model.selectHistory(nil) }
                        .disabled(model.configurationLocked)
                }
                Text("After treasure preferences, follow list order within one tier of the rarest item. Higher-priority gear stays protected.")
                    .font(.callout).foregroundStyle(.secondary)
                if source == .recommendations {
                    RecommendationList(model: model, entries: model.itemHistory.recommendations(for: model.library.hero))
                } else {
                    List(Array(model.treasurePriority.enumerated()), id: \.offset) { index, name in
                        Text("\(index + 1).  \(name)").help(model.library.itemHelp(name))
                    }
                }
            } else {
                itemSets
            }
        }.padding(22)
    }

    private var itemSets: some View {
        let hero = model.library.hero
        let groups = ["Rings", "Trinkets", "Amulets", hero.rawValue] + HeroClass.allCases.filter { $0 != hero }.map(\.rawValue)
        let selected = model.library.items.first { $0.id == model.selectedItem }
        let favorites = model.library.favoriteItems(for: hero)
        let favoriteIDs = Set(favorites.map(\.id))
        let slots = model.library.itemSlots(for: hero)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                setPicker("Item Set", selection: $model.library.activeItemSet)
                Spacer()
                Button("Refresh from game") { model.refreshItems() }.disabled(model.busy)
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(ItemSlot.allCases, id: \.self) { slot in
                    VStack(spacing: 5) {
                        Text(slot.rawValue).font(.caption).foregroundStyle(.secondary)
                        if let entry = slots[slot] {
                            Button { model.selectedItem = entry.id } label: {
                                VStack(spacing: 4) {
                                    icon(entry, size: 32)
                                    Text(entry.title).font(.callout).lineLimit(2)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(tooltip(entry))
                            .accessibilityLabel("\(slot.rawValue), \(entry.title)")
                        } else {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary, style: StrokeStyle(dash: [4]))
                                .frame(width: 32, height: 32).accessibilityLabel("Empty \(slot.rawValue)")
                        }
                    }.frame(maxWidth: .infinity)
                }
            }
            if model.library.items.isEmpty {
                Text("Open Armory → Codex in Azeroth Survivors, click Refresh from game, then switch back to the game.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                HStack(alignment: .top, spacing: 18) {
                    List(selection: $model.selectedItem) {
                        ForEach(groups, id: \.self) { group in
                            Section(group) {
                                ForEach(model.library.items.filter { $0.group == group }) { entry in
                                    HStack {
                                        icon(entry, size: 25)
                                        Text(entry.title)
                                        Spacer()
                                        if favoriteIDs.contains(entry.id) {
                                            Image(systemName: "star.fill").foregroundStyle(.yellow)
                                        }
                                    }.tag(entry.id).help(tooltip(entry))
                                }
                            }
                        }
                    }.frame(minWidth: 230, idealWidth: 285)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Treasure priority").font(.headline)
                            .help("Choose by priority within one tier of the rarest eligible item.")
                        if favorites.isEmpty {
                            Text("Select an item to add it to your favorites.").foregroundStyle(.secondary)
                        } else {
                            favoriteOrder(favorites, for: hero)
                        }
                        if let entry = selected {
                            Divider()
                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        icon(entry, size: 32)
                                        Text(entry.title).font(.title3.bold())
                                    }
                                    if model.library.canFavorite(entry, for: hero) {
                                        Button(favoriteIDs.contains(entry.id) ? "Remove favorite" : "Favorite for \(hero.rawValue)") {
                                            model.library.toggleItem(entry, for: hero)
                                        }.disabled(model.configurationLocked)
                                    }
                                    Text(entry.details.joined(separator: "\n")).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.frame(minWidth: 230, maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func favoriteOrder(_ favorites: [CatalogEntry], for hero: HeroClass) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(Array(favorites.enumerated()), id: \.element.id) { index, entry in
                    HStack {
                        Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                        Button {
                            model.selectedItem = entry.id
                        } label: {
                            HStack {
                                icon(entry, size: 20)
                                Text(entry.title).lineLimit(1)
                            }
                        }.buttonStyle(.plain).help(tooltip(entry))
                        Spacer()
                        priorityButton("Move up", icon: "chevron.up", index: index, target: index - 1,
                                       favorites: favorites, hero: hero)
                        priorityButton("Move down", icon: "chevron.down", index: index, target: index + 1,
                                       favorites: favorites, hero: hero)
                    }
                }
            }.padding(.trailing, 12)
        }.frame(maxHeight: 145)
    }

    private func priorityButton(_ title: String, icon: String, index: Int, target: Int,
                                favorites: [CatalogEntry], hero: HeroClass) -> some View {
        let label = "\(title) \(favorites[index].title)"
        return Button {
            guard favorites.indices.contains(target) else { return }
            model.library.swapItemPriority(favorites[index].id, with: favorites[target].id, for: hero)
        } label: {
            Image(systemName: icon).accessibilityLabel(label)
        }.help(label).disabled(model.configurationLocked || !favorites.indices.contains(target))
    }

    private func reward(_ kind: RewardKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(kind.rawValue).font(.title2.bold())
                if kind == .spell {
                    Toggle("Prefer new favorite spells", isOn: $model.preferNewSpells)
                        .disabled(model.configurationLocked)
                        .help("Applies when the primary spell is absent, unassigned or past rank 5.")
                } else {
                    HStack(spacing: 16) {
                        Button("Item history…", systemImage: "clock.arrow.circlepath") { showingItemHistory = true }
                        if model.itemHistory.selection[model.library.hero.rawValue] == .recommendations {
                            RecommendationPicker(model: model, label: "Rank recommendations by")
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Legendary amulet upgrades").font(.headline)
                        Picker("Minimum rarity for a competing favorite ring or trinket", selection: $model.preferOverAmuletUpgrade) {
                            Text("Off").tag(Rarity?.none)
                            ForEach(Rarity.allCases, id: \.rawValue) { rarity in
                                Text(rarity == .legendary ? "Legendary only" : "\(rarity.title) or better")
                                    .tag(Optional(rarity))
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(model.configurationLocked)
                        Toggle("Ask me when a ring or trinket meets this minimum", isOn: $model.askBeforeAmuletUpgrade)
                            .disabled(model.configurationLocked || model.preferOverAmuletUpgrade == nil)
                        Text("The bot can upgrade a Legendary amulet you wear even if it’s unlisted. Turn off the checkbox to pick a qualifying ring or trinket automatically.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle("Wait for unlisted amulets", isOn: $model.waitForUnlistedAmulet)
                        .disabled(model.configurationLocked)
                        .help("Choose manually for unlisted amulets at or above the selected rarity. Upgrades to your worn Legendary amulet are exempt.")
                    Picker("Minimum rarity for unlisted amulets", selection: $model.unlistedAmuletMinimumRarity) {
                        ForEach(Rarity.allCases.reversed(), id: \.rawValue) { rarity in
                            Text(rarity == .legendary ? "Legendary" : "\(rarity.title) or better").tag(rarity)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(model.configurationLocked || !model.waitForUnlistedAmulet)
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle("Let the bot replace worn amulets with Legendary amulets", isOn: $model.autoReplaceLegendaryAmulets)
                            .disabled(model.configurationLocked)
                        Text("The bot waits for you if rank or priority blocks a listed Legendary swap.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                        .help("Use your treasure rules for Legendary amulet replacements. Leave this off to choose in the game.")
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle("Confirm amulet swaps automatically", isOn: $model.autoConfirmAmuletSwaps)
                            .disabled(model.configurationLocked)
                        Text("When enabled, the bot presses Enter after verifying its own pick. Turn this off to confirm or cancel yourself.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let reward = model.reward, reward.kind == kind {
                    Text(model.feedback).font(.headline).textSelection(.enabled)
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(reward.offers) { offer in
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Card \(offer.id)").font(.caption).foregroundStyle(.secondary)
                                Text(offer.name ?? "Unreadable card").font(.headline)
                                Text(offer.rarity?.title ?? "Rarity unknown").foregroundStyle(.secondary)
                                if offer.isNewSpell {
                                    Text("New spell").font(.callout)
                                } else if let rank = offer.rank {
                                    Text("Rank \(rank)").font(.callout)
                                }
                                if let replaces = offer.replaces {
                                    Text("Replaces \(replaces)" + (offer.replacesRank.map { " · Rank \($0)" } ?? ""))
                                        .font(.callout)
                                }
                            }
                            .padding(12).frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
                            .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                    Label(reward.reroll.label, systemImage: "arrow.clockwise").foregroundStyle(.secondary)
                } else {
                    Text("Open a reward screenshot, or start the bot to see the next \(kind.rawValue.lowercased()) offers.")
                        .foregroundStyle(.secondary)
                }
                Toggle("I verified that numbered rerolls spend a free charge", isOn: $model.verifiedRerolls)
                    .disabled(model.configurationLocked)
                    .help("Confirm in the game that the count drops without spending gold. Paid rerolls always require a manual choice.")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }
    }

    private func tooltip(_ entry: CatalogEntry) -> String {
        ([entry.title] + entry.details).joined(separator: "\n")
    }

    private func icon(_ entry: CatalogEntry, size: CGFloat) -> some View {
        Group {
            if let data = entry.icon, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "questionmark.square").resizable().scaledToFit().foregroundStyle(.tertiary)
            }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 5)).accessibilityHidden(true)
    }
}

private typealias CircleShape = SwiftUI.Circle

private extension Library {
    func itemHelp(_ name: String) -> String {
        guard let item = historyItem(named: name), !item.details.isEmpty else {
            return "\(name)\nRefresh the Item Codex to scan item details."
        }
        return ([name] + item.details).joined(separator: "\n")
    }
}

private struct RecommendationPicker: View {
    @ObservedObject var model: CompanionModel
    let label: String

    var body: some View {
        Picker(label, selection: $model.recommendationPriority) {
            ForEach(ItemHistory.RecommendationPriority.allCases, id: \.self) { priority in
                Text(priority.title).tag(priority)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(model.configurationLocked)
        .help("Use this class’s recorded picks to order recommendations. Each item counts once per run.")
    }
}

private struct RecommendationList: View {
    @ObservedObject var model: CompanionModel
    let entries: [ItemHistory.Recommendation]

    var body: some View {
        let removed = model.itemHistory.removedItems(for: model.library.hero)
        let ties = model.recommendationPriority.tieBreakers
        VStack(alignment: .leading, spacing: 4) {
            RecommendationPicker(model: model, label: "Prioritize")
            if !ties.isEmpty {
                Text("Break ties by \(ties.map { $0.title.lowercased() }.formatted(.list(type: .and))).")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        List(Array(entries.enumerated()), id: \.element.name) { index, entry in
            HStack(spacing: 8) {
                Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name).fontWeight(.medium)
                    let stats = ItemDetails(rank: entry.rank, rarity: entry.rarity)
                    Text("\(entry.count) \(entry.count == 1 ? "run" : "runs") · \(stats.label)")
                        .monospacedDigit().font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .help(model.library.itemHelp(entry.name))
                Button("Remove") { model.setRecommendationRemoved(true, name: entry.name) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(entry.name) from recommendations")
                    .help("Remove from \(model.library.hero.rawValue) recommendations. Keep the recorded picks.")
                    .disabled(model.configurationLocked)
            }.padding(.vertical, 3)
        }
        .overlay {
            if entries.isEmpty {
                Text(removed.isEmpty ? "Review a run to add missing picks." : "No active recommendations.")
                    .foregroundStyle(.secondary)
            }
        }
        if !removed.isEmpty {
            Menu("Restore (\(removed.count))") {
                ForEach(removed, id: \.self) { name in
                    Button(name) { model.setRecommendationRemoved(false, name: name) }
                }
            }.fixedSize().disabled(model.configurationLocked)
        }
    }
}

private struct ItemHistoryView: View {
    @ObservedObject var model: CompanionModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedRun: UUID?

    private var hero: HeroClass { model.library.hero }
    private var history: ItemHistory { model.itemHistory }

    var body: some View {
        let runs = history.runs(for: hero)
        let selected = runs.first { $0.id == selectedRun } ?? runs.first
        let recommended = history.recommendations(for: hero)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("\(hero.rawValue) item history").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let warning = model.historyWarning { Text(warning).foregroundStyle(.orange).textSelection(.enabled) }
            if let run = selected {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recommended").font(.headline)
                        RecommendationList(model: model, entries: recommended)
                        useButton("Use recommendations", .recommendations, empty: recommended.isEmpty)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Run", selection: Binding(get: { run.id }, set: { selectedRun = $0 })) {
                            ForEach(runs) { item in
                                let count = item.suggestionCount
                                let suffix = count == 0 ? "" : " · \(count) to review"
                                Text(item.finished.formatted(date: .abbreviated, time: .standard) + suffix).tag(item.id)
                            }
                        }
                        Text("\(run.names.count) of \(run.picks.count) choices recorded · \(run.outcome.replacingOccurrences(of: "_", with: " "))")
                            .font(.callout).foregroundStyle(.secondary)
                        List {
                            let indices = Array(run.picks.indices)
                            let suggested = indices.filter { run.suggestion(at: $0) != nil }
                            if !suggested.isEmpty {
                                Section("Suggestions · confirm to include") {
                                    ForEach(suggested, id: \.self) { index in
                                        historyRow(run, index: index)
                                    }
                                }
                            }
                            Section("Choices") {
                                ForEach(indices.filter { !suggested.contains($0) }, id: \.self) { index in
                                    historyRow(run, index: index)
                                }
                            }
                        }.id(run.id)
                        Text("Review missing or incorrect picks. The first pick of each item sets its order.")
                            .font(.callout).foregroundStyle(.secondary)
                        useButton("Use this run", .run(run.id), empty: run.names.isEmpty)
                    }
                }
                if history.selection[hero.rawValue] != nil {
                    Button("Return to Item Set \(model.library.activeItemSet.rawValue)") { model.selectHistory(nil) }
                        .disabled(model.configurationLocked)
                }
            } else {
                ContentUnavailableView("No Treasure history yet", systemImage: "clock",
                    description: Text("Finish a bot run with Treasure choices to see them here."))
            }
        }
        .padding(22)
        .frame(width: 760, height: 510)
        .onAppear {
            if case .run(let id) = history.selection[hero.rawValue] { selectedRun = id }
            else { selectedRun = runs.first { $0.suggestionCount > 0 }?.id ?? runs.first?.id }
        }
    }

    private func historyRow(_ run: TreasureRun, index: Int) -> some View {
        let pick = run.picks[index]
        let suggestion = run.suggestion(at: index)
        let title = pick.name ?? (pick.source == .excluded ? "Excluded" : "Choose item…")
        func review(_ slot: Int?) {
            model.reviewPick(runID: run.id, pickID: pick.id, slot: slot)
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(pick.offerID.map { "#\($0)" } ?? "\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                Menu {
                    ForEach(pick.cards.indices, id: \.self) { i in
                        if !pick.cards[i].isEmpty {
                            Button("\(i + 1). \(pick.cards[i]) · \(pick.stats(at: i + 1).label)") { review(i + 1) }
                        }
                    }
                    Divider()
                    Button("Exclude from list") { review(nil) }
                } label: {
                    Text(suggestion == nil ? title : "Choose a different card…")
                }
                .help((pick.name ?? suggestion?.name).map(model.library.itemHelp) ?? "Choose the item you took.")
            }
            if let suggestion {
                Text("Card \(suggestion.slot) · \(suggestion.name)").fontWeight(.medium)
                Text("\(pick.stats(at: suggestion.slot).label) · Offered at rank \(suggestion.rank + 1) in #\(suggestion.nextOffer)")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Confirm") { review(suggestion.slot) }
                    Button("Dismiss") { review(nil) }
                }.buttonStyle(.bordered)
            } else if let slot = pick.slot {
                Text("\(pick.stats(at: slot).label) · \(pick.source.rawValue.capitalized)")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.disabled(model.configurationLocked).padding(.vertical, 3)
    }

    private func useButton(_ title: String, _ selection: ItemHistory.Selection, empty: Bool) -> some View {
        let active = history.selection[hero.rawValue] == selection
        return Button(active ? "In use" : title) { model.selectHistory(selection) }
            .disabled(active || empty || model.configurationLocked)
    }
}
