import AppKit

/// What the person chose on the overlay.
enum CaptureSelection {
    case area(CGRect, NSScreen)
    case window(PickableWindow)
}

/// The dim layer with a crosshair, shown on every screen while choosing what to capture. Drag for an area,
/// press Space to switch to picking a window, Esc to cancel.
@MainActor
final class CaptureOverlay {
    private var panels: [OverlayPanel] = []
    private var completion: ((CaptureSelection?) -> Void)?
    private var windows: [PickableWindow] = []
    private(set) var windowMode = false
    private var hoveredWindow: PickableWindow?
    private var finished = false

    func begin(startInWindowMode: Bool, completion: @escaping (CaptureSelection?) -> Void) {
        self.completion = completion
        windowMode = startInWindowMode
        windows = WindowCatalog.windows()
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen: screen, overlay: self)
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        // The panel under the pointer takes the keys, so Esc and Space work at once.
        let mouse = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.set()
        refresh()
    }

    func toggleMode() {
        windowMode.toggle()
        hoveredWindow = nil
        updateHover(at: NSEvent.mouseLocation)
        refresh()
    }

    func updateHover(at point: CGPoint) {
        guard windowMode else { return }
        let hit = windows.first { $0.frame.contains(point) }
        if hit?.id != hoveredWindow?.id { hoveredWindow = hit; refresh() }
    }

    var highlightedWindow: PickableWindow? { windowMode ? hoveredWindow : nil }

    func refresh() { panels.forEach { $0.contentView?.needsDisplay = true } }

    func finishArea(_ rect: CGRect, on screen: NSScreen) { finish(.area(rect, screen)) }

    func chooseHoveredWindow() {
        if let hoveredWindow { finish(.window(hoveredWindow)) } else { cancel() }
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: CaptureSelection?) {
        guard !finished else { return }
        finished = true
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        let completion = completion
        self.completion = nil
        completion?(selection)
    }
}

private final class OverlayPanel: NSPanel {
    init(screen: NSScreen, overlay: CaptureOverlay) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        identifier = ScreenGrabber.chromeIdentifier
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), overlay: overlay, screen: screen)
        contentView = view
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class OverlayView: NSView {
    unowned let overlay: CaptureOverlay
    let screen: NSScreen
    private var anchor: CGPoint?
    private var current: CGPoint?
    private var pointer: CGPoint?

    init(frame: NSRect, overlay: CaptureOverlay, screen: NSScreen) {
        self.overlay = overlay
        self.screen = screen
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: CGRect? {
        guard let anchor, let current else { return nil }
        return CGRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                      width: abs(anchor.x - current.x), height: abs(anchor.y - current.y))
    }

    private func local(_ global: CGRect) -> CGRect {
        global.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    }

    override func draw(_ dirtyRect: NSRect) {
        let target: CGRect?
        if overlay.windowMode {
            target = overlay.highlightedWindow.map { local($0.frame) }
        } else {
            target = selection
        }
        // Dim everything except the chosen part.
        let dim = NSBezierPath(rect: bounds)
        if let target { dim.append(NSBezierPath(rect: target)); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(overlay.windowMode && target != nil ? 0.38 : 0.30).setFill()
        dim.fill()

        if let target {
            let line = NSBezierPath(rect: target.insetBy(dx: 0.5, dy: 0.5))
            NSColor.white.withAlphaComponent(0.95).setStroke()
            line.lineWidth = 1
            line.stroke()
            if overlay.windowMode {
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                NSBezierPath(rect: target).fill()
                if let owner = overlay.highlightedWindow?.owner, !owner.isEmpty {
                    pill(owner, centeredAt: CGPoint(x: target.midX, y: target.midY))
                }
            } else if target.width > 1 {
                let scale = screen.backingScaleFactor
                pill("\(Int(target.width * scale)) × \(Int(target.height * scale))",
                     centeredAt: CGPoint(x: target.midX, y: max(target.minY - 18, 18)))
            }
        } else if let pointer, !overlay.windowMode {
            // Crosshair guides while nothing is dragged yet.
            NSColor.white.withAlphaComponent(0.45).setStroke()
            let path = NSBezierPath()
            path.move(to: CGPoint(x: pointer.x, y: 0)); path.line(to: CGPoint(x: pointer.x, y: bounds.height))
            path.move(to: CGPoint(x: 0, y: pointer.y)); path.line(to: CGPoint(x: bounds.width, y: pointer.y))
            path.lineWidth = 0.5
            path.stroke()
        }

        if screen == NSScreen.main || NSScreen.screens.count == 1 {
            pill(overlay.windowMode ? "Click a window  ·  Space for an area  ·  Esc to cancel"
                                    : "Drag to capture an area  ·  Space for a window  ·  Esc to cancel",
                 centeredAt: CGPoint(x: bounds.midX, y: 54))
        }
    }

    /// A small dark, rounded label, in the same quiet style as the rest of Fluence.
    private func pill(_ text: String, centeredAt center: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = CGRect(x: center.x - size.width / 2 - 10, y: center.y - size.height / 2 - 5,
                          width: size.width + 20, height: size.height + 10)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: rect.height / 2, yRadius: rect.height / 2)
        rim.lineWidth = 1
        rim.stroke()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 10, y: rect.minY + 5), withAttributes: attributes)
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        overlay.updateHover(at: NSEvent.mouseLocation)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if overlay.windowMode { return }
        anchor = convert(event.locationInWindow, from: nil)
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard anchor != nil else { return }
        current = convert(event.locationInWindow, from: nil)
        pointer = current
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if overlay.windowMode { overlay.chooseHoveredWindow(); return }
        guard let rect = selection, rect.width >= 4, rect.height >= 4 else {
            anchor = nil; current = nil; needsDisplay = true
            return
        }
        overlay.finishArea(rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), on: screen)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: overlay.cancel()                // Esc
        case 49: anchor = nil; current = nil; overlay.toggleMode()   // Space
        default: break
        }
    }

    override func rightMouseDown(with event: NSEvent) { overlay.cancel() }
}
