import AppKit
import ServiceManagement
import SwiftUI

/// The panel that drops from the menu bar icon: switches for every feature, the Dock bar, a few app options,
/// and the actions you reach for most (Settings, open the launcher, quit).
@MainActor
final class MenuBarPanelController {
    private var panel: DockPopoverPanel?
    private weak var appDelegate: AppDelegate?

    static let size = CGSize(width: 380, height: 590)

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
    case features, dock, app, uninstall
    var id: String { rawValue }
    var title: String {
        switch self {
        case .features: "Features"
        case .dock: "Dock Bar"
        case .app: "App"
        case .uninstall: "Uninstall"
        }
    }
    var symbol: String {
        switch self {
        case .features: "slider.horizontal.3"
        case .dock: "dock.rectangle"
        case .app: "square.grid.2x2"
        case .uninstall: "trash"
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
                case .dock: DockTab()
                case .app: AppTab(close: close)
                case .uninstall: UninstallTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .padding(16)
        .frame(width: MenuBarPanelController.size.width, height: MenuBarPanelController.size.height)
        .background { DockGlassSurface(cornerRadius: 26, blurRadius: 24, scrim: 0.5) }
        .preferredColorScheme(.dark)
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
                Text("Your Mac, at a glance.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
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

    private var tools: [LauncherTool] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return ToolRegistry.tools }
        return ToolRegistry.tools.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || $0.keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    private var showsCaffeine: Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || "keep awake caffeine".localizedCaseInsensitiveContains(needle)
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

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FEATURES").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.leading, 6)
                    VStack(spacing: 0) {
                        if showsCaffeine {
                            row(symbol: "cup.and.saucer.fill", tint: .brown, title: "Keep Mac Awake",
                                id: "menubar-toggle-caffeine",
                                isOn: Binding(
                                    get: { caffeine.isActive },
                                    set: { $0 ? caffeine.start(for: nil) : caffeine.stop() }
                                ))
                        }
                        ForEach(tools) { tool in
                            if showsCaffeine || tool.id != tools.first?.id { Divider().opacity(0.25).padding(.leading, 52) }
                            row(symbol: tool.symbol, tint: tool.tint, title: tool.title,
                                id: "menubar-toggle-" + tool.id,
                                isOn: Binding(
                                    get: { settings.isEnabled(tool) },
                                    set: { settings.setEnabled(tool, $0) }
                                ))
                        }
                    }
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if tools.isEmpty && !showsCaffeine {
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
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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

// MARK: Dock bar

private struct DockTab: View {
    @AppStorage(DockBarController.enabledKey) private var enabled = false
    @State private var refresh = 0
    private let controller = DockBarController.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                card {
                    HStack {
                        Label("Show the Dock bar", systemImage: "dock.rectangle")
                        Spacer()
                        Toggle("Show the Dock bar", isOn: $enabled)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            .accessibilityIdentifier("menubar-dockbar-enabled")
                            .onChange(of: enabled) { _, _ in controller.apply() }
                    }
                    .padding(12)
                }
                Text("WIDGETS").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6)
                card {
                    let widgets = controller.allWidgets()
                    VStack(spacing: 0) {
                        ForEach(Array(widgets.enumerated()), id: \.element.id) { index, widget in
                            if index > 0 { Divider().opacity(0.25).padding(.leading, 40) }
                            HStack(spacing: 12) {
                                Image(systemName: widget.symbol).frame(width: 22).foregroundStyle(.secondary)
                                Text(widget.title).lineLimit(1)
                                Spacer(minLength: 8)
                                Toggle(widget.title, isOn: Binding(
                                    get: { _ = refresh; return controller.isWidgetEnabled(widget.id) },
                                    set: { controller.setWidget(widget.id, enabled: $0); refresh += 1 }
                                ))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .accessibilityIdentifier("menubar-widget-" + widget.id)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .opacity(enabled ? 1 : 0.5)
                        }
                    }
                }
                Text("More widget options, such as which side of the Dock each one sits on, are in Settings → Dock Bar.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
        }
        .scrollIndicators(.hidden)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: App

private struct AppTab: View {
    let close: () -> Void
    @AppStorage(StatusItemController.leftClickTogglesKey) private var leftClickCaffeine = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 0) {
                    switchRow("Open at login", symbol: "power.circle", id: "menubar-login", isOn: Binding(
                        get: { launchAtLogin },
                        set: { enabled in
                            do {
                                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                                loginError = nil
                            } catch { loginError = error.localizedDescription }
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }))
                    Divider().opacity(0.25).padding(.leading, 40)
                    switchRow("Click the icon to toggle Caffeine", symbol: "cup.and.saucer", id: "menubar-leftclick",
                              isOn: $leftClickCaffeine)
                }
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red).padding(.horizontal, 6)
                }
                Text("Right-click the icon any time to open this panel.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
                Text("Fluence Launcher \(version)")
                    .font(.caption).foregroundStyle(.tertiary).padding(.horizontal, 6)
            }
        }
        .scrollIndicators(.hidden)
    }

    private func switchRow(_ title: String, symbol: String, id: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 22).foregroundStyle(.secondary)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}
