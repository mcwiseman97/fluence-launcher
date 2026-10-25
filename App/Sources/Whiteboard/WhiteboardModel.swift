import CoreGraphics
import Foundation

// The Whiteboard's data and geometry. Everything here is plain values with no UI, so the self-test can exercise it
// directly: what a board holds, what counts as a hit, where a connector leaves a shape, and how a loaded file is
// cleaned up before anything draws it.

/// What an item on the board is.
enum WBKind: String, Codable, CaseIterable, Sendable {
    case sticky, rectangle, ellipse, diamond, text

    var title: String {
        switch self {
        case .sticky: "Sticky note"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .diamond: "Diamond"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .sticky: "note.text"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .diamond: "diamond"
        case .text: "textformat"
        }
    }

    var defaultSize: CGSize {
        switch self {
        case .sticky: CGSize(width: 168, height: 148)
        case .rectangle: CGSize(width: 168, height: 104)
        case .ellipse: CGSize(width: 168, height: 104)
        case .diamond: CGSize(width: 148, height: 116)
        case .text: CGSize(width: 220, height: 34)
        }
    }

    var minSize: CGSize { self == .text ? CGSize(width: 40, height: 24) : CGSize(width: 56, height: 40) }
}

enum WBColor: String, Codable, CaseIterable, Sendable {
    case yellow, orange, red, pink, purple, blue, green, gray

    var title: String { rawValue.capitalized }
}

enum WBFontSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large, huge

    var points: Double {
        switch self {
        case .small: 12
        case .medium: 16
        case .large: 22
        case .huge: 32
        }
    }

    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .huge: "Huge"
        }
    }
}

enum WBLineStyle: String, Codable, CaseIterable, Sendable {
    case straight, curved, elbow
    var title: String { rawValue.capitalized }
}

enum WBArrow: String, Codable, CaseIterable, Sendable {
    case none, end, both
    var title: String {
        switch self {
        case .none: "No arrowheads"
        case .end: "Arrow at end"
        case .both: "Arrows at both ends"
        }
    }
}

struct WBItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var kind: WBKind
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var text = ""
    var color: WBColor
    var size: WBFontSize

    var rect: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set { x = newValue.origin.x; y = newValue.origin.y; w = newValue.width; h = newValue.height }
    }
    var center: CGPoint { CGPoint(x: x + w / 2, y: y + h / 2) }

    init(kind: WBKind, at origin: CGPoint, size: CGSize? = nil, color: WBColor? = nil, text: String = "") {
        self.kind = kind
        let s = size ?? kind.defaultSize
        x = origin.x; y = origin.y; w = s.width; h = s.height
        self.text = text
        self.color = color ?? (kind == .sticky ? .yellow : kind == .text ? .gray : .blue)
        self.size = kind == .text ? .medium : .medium
    }

    /// Whether a world-space point is inside the shape itself (the corners of an ellipse or a diamond are not).
    func contains(_ p: CGPoint, slop: Double = 0) -> Bool {
        let r = rect.insetBy(dx: -slop, dy: -slop)
        guard r.contains(p) else { return false }
        switch kind {
        case .ellipse:
            let rx = r.width / 2, ry = r.height / 2
            guard rx > 0, ry > 0 else { return false }
            let dx = (p.x - r.midX) / rx, dy = (p.y - r.midY) / ry
            return dx * dx + dy * dy <= 1
        case .diamond:
            let rx = r.width / 2, ry = r.height / 2
            guard rx > 0, ry > 0 else { return false }
            return abs(p.x - r.midX) / rx + abs(p.y - r.midY) / ry <= 1
        default:
            return true
        }
    }

    /// Where a line from the middle of the shape toward `p` crosses its outline.
    func boundaryPoint(toward p: CGPoint) -> CGPoint {
        let c = center
        let dx = p.x - c.x, dy = p.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let hw = max(w / 2, 0.5), hh = max(h / 2, 0.5)
        let scale: Double
        switch kind {
        case .ellipse:
            scale = 1 / ((dx / hw) * (dx / hw) + (dy / hh) * (dy / hh)).squareRoot()
        case .diamond:
            scale = 1 / (abs(dx) / hw + abs(dy) / hh)
        default:
            scale = min(abs(dx) > 0 ? hw / abs(dx) : .infinity, abs(dy) > 0 ? hh / abs(dy) : .infinity)
        }
        return CGPoint(x: c.x + dx * scale, y: c.y + dy * scale)
    }
}

