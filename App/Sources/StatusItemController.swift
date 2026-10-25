import AppKit
import FluenceTools
import Observation

/// The menu bar icon. A left click opens the menu panel; a right click (or Control-click) toggles Caffeine, unless
/// that is switched off in Settings → Caffeine, in which case it opens the panel too.
@MainActor
final class StatusItemController: NSObject {
    /// The key keeps its old name so the saved choice still applies: it now means "the icon's secondary click toggles".
    static let leftClickTogglesKey = "menuBarLeftClickCaffeine"

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var appDelegate: AppDelegate?
    private var panel: MenuBarPanelController?
    /// What the button currently shows. `refresh()` runs on every defaults write, and rebuilding the symbol each time
    /// fills CoreUI's and CoreGraphics' glyph caches with entries that are never reused.
    private var shown = ""

    static var rightClickToggles: Bool {
        UserDefaults.standard.object(forKey: leftClickTogglesKey) as? Bool ?? true
    }

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        super.init()
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Fluence Launcher")
        item.behavior = []
        refresh()
        track()
        // Test runs: `--show-menubar-panel` opens the menu panel shortly after launch.
        if CommandLine.arguments.contains("--show-menubar-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.showMenu() }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Redraws whenever Caffeine turns on or off.
    private func track() {
        withObservationTracking {
            _ = CaffeineService.shared.isActive
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.track()
            }
        }
    }

    private func refresh() {
        let caffeine = CaffeineService.shared
        let symbol = caffeine.isActive ? caffeine.iconSymbol : MenuBarIcon.resolved(
            UserDefaults.standard.string(forKey: MenuBarIcon.storageKey) ?? MenuBarIcon.defaultSymbol)
        let signature = "\(symbol)|\(caffeine.isActive)|\(caffeine.isActive ? caffeine.iconColor.rawValue : "")|\(Self.rightClickToggles)"
        guard signature != shown else { return }
        shown = signature
        var image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Fluence Launcher")
        if caffeine.isActive {
            // Orange while Caffeine is on. A colored symbol can't be a template, so the system won't recolor it.
            if let color = caffeine.iconColor.nsColor {
                image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
                image?.isTemplate = false
            } else {
                image?.isTemplate = true
            }
        } else {
            image?.isTemplate = true
        }
        item.button?.image = image
        item.button?.toolTip = caffeine.isActive
            ? (Self.rightClickToggles ? "Caffeine is on. Click for the menu, right-click to turn it off." : "Caffeine is on. Click for the menu.")
            : (Self.rightClickToggles ? "Fluence Launcher. Click for the menu, right-click to keep your Mac awake." : "Fluence Launcher. Click for the menu.")
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isRightClick, Self.rightClickToggles {
            toggleCaffeine()
        } else {
            showMenu()
        }
    }

    private func toggleCaffeine() {
        let caffeine = CaffeineService.shared
        if caffeine.isActive { caffeine.stop() } else { caffeine.start(for: nil) }
        refresh()
    }

    /// Opens (or closes) the panel under the icon.
    private func showMenu() {
        guard let appDelegate, let button = item.button else { return }
        let panel = panel ?? MenuBarPanelController(appDelegate: appDelegate)
        self.panel = panel
        panel.toggle(below: button)
    }
}
