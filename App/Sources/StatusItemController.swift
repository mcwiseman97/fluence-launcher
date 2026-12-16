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

    /// Redraws whenever Caffeine turns on or off, or a Fluence update starts or stops waiting.
    private func track() {
        withObservationTracking {
            _ = CaffeineService.shared.isActive
            _ = AppUpdater.shared.pending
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
        let update = AppUpdater.shared.pending
        let signature = "\(symbol)|\(caffeine.isActive)|\(caffeine.isActive ? caffeine.iconColor.rawValue : "")|\(Self.rightClickToggles)|\(update?.build ?? "")"
        guard signature != shown else { return }
        shown = signature
        var image = MenuBarIcon.image(symbol)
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
        if update != nil, let base = image { image = Self.withUpdateDot(base) }
        item.button?.image = image
        if let update {
            item.button?.toolTip = "Fluence \(update.version) is available. Click for the menu."
            return
        }
        item.button?.toolTip = caffeine.isActive
            ? (Self.rightClickToggles ? "Caffeine is on. Click for the menu, right-click to turn it off." : "Caffeine is on. Click for the menu.")
            : (Self.rightClickToggles ? "Fluence Launcher. Click for the menu, right-click to keep your Mac awake." : "Fluence Launcher. Click for the menu.")
    }

    /// The icon with a small accent dot in its top-right corner, drawn in the menu bar's own colors so it still reads
    /// as a template icon beside the dot.
    private static func withUpdateDot(_ base: NSImage) -> NSImage {
        let size = base.size
        let image = NSImage(size: size, flipped: false) { rect in
            let tint = base.isTemplate ? NSColor.labelColor : nil
            if let tint {
                let symbol = base.copy() as! NSImage
                symbol.lockFocus()
                tint.set()
                NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
                symbol.unlockFocus()
                symbol.draw(in: rect)
            } else {
                base.draw(in: rect)
            }
            let d = max(5, size.height * 0.34)
            let dot = NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)
            // A ring the color of the bar keeps the dot apart from the symbol under it.
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.2, dy: -1.2)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Fluence Launcher, update available"
        return image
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
