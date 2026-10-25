import AppKit
import SwiftUI

/// The drawing surface: grid, connectors, items, selection feedback, with an AppKit layer on top that turns the mouse,
/// trackpad and keyboard into calls on the controller.
struct WhiteboardCanvas: View {
    let controller: WhiteboardController

    var body: some View {
        let board = controller.board
        let vp = board.viewport
        let editing = controller.editing
        ZStack(alignment: .topLeading) {
            WBGridLayer(vp: vp).accessibilityIdentifier("wb-canvas")
            WBConnectorsLayer(controller: controller, board: board, selected: controller.selectedConnector)
            if editing != nil {
                // A click anywhere outside the text being edited finishes the edit.
                Color.clear.contentShape(Rectangle()).onTapGesture { controller.endEditing() }
            }
            ZStack(alignment: .topLeading) {
                ForEach(board.items) { item in
                    WBItemView(item: item, controller: controller, isEditing: editing == .item(item.id))
                }
                ForEach(board.connectors) { c in
                    if let r = controller.route(c), !c.label.isEmpty || editing == .label(c.id) {
                        WBConnectorLabel(connector: c, at: r.mid, controller: controller, isEditing: editing == .label(c.id))
                    }
                }
            }
            .scaleEffect(vp.zoom, anchor: .topLeading)
            .offset(x: vp.x, y: vp.y)
            WBChromeLayer(controller: controller, board: board)
                .allowsHitTesting(false)
            WBEventLayer(controller: controller)
                .allowsHitTesting(editing == nil)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Grid

private struct WBGridLayer: View {
    let vp: WBViewport

    var body: some View {
        let style = WBPrefs.grid
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.primary.opacity(0.035)))
            guard style != "none" else { return }
            var step = WBPrefs.gridSize * vp.zoom
            // Zoomed far out the grid would turn to mush: use every fifth line instead.
            while step < 10 { step *= 5 }
            let ox = vp.x.truncatingRemainder(dividingBy: step)
            let oy = vp.y.truncatingRemainder(dividingBy: step)
            let color = GraphicsContext.Shading.color(Color.primary.opacity(style == "lines" ? 0.07 : 0.2))
            if style == "lines" {
                var p = Path()
                var x = ox
                while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                var y = oy
                while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                ctx.stroke(p, with: color, lineWidth: 1)
            } else {
                var p = Path()
                let r = max(1, min(1.8, step / 16))
                var x = ox
                while x < size.width {
                    var y = oy
                    while y < size.height { p.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)); y += step }
                    x += step
                }
                ctx.fill(p, with: color)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Connectors

private struct WBConnectorsLayer: View {
    let controller: WhiteboardController
    let board: WBBoard
    let selected: UUID?

    var body: some View {
        let vp = board.viewport
        Canvas { ctx, _ in
            var ctx = ctx
            ctx.translateBy(x: vp.x, y: vp.y)
            ctx.scaleBy(x: vp.zoom, y: vp.zoom)
            for c in board.connectors {
                guard let a = board.item(c.from), let b = board.item(c.to), let r = WBGeometry.route(c, from: a, to: b) else { continue }
                WBDraw.connector(c, route: r, selected: c.id == selected, zoom: vp.zoom, in: ctx)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Selection, handles and gesture feedback (always the same size on screen)

private struct WBChromeLayer: View {
    let controller: WhiteboardController
    let board: WBBoard

    var body: some View {
        let selection = controller.selection
        let gesture = controller.gesture
        let hover = controller.hoverItem
        let vp = board.viewport
        let tool = controller.tool
        Canvas { ctx, _ in
            func s(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * vp.zoom + vp.x, y: r.minY * vp.zoom + vp.y, width: r.width * vp.zoom, height: r.height * vp.zoom)
            }
            func sp(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * vp.zoom + vp.x, y: p.y * vp.zoom + vp.y) }
            let accent = Color.accentColor
            let items = board.items.filter { selection.contains($0.id) }
            for item in items {
                let r = s(item.rect).insetBy(dx: -3, dy: -3)
                ctx.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(accent.opacity(items.count == 1 ? 0.9 : 0.7)), lineWidth: 1.5)
            }
            if items.count == 1, let item = items.first, tool == .select, case .none = gesture {
                drawHandles(on: s(item.rect), in: ctx)
            } else if items.count == 1, let item = items.first, tool == .select {
                drawHandles(on: s(item.rect), in: ctx)
            } else if items.count > 1, let box = WBGeometry.bounds(of: items) {
                ctx.stroke(Path(roundedRect: s(box).insetBy(dx: -6, dy: -6), cornerRadius: 8), with: .color(accent.opacity(0.5)),
                           style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            if let hover, let item = board.item(hover) {
                ctx.stroke(Path(roundedRect: s(item.rect).insetBy(dx: -4, dy: -4), cornerRadius: 7), with: .color(accent.opacity(0.7)), lineWidth: 2)
            }
            switch gesture {
            case .marquee(let a, let b, _):
                let r = s(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
                ctx.fill(Path(r), with: .color(accent.opacity(0.1)))
                ctx.stroke(Path(r), with: .color(accent.opacity(0.8)), lineWidth: 1)
            case .create(let kind, let a, let b):
                var r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                if hypot(a.x - b.x, a.y - b.y) * vp.zoom < 5 {
                    let size = kind.defaultSize
                    r = CGRect(x: a.x - size.width / 2, y: a.y - size.height / 2, width: size.width, height: size.height)
                }
                let sr = s(r)
                let path: Path
                switch kind {
                case .ellipse: path = Path(ellipseIn: sr)
                case .diamond: path = WBDiamond().path(in: sr)
                default: path = Path(roundedRect: sr, cornerRadius: 8)
                }
                ctx.fill(path, with: .color(accent.opacity(0.1)))
                ctx.stroke(path, with: .color(accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            case .connect(let from, let cur, let target):
                guard let a = board.item(from) else { break }
                var end = cur
                if let target, let t = board.item(target) {
                    end = t.boundaryPoint(toward: a.center)
                    ctx.stroke(Path(roundedRect: s(t.rect).insetBy(dx: -4, dy: -4), cornerRadius: 7), with: .color(accent), lineWidth: 2.5)
                }
                let start = a.boundaryPoint(toward: end)
                var p = Path()
                p.move(to: sp(start)); p.addLine(to: sp(end))
                ctx.stroke(p, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [7, 5]))
                let angle = atan2(end.y - start.y, end.x - start.x)
                var head = Path()
                let tip = sp(end)
                head.move(to: tip)
                head.addLine(to: CGPoint(x: tip.x - cos(angle - 0.45) * 11, y: tip.y - sin(angle - 0.45) * 11))
                head.addLine(to: CGPoint(x: tip.x - cos(angle + 0.45) * 11, y: tip.y - sin(angle + 0.45) * 11))
                head.closeSubpath()
                ctx.fill(head, with: .color(accent))
            default:
                break
            }
        }
        .allowsHitTesting(false)
    }

    private func drawHandles(on r: CGRect, in ctx: GraphicsContext) {
        for h in WBHandle.allCases {
            let p = h.point(on: r)
            let box = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
            let path = Path(roundedRect: box, cornerRadius: 2.5)
            ctx.fill(path, with: .color(.white))
            ctx.stroke(path, with: .color(Color.accentColor), lineWidth: 1.5)
        }
    }
}

// MARK: - Input

struct WBEventLayer: NSViewRepresentable {
    let controller: WhiteboardController

    func makeNSView(context: Context) -> WBEventView {
        let v = WBEventView(controller: controller)
        return v
    }

    func updateNSView(_ nsView: WBEventView, context: Context) {}
}

final class WBMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, key: String = "", enabled: Bool = true, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        isEnabled = enabled
    }
    required init(coder: NSCoder) { fatalError() }
    @MainActor @objc private func fire() { run() }
}

final class WBEventView: NSView {
    private let controller: WhiteboardController
    private var lastPoint = CGPoint.zero

    init(controller: WhiteboardController) {
        self.controller = controller
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window.contentView || window.firstResponder === window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let size = newSize
        DispatchQueue.main.async { [controller] in MainActor.assumeIsolated { controller.viewSizeChanged(size) } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        lastPoint = p
        return p
    }

    @MainActor private func refreshCursor() { controller.cursor(at: lastPoint).set() }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        do {
            controller.mouseDown(point(e), shift: e.modifierFlags.contains(.shift), clicks: e.clickCount)
            refreshCursor()
        }
    }

    override func mouseDragged(with e: NSEvent) {
        do { controller.mouseDragged(point(e), shift: e.modifierFlags.contains(.shift)); refreshCursor() }
    }

    override func mouseUp(with e: NSEvent) {
        do { controller.mouseUp(point(e)); refreshCursor() }
    }

    override func otherMouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        do { controller.mouseDown(point(e), forcePan: true); refreshCursor() }
    }
    override func otherMouseDragged(with e: NSEvent) { do { controller.mouseDragged(point(e)) } }
    override func otherMouseUp(with e: NSEvent) { do { controller.mouseUp(point(e)); refreshCursor() } }

    override func mouseMoved(with e: NSEvent) {
        do { controller.mouseMoved(point(e)); refreshCursor() }
    }

    override func cursorUpdate(with e: NSEvent) { do { _ = point(e); refreshCursor() } }

    override func scrollWheel(with e: NSEvent) {
        do {
            let p = point(e)
            if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) {
                let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.012 : e.scrollingDeltaY * 0.06
                controller.zoom(by: exp(dy), around: p)
            } else {
                let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 9
                controller.pan(by: CGSize(width: e.scrollingDeltaX * k, height: e.scrollingDeltaY * k))
            }
        }
    }

    override func magnify(with e: NSEvent) {
        do { controller.zoom(by: max(0.2, 1 + e.magnification), around: point(e)) }
    }

    override func smartMagnify(with e: NSEvent) { do { controller.fitContent() } }

    // MARK: Context menu

    override func rightMouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(e)
        do { NSMenu.popUpContextMenu(contextMenu(at: p), with: e, for: self) }
    }

    @MainActor private func contextMenu(at p: CGPoint) -> NSMenu {
        let c = controller
        let w = c.world(p)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let hit = c.item(at: w) {
            if !c.selection.contains(hit.id) { c.select(hit.id) }
            menu.addItem(WBMenuItem("Edit Text") { c.startEditing(.item(hit.id)) })
            menu.addItem(WBMenuItem("Duplicate") { c.duplicateSelection() })
            menu.addItem(WBMenuItem("Copy") { c.copySelection() })
            menu.addItem(.separator())
            menu.addItem(WBMenuItem("Bring to Front") { c.bringToFront() })
            menu.addItem(WBMenuItem("Send to Back") { c.sendToBack() })
            menu.addItem(.separator())
            menu.addItem(WBMenuItem("Delete") { c.deleteSelection() })
        } else if let conn = c.connector(at: w) {
            c.selection = []
            c.selectedConnector = conn.id
            menu.addItem(WBMenuItem("Edit Label") { c.startEditing(.label(conn.id)) })
            menu.addItem(WBMenuItem("Reverse Direction") { c.reverse(conn.id) })
            menu.addItem(.separator())
            menu.addItem(WBMenuItem("Delete") { c.deleteSelection() })
        } else {
            c.clearSelection()
            for kind in [WBKind.sticky, .rectangle, .ellipse, .diamond, .text] {
                menu.addItem(WBMenuItem("New \(kind.title)") {
                    if let item = c.addItem(kind, at: w) { c.select(item.id); c.startEditing(.item(item.id), created: true) }
                })
            }
            menu.addItem(.separator())
            menu.addItem(WBMenuItem("Paste") { c.paste() })
            menu.addItem(WBMenuItem("Select All", enabled: !c.board.items.isEmpty) { c.selectAll() })
            menu.addItem(WBMenuItem("Zoom to Fit", enabled: !c.board.items.isEmpty) { c.fitContent() })
        }
        return menu
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        let handled = handleKey(e)
        if !handled { super.keyDown(with: e) }
    }

    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 {
            do { controller.spaceHeld = false; refreshCursor() }
        } else {
            super.keyUp(with: e)
        }
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return false }
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods.contains(.command), !mods.contains(.control), !mods.contains(.option) else { return false }
        let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
        do {
            let c = controller
            switch key {
            case "a": c.selectAll()
            case "c": c.copySelection()
            case "x": c.cutSelection()
            case "v": c.paste()
            case "d": c.duplicateSelection()
            case "z": mods.contains(.shift) ? c.redo() : c.undo()
            case "0": c.fitContent()
            case "1": c.resetZoom()
            case "=", "+": c.zoom(by: 1.25)
            case "-": c.zoom(by: 0.8)
            default: return false
            }
            return true
        }
    }

    @MainActor private func handleKey(_ e: NSEvent) -> Bool {
        let c = controller
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return false }
        let step: Double = e.modifierFlags.contains(.shift) ? 10 : 1
        switch e.keyCode {
        case 51, 117: c.deleteSelection(); return true
        case 123: c.nudge(dx: -step, dy: 0); return true
        case 124: c.nudge(dx: step, dy: 0); return true
        case 125: c.nudge(dx: 0, dy: step); return true
        case 126: c.nudge(dx: 0, dy: -step); return true
        case 36, 76:
            if c.selection.count == 1, let id = c.selection.first { c.startEditing(.item(id)); return true }
            if let id = c.selectedConnector { c.startEditing(.label(id)); return true }
            return false
        case 49:
            if !e.isARepeat { c.spaceHeld = true; refreshCursor() }
            return true
        default: break
        }
        let key = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if let tool = WBTool.allCases.first(where: { $0.key == key }) { c.tool = tool; refreshCursor(); return true }
        switch key {
        case "[": c.sendToBack(); return true
        case "]": c.bringToFront(); return true
        case "=", "+": c.zoom(by: 1.25); return true
        case "-": c.zoom(by: 0.8); return true
        case "g": c.snap.toggle(); return true
        default: return false
        }
    }
}
