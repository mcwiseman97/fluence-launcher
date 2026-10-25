import AppKit
import FluenceTools
import SwiftUI

/// The Cheatsheet: one resizable window of everything the launcher can do and the keys and gestures that reach it.
/// It is its own window, not part of the launcher panel, and stays until its close button is pressed: no Escape, no
/// click elsewhere. The shortcut that opens it brings it forward again if it is already showing.
@MainActor
final class CheatsheetController: NSObject, NSWindowDelegate {
    static let shared = CheatsheetController()
    static let shortcutID = ShortcutStore.toolKey("cheatsheet")
    private static let seededKey = "cheatsheetShortcutSeeded"
    private static let frameKey = "cheatsheetWindowFrame"

    private var window: NSWindow?
    var isVisible: Bool { window?.isVisible == true }

    /// Gives the shortcut a starting combination the first time, when nothing else uses it.
    func seedShortcut() {
        guard !UserDefaults.standard.bool(forKey: Self.seededKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.seededKey)
        let store = ShortcutStore.shared
        if store.map.bindings[Self.shortcutID] == nil {
            store.set(Shortcut(keyCode: 44, modifiers: [.control, .option]), for: Self.shortcutID)    // ⌃⌥/
        }
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        CheatsheetModel.shared.refresh()
        AppDelegate.bringToFront()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Cheatsheet"
        window.identifier = NSUserInterfaceItemIdentifier("fluence-cheatsheet")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 340, height: 380)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        // The window keeps the size it was given; the list scrolls instead of stretching the window to fit.
        let host = NSHostingView(rootView: CheatsheetView(close: { [weak window] in window?.close() }))
        host.sizingOptions = []
        // A plain container, so nothing in the SwiftUI content can pin the window's height or width.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 720))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
            window.setFrame(NSRectFromString(saved), display: false)
            Self.keepOnScreen(window)
        } else {
            window.center()
        }
        return window
    }

    /// A saved frame from a display that is no longer attached would leave the window out of reach.
    private static func keepOnScreen(_ window: NSWindow) {
        let visible = NSScreen.screens.map(\.visibleFrame)
        guard !visible.contains(where: { $0.intersects(window.frame) && $0.intersection(window.frame).width > 120 }) else { return }
        window.center()
    }

    private func saveFrame() {
        guard let window else { return }
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.frameKey)
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        CheatsheetModel.shared.refresh()
    }

    /// Never leave the real shortcuts released: a recording ends the moment the window stops being the one typed into.
    func windowDidResignKey(_ notification: Notification) {
        CheatsheetModel.shared.cancelRecording()
    }

    func windowWillClose(_ notification: Notification) {
        CheatsheetModel.shared.cancelRecording()
        saveFrame()
        // Let go of the view tree; the next show builds a fresh window at the saved frame.
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        DispatchQueue.main.async {
            closing.delegate = nil
            closing.contentView = nil
            MemoryRelief.schedule(after: 1)
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
}

extension LauncherTool {
    /// Opens the Cheatsheet window. Its shortcut and alias come from the tool registry like any other tool's.
    @MainActor static let cheatsheet = LauncherTool(
        id: "cheatsheet", title: "Cheatsheet", summary: "Every action with its shortcut and gesture, and change shortcuts in place",
        symbol: "keyboard", tint: .indigo,
        keywords: ["cheat sheet", "shortcuts", "keybinds", "keybindings", "hotkeys", "gestures", "help", "keys"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { CheatsheetController.shared.show() },
        jarvis: [.shortcutLookup]
    )
}