struct WBConnector: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var from: UUID
    var to: UUID
    var style: WBLineStyle = .straight
    var arrow: WBArrow = .end
    var dashed = false
    var color: WBColor?
    var label = ""
}

struct WBViewport: Codable, Equatable, Sendable {
    var x = 0.0       // where the world origin sits, in view points
    var y = 0.0
    var zoom = 1.0
}

struct WBBoard: Codable, Identifiable, Equatable, Sendable {
    static let currentVersion = 1
    var version = WBBoard.currentVersion
    var id = UUID()
    var name: String
    var created = Date()
    var modified = Date()
    var items: [WBItem] = []
    var connectors: [WBConnector] = []
    var viewport = WBViewport()

    init(name: String) { self.name = name }

    func item(_ id: UUID) -> WBItem? { items.first { $0.id == id } }
    func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }
}

/// One entry in the list of boards.
struct WBBoardInfo: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var modified: Date
    var itemCount: Int
}

enum WBLimits {
    static let maxItems = 2000
    static let maxConnectors = 4000
    static let maxText = 10_000
    static let maxLabel = 200
    static let maxName = 80
    static let maxBoards = 200
    static let maxFileBytes = 12 * 1024 * 1024
    static let coordinate = 200_000.0
    static let maxSide = 6_000.0
    static let minZoom = 0.1
    static let maxZoom = 4.0
}

// MARK: - Cleaning up what was read from disk or the clipboard

extension WBBoard {
    /// Brings a decoded board within every limit: numbers finite and in range, text capped, ids unique, and no
    /// connector pointing at something that isn't there. A file that was edited by hand or damaged never gets past this
    /// with anything the canvas can't draw.
    mutating func sanitize() {
        name = WBText.cleanName(name, fallback: "Untitled board")
        if items.count > WBLimits.maxItems { items = Array(items.prefix(WBLimits.maxItems)) }
        var seen = Set<UUID>()
        items = items.compactMap { raw in
            var item = raw
            guard !seen.contains(item.id) else { return nil }
            seen.insert(item.id)
            item.sanitize()
            return item
        }
        var seenConnectors = Set<UUID>()
        var pairs = Set<WBPair>()
        connectors = connectors.compactMap { raw in
            var c = raw
            guard seen.contains(c.from), seen.contains(c.to), c.from != c.to, !seenConnectors.contains(c.id) else { return nil }
            let pair = WBPair(c.from, c.to)
            guard !pairs.contains(pair) else { return nil }
            seenConnectors.insert(c.id); pairs.insert(pair)
            c.label = WBText.cap(c.label, WBLimits.maxLabel)
            return c
        }
        if connectors.count > WBLimits.maxConnectors { connectors = Array(connectors.prefix(WBLimits.maxConnectors)) }
        viewport.sanitize()
        if !modified.timeIntervalSince1970.isFinite { modified = Date() }
        if !created.timeIntervalSince1970.isFinite { created = modified }
    }
}

/// A pair of items, in either order: there is at most one connector between two items.
struct WBPair: Hashable {
    let a: UUID, b: UUID
    init(_ x: UUID, _ y: UUID) { if x.uuidString < y.uuidString { a = x; b = y } else { a = y; b = x } }
}

