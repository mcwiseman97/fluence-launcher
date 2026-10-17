import AppKit

/// A capture floating above everything as a reference while working: drag it anywhere, resize it from an edge
/// (it keeps its shape), scroll over it to change its opacity, double-click to close. Right-click for more.
@MainActor
final class FloatingPin: NSObject, NSWindowDelegate {
    private static var open: [FloatingPin] = []

    private let panel: PinPanel
    private let image: NSImage

    static func show(_ image: NSImage, near frame: NSRect? = nil) {
        let pin = FloatingPin(image: image, near: frame)
        open.append(pin)
    }

    private init(image: NSImage, near anchor: NSRect?) {
        self.image = image
        let screen = anchor.flatMap { ScreenGrabber.screen(containing: CGPoint(x: $0.midX, y: $0.midY)) } ?? NSScreen.main
        let visible = screen?.dockClearFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        // Its real size (points), shrunk to fit comfortably on the screen.
        let fit = min(1, visible.width * 0.5 / max(image.size.width, 1), visible.height * 0.6 / max(image.size.height, 1))
        let size = NSSize(width: max(80, image.size.width * fit), height: max(60, image.size.height * fit))
        var origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        if let anchor {
            origin = NSPoint(x: max(visible.minX + 12, anchor.minX - size.width - 16), y: max(visible.minY + 12, min(anchor.minY, visible.maxY - size.height - 12)))
        }
        panel = PinPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                         backing: .buffered, defer: false)
        super.init()
        // Not part of the capture tool's own chrome: a floating picture shows up in later screenshots like any window.
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentAspectRatio = size
        panel.minSize = NSSize(width: 60, height: 60 * size.height / max(size.width, 1))
        panel.delegate = self
        panel.setAccessibilityLabel("Floating screenshot")
        let view = PinView(image: image)
        view.onClose = { [weak self] in self?.close() }
        view.onCopy = { ScreenshotService.copy(image) }
        view.onEdit = { [weak self] in
            guard let self else { return }
            AnnotationEditor.open(ShotItem(image: self.image))
        }
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
    }

    func close() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; panel.animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated {
                self.panel.orderOut(nil)
                Self.open.removeAll { $0 === self }
            }
        })
    }

    static func closeAll() { open.forEach { $0.close() } }
}

private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PinView: NSView {
    private let image: NSImage
    var onClose: (() -> Void)?
    var onCopy: (() -> Void)?
    var onEdit: (() -> Void)?
    private var opacity: CGFloat = 1
    private let closeButton = NSButton()
    private var tracking: NSTrackingArea?

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layer?.borderWidth = 1
        layer?.contents = image.bestCGImage
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
        layer?.minificationFilter = .trilinear

        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        closeButton.isBordered = false
        closeButton.contentTintColor = .white
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        closeButton.setAccessibilityLabel("Close floating screenshot")
        closeButton.wantsLayer = true
        closeButton.layer?.shadowColor = NSColor.black.cgColor
        closeButton.layer?.shadowOpacity = 0.6
        closeButton.layer?.shadowRadius = 3
        addSubview(closeButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: 6, y: bounds.height - 28, width: 22, height: 22)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func closeClicked() { onClose?() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onClose?(); return }
        window?.performDrag(with: event)
    }

    /// Scrolling over the picture fades it, so what is underneath shows through.
    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 300 : event.scrollingDeltaY / 20
        setOpacity(opacity + delta)
    }

    private func setOpacity(_ value: CGFloat) {
        opacity = min(1, max(0.2, value))
        window?.alphaValue = opacity
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(item("Copy", #selector(copyClicked)))
        menu.addItem(item("Edit…", #selector(editClicked)))
        menu.addItem(.separator())
        for value in [100, 75, 50, 25] {
            let entry = item("Opacity \(value)%", #selector(opacityClicked(_:)))
            entry.tag = value
            entry.state = Int((opacity * 100).rounded()) == value ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(item("Actual Size", #selector(actualSize)))
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(closeClicked)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func copyClicked() { onCopy?() }
    @objc private func editClicked() { onEdit?() }
    @objc private func opacityClicked(_ sender: NSMenuItem) { setOpacity(CGFloat(sender.tag) / 100) }
    @objc private func actualSize() {
        guard let window else { return }
        var frame = window.frame
        frame.origin.y += frame.height - image.size.height
        frame.size = image.size
        window.setFrame(frame, display: true, animate: true)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" { onCopy?() } else { super.keyDown(with: event) }
    }
    override var acceptsFirstResponder: Bool { true }
}
