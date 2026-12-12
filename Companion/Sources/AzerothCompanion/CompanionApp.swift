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
        if arguments.first == "--inspect-game" {
            Task { @MainActor in
                do {
                    let window = try await GameWindow.connect()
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
                            print("Live gameplay HUD recognized.")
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
                    Text(model.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                }
                .toolbar {
                    ToolbarItemGroup {
                        Button("Open Screenshot", systemImage: "photo") { openScreenshot() }
                            .disabled(model.busy)
                        Button("Open Log", systemImage: "doc.text") { model.openLog() }
                        Button("macOS Permissions", systemImage: "lock.shield") { model.permission() }
                        if model.busy {
                            Button("Stop", systemImage: "stop.fill") { model.stop() }
                                .keyboardShortcut(.escape, modifiers: [.command, .shift])
                        } else {
                            Button("Start Bot", systemImage: "play.fill") { model.startRun() }
                                .disabled(model.selectedSpells.count != 6)
                        }
                    }
                }
            }
            .frame(minWidth: 780, minHeight: 560)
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
                    Spacer()
                    Button("Scan current class") { model.refreshSpells(currentClassOnly: true) }
                    Button("Scan all classes") { model.refreshSpells() }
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
            }.padding(22).disabled(model.busy)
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
                    Picker("Obstacle recovery", selection: $model.obstacleRecovery) {
                        ForEach(ObstacleRecovery.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                }
                if mode == .circle || (mode == .forward && recovery != .off) {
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
                            if mode == .circle {
                                Stepper(value: $model.circleTurnMilliseconds, in: Circle.turnRange, step: 50) {
                                    let seconds = Double(model.circleTurnMilliseconds) / 1_000
                                    Text("Turn every \(seconds, format: .number.precision(.fractionLength(2))) seconds")
                                }
                            }
                            Button("Capture minimap") { model.previewMinimap() }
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
                HStack(spacing: 20) {
                    Toggle("Press Esc at low health", isOn: $model.pauseAtLowHealth)
                    Stepper("Health threshold \(model.healthThreshold)%", value: $model.healthThreshold, in: 1...100)
                        .fixedSize().disabled(!model.pauseAtLowHealth)
                }
            }.padding(22).disabled(model.busy)
        }
    }

    private var classPicker: some View {
        Picker("Class", selection: $model.library.hero) {
            ForEach(HeroClass.allCases) { Text($0.rawValue).tag($0) }
        }.fixedSize().disabled(model.busy)
    }

    private var codex: some View {
        let hero = model.library.hero
        let groups = ["Rings", "Trinkets", "Amulets", hero.rawValue] + HeroClass.allCases.filter { $0 != hero }.map(\.rawValue)
        let selected = model.library.items.first { $0.id == model.selectedItem }
        let favorites = model.library.favoriteItems(for: hero)
        let favoriteIDs = Set(favorites.map(\.id))
        let slots = model.library.itemSlots(for: hero)
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Item Codex").font(.title2.bold())
                classPicker
                Spacer()
                Button("Refresh from game") { model.refreshItems() }.disabled(model.busy)
            }
            Toggle("Prefer new items", isOn: $model.preferNewItems)
                .disabled(model.busy)
                .help("Give favorites that fill an empty slot priority over upgrades. Compare those favorites by rarity, then list order.")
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
                                    }.tag(entry.id)
                                }
                            }
                        }
                    }.frame(minWidth: 230, idealWidth: 285)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Treasure priority").font(.headline)
                            .help("Higher rarity wins among eligible favorites. List order breaks ties.")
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
                                        }.disabled(model.busy)
                                    }
                                    Text(entry.details.joined(separator: "\n")).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.frame(minWidth: 230, maxWidth: .infinity, alignment: .leading)
                }
            }
        }.padding(22)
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
                        }.buttonStyle(.plain).help(entry.title)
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
        }.help(label).disabled(model.busy || !favorites.indices.contains(target))
    }

    private func reward(_ kind: RewardKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(kind.rawValue).font(.title2.bold())
                if kind == .spell {
                    Toggle("Prefer new favorite spells", isOn: $model.preferNewSpells)
                        .disabled(model.busy)
                        .help("Learn a new favorite before upgrading a known favorite, even if the upgrade has higher rarity.")
                } else {
                    Toggle("Let the bot replace worn amulets with Legendary amulets", isOn: $model.autoReplaceLegendaryAmulets)
                        .disabled(model.busy)
                        .help("Use your treasure rules for Legendary amulet replacements. Leave this off to choose in the game.")
                }
                if let reward = model.reward, reward.kind == kind {
                    Text(model.feedback).font(.headline)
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
                                if let replaces = offer.replaces { Text("Replaces \(replaces)").font(.callout) }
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
                    .disabled(model.busy)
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
