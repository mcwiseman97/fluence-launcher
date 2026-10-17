import AppKit
import FluenceApps
import SwiftUI
import UniformTypeIdentifiers

/// The dashboard: an app and folder launcher, quick toggles, four widget slots, Shortcuts and Scenes, all set per
/// profile.
struct NotchHomeView: View {
    private let profiles = NotchProfileStore.shared

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            NotchLauncherCard()
                .frame(width: 298)
            VStack(spacing: 10) {
                NotchTogglesCard()
                    .frame(height: 74)
                NotchWidgetSlots()
                    .frame(height: 86)
                NotchActionsCard()
            }
        }
    }
}

// MARK: - Launcher

private struct NotchLauncherCard: View {
    private let profiles = NotchProfileStore.shared
    private let services = NotchController.shared.services
    @State private var page = 0
    @State private var revision = 0

    private struct Item: Identifiable, Hashable {
        let path: String
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path) }
        var name: String { FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "") }
        var isApp: Bool { path.hasSuffix(".app") }
    }

    private var pinned: [Item] { profiles.active.launcherItems.filter { FileManager.default.fileExists(atPath: $0) }.map(Item.init) }

    private var items: [Item] {
        let chosen = pinned
        if !chosen.isEmpty { return chosen }
        let frequent = services.apps.notchFrequentApps(limit: 12).map { Item(path: $0.url.path) }
        if !frequent.isEmpty { return frequent }
        // Nothing launched from Fluence yet: the apps that are open now.
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { $0.bundleURL?.path }.prefix(12).map(Item.init)
    }

    var body: some View {
        let layout = profiles.active.launcherLayout
        NotchCard() {
            VStack(alignment: .leading, spacing: 8) {
                NotchHeading(pinned.isEmpty ? "Suggested Apps" : "Launcher", trailing: AnyView(controls(layout)))
                if items.isEmpty {
                    Text("Add apps and folders with +.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch layout {
                    case .icons: iconGrid(items)
                    case .list: list(items)
                    case .paged: paged(items)
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in add([url]) }
                }
            }
            return true
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-launcher")
    }

    private func controls(_ layout: NotchLauncherLayout) -> some View {
        HStack(spacing: 4) {
            ForEach(NotchLauncherLayout.allCases) { option in
                Button {
                    profiles.updateActive { $0.launcherLayout = option }
                    page = 0
                } label: {
                    Image(systemName: option == .icons ? "square.grid.3x3.fill" : option == .list ? "list.bullet" : "rectangle.split.3x1.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(layout == option ? Color.primary : Color.primary.opacity(0.4))
                        .frame(width: 18, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option == .icons ? String(localized: "Icons") : option == .list ? String(localized: "List") : String(localized: "Pages"))
                .accessibilityLabel(option == .icons ? String(localized: "Icons") : option == .list ? String(localized: "List") : String(localized: "Pages"))
                .accessibilityIdentifier("notch-launcher-layout-" + option.rawValue)
            }
            Button(action: choose) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Add Apps or Folders"))
            .accessibilityLabel(String(localized: "Add Apps or Folders"))
            .accessibilityIdentifier("notch-launcher-add")
        }
    }

    private func iconGrid(_ items: [Item]) -> some View {
        ScrollView(.vertical) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 4), spacing: 8) {
                ForEach(items) { item in tile(item) }
            }
        }
        .scrollIndicators(.never)
    }

    private func list(_ items: [Item]) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 2) {
                ForEach(items) { item in
                    Button { open(item) } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(width: 20, height: 20)
                            Text(item.name).font(.system(size: 12.5)).lineLimit(1)
                            Spacer()
                            Image(systemName: item.isApp ? "arrow.up.forward.app" : "folder").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.35))
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchRowStyle())
                    .contextMenu { menu(for: item) }
                    .accessibilityLabel(item.name)
                    .accessibilityIdentifier("notch-launcher-item-" + item.name)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func paged(_ items: [Item]) -> some View {
        let perPage = 8
        let pages = max(Int(ceil(Double(items.count) / Double(perPage))), 1)
        let current = min(page, pages - 1)
        let slice = Array(items.dropFirst(current * perPage).prefix(perPage))
        return VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 4), spacing: 6) {
                ForEach(slice) { item in tile(item) }
            }
            .id(current)
            .transition(.push(from: .trailing))
            .frame(maxHeight: .infinity, alignment: .top)
            HStack(spacing: 6) {
                Button { withAnimation(.smooth) { page = max(current - 1, 0) } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).disabled(current == 0).accessibilityLabel(String(localized: "Previous Page"))
                ForEach(0..<pages, id: \.self) { index in
                    Circle().fill(.primary.opacity(index == current ? 0.9 : 0.25)).frame(width: 5, height: 5)
                }
                Button { withAnimation(.smooth) { page = min(current + 1, pages - 1) } } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain).disabled(current >= pages - 1).accessibilityLabel(String(localized: "Next Page"))
                    .accessibilityIdentifier("notch-launcher-next-page")
            }
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.primary.opacity(0.7))
        }
    }

    private func tile(_ item: Item) -> some View {
        Button { open(item) } label: {
            VStack(spacing: 3) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().aspectRatio(contentMode: .fit).frame(width: 36, height: 36)
                Text(item.name).font(.system(size: 10)).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary.opacity(0.85))
            }
            .frame(width: 64, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchRowStyle())
        .contextMenu { menu(for: item) }
        .help(item.name)
        .accessibilityLabel(item.name)
        .accessibilityIdentifier("notch-launcher-item-" + item.name)
    }

    @ViewBuilder
    private func menu(for item: Item) -> some View {
        Button(String(localized: "Open")) { open(item) }
        Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        if profiles.active.launcherItems.contains(item.path) {
            Button(String(localized: "Move Earlier")) { move(item, by: -1) }
            Button(String(localized: "Move Later")) { move(item, by: 1) }
            Divider()
            Button(String(localized: "Remove from Launcher"), role: .destructive) {
                profiles.updateActive { $0.launcherItems.removeAll { $0 == item.path } }
            }
        } else {
            Button(String(localized: "Pin to Launcher")) { add([item.url]) }
        }
    }

    private func open(_ item: Item) {
        if item.isApp {
            AppDelegate.shared?.usage.recordLaunch(id: "app:" + item.path, query: "")
            NSWorkspace.shared.openApplication(at: item.url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(item.url)
        }
        NotchController.shared.collapse()
    }

    private func move(_ item: Item, by offset: Int) {
        profiles.updateActive { profile in
            guard let index = profile.launcherItems.firstIndex(of: item.path), profile.launcherItems.indices.contains(index + offset) else { return }
            profile.launcherItems.swapAt(index, index + offset)
        }
    }

    private func add(_ urls: [URL]) {
        let paths = urls.map(\.standardizedFileURL.path).filter { FileManager.default.fileExists(atPath: $0) }
        profiles.updateActive { profile in
            for path in paths where !profile.launcherItems.contains(path) { profile.launcherItems.append(path) }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose apps and folders for the notch launcher.")
        NotchController.shared.holdCount += 1
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { add(panel.urls) }
        NotchController.shared.holdCount -= 1
    }
}

/// Highlights a row or tile under the pointer.
struct NotchRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        NotchRowBody(configuration: configuration)
    }

    private struct NotchRowBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : 0)))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Quick toggles

