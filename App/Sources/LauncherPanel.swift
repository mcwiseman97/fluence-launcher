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

    /// The size the surface is drawn at, shared with `LauncherView`.
    var sizing: LauncherPanelSizing?
    /// The frame the panel had before it first grew, and the frame it was last given, so growing, dragging and
    /// shrinking back all land where the user expects.
    private var originalFrame: NSRect?
    private var appliedFrame: NSRect?
    /// A resize whose surface is still moving; the window is still larger than `frame` until it lands.
    private var pendingResize: (token: UUID, frame: NSRect)?

    var onEscape: (() -> Void)?
    var onResignKey: (() -> Void)?

    /// Builds the SwiftUI root. The hosting view exists only while the launcher is on screen (and briefly after),
    /// so a hidden launcher doesn't keep a whole view tree and its observation graph alive.
    private let makeRoot: () -> AnyView
    private var releaseTask: Task<Void, Never>?

    init(rootView: @escaping () -> some View) {
        // The surface sits over a flexible clear layer so the hosting view never sizes the window to it: the panel
        // sets its own frame (see `resize(to:)`).
        makeRoot = { AnyView(Color.clear.overlay { rootView() }.ignoresSafeArea()) }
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
        let hosting = NSHostingView(rootView: makeRoot())
        // The window's size is set here, in steps; the content must not pull it back to its own ideal size.
        hosting.sizingOptions = []
        contentView = hosting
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
        resetSizing()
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

    /// Lands the window on the frame of a resize still in motion, with the surface centered in it.
    private func finishPendingResize() {
        guard let pending = pendingResize else { return }
        pendingResize = nil
        setFrame(pending.frame, display: false)
        sizing?.begin(from: .zero)
    }

    /// Forgets any growth, so the next frame is the standard one.
    private func resetSizing() {
        pendingResize = nil
        originalFrame = nil
        appliedFrame = nil
        sizing?.snap(to: Self.contentSize)
    }

    /// Back to exactly the standard size and the frame the panel had before it grew (hiding, and the next show).
    func restoreStandardSize() {
        finishPendingResize()
        if let originalFrame {
            // Keep any distance the user dragged the panel since.
            let drag = appliedFrame.map { NSPoint(x: frame.origin.x - $0.origin.x, y: frame.origin.y - $0.origin.y) } ?? .zero
            setFrame(originalFrame.offsetBy(dx: drag.x, dy: drag.y), display: false)
        }
        resetSizing()
    }

    /// Grows the panel to `target` (never below the standard size) from its center, or returns it to the standard
    /// frame. The window jumps to its final frame at once, and the surface animates from where it was, so the glass,
    /// its shadow and its corners move as one.
    func resize(to requested: NSSize) {
        guard let sizing, isVisible else { return }
        let target = NSSize(width: max(requested.width, Self.contentSize.width), height: max(requested.height, Self.contentSize.height))
        guard target != sizing.size else { return }
        finishPendingResize()

        // Carry a drag into the saved frame.
        if let applied = appliedFrame, var original = originalFrame {
            original.origin.x += frame.origin.x - applied.origin.x
            original.origin.y += frame.origin.y - applied.origin.y
            originalFrame = original
        }
        let base = originalFrame ?? frame
        let before = frame
        var next: NSRect
        if target == Self.contentSize {
            next = base
            originalFrame = nil
        } else {
            originalFrame = base
            let size = NSSize(width: target.width + Self.margin * 2, height: target.height + Self.margin * 2)
            next = NSRect(x: base.midX - size.width / 2, y: base.midY - size.height / 2, width: size.width, height: size.height)
            if let visible = (screen ?? NSScreen.main)?.visibleFrame {
                // Slide back just enough that the surface (not the transparent margin) fits on screen.
                let inset = Self.margin
                let bounds = visible.insetBy(dx: -inset, dy: -inset)
                next.origin.x = min(max(next.origin.x, bounds.minX), max(bounds.minX, bounds.maxX - next.width))
                next.origin.y = min(max(next.origin.y, bounds.minY), max(bounds.minY, bounds.maxY - next.height))
            }
        }
        appliedFrame = next
        // The window first becomes big enough for both the old and the new surface, so nothing is ever clipped
        // mid-motion (shrinking used to cut the old content off, then flash). The surface then animates between the
        // two, and only after it lands does the window settle on exactly the new frame.
        let union = before.union(next)
        if union != before { setFrame(union, display: true) }
        func offset(of rect: NSRect) -> CGSize { CGSize(width: rect.midX - union.midX, height: union.midY - rect.midY) }
        sizing.begin(from: offset(of: before))
        let token = UUID()
        pendingResize = (token, next)
        DispatchQueue.main.async { [weak self] in
            sizing.animate(to: target, offset: offset(of: next)) {
                guard let self, self.pendingResize?.token == token else { return }
                self.finishPendingResize()
            }
        }
    }
}