extension WBItem {
    mutating func sanitize() {
        func clean(_ v: Double, _ fallback: Double, _ lo: Double, _ hi: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : fallback }
        x = clean(x, 0, -WBLimits.coordinate, WBLimits.coordinate)
        y = clean(y, 0, -WBLimits.coordinate, WBLimits.coordinate)
        w = clean(w, kind.defaultSize.width, kind.minSize.width, WBLimits.maxSide)
        h = clean(h, kind.defaultSize.height, kind.minSize.height, WBLimits.maxSide)
        text = WBText.cap(text, WBLimits.maxText)
    }
}

extension WBViewport {
    mutating func sanitize() {
        zoom = zoom.isFinite ? min(max(zoom, WBLimits.minZoom), WBLimits.maxZoom) : 1
        x = x.isFinite ? min(max(x, -4_000_000), 4_000_000) : 0
        y = y.isFinite ? min(max(y, -4_000_000), 4_000_000) : 0
    }
}

enum WBText {
    static func cap(_ s: String, _ limit: Int) -> String { s.count > limit ? String(s.prefix(limit)) : s }

    static func cleanName(_ s: String, fallback: String) -> String {
        let trimmed = s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : cap(trimmed, WBLimits.maxName)
    }
}

// MARK: - Connector geometry

/// A connector worked out for the current positions of the two items it joins.
struct WBRoute {
    var points: [CGPoint]        // a polyline fine enough to draw as-is and to hit-test
    var start: CGPoint
    var end: CGPoint
    var startAngle: Double       // direction the line is travelling when it leaves, and when it arrives
    var endAngle: Double
    var mid: CGPoint
}

enum WBGeometry {
    static func route(_ c: WBConnector, from a: WBItem, to b: WBItem) -> WBRoute? {
        let ac = a.center, bc = b.center
        guard hypot(ac.x - bc.x, ac.y - bc.y) > 1 else { return nil }
        switch c.style {
        case .straight:
            let p0 = a.boundaryPoint(toward: bc), p1 = b.boundaryPoint(toward: ac)
            let angle = atan2(p1.y - p0.y, p1.x - p0.x)
            return WBRoute(points: [p0, p1], start: p0, end: p1, startAngle: angle, endAngle: angle,
                           mid: CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2))
        case .curved:
            // A gentle bow: the control point sits off to one side of the middle of the straight line.
            let dx = bc.x - ac.x, dy = bc.y - ac.y
            let length = hypot(dx, dy)
            let control = CGPoint(x: (ac.x + bc.x) / 2 - dy / length * length * 0.22, y: (ac.y + bc.y) / 2 + dx / length * length * 0.22)
            let p0 = a.boundaryPoint(toward: control), p1 = b.boundaryPoint(toward: control)
            var pts: [CGPoint] = []
            let steps = 28
            for i in 0...steps {
                let t = Double(i) / Double(steps), u = 1 - t
                pts.append(CGPoint(x: u * u * p0.x + 2 * u * t * control.x + t * t * p1.x,
                                   y: u * u * p0.y + 2 * u * t * control.y + t * t * p1.y))
            }
            let startAngle = atan2(control.y - p0.y, control.x - p0.x)
            let endAngle = atan2(p1.y - control.y, p1.x - control.x)
            let mid = CGPoint(x: 0.25 * p0.x + 0.5 * control.x + 0.25 * p1.x, y: 0.25 * p0.y + 0.5 * control.y + 0.25 * p1.y)
            return WBRoute(points: pts, start: p0, end: p1, startAngle: startAngle, endAngle: endAngle, mid: mid)
        case .elbow:
            return elbowRoute(a, b)
        }
    }

    /// Right-angled: leaves each shape through the side facing the other one.
    private static func elbowRoute(_ a: WBItem, _ b: WBItem) -> WBRoute? {
        let ar = a.rect, br = b.rect
        let horizontal = abs(b.center.x - a.center.x) >= abs(b.center.y - a.center.y)
        var pts: [CGPoint]
        let p0: CGPoint, p1: CGPoint
        let startAngle: Double, endAngle: Double
        if horizontal {
            let right = b.center.x >= a.center.x
            p0 = CGPoint(x: right ? ar.maxX : ar.minX, y: ar.midY)
            p1 = CGPoint(x: right ? br.minX : br.maxX, y: br.midY)
            let midX = (p0.x + p1.x) / 2
            pts = [p0, CGPoint(x: midX, y: p0.y), CGPoint(x: midX, y: p1.y), p1]
            startAngle = right ? 0 : .pi
            endAngle = right ? 0 : .pi
        } else {
            let down = b.center.y >= a.center.y
            p0 = CGPoint(x: ar.midX, y: down ? ar.maxY : ar.minY)
            p1 = CGPoint(x: br.midX, y: down ? br.minY : br.maxY)
            let midY = (p0.y + p1.y) / 2
            pts = [p0, CGPoint(x: p0.x, y: midY), CGPoint(x: p1.x, y: midY), p1]
            startAngle = down ? .pi / 2 : -.pi / 2
            endAngle = down ? .pi / 2 : -.pi / 2
        }
        let mid = CGPoint(x: (pts[1].x + pts[2].x) / 2, y: (pts[1].y + pts[2].y) / 2)
        return WBRoute(points: pts, start: p0, end: p1, startAngle: startAngle, endAngle: endAngle, mid: mid)
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0), 1)
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func distance(from p: CGPoint, to points: [CGPoint]) -> Double {
        guard points.count > 1 else { return .infinity }
        var best = Double.infinity
        for i in 1..<points.count { best = min(best, distance(from: p, toSegment: points[i - 1], points[i])) }
        return best
    }

    static func bounds(of items: [WBItem]) -> CGRect? {
        guard var r = items.first?.rect else { return nil }
        for item in items.dropFirst() { r = r.union(item.rect) }
        return r
    }

    static func snap(_ v: Double, to grid: Double) -> Double { (v / grid).rounded() * grid }
}

