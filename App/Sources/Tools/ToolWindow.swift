import AppKit
import SwiftUI

/// A tool's full-size window: the same glass (or Paper) surface as the launcher panel, remembered size and position,
/// closed with ⌘W. The launcher keeps a glanceable view of the tool; this is where the real work happens. The Markdown
/// window predates this helper and keeps its own copy.
@MainActor
final class ToolWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let navigation = LauncherNavigation()
    private let title: String
    private let size: NSSize
    private var minSize: NSSize
    private let autosaveName: String
    private let content: (_ close: @escaping () -> Void) -> AnyView
    var onClose: (() -> Void)?

    init(title: String, size: NSSize, minSize: NSSize, autosaveName: String,
         content: @escaping (_ close: @escaping () -> Void) -> AnyView) {
        self.title = title; self.size = size; self.minSize = minSize
        self.autosaveName = autosaveName; self.content = content
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        AppDelegate.shared?.hideLauncher()
        if window == nil { window = makeWindow() }
        guard let window else { return }
        // Test copies open their windows behind everything, so a check never takes over the screen.
        if ProcessInfo.processInfo.environment["FLUENCE_TEST_BACKGROUND"] == "1" { window.orderBack(nil); return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    /// Changes the smallest size the window can be resized to, and (when `resize` is set) the window's size too, keeping
    /// its top-left corner and staying on screen. A window that is not open picks the new size up when it opens.
    func apply(size newSize: NSSize, minSize newMin: NSSize, resize: Bool) {
        minSize = newMin
        guard let window, window.isVisible else { return }
        window.minSize = newMin
        guard resize else { return }
        var frame = window.frame
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize
        if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.width = min(frame.width, area.width); frame.size.height = min(frame.height, area.height)
            frame.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.minSize = minSize
        window.setFrameAutosaveName(autosaveName)
        window.delegate = self
        let root = ToolWindowRoot(content: content({ [weak window] in window?.close() })).environment(navigation)
        window.contentView = NSHostingView(rootView: root)
        if !window.setFrameUsingName(autosaveName) { window.center() }
        return window
    }

    /// A closed tool window lets go of its whole SwiftUI tree (some hold tens of thousands of nodes), and the next
    /// `show()` builds a fresh one.
    func windowWillClose(_ notification: Notification) {
        onClose?()
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
        DispatchQueue.main.async {
            closing.delegate = nil
            closing.contentView = nil
            MemoryRelief.schedule(after: 1)
        }
    }
}

private struct ToolWindowRoot: View {
    let content: AnyView
    @Environment(\.colorScheme) private var scheme
    private var appearance = AppearanceStorage()
    @AppStorage(FluenceTheme.storageKey) private var themeChoice = ThemeID.current.rawValue
    @AppStorage(ThemeAppearance.key) private var schemeChoice = ThemeAppearance.Choice.light.rawValue

    init(content: AnyView) { self.content = content }

    var body: some View {
        content
            .padding(.horizontal, Theme.active.panelPadding + 4).padding(.top, 34).padding(.bottom, Theme.active.panelPadding + 2)
            .scrollContentBackground(.hidden)
            .background(Color.black.opacity(scheme == .dark ? 0.42 : 0.10))
            .panelSurface(appearance.style, in: RoundedRectangle(cornerRadius: 0, style: .continuous))
            .ignoresSafeArea()
            .themeRoot()
            .id(themeChoice + schemeChoice)
    }
}

/// The small "open in a window" pill shown in a tool's launcher header.
struct OpenInWindowButton: View {
    let title: String
    let identifier: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "macwindow").font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 11).frame(height: 30).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .themedControl(.capsule)
        .help("Open this tool in its own window")
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
