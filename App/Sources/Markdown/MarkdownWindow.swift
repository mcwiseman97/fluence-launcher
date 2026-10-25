import AppKit
import SwiftUI

/// The Markdown tool in a window of its own: editor, split and preview views with every editing tool. The launcher shows
/// only the preview; this is where the writing happens. Both show the same document.
@MainActor
final class MarkdownWindow: NSObject, NSWindowDelegate {
    static let shared = MarkdownWindow()
    private var window: NSWindow?
    private let navigation = LauncherNavigation()

    static func show() { shared.present() }

    private func present() {
        AppDelegate.shared?.hideLauncher()
        if window == nil { window = makeWindow() }
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        MarkdownController.shared.navigation = navigation
        MarkdownController.shared.checkDisk()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Markdown"
        window.titlebarAppearsTransparent = true
        // The surface is drawn by SwiftUI, in the same glass (or Paper) as the launcher panel.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 420)
        window.setFrameAutosaveName("FluenceMarkdownWindow")
        window.delegate = self
        let root = MarkdownWindowRoot(window: window).environment(navigation)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        MarkdownController.shared.saveIfNeeded()
        MarkdownController.shared.flush()
        // Let go of the editor's view tree; the next `present()` builds a fresh one.
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        DispatchQueue.main.async {
            closing.delegate = nil
            closing.contentView = nil
            MemoryRelief.schedule(after: 1)
        }
    }
}

/// Keeps the window's title, its edited dot and its file icon in step with the document.
private struct MarkdownWindowRoot: View {
    let window: NSWindow
    @State private var controller = MarkdownController.shared
    @Environment(\.colorScheme) private var scheme
    private var appearance = AppearanceStorage()
    /// Changing the theme or its color scheme rebuilds the window's content so every view reads the new tokens.
    @AppStorage(FluenceTheme.storageKey) private var themeChoice = ThemeID.current.rawValue
    @AppStorage(ThemeAppearance.key) private var schemeChoice = ThemeAppearance.Choice.light.rawValue

    var body: some View {
        MarkdownScreen(dismiss: { window.close() }, controller: controller, embedded: false)
            .padding(.horizontal, Theme.active.panelPadding + 4).padding(.top, 34).padding(.bottom, Theme.active.panelPadding + 2)
            .scrollContentBackground(.hidden)
            // A shade over the glass keeps the text readable on a busy background.
            .background(Color.black.opacity(scheme == .dark ? 0.42 : 0.10))
            .panelSurface(appearance.style, in: RoundedRectangle(cornerRadius: 0, style: .continuous))
            .ignoresSafeArea()
            .themeRoot()
            .id(themeChoice + schemeChoice)
            .onAppear(perform: sync)
            .onChange(of: controller.displayName) { sync() }
            .onChange(of: controller.dirty) { sync() }
            .onChange(of: controller.fileURL) { sync() }
    }

    private func sync() {
        window.title = controller.displayName
        window.representedURL = controller.fileURL
        window.isDocumentEdited = controller.dirty
    }
}