// MARK: - Resizing

enum WBHandle: CaseIterable, Sendable {
    case nw, n, ne, e, se, s, sw, w

    /// Where the handle sits on a rectangle.
    func point(on r: CGRect) -> CGPoint {
        switch self {
        case .nw: CGPoint(x: r.minX, y: r.minY)
        case .n: CGPoint(x: r.midX, y: r.minY)
        case .ne: CGPoint(x: r.maxX, y: r.minY)
        case .e: CGPoint(x: r.maxX, y: r.midY)
        case .se: CGPoint(x: r.maxX, y: r.maxY)
        case .s: CGPoint(x: r.midX, y: r.maxY)
        case .sw: CGPoint(x: r.minX, y: r.maxY)
        case .w: CGPoint(x: r.minX, y: r.midY)
        }
    }

    var movesLeft: Bool { self == .nw || self == .w || self == .sw }
    var movesRight: Bool { self == .ne || self == .e || self == .se }
    var movesTop: Bool { self == .nw || self == .n || self == .ne }
    var movesBottom: Bool { self == .sw || self == .s || self == .se }

    /// The rectangle after dragging this handle to `p`, never smaller than `minSize` and never flipping over.
    func resize(_ r: CGRect, to p: CGPoint, minSize: CGSize, keepAspect: Bool = false) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if movesLeft { minX = min(p.x, maxX - minSize.width) }
        if movesRight { maxX = max(p.x, minX + minSize.width) }
        if movesTop { minY = min(p.y, maxY - minSize.height) }
        if movesBottom { maxY = max(p.y, minY + minSize.height) }
        var out = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if keepAspect, r.width > 0, r.height > 0, (movesLeft || movesRight), (movesTop || movesBottom) {
            let ratio = r.width / r.height
            let height = max(out.width / ratio, minSize.height)
            let width = height * ratio
            out.size = CGSize(width: width, height: height)
            if movesLeft { out.origin.x = r.maxX - width }
            if movesTop { out.origin.y = r.maxY - height }
        }
        out.size.width = min(out.width, WBLimits.maxSide)
        out.size.height = min(out.height, WBLimits.maxSide)
        return out
    }
}