private struct NotchTogglesCard: View {
    private let profiles = NotchProfileStore.shared
    private let caffeine = CaffeineService.shared
    private let lofi = LofiPlayer.shared
    private let focus = FocusBridge.shared
    private let bluetooth = BluetoothPower.shared
    @State private var darkMode = NotchSystemToggles.isDarkMode
    @State private var muted = HAL.isOutputMuted() ?? false
    @State private var desktopHidden = NotchSystemToggles.desktopIconsHidden

    var body: some View {
        NotchCard() {
            HStack(spacing: 6) {
                ForEach(profiles.active.quickToggles) { toggle in
                    NotchToggleButton(toggle: toggle, isOn: isOn(toggle)) { flip(toggle) }
                }
                if profiles.active.quickToggles.isEmpty {
                    Text("Choose toggles in Settings › Fluence Notch.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                    Spacer(minLength: 0)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .onAppear(perform: refresh)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-toggles")
    }

    private func refresh() {
        darkMode = NotchSystemToggles.isDarkMode
        muted = HAL.isOutputMuted() ?? false
        desktopHidden = NotchSystemToggles.desktopIconsHidden
        bluetooth.refresh()
    }

    private func isOn(_ toggle: NotchQuickToggle) -> Bool {
        switch toggle {
        case .keepAwake: caffeine.isActive
        case .darkMode: darkMode
        case .focus: focus.reasons.contains(.manual)
        case .mute: muted
        case .lofi: lofi.isPlaying
        case .desktopIcons: desktopHidden
        case .bluetooth: bluetooth.isOn ?? false
        }
    }

    private func flip(_ toggle: NotchQuickToggle) {
        switch toggle {
        case .keepAwake: caffeine.isActive ? caffeine.stop() : caffeine.start(for: nil)
        case .darkMode:
            darkMode.toggle()
            NotchSystemToggles.setDarkMode(darkMode)
        case .focus: focus.toggleManual()
        case .mute: if HAL.setOutputMuted(!muted) { muted.toggle() }
        case .lofi: lofi.togglePlay()
        case .desktopIcons:
            desktopHidden.toggle()
            NotchSystemToggles.setDesktopIconsHidden(desktopHidden)
        case .bluetooth: bluetooth.set(!(bluetooth.isOn ?? false))
        }
    }
}

struct NotchToggleButton: View {
    let toggle: NotchQuickToggle
    let isOn: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: toggle.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isOn ? scheme.notchInverse : Color.primary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(isOn ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.primary.opacity(0.09))))
                    .contentTransition(.symbolEffect(.replace))
                Text(toggle.title).font(.system(size: 9.5, weight: .medium)).lineLimit(1).foregroundStyle(.primary.opacity(0.75))
            }
            .frame(minWidth: 52, maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle())
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isOn)
        .accessibilityLabel(toggle.title)
        .accessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("notch-toggle-" + toggle.rawValue)
    }
}

