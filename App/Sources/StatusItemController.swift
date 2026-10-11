import AppKit
import FluenceTools
import Observation

/// The menu bar icon. A left click toggles Caffeine (unless switched off in Settings → Caffeine);
/// a right click, or a left click with that option off, opens the menu panel.
@MainActor
final class StatusItemController: NSObject {
    static let leftClickTogglesKey = "menuBarLeftClickCaffeine"

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private weak var appDelegate: AppDelegate?
    private var panel: MenuBarPanelController?

    static var leftClickToggles: Bool {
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
            ? "Caffeine is on. Click to turn it off, right-click for the menu."
            : "Fluence Launcher. Click to keep your Mac awake, right-click for the menu."
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isRightClick || !Self.leftClickToggles {
            showMenu()
        } else {
            toggleCaffeine()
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
