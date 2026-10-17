import AppKit
import ServiceManagement
import SwiftUI

/// The panel that drops from the menu bar icon: switches for every feature, the Dock bar, a few app options,
/// and the actions you reach for most (Settings, open the launcher, quit).
@MainActor
final class MenuBarPanelController {
    private var panel: DockPopoverPanel?
    private weak var appDelegate: AppDelegate?

    static let size = CGSize(width: 410, height: 700)

    init(appDelegate: AppDelegate) { self.appDelegate = appDelegate }

    var isShown: Bool { panel?.isVisible == true }

    func toggle(below button: NSStatusBarButton) {
        if isShown { close() } else { show(below: button) }
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(below button: NSStatusBarButton) {
        guard let window = button.window, let appDelegate else { return }
        let size = Self.size
        let root = MenuBarPanelView(
            close: { [weak self] in self?.close() },
            openSettings: { [weak self] in self?.close(); appDelegate.openSettings() },
            openLauncher: { [weak self] in self?.close(); appDelegate.showLauncher() },
            openTool: { [weak self] id in self?.close(); appDelegate.openTool(id) },
            quit: { NSApp.terminate(nil) }
        )
        let panel = DockPopoverPanel(size: size)
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.allowsTypingAssist = false
        panel.onClose = { [weak self] in self?.panel = nil }
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        host.layer?.backgroundColor = .clear
        panel.contentView = host

        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = window.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = anchor.minY - size.height - 6
        panel.setFrame(NSRect(x: x, y: max(y, visible.minY + 8), width: size.width, height: size.height), display: true)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        // The lists scroll; their bars are noise in a panel this size. Hidden once SwiftUI has built them.
        DispatchQueue.main.async { DockBarController.hideScrollers(in: host) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { DockBarController.hideScrollers(in: host) }
    }
}

// MARK: - Content

private enum MenuBarTab: String, CaseIterable, Identifiable {
    case features, dock, system, cleaner, uninstall
    var id: String { rawValue }
    var title: String {
        switch self {
        case .features: "Features"
        case .dock: "Dock"
        case .cleaner: "Cleaner"
        case .uninstall: "Uninstall"
        case .system: "System"
        }
    }
    var symbol: String {
        switch self {
        case .features: "slider.horizontal.3"
        case .dock: "dock.rectangle"
        case .cleaner: "sparkles"
        case .uninstall: "trash"
        case .system: "waveform.path.ecg"
        }
    }
}

struct MenuBarPanelView: View {
    let close: () -> Void
    let openSettings: () -> Void
    let openLauncher: () -> Void
    let openTool: (String) -> Void
    let quit: () -> Void

    @State private var tab = MenuBarTab.features
    @State private var query = ""

    var body: some View {
        VStack(spacing: 14) {
            header
            tabBar
            Group {
                switch tab {
                case .features: FeaturesTab(query: $query, openTool: openTool)
                        .environment(\.openSettingsPane, { pane in
                            SettingsNavigator.shared.request = pane
                            openSettings()
                        })
                case .dock: DockTab(close: close, openPane: { pane in
                        SettingsNavigator.shared.request = pane
                        openSettings()
                    })
                case .cleaner: CleanerTab()
                case .uninstall: UninstallTab()
                case .system: SystemTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .padding(16)
        // Scroll bars are noise in a panel this size; each tab's are hidden as it appears.
        .onChange(of: tab) {
            for delay in [0.02, 0.25] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    for window in NSApp.windows where window is DockPopoverPanel {
                        if let view = window.contentView { DockBarController.hideScrollers(in: view) }
                    }
                }
            }
        }
        .frame(width: MenuBarPanelController.size.width, height: MenuBarPanelController.size.height)
        .background { FrostedSurface(cornerRadius: 26) }
        .preferredColorScheme(.dark)
        .onAppear { BatteryModel.shared.start() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fluence Launcher menu")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "command")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Fluence Launcher").font(.title3.weight(.semibold))
                Text(statusLine).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("menubar-status")
            }
            Spacer(minLength: 0)
            Button {
                SettingsNavigator.shared.request = "performance"
                openSettings()
            } label: {
                MemoryMeter()
            }
            .buttonStyle(.plain)
            .help("See what each feature costs")
        }
        .padding(.horizontal, 4)
    }

    /// What is on right now, in a few words: which dock, whether the Mac is being kept awake, and the battery.
    private var statusLine: String {
        var parts = [FluenceDockController.shared.isEnabled ? "Fluence Dock" : "macOS Dock"]
        if CaffeineService.shared.isActive { parts.append("Awake") }
        let battery = BatteryModel.shared.reading
        if battery.present { parts.append("\(battery.percent)%\(battery.charging ? " charging" : "")") }
        return parts.joined(separator: " · ")
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(MenuBarTab.allCases) { item in
                Button { tab = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.system(size: 16, weight: .medium))
                        Text(item.title).font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(tab == item ? Color.white.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        if tab == item {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(tab == item ? .primary : .secondary)
                .accessibilityIdentifier("menubar-tab-" + item.rawValue)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            footerButton("Settings", symbol: "gearshape", id: "menubar-settings", action: openSettings)
            footerButton("Open Fluence", symbol: "command", id: "menubar-open", action: openLauncher)
            footerButton("Quit", symbol: "power", id: "menubar-quit", action: quit)
        }
    }

    private func footerButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// MARK: Features

private struct FeaturesTab: View {
    @Binding var query: String
    let openTool: (String) -> Void
    @State private var settings = ToolSettings.shared
    private let caffeine = CaffeineService.shared
    @FocusState private var searchFocused: Bool
    @AppStorage(GestureStore.enabledKey) private var gestures = true
    @AppStorage(CommandTabService.enabledKey) private var commandTab = true

    private var tools: [LauncherTool] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let shown = ToolRegistry.tools.filter(\.hasSettingsPage)
        guard !needle.isEmpty else { return shown }
        return shown.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || $0.keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a feature", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityIdentifier("menubar-search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                quick("Clipboard", symbol: "doc.on.clipboard", id: "clipboard")
                quick("Snippets", symbol: "text.badge.plus", id: "snippets")
                quick("Text Grab", symbol: "text.viewfinder", id: "text-grab")
            }
            HStack(spacing: 8) {
                quick("Capture", symbol: "viewfinder", id: "screenshot-area")
                quick("To Phone", symbol: "iphone.and.arrow.forward", id: "screenshot-phone")
                quick("Windows", symbol: "square.on.square", id: "window-switcher")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if query.isEmpty {
                        CaffeineMenuSection()
                        Text("SWITCHES").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.leading, 6)
                        VStack(spacing: 0) {
                            row(symbol: "scribble.variable", tint: .orange, title: "Draw gestures while holding ⌘",
                                id: "menubar-switch-gestures", isOn: $gestures)
                            Divider().opacity(0.2).padding(.leading, 48)
                            row(symbol: "square.on.square", tint: .gray, title: "Window switcher on ⌘Tab",
                                id: "menubar-switch-commandtab", isOn: $commandTab)
                        }
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onChange(of: gestures) { GestureService.shared.apply() }
                        .onChange(of: commandTab) { CommandTabService.shared.apply() }
                        KeyboardCleaningCard()
                    }
                    Text("FEATURES").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.leading, 6)
                    VStack(spacing: 0) {
                        ForEach(tools) { tool in
                            if tool.id != tools.first?.id { Divider().opacity(0.2).padding(.leading, 48) }
                            row(symbol: tool.symbol, tint: tool.tint, title: tool.title,
                                id: "menubar-toggle-" + tool.id,
                                isOn: Binding(
                                    get: { settings.isEnabled(tool) },
                                    set: { settings.setEnabled(tool, $0) }
                                ))
                        }
                    }
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if tools.isEmpty {
                        Text("No feature matches \u{201C}\(query)\u{201D}.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .onAppear { searchFocused = false }
    }

    private func quick(_ title: String, symbol: String, id: String) -> some View {
        Button { openTool(id) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("menubar-open-" + id)
    }

    private func row(symbol: String, tint: Color, title: String, id: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: Dock

/// The dock in use: the Fluence Dock with its profile and tiles, or the widget bar beside the macOS Dock.
private struct DockTab: View {
    let close: () -> Void
    let openPane: (String) -> Void
    @AppStorage(FluenceDockController.enabledKey) private var fluence = false
    @AppStorage(DockBarController.enabledKey) private var bar = false
    @State private var store = DockProfileStore.shared
    @State private var dock = FluenceDockController.shared
    @State private var refresh = 0
    private let controller = DockBarController.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                card {
                    HStack(spacing: 12) {
                        Image(systemName: "dock.arrow.up.rectangle").frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Use the Fluence Dock")
                            Text(fluence ? "The macOS Dock is hidden" : "The macOS Dock is showing").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Use the Fluence Dock", isOn: $fluence)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            .accessibilityIdentifier("menubar-fluence-dock")
                            .onChange(of: fluence) { _, _ in dock.apply() }
                    }
                    .padding(12)
                }
                if fluence { fluenceSection } else { barSection }
            }
        }
        .scrollIndicators(.hidden)
        .onAppear { dock.layoutForSettings() }
    }

    // MARK: Fluence Dock

    @ViewBuilder
    private var fluenceSection: some View {
        let displays = dock.connected
        heading(displays.count == 1 ? "PROFILE" : "PROFILE FOR EACH DISPLAY")
        card {
            VStack(spacing: 0) {
                ForEach(Array(displays.enumerated()), id: \.element.id) { index, display in
                    if index > 0 { Divider().opacity(0.25).padding(.leading, 40) }
                    HStack(spacing: 12) {
                        Image(systemName: "display").frame(width: 22).foregroundStyle(.secondary)
                        Text(display.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Picker("Profile for \(display.name)", selection: Binding(
                            get: { store.assignment(forDisplay: display.id) },
                            set: { store.assign($0, toDisplay: display.id) }
                        )) {
                            Text("Default (\(store.profile(store.defaultProfileID)?.name ?? "Dock"))").tag("")
                            ForEach(store.profiles) { Text($0.name).tag($0.id.uuidString) }
                            Divider()
                            Text("No Dock").tag(DockProfileStore.noDock)
                        }
                        .labelsHidden().controlSize(.small).fixedSize()
                        .accessibilityIdentifier("menubar-profile-" + display.id)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }
        }
        if let profile = displays.first.flatMap({ store.profile(forDisplay: $0.id) }) {
            HStack(spacing: 8) {
                action("Edit on the Dock", symbol: "square.and.pencil", id: "menubar-dock-edit") {
                    close()
                    dock.setEditing(profile.id)
                }
                action("Dock Settings", symbol: "gearshape", id: "menubar-dock-settings") { openPane("fluence-dock") }
            }
            heading("WIDGETS ON “\(profile.name.uppercased())”")
            card {
                let widgets = controller.allWidgets()
                VStack(spacing: 0) {
                    ForEach(Array(widgets.enumerated()), id: \.element.id) { index, widget in
                        if index > 0 { Divider().opacity(0.25).padding(.leading, 40) }
                        widgetRow(widget, isOn: Binding(
                            get: { store.profile(profile.id)?.allItems.contains { $0.kind == .widget && $0.ref == widget.id } ?? false },
                            set: { on in
                                store.update(profile.id) { profile in
                                    if on {
                                        if !profile.allItems.contains(where: { $0.kind == .widget && $0.ref == widget.id }) { profile.items.append(.widget(widget.id)) }
                                    } else {
                                        for index in profile.pages.indices { profile.pages[index].removeAll { $0.kind == .widget && $0.ref == widget.id } }
                                    }
                                }
                            }
                        ), id: "menubar-tile-" + widget.id)
                    }
                }
            }
            note("A widget switched on here goes at the end of the dock. Use Edit on the Dock to move it or make it wide.")
        } else {
            note("This display is set to have no dock.")
        }
    }

    // MARK: Widget bar beside the macOS Dock

    @ViewBuilder
    private var barSection: some View {
        card {
            HStack(spacing: 12) {
                Image(systemName: "dock.rectangle").frame(width: 22).foregroundStyle(.secondary)
                Text("Show widgets beside the macOS Dock")
                Spacer()
                Toggle("Show widgets beside the macOS Dock", isOn: $bar)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .accessibilityIdentifier("menubar-dockbar-enabled")
                    .onChange(of: bar) { _, _ in controller.apply() }
            }
            .padding(12)
        }
        heading("WIDGETS")
        card {
            let widgets = controller.allWidgets()
            VStack(spacing: 0) {
                ForEach(Array(widgets.enumerated()), id: \.element.id) { index, widget in
                    if index > 0 { Divider().opacity(0.25).padding(.leading, 40) }
                    widgetRow(widget, isOn: Binding(
                        get: { _ = refresh; return controller.isWidgetEnabled(widget.id) },
                        set: { controller.setWidget(widget.id, enabled: $0); refresh += 1 }
                    ), id: "menubar-widget-" + widget.id)
                    .opacity(bar ? 1 : 0.5)
                }
            }
        }
        note("Which side of the Dock each widget sits on is in Settings › Dock Bar.")
    }

    // MARK: Pieces

    private func widgetRow(_ widget: DockWidget, isOn: Binding<Bool>, id: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: widget.symbol).frame(width: 22).foregroundStyle(.secondary)
            Text(widget.title).lineLimit(1)
            Spacer(minLength: 8)
            Toggle(widget.title, isOn: isOn)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6).lineLimit(1)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
    }

    private func action(_ title: String, symbol: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
