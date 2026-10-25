import AppKit
import SwiftUI

enum DiskColorMode: String, CaseIterable, Identifiable, Sendable {
    case type = "Type", size = "Size", age = "Age"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .type: "square.grid.2x2"
        case .size: "scalemass"
        case .age: "clock"
        }
    }
}

/// How tiles and rows are colored: by what the file is, how big it is next to its neighbours, or how long since it changed.
enum DiskPalette {
    struct Context {
        var smallest: Int64 = 1
        var largest: Int64 = 1
        var now = Date().timeIntervalSince1970
    }

    static func context(for folder: DiskNode?) -> Context {
        var context = Context()
        let sizes = (folder?.children ?? []).map(\.size).filter { $0 > 0 }
        context.smallest = max(1, sizes.min() ?? 1)
        context.largest = max(context.smallest + 1, sizes.max() ?? 2)
        return context
    }

    static func hue(of category: DiskCategory) -> (h: CGFloat, s: CGFloat) {
        switch category {
        case .image: (0.92, 0.55)
        case .video: (0.01, 0.62)
        case .audio: (0.11, 0.65)
        case .document: (0.59, 0.60)
        case .archive: (0.76, 0.50)
        case .code: (0.38, 0.55)
        case .app: (0.49, 0.58)
        case .other: (0.62, 0.22)
        }
    }

    static func color(for node: DiskNode, mode: DiskColorMode, context: Context) -> NSColor {
        func make(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat = 0.86) -> NSColor { NSColor(hue: h, saturation: s, brightness: b, alpha: 1) }
        if node.isAggregate { return NSColor(white: 0.55, alpha: 1) }
        switch mode {
        case .type:
            let (h, s) = hue(of: node.dominantCategory)
            return make(h, s)
        case .size:
            let span = log(Double(context.largest)) - log(Double(context.smallest))
            let t = span > 0 ? min(1, max(0, (log(Double(max(node.size, 1))) - log(Double(context.smallest))) / span)) : 0.5
            // Cool and quiet for small, warm and loud for the big ones.
            return make(CGFloat(0.60 - 0.60 * t), 0.35 + 0.35 * CGFloat(t), 0.80 + 0.08 * CGFloat(t))
        case .age:
            let days = node.newest > 0 ? (context.now - node.newest) / 86_400 : 9999
            switch days {
            case ..<7: return make(0.37, 0.58)
            case ..<30: return make(0.45, 0.55)
            case ..<180: return make(0.58, 0.45)
            case ..<365: return make(0.13, 0.62)
            case ..<730: return make(0.06, 0.66)
            default: return make(0.99, 0.62)
            }
        }
    }

    static func legend(_ mode: DiskColorMode) -> [(String, NSColor)] {
        func make(_ h: CGFloat, _ s: CGFloat) -> NSColor { NSColor(hue: h, saturation: s, brightness: 0.86, alpha: 1) }
        switch mode {
        case .type: return DiskCategory.allCases.map { ($0.title, make(hue(of: $0).h, hue(of: $0).s)) }
        case .size: return [("Small", make(0.60, 0.35)), ("", make(0.40, 0.45)), ("", make(0.20, 0.55)), ("Large", make(0.0, 0.70))]
        case .age: return [("This week", make(0.37, 0.58)), ("This month", make(0.45, 0.55)), ("6 months", make(0.58, 0.45)),
                           ("A year", make(0.13, 0.62)), ("2 years", make(0.06, 0.66)), ("Older", make(0.99, 0.62))]
        }
    }
}

/// The treemap itself, drawn and driven by hand: it needs exact hit-testing, right-click on a tile, arrow-key
/// movement and one accessibility element per tile, which a plain SwiftUI canvas can't give.
struct DiskTreemap: NSViewRepresentable {
    var model: DiskExplorerModel

    func makeNSView(context: Context) -> DiskTreemapNSView {
        let view = DiskTreemapNSView()
        view.model = model
        return view
    }

    func updateNSView(_ view: DiskTreemapNSView, context: Context) {
        view.model = model
        view.refresh(folder: model.current, mode: model.colorMode, selection: model.selectionIDs, revision: model.revision)
    }
}

