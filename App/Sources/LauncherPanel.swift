import AppKit
import SwiftUI

/// The command palette window: a borderless, non-activating panel that floats
/// over every Space and takes keyboard input without stealing focus from the
/// app the user is working in.
final class LauncherPanel: NSPanel {
    /// The glass surface.
    static let contentSize = NSSize(width: 720, height: 460)
    /// Transparent room around the surface. Liquid Glass draws a soft shadow past its edge, and a window
    /// cut off right at the surface clipped it into hard, pointed corners.
    static let margin: CGFloat = 32
    static var windowSize: NSSize {
        NSSize(width: contentSize.width + margin * 2, height: contentSize.height + margin * 2)
    }

    var onEscape: (() -> Void)?
    var onResignKey: (() -> Void)?

    /// Builds the SwiftUI root. The hosting view exists only while the launcher is on screen (and briefly after),
    /// so a hidden launcher doesn't keep a whole view tree and its observation graph alive.
    private let makeRoot: () -> AnyView
    private var releaseTask: Task<Void, Never>?

    init(rootView: @escaping () -> some View) {
        makeRoot = { AnyView(rootView().ignoresSafeArea()) }
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        animationBehavior = .utilityWindow

        // The Liquid Glass surface is drawn by SwiftUI, so the window itself
        // contributes no background, chrome or shadow.
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true

    }

    /// Makes sure the SwiftUI content exists; call before showing the panel.
    /// Returns true when the content had to be built just now.
    @discardableResult
    func installContent() -> Bool {
        releaseTask?.cancel()
        releaseTask = nil
        guard contentView as? NSHostingView<AnyView> == nil else { return false }
        contentView = NSHostingView(rootView: makeRoot())
        return true
    }

    /// Drops the SwiftUI content after a pause, if the panel is still hidden then. The pause keeps quick re-opens instant.
    func scheduleContentRelease(after delay: Duration = .seconds(20)) {
        releaseTask?.cancel()
        releaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.isVisible else { return }
            self.contentView = NSView()
            MemoryRelief.schedule()
        }
    }

    // Borderless windows refuse key status by default.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// Centers the panel horizontally in the upper part of the screen that
    /// currently holds the pointer.
    func positionOnActiveScreen() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = Self.windowSize
        setFrame(
            NSRect(
                x: visible.midX - size.width / 2,
                y: visible.minY + (visible.height - size.height) * 0.65,
                width: size.width,
                height: size.height
            ),
            display: true
        )
    }
}