/// System switches without a public API: they go through the same mechanisms the user would (System Events for
/// appearance, Finder's own setting for desktop icons).
@MainActor
enum NotchSystemToggles {
    static var isDarkMode: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }

    static func setDarkMode(_ dark: Bool) {
        run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark ? "true" : "false")"])
    }

    static var desktopIconsHidden: Bool {
        (CFPreferencesCopyAppValue("CreateDesktop" as CFString, "com.apple.finder" as CFString) as? Bool) == false
    }

    static func setDesktopIconsHidden(_ hidden: Bool) {
        CFPreferencesSetAppValue("CreateDesktop" as CFString, (!hidden) as CFBoolean, "com.apple.finder" as CFString)
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        // Finder reads the setting when it starts.
        run("/usr/bin/killall", ["Finder"])
    }

    private static func run(_ tool: String, _ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }
}

// MARK: - Widget slots

private struct NotchWidgetSlots: View {
    private let profiles = NotchProfileStore.shared
    private let controller = NotchController.shared

    var body: some View {
        let widgets = controller.services.widgets.notchWidgets
        HStack(spacing: 10) {
            ForEach(0..<4, id: \.self) { index in
                let id = profiles.active.widgetSlots[safe: index] ?? ""
                if let widget = widgets.first(where: { $0.id == id }) {
                    Button {
                        withAnimation(FluenceMotion.resize) { controller.openWidgetID = widget.id }
                    } label: {
                        VStack(spacing: 2) {
                            widget.tile().dockTileFrame(50)
                            Text(widget.title).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.primary.opacity(0.55)).lineLimit(1)
                                .minimumScaleFactor(0.8).padding(.horizontal, 4)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.07)))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(NotchPressStyle())
                    .contextMenu { picker(index, widgets: widgets) }
                    .accessibilityLabel(widget.title)
                    .accessibilityIdentifier("notch-slot-\(index)")
                } else {
                    Menu { picker(index, widgets: widgets) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                            Text("Add Widget").font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(.primary.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(String(localized: "Add Widget"))
                    .accessibilityIdentifier("notch-slot-\(index)")
                }
            }
        }
    }

    @ViewBuilder
    private func picker(_ index: Int, widgets: [DockWidget]) -> some View {
        ForEach(widgets, id: \.id) { widget in
            Button { set(index, widget.id) } label: { Label(widget.title, systemImage: widget.symbol) }
        }
        Divider()
        Button(String(localized: "Empty Slot")) { set(index, "") }
    }

    private func set(_ index: Int, _ id: String) {
        profiles.updateActive { profile in
            if profile.widgetSlots.indices.contains(index) { profile.widgetSlots[index] = id }
        }
    }
}

// MARK: - Shortcuts and Scenes

private struct NotchActionsCard: View {
    private let profiles = NotchProfileStore.shared
    private let services = NotchController.shared.services
    @State private var running: String?
    @State private var result: String?

    var body: some View {
        NotchCard() {
            VStack(alignment: .leading, spacing: 7) {
                NotchHeading("Shortcuts & Scenes", trailing: AnyView(addMenu))
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(profiles.active.shortcuts, id: \.self) { name in
                            NotchPillButton(title: name, symbol: running == name ? "hourglass" : "bolt.fill", tint: .pink, identifier: "notch-shortcut-" + name) {
                                run(name)
                            }
                            .contextMenu {
                                Button(String(localized: "Remove"), role: .destructive) { profiles.updateActive { $0.shortcuts.removeAll { $0 == name } } }
                            }
                        }
                        ForEach(services.scenes.notchScenes) { scene in
                            NotchPillButton(title: scene.name, symbol: scene.symbol, tint: .teal, identifier: "notch-scene-" + scene.name) {
                                services.scenes.notchLaunch(scene.id)
                                NotchActivityCenter.shared.flash(symbol: scene.symbol, text: scene.name, tint: .teal)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                if profiles.active.shortcuts.isEmpty && services.scenes.notchScenes.isEmpty {
                    Text("Add a shortcut with +, or make a Scene in the Dock's Scenes widget.")
                        .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let result {
                    Text(result).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                }
            }
        }
        .onAppear { services.shortcuts.notchRefreshShortcuts() }
    }

    private var addMenu: some View {
        Menu {
            let names = services.shortcuts.notchShortcutNames.filter { !profiles.active.shortcuts.contains($0) }
            if names.isEmpty { Text(String(localized: "No other shortcuts")) }
            ForEach(names.prefix(60), id: \.self) { name in
                Button(name) { profiles.updateActive { $0.shortcuts.append(name) } }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 10, weight: .bold))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "Add Shortcut"))
        .accessibilityIdentifier("notch-add-shortcut")
    }

    private func run(_ name: String) {
        guard running == nil else { return }
        running = name
        result = nil
        Task {
            let outcome = await services.shortcuts.notchRunShortcut(name)
            running = nil
            result = outcome.ok ? (outcome.message.isEmpty ? String(localized: "Ran “\(name)”.") : outcome.message) : outcome.message
        }
    }
}
