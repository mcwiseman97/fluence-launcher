import AppKit

/// A thin invisible window whose tracking area wakes the app when the pointer reaches it (or a file is dragged over
/// it), so an edge or strip can be watched without receiving every mouse move on the Mac. It exists only while the
/// thing it guards is at rest.
@MainActor
final class EdgeTrigger {
    private let panel: NSPanel
    private let view: TriggerView

    init(onEnter: @escaping () -> Void, onClick: @escaping () -> Void = {}) {
        view = TriggerView(onEnter: onEnter, onClick: onClick)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.sharingType = .none
        panel.contentView = view
    }

    func show(over rect: CGRect, level: NSWindow.Level) {
        panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { if panel.isVisible { panel.orderOut(nil) } }

    private final class TriggerView: NSView {
        let onEnter: () -> Void
        let onClick: () -> Void
        init(onEnter: @escaping () -> Void, onClick: @escaping () -> Void) {
            self.onEnter = onEnter
            self.onClick = onClick
            super.init(frame: .zero)
            registerForDraggedTypes([.fileURL])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { onEnter() }
        override func mouseMoved(with event: NSEvent) { onEnter() }
        override func mouseDown(with event: NSEvent) { onClick() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            onEnter()
            return []
        }
    }
}
