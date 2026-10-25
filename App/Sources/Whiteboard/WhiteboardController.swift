import AppKit
import Observation
import SwiftUI

// The Whiteboard's brain: which board is open, what's selected, and what each mouse gesture or command does.
// The canvas view only forwards raw events here (in view points, top-left origin), so the self-test can drive the
// same code paths with synthetic points.

enum WBTool: String, CaseIterable, Identifiable, Sendable {
    case select, sticky, rectangle, ellipse, diamond, text, connector, hand
    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .sticky: "Sticky note"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .diamond: "Diamond"
        case .text: "Text"
        case .connector: "Connector"
        case .hand: "Hand (pan)"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .sticky: "note.text"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .diamond: "diamond"
        case .text: "textformat"
        case .connector: "arrow.up.right"
        case .hand: "hand.raised"
        }
    }

    /// The single key that picks the tool.
    var key: String {
        switch self {
        case .select: "v"
        case .sticky: "n"
        case .rectangle: "r"
        case .ellipse: "o"
        case .diamond: "d"
        case .text: "t"
        case .connector: "c"
        case .hand: "h"
        }
    }

    var kind: WBKind? {
        switch self {
        case .sticky: .sticky
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .diamond: .diamond
        case .text: .text
        default: nil
        }
    }
}

enum WBEditing: Equatable, Sendable {
    case item(UUID)
    case label(UUID)
}

/// What the pointer is in the middle of. The canvas draws the matching feedback.
enum WBGesture {
    case none
    case pan(startViewport: WBViewport, startPoint: CGPoint)
    case move(startWorld: CGPoint, originals: [UUID: CGRect], moved: Bool)
    case resize(id: UUID, handle: WBHandle, original: CGRect, moved: Bool)
    case marquee(start: CGPoint, current: CGPoint, base: Set<UUID>)
    case create(kind: WBKind, start: CGPoint, current: CGPoint)
    case connect(from: UUID, current: CGPoint, target: UUID?)
}

/// User preferences, shared by the Settings page (through `@AppStorage`) and the canvas.
enum WBPrefs {
    static let snapKey = "whiteboard.snapToGrid"
    static let gridKey = "whiteboard.gridStyle"
    static let stickyColorKey = "whiteboard.stickyColor"
    static let confirmKey = "whiteboard.confirmBoardDelete"
    static let reopenKey = "whiteboard.reopenLast"

    static var snap: Bool {
        get { UserDefaults.standard.object(forKey: snapKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: snapKey) }
    }
    static var grid: String { UserDefaults.standard.string(forKey: gridKey) ?? "dots" }
    static var stickyColor: WBColor { WBColor(rawValue: UserDefaults.standard.string(forKey: stickyColorKey) ?? "") ?? .yellow }
    static var confirmBoardDelete: Bool { UserDefaults.standard.object(forKey: confirmKey) as? Bool ?? true }
    static var reopenLast: Bool { UserDefaults.standard.object(forKey: reopenKey) as? Bool ?? true }
    static let gridSize = 24.0
}

enum WBMeasure {
    static let padding = 10.0

    static func font(_ pts: Double) -> NSFont { NSFont.systemFont(ofSize: pts) }

    /// How tall `text` wraps to at `width`, with the same padding the item view uses.
    static func height(of text: String, width: Double, points: Double) -> Double {
        let inner = max(width - padding * 2, 10)
        let str = text.isEmpty ? "Ag" : text
        let rect = (str as NSString).boundingRect(
            with: CGSize(width: inner, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font(points)]
        )
        return ceil(rect.height) + padding * 2 - 2
    }
}

@MainActor
@Observable
final class WhiteboardController {
    static let shared = WhiteboardController()

    // MARK: State

