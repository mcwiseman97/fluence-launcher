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
    case features, dock, system, updates, cleaner, uninstall
    var id: String { rawValue }
    var title: String {
        switch self {
        case .features: "Features"
        case .dock: "Dock"
        case .cleaner: "Cleaner"
        case .uninstall: "Uninstall"
        case .system: "System"
        case .updates: "Updates"
        }
    }
    var symbol: String {
        switch self {
        case .features: "slider.horizontal.3"
        case .dock: "dock.rectangle"
        case .cleaner: "sparkles"
        case .uninstall: "trash"
        case .system: "waveform.path.ecg"
        case .updates: "arrow.down.circle"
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
            if let update = AppUpdater.shared.pending { updateBanner(update) }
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
                case .updates: UpdatesTab()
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
        var parts = [(FDController.shared.isEnabled || FluenceDockController.shared.isEnabled) ? "Fluence Dock" : "macOS Dock"]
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
                            .overlay(alignment: .topTrailing) {
                                if item == .updates, UpdateService.shared.pendingCount > 0 {
                                    Circle().fill(Color.accentColor).frame(width: 8, height: 8).offset(x: 5, y: -3)
                                }
                            }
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

    /// The daily check found a new version of Fluence: one click shows it in Sparkle's window.
    private func updateBanner(_ update: AppUpdater.Pending) -> some View {
        Button {
            close()
            AppUpdater.shared.checkForUpdates()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Fluence \(update.version) is available").font(.system(size: 13, weight: .semibold))
                    Text(update.downloaded ? "Downloaded. Install and relaunch" : "See what's new and install it")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Fluence \(update.version) is available. Show the update.")
        .accessibilityIdentifier("menubar-update-banner")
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

/// One on/off row on the Features page. `rare` rows fold away under "More" until searched for.
private struct FeatureSwitch: Identifiable {
    let id: String
    let symbol: String
    let title: String
    var keywords: [String] = []
    var rare = false
    let row: () -> AnyView

    func matches(_ needle: String) -> Bool {
        title.localizedCaseInsensitiveContains(needle) || keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

/// A switch stored in UserDefaults under `key`, followed by whatever the owning service needs to hear about it.
private struct DefaultsSwitchRow: View {
    let symbol: String
    let title: String
    let id: String
    @AppStorage private var isOn: Bool
    let changed: (() -> Void)?

    init(symbol: String, title: String, id: String, key: String, default fallback: Bool, changed: (() -> Void)? = nil) {
        self.symbol = symbol; self.title = title; self.id = id; self.changed = changed
        _isOn = AppStorage(wrappedValue: fallback, key)
    }

    var body: some View {
        FeatureRowChrome(symbol: symbol, title: title, id: id, isOn: $isOn)
            .onChange(of: isOn) { _, _ in changed?() }
    }
}

private struct FeatureRowChrome: View {
    let symbol: String
    let title: String
    let id: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct NotchSwitchRow: View {
    @State private var prefs = NotchPreferences.shared
    var body: some View {
        FeatureRowChrome(symbol: "rectangle.topthird.inset.filled", title: "Fluence Notch", id: "menubar-switch-notch",
                         isOn: Binding(get: { prefs.data.enabled }, set: { prefs.data.enabled = $0 }))
    }
}

private struct BarberSwitchRow: View {
    @State private var barber = BarberService.shared
    var body: some View {
        VStack(spacing: 0) {
            FeatureRowChrome(symbol: "scissors", title: "Hide menu bar icons (Barber)", id: "menubar-switch-barber",
                             isOn: Binding(get: { barber.enabled }, set: { barber.enabled = $0 }))
            // The way back to every hidden icon, even if the chevron is out of reach.
            if barber.enabled {
                HStack(spacing: 8) {
                    Button("Show all icons now") { barber.showAllNow() }
                        .accessibilityIdentifier("menubar-barber-show-all")
                    Button("Hidden icons…") { barber.showHiddenIconsMenu() }
                        .accessibilityIdentifier("menubar-barber-hidden")
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
    }
}

private struct SmoothScrollSwitchRow: View {
    @State private var scroll = SmoothScroll.shared
    var body: some View {
        FeatureRowChrome(symbol: "computermouse", title: "Smooth mouse-wheel scrolling", id: "menubar-switch-smoothscroll",
                         isOn: Binding(get: { scroll.enabled }, set: { scroll.enabled = $0 }))
    }
}

private struct KeySoundsSwitchRow: View {
    @State private var sounds = KeySounds.shared
    var body: some View {
        VStack(spacing: 0) {
            FeatureRowChrome(symbol: "keyboard", title: "Mechanical keyboard sounds", id: "menubar-switch-keysounds",
                             isOn: Binding(get: { sounds.enabled }, set: { sounds.enabled = $0 }))
            if sounds.enabled {
                if sounds.needsPermission {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Key sounds need Accessibility access to hear your keys. Allow Fluence Launcher in System Settings → Privacy & Security → Accessibility; this turns on by itself once it is allowed.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Accessibility settings…") { sounds.requestPermission() }
                            .controlSize(.small)
                            .accessibilityIdentifier("menubar-keysounds-allow")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 10)
                } else if sounds.failed {
                    Text("The sound files could not be loaded.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.bottom, 10)
                } else {
                    controls
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("Switch").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker("Switch", selection: Binding(get: { sounds.profile }, set: { sounds.profile = $0 })) {
                    ForEach(KeySounds.profiles) { profile in
                        Text("\(profile.name) · \(profile.blurb)").tag(profile.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("menubar-keysounds-profile")
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                Slider(value: Binding(get: { sounds.volume }, set: { sounds.volume = $0 }), in: 0...1) { editing in
                    if !editing { sounds.preview() }
                }
                .controlSize(.small)
                .accessibilityLabel("Key sound volume")
                .accessibilityIdentifier("menubar-keysounds-volume")
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                Toggle("Key release", isOn: Binding(get: { sounds.release }, set: { sounds.release = $0 }))
                    .accessibilityIdentifier("menubar-keysounds-release")
                Toggle("Natural variation", isOn: Binding(get: { sounds.variety }, set: { sounds.variety = $0 }))
                    .accessibilityIdentifier("menubar-keysounds-variety")
                Spacer(minLength: 0)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .font(.system(size: 12))
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

/// The menu bar switch drives the new Fluence Dock (the earlier dock is retired and never runs beside it).
private struct FluenceDockSwitchRow: View {
    var body: some View {
        let on = Binding(get: { FDStore.shared.s.enabled }, set: { FDController.shared.setEnabled($0) })
        FeatureRowChrome(symbol: "dock.arrow.up.rectangle", title: "Fluence Dock", id: "menubar-switch-fluencedock", isOn: on)
    }
}

private struct ToolSwitchRow: View {
    let tool: LauncherTool
    let id: String
    @State private var settings = ToolSettings.shared
    var body: some View {
        FeatureRowChrome(symbol: tool.symbol, title: tool.title, id: id,
                         isOn: Binding(get: { settings.isEnabled(tool) }, set: { settings.setEnabled(tool, $0) }))
    }
}

private struct FeaturesTab: View {
    @Binding var query: String
    let openTool: (String) -> Void
    @FocusState private var searchFocused: Bool
    /// Folded away every time the panel opens.
    @State private var moreOpen = false
    @Environment(\.openSettingsPane) private var openSettingsPane

    /// Tools people switch on and off now and then keep their place; the rest fold under "More".
    private static let everyday: Set<String> = [
        "clipboard", "snippets", "notes", "side-notes", "windows", "screenshot", "text-grab", "shelf", "hop", "jarvis", "ask-ai", "reminders", "timers",
    ]

    private var toolSwitches: [FeatureSwitch] {
        ToolRegistry.tools.filter(\.hasSettingsPage).map { tool in
            // Keep Awake's own card carries the "menubar-toggle-caffeine" id.
            let id = tool.id == "caffeine" ? "menubar-toggle-caffeine-tool" : "menubar-toggle-" + tool.id
            return FeatureSwitch(id: "tool-" + tool.id, symbol: tool.symbol, title: tool.title, keywords: tool.keywords,
                                 rare: !Self.everyday.contains(tool.id)) { AnyView(ToolSwitchRow(tool: tool, id: id)) }
        }
    }

    /// Switches for things that work on the whole Mac rather than inside the launcher.
    private var systemSwitches: [FeatureSwitch] {
        [
            FeatureSwitch(id: "gestures", symbol: "scribble.variable", title: "Draw gestures while holding ⌘",
                          keywords: ["shape", "command key"]) {
                AnyView(DefaultsSwitchRow(symbol: "scribble.variable", title: "Draw gestures while holding ⌘", id: "menubar-switch-gestures",
                                          key: GestureStore.enabledKey, default: true) { GestureService.shared.apply() })
            },
            FeatureSwitch(id: "commandtab", symbol: "square.on.square", title: "Window switcher on ⌘Tab",
                          keywords: ["command tab", "app switcher"]) {
                AnyView(DefaultsSwitchRow(symbol: "square.on.square", title: "Window switcher on ⌘Tab", id: "menubar-switch-commandtab",
                                          key: CommandTabService.enabledKey, default: true) { CommandTabService.shared.apply() })
            },
            FeatureSwitch(id: "notch", symbol: "rectangle.topthird.inset.filled", title: "Fluence Notch",
                          keywords: ["notch", "media", "calendar", "live activities"]) { AnyView(NotchSwitchRow()) },
            FeatureSwitch(id: "key-sounds", symbol: "keyboard", title: "Mechanical keyboard sounds",
                          keywords: ["klack", "typing", "click", "clack", "switch", "sound", "keyboard"]) { AnyView(KeySoundsSwitchRow()) },
            FeatureSwitch(id: "fluence-dock", symbol: "dock.arrow.up.rectangle", title: "Fluence Dock",
                          keywords: ["dock", "macos dock"]) { AnyView(FluenceDockSwitchRow()) },
            FeatureSwitch(id: "barber", symbol: "scissors", title: "Hide menu bar icons (Barber)",
                          keywords: ["barber", "bartender", "chevron", "menu bar"]) { AnyView(BarberSwitchRow()) },
            FeatureSwitch(id: "swipe-pad", symbol: "hand.draw", title: "Swipe to type on the trackpad",
                          keywords: ["swipe pad", "swipe typing", "keyboard"]) {
                AnyView(DefaultsSwitchRow(symbol: "hand.draw", title: "Swipe to type on the trackpad", id: "menubar-switch-swipepad",
                                          key: SwipePadService.enabledKey, default: false))
            },
            // Rarely changed once set up.
            FeatureSwitch(id: "radial", symbol: "circle.hexagongrid", title: "Radial menu", keywords: ["ring", "pie menu", "four finger", "flick"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "circle.hexagongrid", title: "Radial menu", id: "menubar-switch-radial",
                                          key: RadialModel.enabledKey, default: true))
            },
            FeatureSwitch(id: "hop-chord", symbol: "command", title: "Start Hop with both ⌘ keys", keywords: ["hop", "chord", "click by typing"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "command", title: "Start Hop with both ⌘ keys", id: "menubar-switch-hop-chord",
                                          key: HopChord.enabledKey, default: true) { HopChord.shared.apply() })
            },
            FeatureSwitch(id: "hyper", symbol: "capslock", title: "Hyper key", keywords: ["caps lock", "hyper"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "capslock", title: "Hyper key", id: "menubar-switch-hyper",
                                          key: HyperKeyService.enabledKey, default: false) { HyperKeyService.shared.apply() })
            },
            FeatureSwitch(id: "edges", symbol: "slider.horizontal.below.rectangle", title: "Trackpad edge sliders", keywords: ["volume", "brightness", "slider"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "slider.horizontal.below.rectangle", title: "Trackpad edge sliders", id: "menubar-switch-edges",
                                          key: EdgeSliderService.enabledKey, default: true) { EdgeSliderService.shared.apply() })
            },
            FeatureSwitch(id: "smooth-scroll", symbol: "computermouse", title: "Smooth mouse-wheel scrolling", keywords: ["mouse wheel", "scrolling"], rare: true) {
                AnyView(SmoothScrollSwitchRow())
            },
            FeatureSwitch(id: "drag-snap", symbol: "rectangle.lefthalf.inset.filled.arrow.left", title: "Drag a window to snap it", keywords: ["snap", "edge", "corner"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "rectangle.lefthalf.inset.filled.arrow.left", title: "Drag a window to snap it", id: "menubar-switch-dragsnap",
                                          key: DragSnap.enabledKey, default: false) { DragSnap.shared.sync() })
            },
            FeatureSwitch(id: "title-swipe", symbol: "hand.point.up.left", title: "Swipe on a title bar to snap", keywords: ["window", "snap", "trackpad"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "hand.point.up.left", title: "Swipe on a title bar to snap", id: "menubar-switch-titleswipe",
                                          key: TitleBarSwipe.enabledKey, default: true) { TitleBarSwipe.shared.sync() })
            },
            FeatureSwitch(id: "green-button", symbol: "arrow.up.left.and.arrow.down.right", title: "Green button maximizes", keywords: ["full screen", "zoom", "window"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "arrow.up.left.and.arrow.down.right", title: "Green button maximizes", id: "menubar-switch-greenbutton",
                                          key: GreenButtonMaximize.enabledKey, default: true) { GreenButtonMaximize.shared.sync() })
            },
            FeatureSwitch(id: "finder-cut", symbol: "scissors.badge.ellipsis", title: "Cut & paste files in Finder", keywords: ["move files", "cut"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "scissors.badge.ellipsis", title: "Cut & paste files in Finder", id: "menubar-switch-findercut",
                                          key: FinderCutPaste.enabledKey, default: true) { FinderCutPaste.shared.sync() })
            },
            FeatureSwitch(id: "quit-on-close", symbol: "xmark.rectangle", title: "Quit apps when their last window closes", keywords: ["last window", "close"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "xmark.rectangle", title: "Quit apps when their last window closes", id: "menubar-switch-quitonclose",
                                          key: QuitOnLastWindow.enabledKey, default: false) { QuitOnLastWindow.shared.sync() })
            },
            FeatureSwitch(id: "dmg-install", symbol: "externaldrive.badge.checkmark", title: "Install apps from disk images", keywords: ["dmg", "installer", "disk image", "eject"], rare: true) {
                AnyView(DefaultsSwitchRow(symbol: "externaldrive.badge.checkmark", title: "Install apps from disk images", id: "menubar-switch-dmginstall",
                                          key: DMGAutoInstall.enabledKey, default: true) { DMGAutoInstall.shared.sync() })
            },
        ]
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 12) {
            searchField
            quickActions
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if searching { searchResults } else { browse }
                }
            }
            .scrollIndicators(.hidden)
        }
        .onAppear { searchFocused = false }
    }

    // MARK: Pieces

    private var searchField: some View {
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
    }

    private var quickActions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                quick("Clipboard", symbol: "doc.on.clipboard", id: "clipboard")
                quick("Snippets", symbol: "text.badge.plus", id: "snippets")
                quick("Text Grab", symbol: "text.viewfinder", id: "text-grab")
            }
            HStack(spacing: 8) {
                quick("Capture", symbol: "viewfinder", id: "screenshot-area")
                quick("To Phone", symbol: "iphone.and.arrow.forward", id: "screenshot-phone")
                quick("Windows", symbol: "square.on.square", id: "window-switcher")
                quick("Notes", symbol: "sidebar.right", id: "side-notes")
            }
        }
    }

    /// The page as it opens: Keep Awake, what gets switched on and off often, then everything else folded away.
    @ViewBuilder
    private var browse: some View {
        CaffeineMenuSection()
        let system = systemSwitches
        heading("SWITCHES")
        card(system.filter { !$0.rare })
        KeyboardCleaningCard()
        heading("FEATURES")
        card(toolSwitches.filter { !$0.rare })
        moreHeader
        if moreOpen {
            let rareSystem = system.filter(\.rare)
            let rareTools = toolSwitches.filter(\.rare)
            heading("MAC TWEAKS")
            card(rareSystem)
            heading("OTHER FEATURES")
            card(rareTools)
            Button { openSettingsPane("general") } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape").font(.system(size: 12, weight: .medium))
                    Text("Every option is in Settings").font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menubar-more-settings")
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let found = (systemSwitches + toolSwitches).filter { $0.matches(needle) }
        if found.isEmpty {
            Text("No feature matches \u{201C}\(needle)\u{201D}.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
        } else {
            card(found)
        }
    }

    private var moreHeader: some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { moreOpen.toggle() }
        } label: {
            HStack(spacing: 8) {
                Text("MORE").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text("Rarely changed — tweaks and less-used tools").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(moreOpen ? 90 : 0))
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("menubar-more")
        .accessibilityLabel("More: rarely changed switches")
        .accessibilityValue(moreOpen ? "expanded" : "collapsed")
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6)
    }

    private func card(_ items: [FeatureSwitch]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().opacity(0.2).padding(.leading, 48) }
                item.row()
            }
        }
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
