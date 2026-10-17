import AppKit
import SwiftUI

/// The window the notch is drawn in: borderless, transparent, above the menu bar, on every Space and beside
/// full-screen apps. It never activates Fluence; it takes the keyboard only while the dashboard is open and something
/// in it needs typing.
final class NotchPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    init(rootView: some View) {
        super.init(contentRect: NSRect(origin: .zero, size: NotchMetrics.canvasSize),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        // Above the menu bar and its items, below screen savers and alerts.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        ignoresMouseEvents = true
        // Fluence's capture tools, Jarvis's screen page included, leave the notch out of every picture.
        identifier = ScreenGrabber.chromeIdentifier
        setAccessibilityIdentifier("fluence-notch")
        setAccessibilityLabel("Fluence Notch")

        let host = NotchHostingView(rootView: rootView)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: NotchMetrics.canvasSize)
        host.autoresizingMask = [.width, .height]
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Lets the first click on the notch act at once, instead of only bringing the window forward.
private final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }
}