    private(set) var board: WBBoard
    private(set) var boards: [WBBoardInfo] = []
    var selection: Set<UUID> = []
    var selectedConnector: UUID?
    var tool: WBTool = .select {
        didSet { if tool != .connector { hoverItem = nil } }
    }
    private(set) var editing: WBEditing?
    private(set) var gesture: WBGesture = .none
    var hoverItem: UUID?
    var spaceHeld = false
    var snap: Bool = WBPrefs.snap {
        didSet { WBPrefs.snap = snap }
    }
    var viewSize: CGSize = .zero
    private(set) var saveFailed = false
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored let store: WBStore
    @ObservationIgnored weak var navigation: LauncherNavigation?
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var needsPlacement = true
    @ObservationIgnored private var editBaseline: Snapshot?
    @ObservationIgnored private var editStartText = ""
    @ObservationIgnored private var editCreated = false
    @ObservationIgnored private var lastNudge = Date.distantPast
    @ObservationIgnored private var pasteSerial = 0
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    struct Snapshot { var items: [WBItem]; var connectors: [WBConnector] }

    static let pasteType = NSPasteboard.PasteboardType("com.mcwiseman.fluence.whiteboard.items")

    // MARK: Setup

    init(store: WBStore = WBStore()) {
        self.store = store
        let index = store.index()
        var opened: WBBoard?
        var failure: String?
        let order = ([WBPrefs.reopenLast ? index.last : nil].compactMap { $0 }) + index.boards.map(\.id)
        for id in order {
            switch store.load(id) {
            case .board(let b): opened = b
            case .unreadable(let moved): failure = moved.map { "A board couldn't be read and was set aside as \($0)." } ?? "A board couldn't be read."
            case .missing: break
            }
            if opened != nil { break }
        }
        board = opened ?? WBBoard(name: "My board")
        boards = store.index().boards
        if opened == nil { dirty = true; flush() }
        needsPlacement = board.viewport == WBViewport()
        startupNotice = failure
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    @ObservationIgnored var startupNotice: String?

    func screenAppeared(navigation: LauncherNavigation) {
        self.navigation = navigation
        navigation.escapeHandler = { [weak self] in self?.escape() ?? false }
        if let notice = startupNotice { navigation.show(notice); startupNotice = nil }
        refreshBoards()
    }

    func screenDisappeared() {
        endEditing()
        gesture = .none
        flush()
        navigation?.escapeHandler = nil
    }

    /// Escape closes the innermost thing first: a text edit, then a half-finished gesture or the selected tool,
    /// then the selection. Only when none of those is open does it return false so the launcher goes back.
    func escape() -> Bool {
        if editing != nil { endEditing(); return true }
        if case .none = gesture {} else { gesture = .none; return true }
        if tool != .select { tool = .select; return true }
        if !selection.isEmpty || selectedConnector != nil { clearSelection(); return true }
        return false
    }

    // MARK: Coordinates

    func world(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - board.viewport.x) / board.viewport.zoom, y: (p.y - board.viewport.y) / board.viewport.zoom)
    }

    func screen(_ w: CGPoint) -> CGPoint {
        CGPoint(x: w.x * board.viewport.zoom + board.viewport.x, y: w.y * board.viewport.zoom + board.viewport.y)
    }

    func screen(_ r: CGRect) -> CGRect {
        let o = screen(r.origin), z = board.viewport.zoom
        return CGRect(x: o.x, y: o.y, width: r.width * z, height: r.height * z)
    }

    var zoom: Double { board.viewport.zoom }
    var viewCenter: CGPoint { CGPoint(x: viewSize.width / 2, y: viewSize.height / 2) }

    /// The part of the world currently on screen.
    var visibleWorld: CGRect {
        let a = world(.zero), b = world(CGPoint(x: viewSize.width, y: viewSize.height))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    func viewSizeChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        viewSize = size
        if needsPlacement {
            needsPlacement = false
            if board.items.isEmpty {
                board.viewport = WBViewport(x: size.width / 2, y: size.height / 2, zoom: 1)
            } else {
                fitContent(animated: false)
            }
        }
    }

    // MARK: Zoom and pan

    func setZoom(_ target: Double, around p: CGPoint? = nil) {
        let anchor = p ?? viewCenter
        let old = board.viewport.zoom
        let z = min(max(target, WBLimits.minZoom), WBLimits.maxZoom)
        guard z != old else { return }
        let k = z / old
        board.viewport.x = anchor.x - (anchor.x - board.viewport.x) * k
        board.viewport.y = anchor.y - (anchor.y - board.viewport.y) * k
        board.viewport.zoom = z
        board.viewport.sanitize()
        viewChanged()
    }

    func zoom(by factor: Double, around p: CGPoint? = nil) { setZoom(board.viewport.zoom * factor, around: p) }

    func pan(by d: CGSize) {
        board.viewport.x += d.width
        board.viewport.y += d.height
        board.viewport.sanitize()
        viewChanged()
    }

    func resetZoom() { setZoom(1) }

    func fitContent(animated: Bool = true) {
        let targets = selection.isEmpty ? board.items : board.items.filter { selection.contains($0.id) }
        guard let bounds = WBGeometry.bounds(of: targets), viewSize.width > 0 else {
            board.viewport = WBViewport(x: viewSize.width / 2, y: viewSize.height / 2, zoom: 1)
            viewChanged()
            return
        }
        let pad = 48.0
        let zx = (viewSize.width - pad * 2) / max(bounds.width, 1)
        let zy = (viewSize.height - pad * 2) / max(bounds.height, 1)
        let z = min(max(min(zx, zy), WBLimits.minZoom), 1.5)
        board.viewport = WBViewport(x: viewSize.width / 2 - bounds.midX * z, y: viewSize.height / 2 - bounds.midY * z, zoom: z)
        board.viewport.sanitize()
        viewChanged()
    }

    private func viewChanged() { dirty = true; scheduleSave() }

    // MARK: Undo

    private func snapshot() -> Snapshot { Snapshot(items: board.items, connectors: board.connectors) }

    /// Saves the state before a change so Undo can bring it back.
    func checkpoint() {
        undoStack.append(snapshot())
        if undoStack.count > 150 { undoStack.removeFirst(undoStack.count - 150) }
        redoStack.removeAll()
        syncUndoFlags()
    }

    private func syncUndoFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }

    private func restore(_ s: Snapshot) {
        board.items = s.items
        board.connectors = s.connectors
        pruneSelection()
        contentChanged()
    }

    func undo() {
        endEditing()
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot())
        restore(s)
        syncUndoFlags()
    }

    func redo() {
        endEditing()
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot())
        restore(s)
        syncUndoFlags()
    }

    private func pruneSelection() {
        let ids = Set(board.items.map(\.id))
        selection = selection.filter { ids.contains($0) }
        if let c = selectedConnector, !board.connectors.contains(where: { $0.id == c }) { selectedConnector = nil }
        if let e = editing {
            switch e {
            case .item(let id): if !ids.contains(id) { editing = nil }
            case .label(let id): if !board.connectors.contains(where: { $0.id == id }) { editing = nil }
            }
        }
    }

    // MARK: Saving

    private func contentChanged() {
        board.modified = Date()
        dirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        saveTask?.cancel()
        guard dirty else { return }
        dirty = false
        let ok = store.save(board)
        if ok != !saveFailed { saveFailed = !ok }
        if !ok { navigation?.show("Couldn't save this board. Check that the disk isn't full.") }
        refreshBoards()
    }

    func refreshBoards() { boards = store.index().boards.sorted { $0.modified > $1.modified } }

    // MARK: Looking things up

    func item(at world: CGPoint) -> WBItem? {
        let slop = 2 / board.viewport.zoom
        return board.items.last { $0.contains(world, slop: slop) }
    }

    func route(_ c: WBConnector) -> WBRoute? {
        guard let a = board.item(c.from), let b = board.item(c.to) else { return nil }
        return WBGeometry.route(c, from: a, to: b)
    }

    func connector(at world: CGPoint) -> WBConnector? {
        let tolerance = 6 / board.viewport.zoom
        var best: (WBConnector, Double)?
        for c in board.connectors {
            guard let r = route(c) else { continue }
            let d = WBGeometry.distance(from: world, to: r.points)
            if d <= tolerance, d < (best?.1 ?? .infinity) { best = (c, d) }
        }
        return best?.0
    }

    /// Which resize handle of the single selected item is under a view point.
    func handle(at p: CGPoint) -> (UUID, WBHandle)? {
        guard selection.count == 1, selectedConnector == nil, let id = selection.first, let item = board.item(id) else { return nil }
        let r = screen(item.rect)
        let order: [WBHandle] = [.nw, .ne, .se, .sw, .n, .e, .s, .w]
        for h in order {
            let hp = h.point(on: r)
            if abs(hp.x - p.x) <= 8, abs(hp.y - p.y) <= 8 { return (id, h) }
        }
        return nil
    }

    func cursor(at p: CGPoint) -> NSCursor {
        if case .pan = gesture { return .closedHand }
        if spaceHeld || tool == .hand { return .openHand }
        if tool != .select { return .crosshair }
        if let (_, h) = handle(at: p) {
            switch h {
            case .n, .s: return .resizeUpDown
            case .e, .w: return .resizeLeftRight
            case .nw: return .frameResize(position: .topLeft, directions: .all)
            case .ne: return .frameResize(position: .topRight, directions: .all)
            case .sw: return .frameResize(position: .bottomLeft, directions: .all)
            case .se: return .frameResize(position: .bottomRight, directions: .all)
            }
        }
        return .arrow
    }

    // MARK: Selection

    func clearSelection() { selection = []; selectedConnector = nil }

    func select(_ id: UUID) { selection = [id]; selectedConnector = nil }

    func selectAll() { selection = Set(board.items.map(\.id)); selectedConnector = nil }

    var selectedItems: [WBItem] { board.items.filter { selection.contains($0.id) } }

    // MARK: Pointer

    private var effectiveTool: WBTool { spaceHeld ? .hand : tool }

    func mouseDown(_ p: CGPoint, shift: Bool = false, clicks: Int = 1, forcePan: Bool = false) {
        if editing != nil { endEditing() }
        let w = world(p)
        if forcePan || effectiveTool == .hand {
            gesture = .pan(startViewport: board.viewport, startPoint: p)
            return
        }
        if let kind = effectiveTool.kind {
            gesture = .create(kind: kind, start: w, current: w)
            return
        }
        if effectiveTool == .connector {
            if let hit = item(at: w) { gesture = .connect(from: hit.id, current: w, target: nil) } else { clearSelection() }
            return
        }
        // Select tool.
        if clicks >= 2 {
            if let hit = item(at: w) { select(hit.id); startEditing(.item(hit.id)); return }
            if let c = connector(at: w) { selection = []; selectedConnector = c.id; startEditing(.label(c.id)); return }
            let item = addItem(.sticky, at: w, centered: true)
            if let item { select(item.id); startEditing(.item(item.id), created: true) }
            return
        }
        if let (id, h) = handle(at: p), let item = board.item(id) {
            gesture = .resize(id: id, handle: h, original: item.rect, moved: false)
            return
        }
        if let hit = item(at: w) {
            selectedConnector = nil
            if shift {
                if selection.contains(hit.id) { selection.remove(hit.id); gesture = .none; return }
                selection.insert(hit.id)
            } else if !selection.contains(hit.id) {
                selection = [hit.id]
            }
            let originals = Dictionary(uniqueKeysWithValues: selectedItems.map { ($0.id, $0.rect) })
            gesture = .move(startWorld: w, originals: originals, moved: false)
            return
        }
        if let c = connector(at: w) {
            selection = []
            selectedConnector = c.id
            gesture = .none
            return
        }
        let base = shift ? selection : []
        if !shift { clearSelection() }
        gesture = .marquee(start: w, current: w, base: base)
    }

    func mouseDragged(_ p: CGPoint, shift: Bool = false) {
        let w = world(p)
        switch gesture {
        case .none:
            break
        case .pan(let start, let from):
            board.viewport.x = start.x + (p.x - from.x)
            board.viewport.y = start.y + (p.y - from.y)
            board.viewport.sanitize()
            viewChanged()
        case .move(let startWorld, let originals, let moved):
            var dx = w.x - startWorld.x, dy = w.y - startWorld.y
            if !moved {
                // A click that wobbles a couple of points is still a click.
                guard hypot(dx, dy) * board.viewport.zoom > 3 else { return }
                checkpoint()
            }
            if snap, let anchor = originals.values.first {
                dx = WBGeometry.snap(anchor.minX + dx, to: WBPrefs.gridSize) - anchor.minX
                dy = WBGeometry.snap(anchor.minY + dy, to: WBPrefs.gridSize) - anchor.minY
            }
            for (id, r) in originals {
                guard let i = board.index(id) else { continue }
                board.items[i].x = min(max(r.minX + dx, -WBLimits.coordinate), WBLimits.coordinate)
                board.items[i].y = min(max(r.minY + dy, -WBLimits.coordinate), WBLimits.coordinate)
            }
            gesture = .move(startWorld: startWorld, originals: originals, moved: true)
            contentChanged()
        case .resize(let id, let handle, let original, let moved):
            guard let i = board.index(id) else { gesture = .none; return }
            if !moved { checkpoint() }
            var target = w
            if snap { target = CGPoint(x: WBGeometry.snap(w.x, to: WBPrefs.gridSize), y: WBGeometry.snap(w.y, to: WBPrefs.gridSize)) }
            var rect = handle.resize(original, to: target, minSize: board.items[i].kind.minSize, keepAspect: shift)
            if board.items[i].kind == .text {
                // Text keeps the height its words need; only the width is the user's choice.
                rect.size.height = WBMeasure.height(of: board.items[i].text, width: rect.width, points: board.items[i].size.points)
                if handle.movesTop { rect.origin.y = original.maxY - rect.height }
            }
            board.items[i].rect = rect
            gesture = .resize(id: id, handle: handle, original: original, moved: true)
            contentChanged()
        case .marquee(let start, _, let base):
            let rect = CGRect(x: min(start.x, w.x), y: min(start.y, w.y), width: abs(w.x - start.x), height: abs(w.y - start.y))
            selection = base.union(board.items.filter { $0.rect.intersects(rect) }.map(\.id))
            gesture = .marquee(start: start, current: w, base: base)
        case .create(let kind, let start, _):
            gesture = .create(kind: kind, start: start, current: w)
        case .connect(let from, _, _):
            let target = item(at: w).flatMap { $0.id == from ? nil : $0.id }
            gesture = .connect(from: from, current: w, target: target)
        }
    }

    func mouseUp(_ p: CGPoint) {
        let w = world(p)
        defer { gesture = .none }
        switch gesture {
        case .create(let kind, let start, _):
            var rect: CGRect
            let drag = hypot(w.x - start.x, w.y - start.y) * board.viewport.zoom
            if drag < 5 {
                let s = kind.defaultSize
                rect = CGRect(x: start.x - s.width / 2, y: start.y - s.height / 2, width: s.width, height: s.height)
            } else {
                rect = CGRect(x: min(start.x, w.x), y: min(start.y, w.y), width: abs(w.x - start.x), height: abs(w.y - start.y))
                rect.size.width = max(rect.width, kind.minSize.width)
                rect.size.height = max(rect.height, kind.minSize.height)
            }
            if let item = addItem(kind, rect: rect) {
                select(item.id)
                tool = .select
                startEditing(.item(item.id), created: true)
            }
        case .connect(let from, _, let target):
            if let target, let c = connect(from, target) {
                selection = []
                selectedConnector = c.id
            }
        case .move(_, _, let moved):
            if moved { flush() }
        case .resize(_, _, _, let moved):
            if moved { flush() }
        default:
            break
        }
    }

    func mouseMoved(_ p: CGPoint) {
        let hit = tool == .connector ? item(at: world(p))?.id : nil
        if hit != hoverItem { hoverItem = hit }
    }

    // MARK: Creating and changing things

    @discardableResult
    func addItem(_ kind: WBKind, at p: CGPoint, centered: Bool = true) -> WBItem? {
        let s = kind.defaultSize
        let origin = centered ? CGPoint(x: p.x - s.width / 2, y: p.y - s.height / 2) : p
        return addItem(kind, rect: CGRect(origin: origin, size: s))
    }

    @discardableResult
    func addItem(_ kind: WBKind, rect: CGRect, text: String = "") -> WBItem? {
        guard board.items.count < WBLimits.maxItems else {
            navigation?.show("This board is full (\(WBLimits.maxItems) items). Start another board.")
            return nil
        }
        checkpoint()
        var r = rect
        if snap {
            r.origin = CGPoint(x: WBGeometry.snap(r.minX, to: WBPrefs.gridSize), y: WBGeometry.snap(r.minY, to: WBPrefs.gridSize))
        }
        var item = WBItem(kind: kind, at: r.origin, size: r.size, color: kind == .sticky ? WBPrefs.stickyColor : nil, text: WBText.cap(text, WBLimits.maxText))
        item.sanitize()
        board.items.append(item)
        contentChanged()
        return item
    }

    /// Adds a new item in the middle of the view (toolbar buttons, the menu and paste use this).
    @discardableResult
    func addAtCenter(_ kind: WBKind) -> WBItem? {
        let item = addItem(kind, at: world(viewCenter))
        if let item { select(item.id); tool = .select; startEditing(.item(item.id), created: true) }
        return item
    }

    func connect(_ from: UUID, _ to: UUID) -> WBConnector? {
        guard from != to, board.item(from) != nil, board.item(to) != nil else { return nil }
        let pair = WBPair(from, to)
        if let existing = board.connectors.first(where: { WBPair($0.from, $0.to) == pair }) { return existing }
        guard board.connectors.count < WBLimits.maxConnectors else { return nil }
        checkpoint()
        let c = WBConnector(from: from, to: to)
        board.connectors.append(c)
        contentChanged()
        return c
    }

    func deleteSelection() {
        endEditing()
        if let c = selectedConnector {
            checkpoint()
            board.connectors.removeAll { $0.id == c }
            selectedConnector = nil
            contentChanged()
            return
        }
        guard !selection.isEmpty else { return }
        checkpoint()
        let ids = selection
        board.items.removeAll { ids.contains($0.id) }
        board.connectors.removeAll { ids.contains($0.from) || ids.contains($0.to) }
        selection = []
        contentChanged()
    }

    func duplicateSelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        insert(items: items, connectors: board.connectors.filter { selection.contains($0.from) && selection.contains($0.to) }, offset: CGSize(width: 24, height: 24))
    }

    /// Adds copies (fresh ids) of items and the connectors between them, then selects the copies.
    private func insert(items: [WBItem], connectors: [WBConnector], offset: CGSize) {
        guard board.items.count + items.count <= WBLimits.maxItems else {
            navigation?.show("There isn't room for that many more items on this board.")
            return
        }
        checkpoint()
        var map: [UUID: UUID] = [:]
        var made: [WBItem] = []
        for old in items {
            var item = old
            item.id = UUID()
            item.x += offset.width
            item.y += offset.height
            item.sanitize()
            map[old.id] = item.id
            made.append(item)
        }
        board.items.append(contentsOf: made)
        for c in connectors {
            guard let f = map[c.from], let t = map[c.to] else { continue }
            var copy = c
            copy.id = UUID(); copy.from = f; copy.to = t
            board.connectors.append(copy)
        }
        selection = Set(made.map(\.id))
        selectedConnector = nil
        contentChanged()
    }

    // MARK: Clipboard

    private struct Clip: Codable { var items: [WBItem]; var connectors: [WBConnector] }

    func copySelection() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let clip = Clip(items: items, connectors: board.connectors.filter { selection.contains($0.from) && selection.contains($0.to) })
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = try? JSONEncoder().encode(clip) { pb.setData(data, forType: Self.pasteType) }
        // Anything else can still read the words.
        let words = items.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !words.isEmpty { pb.setString(words, forType: .string) }
        pasteSerial = 0
    }

    func cutSelection() { copySelection(); deleteSelection() }

    func paste() {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: Self.pasteType), data.count < WBLimits.maxFileBytes,
           let clip = try? JSONDecoder().decode(Clip.self, from: data) {
            var scratch = WBBoard(name: "x")
            scratch.items = clip.items
            scratch.connectors = clip.connectors
            scratch.sanitize()
            guard let bounds = WBGeometry.bounds(of: scratch.items) else { return }
            pasteSerial += 1
            var offset = CGSize(width: 24 * Double(pasteSerial), height: 24 * Double(pasteSerial))
            if !visibleWorld.intersects(bounds) {
                let c = world(viewCenter)
                offset = CGSize(width: c.x - bounds.midX, height: c.y - bounds.midY)
            }
            insert(items: scratch.items, connectors: scratch.connectors, offset: offset)
            return
        }
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let c = world(viewCenter)
            let s = WBKind.sticky.defaultSize
            let rect = CGRect(x: c.x - s.width / 2 + Double(pasteSerial % 6) * 20, y: c.y - s.height / 2 + Double(pasteSerial % 6) * 20, width: s.width, height: s.height)
            pasteSerial += 1
            if let item = addItem(.sticky, rect: rect, text: text) { select(item.id) }
            return
        }
        navigation?.show("Nothing on the clipboard to paste.")
    }

    // MARK: Arranging and styling

    func bringToFront() {
        guard !selection.isEmpty else { return }
        checkpoint()
        let front = board.items.filter { selection.contains($0.id) }
        board.items.removeAll { selection.contains($0.id) }
        board.items.append(contentsOf: front)
        contentChanged()
    }

    func sendToBack() {
        guard !selection.isEmpty else { return }
        checkpoint()
        let back = board.items.filter { selection.contains($0.id) }
        board.items.removeAll { selection.contains($0.id) }
        board.items.insert(contentsOf: back, at: 0)
        contentChanged()
    }

    func nudge(dx: Double, dy: Double) {
        guard !selection.isEmpty else { return }
        if Date().timeIntervalSince(lastNudge) > 0.8 { checkpoint() }
        lastNudge = Date()
        for i in board.items.indices where selection.contains(board.items[i].id) {
            board.items[i].x = min(max(board.items[i].x + dx, -WBLimits.coordinate), WBLimits.coordinate)
            board.items[i].y = min(max(board.items[i].y + dy, -WBLimits.coordinate), WBLimits.coordinate)
        }
        contentChanged()
    }

    func setColor(_ color: WBColor) {
        if let c = selectedConnector, let i = board.connectors.firstIndex(where: { $0.id == c }) {
            checkpoint(); board.connectors[i].color = color; contentChanged(); return
        }
        guard !selection.isEmpty else { return }
        checkpoint()
        for i in board.items.indices where selection.contains(board.items[i].id) { board.items[i].color = color }
        contentChanged()
    }

    func setFontSize(_ size: WBFontSize) {
        guard !selection.isEmpty else { return }
        checkpoint()
        for i in board.items.indices where selection.contains(board.items[i].id) {
            board.items[i].size = size
            if board.items[i].kind == .text { fit(i) }
        }
        contentChanged()
    }

    func updateConnector(_ id: UUID, _ change: (inout WBConnector) -> Void) {
        guard let i = board.connectors.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        change(&board.connectors[i])
        contentChanged()
    }

    func reverse(_ id: UUID) { updateConnector(id) { swap(&$0.from, &$0.to) } }

    var selectedConnectorValue: WBConnector? { selectedConnector.flatMap { id in board.connectors.first { $0.id == id } } }

    /// A text item grows or shrinks to fit its words.
    private func fit(_ i: Int) {
        let item = board.items[i]
        let h = max(item.kind.minSize.height, WBMeasure.height(of: item.text, width: item.w, points: item.size.points))
        if abs(h - item.h) > 0.5 { board.items[i].h = min(h, WBLimits.maxSide) }
    }

    // MARK: Text editing

    func startEditing(_ target: WBEditing, created: Bool = false) {
        endEditing()
        switch target {
        case .item(let id):
            guard let item = board.item(id) else { return }
            editStartText = item.text
        case .label(let id):
            guard let c = board.connectors.first(where: { $0.id == id }) else { return }
            editStartText = c.label
        }
        // If this edit follows creating the item, Undo should remove the item, so the baseline is the state before it.
        editBaseline = created ? undoStack.last : snapshot()
        editCreated = created
        editing = target
    }

    func endEditing() {
        guard let target = editing else { return }
        editing = nil
        let baseline = editBaseline
        editBaseline = nil
        var changed = false
        switch target {
        case .item(let id):
            guard let i = board.index(id) else { return }
            let text = board.items[i].text
            changed = text != editStartText
            if board.items[i].kind == .text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // An empty text box is invisible clutter: drop it. If it was just made, drop its undo step too.
                board.items.remove(at: i)
                board.connectors.removeAll { $0.from == id || $0.to == id }
                selection.remove(id)
                if editCreated, !undoStack.isEmpty { undoStack.removeLast(); syncUndoFlags() } else if let baseline { pushBaseline(baseline) }
                contentChanged()
                return
            }
        case .label(let id):
            guard let c = board.connectors.first(where: { $0.id == id }) else { return }
            changed = c.label != editStartText
        }
        if changed, !editCreated, let baseline { pushBaseline(baseline) }
        if changed || editCreated { contentChanged() }
    }

    private func pushBaseline(_ s: Snapshot) {
        undoStack.append(s)
        redoStack.removeAll()
        syncUndoFlags()
    }

    func text(for id: UUID) -> String { board.item(id)?.text ?? "" }

    func setText(_ text: String, for id: UUID) {
        guard let i = board.index(id) else { return }
        let capped = WBText.cap(text, WBLimits.maxText)
        guard capped != board.items[i].text else { return }
        board.items[i].text = capped
        if board.items[i].kind == .text { fit(i) }
        contentChanged()
    }

    func label(for id: UUID) -> String { board.connectors.first { $0.id == id }?.label ?? "" }

    func setLabel(_ text: String, for id: UUID) {
        guard let i = board.connectors.firstIndex(where: { $0.id == id }) else { return }
        let capped = WBText.cap(text.replacingOccurrences(of: "\n", with: " "), WBLimits.maxLabel)
        guard capped != board.connectors[i].label else { return }
        board.connectors[i].label = capped
        contentChanged()
    }

    // MARK: Boards

    func rename(_ name: String) {
        let clean = WBText.cleanName(name, fallback: board.name)
        guard clean != board.name else { return }
        board.name = clean
        contentChanged()
        flush()
    }

    private func resetForNewBoard(_ b: WBBoard) {
        endEditing()
        flush()
        board = b
        selection = []; selectedConnector = nil; gesture = .none; tool = .select
        undoStack = []; redoStack = []; syncUndoFlags()
        needsPlacement = b.viewport == WBViewport()
        if viewSize != .zero { viewSizeChanged(viewSize) }
        store.setLast(b.id)
    }

    func newBoard() {
        guard boards.count < WBLimits.maxBoards else { navigation?.show("That's a lot of boards. Delete one first."); return }
        var b = WBBoard(name: uniqueName("Board"))
        b.viewport = WBViewport()
        resetForNewBoard(b)
        dirty = true
        flush()
    }

    func duplicateBoard() {
        guard boards.count < WBLimits.maxBoards else { navigation?.show("That's a lot of boards. Delete one first."); return }
        flush()
        var b = board
        b.id = UUID()
        b.name = uniqueName(board.name + " copy")
        b.created = Date(); b.modified = Date()
        resetForNewBoard(b)
        dirty = true
        flush()
    }

    func open(_ id: UUID) {
        guard id != board.id else { return }
        switch store.load(id) {
        case .board(let b): resetForNewBoard(b)
        case .missing: navigation?.show("That board is gone."); refreshBoards()
        case .unreadable(let moved):
            navigation?.show(moved.map { "That board couldn't be read and was set aside as \($0)." } ?? "That board couldn't be read.")
            refreshBoards()
        }
    }

    func requestDeleteBoard() {
        let name = board.name
        let go: @MainActor () -> Void = { [weak self] in self?.deleteCurrentBoard() }
        if WBPrefs.confirmBoardDelete, let navigation {
            navigation.confirmation = PendingConfirmation(
                title: "Delete “\(name)”?",
                message: "The board and everything on it will be deleted. This can't be undone.",
                confirmTitle: "Delete Board", action: go)
        } else {
            go()
        }
    }

    func deleteCurrentBoard() {
        let id = board.id
        editing = nil
        editBaseline = nil
        dirty = false
        saveTask?.cancel()
        store.delete(id)
        let rest = store.index().boards.sorted { $0.modified > $1.modified }
        if let next = rest.first, case .board(let b) = store.load(next.id) {
            resetForNewBoard(b)
        } else {
            var b = WBBoard(name: "My board")
            b.viewport = WBViewport()
            resetForNewBoard(b)
            dirty = true
            flush()
        }
        refreshBoards()
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(boards.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}