final class DiskTreemapNSView: NSView {
    var model: DiskExplorerModel?
    private var folder: DiskNode?
    private var mode: DiskColorMode = .type
    private var selection: Set<ObjectIdentifier> = []
    private var revision = -1
    private var tiles: [TreemapTile] = []
    private var laidOutFor: (CGSize, ObjectIdentifier?, Int)?
    private var hovered: ObjectIdentifier?
    private var palette = DiskPalette.Context()
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }

    func refresh(folder: DiskNode?, mode: DiskColorMode, selection: Set<ObjectIdentifier>, revision: Int) {
        let structural = folder !== self.folder || revision != self.revision
        self.folder = folder
        self.mode = mode
        self.selection = selection
        self.revision = revision
        if structural { laidOutFor = nil; palette = DiskPalette.context(for: folder); NSAccessibility.post(element: self, notification: .layoutChanged) }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        laidOutFor = nil
        needsDisplay = true
    }

    private func ensureLayout() {
        let key = (bounds.size, folder.map { ObjectIdentifier($0) }, revision)
        if let last = laidOutFor, last.0 == key.0, last.1 == key.1, last.2 == key.2 { return }
        laidOutFor = key
        tiles = folder.map { TreemapLayout.layout($0, in: bounds) } ?? []
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        ensureLayout()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for tile in tiles { drawTile(tile, in: context) }
    }

    private func drawTile(_ tile: TreemapTile, in context: CGContext) {
        let node = tile.node
        let base = DiskPalette.color(for: node, mode: mode, context: palette)
        let isSelected = selection.contains(node.id)
        let isHovered = hovered == node.id
        let r = tile.rect.insetBy(dx: TreemapLayout.gap / 2, dy: TreemapLayout.gap / 2)
        guard r.width >= 2, r.height >= 2 else { return }
        let radius = min(9, min(r.width, r.height) / 4)
        let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let container = !tile.inner.isEmpty

        context.saveGState()
        context.addPath(path)
        context.clip()
        let top = base.blended(withFraction: container ? 0.0 : 0.22, of: .white) ?? base
        let bottom = base.blended(withFraction: container ? 0.0 : 0.16, of: .black) ?? base
        let alpha: CGFloat = container ? 0.30 : 0.90
        let colors = [top.withAlphaComponent(alpha).cgColor, bottom.withAlphaComponent(alpha).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.minX, y: r.maxY), options: [])
        }
        if isHovered { context.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor); context.fill(r) }
        // The glassy rim light along the top.
        if !container, r.height > 10 {
            let shine = [NSColor.white.withAlphaComponent(0.28).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shine, locations: [0, 1]) {
                context.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.minX, y: r.minY + min(14, r.height * 0.4)), options: [])
            }
        }
        context.restoreGState()

        context.addPath(path)
        context.setStrokeColor((container ? base.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.20)).cgColor)
        context.setLineWidth(0.75)
        context.strokePath()

        if container {
            drawLabel(node, in: CGRect(x: r.minX + 7, y: r.minY + 2, width: r.width - 14, height: tile.header - 3), single: true)
            for inner in tile.inner { drawTile(inner, in: context) }
        } else if r.width >= 52, r.height >= 26 {
            drawLabel(node, in: r.insetBy(dx: 6, dy: 4), single: false)
        }
        if isSelected {
            context.addPath(path)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(2.5)
            context.setShadow(offset: .zero, blur: 6, color: NSColor.controlAccentColor.cgColor)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0)
            context.addPath(CGPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
            context.setLineWidth(0.75)
            context.strokePath()
        }
    }

    private func drawLabel(_ node: DiskNode, in rect: CGRect, single: Bool) {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowBlurRadius = 1.5
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white, .shadow: shadow, .paragraphStyle: paragraph]
        let sizeAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.85), .shadow: shadow, .paragraphStyle: paragraph]
        let display = node.isRoot ? node.name : (node.isAggregate ? node.name : node.name)
        let sizeText = ExplorerFormat.bytes(node.size)
        if single {
            let text = "\(display)  \(sizeText)"
            NSAttributedString(string: text, attributes: nameAttrs).draw(with: rect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
            return
        }
        NSAttributedString(string: display, attributes: nameAttrs).draw(with: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 15), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        if rect.height >= 32 {
            NSAttributedString(string: sizeText, attributes: sizeAttrs).draw(with: CGRect(x: rect.minX, y: rect.minY + 14, width: rect.width, height: 14), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
        }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private func node(at event: NSEvent) -> DiskNode? {
        ensureLayout()
        return TreemapLayout.hit(tiles, at: convert(event.locationInWindow, from: nil))?.node
    }

    override func mouseMoved(with event: NSEvent) {
        let hit = node(at: event)
        guard hit?.id != hovered else { return }
        hovered = hit?.id
        model?.hover(hit)
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
        model?.hover(nil)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model else { return }
        guard let hit = node(at: event) else { model.clearSelection(); return }
        if event.clickCount >= 2 { model.open(hit); return }
        model.select(hit, toggle: event.modifierFlags.contains(.command), extend: event.modifierFlags.contains(.shift))
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model, let hit = node(at: event) else { return }
        if !selection.contains(hit.id) { model.select(hit, toggle: false, extend: false) }
        let menu = model.contextMenu(for: hit)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let model else { return super.keyDown(with: event) }
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 123: move(.left, model)
        case 124: move(.right, model)
        case 125: if command { model.openSelection() } else { move(.down, model) }
        case 126: if command { model.goUp() } else { move(.up, model) }
        case 36, 76: model.openSelection()
        case 49: model.quickLookSelection()
        case 51: if command { model.requestTrash() } else { model.goUp() }
        case 117: model.requestTrash()
        case 15 where command: model.revealSelection()
        default: super.keyDown(with: event)
        }
    }

    private enum Direction { case left, right, up, down }

    private func move(_ direction: Direction, _ model: DiskExplorerModel) {
        ensureLayout()
        let flat = tiles.flatMap { [$0] + $0.inner }.filter { $0.inner.isEmpty }
        guard !flat.isEmpty else { return }
        guard let current = flat.first(where: { selection.contains($0.node.id) }) ?? (model.focus.flatMap { f in flat.first { $0.node === f } }) else {
            model.select(flat[0].node, toggle: false, extend: false); return
        }
        let c = CGPoint(x: current.rect.midX, y: current.rect.midY)
        var best: (TreemapTile, CGFloat)?
        for tile in flat where tile.node !== current.node {
            let p = CGPoint(x: tile.rect.midX, y: tile.rect.midY)
            let dx = p.x - c.x, dy = p.y - c.y
            let (along, across): (CGFloat, CGFloat)
            switch direction {
            case .left: (along, across) = (-dx, abs(dy))
            case .right: (along, across) = (dx, abs(dy))
            case .up: (along, across) = (-dy, abs(dx))
            case .down: (along, across) = (dy, abs(dx))
            }
            guard along > 1 else { continue }
            let score = along + across * 2
            if best == nil || score < best!.1 { best = (tile, score) }
        }
        if let best { model.select(best.0.node, toggle: false, extend: false) }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        ensureLayout()
        guard let window else { return [] }
        func element(_ tile: TreemapTile) -> NSAccessibilityElement {
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.button)
            e.setAccessibilityParent(self)
            let node = tile.node
            e.setAccessibilityLabel("\(node.name), \(ExplorerFormat.bytes(node.size))")
            e.setAccessibilityIdentifier("disk-tile-" + node.name)
            e.setAccessibilityHelp(node.isDirectory ? "Folder. Activate to open" : "File")
            e.setAccessibilityFrame(window.convertToScreen(convert(tile.rect, to: nil)))
            let isSelected = selection.contains(node.id)
            e.setAccessibilityValue(isSelected ? "selected" : "")
            return e
        }
        return tiles.flatMap { tile -> [NSAccessibilityElement] in [element(tile)] + tile.inner.map(element) }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Treemap of \(folder?.name ?? "nothing")" }
    override func accessibilityIdentifier() -> String { "disk-treemap" }
}
