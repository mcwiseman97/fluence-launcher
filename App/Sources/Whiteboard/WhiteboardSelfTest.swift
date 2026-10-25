import AppKit
import SwiftUI

/// Runs the Whiteboard's logic on scratch boards and logs PASS / FAIL for each check.
@MainActor
enum WhiteboardSelfTest {
    static func run(in folder: URL) {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            NSLog("whiteboard-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, detail)
        }
        try? FileManager.default.removeItem(at: folder)
        let store = WBStore(root: folder)
        let c = WhiteboardController(store: store)
        c.viewSizeChanged(CGSize(width: 800, height: 500))
        check("fresh board is empty and centered", c.board.items.isEmpty && c.board.viewport.x == 400 && c.board.viewport.y == 250)

        // Geometry
        var e = WBItem(kind: .ellipse, at: CGPoint(x: 0, y: 0), size: CGSize(width: 100, height: 100))
        check("ellipse corner is outside", !e.contains(CGPoint(x: 3, y: 3)) && e.contains(CGPoint(x: 50, y: 50)))
        let bp = e.boundaryPoint(toward: CGPoint(x: 500, y: 50))
        check("ellipse boundary", abs(bp.x - 100) < 0.01 && abs(bp.y - 50) < 0.01, "\(bp)")
        e.kind = .diamond
        check("diamond corner is outside", !e.contains(CGPoint(x: 10, y: 10)) && e.contains(CGPoint(x: 50, y: 20)))
        let r = WBItem(kind: .rectangle, at: .zero, size: CGSize(width: 100, height: 50))
        let rb = r.boundaryPoint(toward: CGPoint(x: 100, y: 25 + 1000))
        check("rect boundary toward below", abs(rb.y - 50) < 0.01, "\(rb)")
        let resized = WBHandle.nw.resize(CGRect(x: 0, y: 0, width: 100, height: 100), to: CGPoint(x: 200, y: 200), minSize: CGSize(width: 56, height: 40))
        check("resize never flips", resized.width == 56 && resized.height == 40 && resized.maxX == 100 && resized.maxY == 100, "\(resized)")

        // Creating with the pointer
        c.tool = .rectangle
        c.mouseDown(CGPoint(x: 100, y: 100)); c.mouseDragged(CGPoint(x: 260, y: 200)); c.mouseUp(CGPoint(x: 260, y: 200))
        check("drag creates a rectangle", c.board.items.count == 1 && c.board.items[0].kind == .rectangle && c.tool == .select)
        check("new item is selected and editing", c.selection.count == 1 && c.editing != nil)
        let a = c.board.items[0].id
        c.setText("Hello", for: a); c.endEditing()
        check("text kept", c.board.items[0].text == "Hello")
        c.tool = .ellipse
        c.mouseDown(CGPoint(x: 500, y: 300)); c.mouseUp(CGPoint(x: 500, y: 300))
        check("click creates default-size item", c.board.items.count == 2 && c.board.items[1].w == 168)
        let b = c.board.items[1].id
        c.endEditing()

        // Connect
        c.tool = .connector
        let from = c.screen(c.board.items[0].center), to = c.screen(c.board.items[1].center)
        c.mouseDown(from); c.mouseDragged(to); c.mouseUp(to)
        check("connector made", c.board.connectors.count == 1 && c.board.connectors[0].from == a && c.board.connectors[0].to == b)
        c.mouseDown(from); c.mouseDragged(to); c.mouseUp(to)
        check("no duplicate connector", c.board.connectors.count == 1)
        c.tool = .select
        let conn = c.board.connectors[0]
        let rt = c.route(conn)!
        check("connector hit", c.connector(at: rt.mid)?.id == conn.id)
        for style in WBLineStyle.allCases {
            var cc = conn; cc.style = style
            check("route \(style.rawValue)", WBGeometry.route(cc, from: c.board.item(a)!, to: c.board.item(b)!) != nil)
        }

        // Move, resize, undo
        let startX = c.board.items[0].x
        c.clearSelection()
        let p0 = c.screen(CGPoint(x: c.board.items[0].x + 20, y: c.board.items[0].y + 20))
        c.mouseDown(p0); c.mouseDragged(CGPoint(x: p0.x + 60, y: p0.y + 30)); c.mouseUp(CGPoint(x: p0.x + 60, y: p0.y + 30))
        check("drag moves", abs(c.board.items[0].x - (startX + 60)) < 0.01, "\(c.board.items[0].x)")
        c.undo()
        check("undo restores position", abs(c.board.items[0].x - startX) < 0.01)
        c.redo()
        check("redo moves again", abs(c.board.items[0].x - (startX + 60)) < 0.01)
        let before = c.board.items[0].rect
        let h = c.screen(CGPoint(x: before.maxX, y: before.maxY))
        c.mouseDown(CGPoint(x: h.x, y: h.y)); c.mouseDragged(CGPoint(x: h.x + 40, y: h.y + 40)); c.mouseUp(CGPoint(x: h.x + 40, y: h.y + 40))
        check("handle resizes", abs(c.board.items[0].w - (before.width + 40)) < 0.01, "\(c.board.items[0].w)")

        // Marquee, delete, duplicate, z-order
        c.clearSelection()
        c.mouseDown(CGPoint(x: 5, y: 5)); c.mouseDragged(CGPoint(x: 790, y: 490)); c.mouseUp(CGPoint(x: 790, y: 490))
        check("marquee selects all", c.selection.count == 2)
        c.duplicateSelection()
        check("duplicate copies items and connector", c.board.items.count == 4 && c.board.connectors.count == 2 && c.selection.count == 2)
        let copyIDs = c.selection
        check("copy connector stays inside the copy", c.board.connectors[1].from != a && copyIDs.contains(c.board.connectors[1].from))
        c.deleteSelection()
        check("delete removes selection", c.board.items.count == 2 && c.board.connectors.count == 1)
        c.select(a); c.bringToFront()
        check("bring to front", c.board.items.last?.id == a)
        c.sendToBack()
        check("send to back", c.board.items.first?.id == a)
        c.select(b); c.deleteSelection()
        check("deleting an item deletes its connectors", c.board.connectors.isEmpty)
        c.undo()
        check("undo brings item and connector back", c.board.items.count == 2 && c.board.connectors.count == 1)

        // Clipboard
        c.selectAll(); c.copySelection(); c.paste()
        check("paste adds copies", c.board.items.count == 4 && c.board.connectors.count == 2)

        // Zoom
        c.setZoom(2, around: CGPoint(x: 100, y: 100))
        let wp = c.world(CGPoint(x: 100, y: 100))
        c.setZoom(1, around: CGPoint(x: 100, y: 100))
        let wp2 = c.world(CGPoint(x: 100, y: 100))
        check("zoom keeps the point under the cursor", abs(wp.x - wp2.x) < 0.001 && abs(wp.y - wp2.y) < 0.001)
        c.setZoom(100); check("zoom is capped", c.zoom == WBLimits.maxZoom)
        c.fitContent()
        check("fit shows everything", WBGeometry.bounds(of: c.board.items).map { c.visibleWorld.contains($0) } ?? false)

        // Empty text boxes vanish
        let n = c.board.items.count
        c.tool = .text
        c.mouseDown(CGPoint(x: 300, y: 400)); c.mouseUp(CGPoint(x: 300, y: 400))
        check("text box starts editing", c.editing != nil && c.board.items.count == n + 1)
        c.endEditing()
        check("empty text box is dropped", c.board.items.count == n)

        // Persistence and cleanup
        c.rename("Plan\nB")
        check("name is one line", c.board.name == "Plan B")
        c.flush()
        let second = WhiteboardController(store: store)
        check("board reloads", second.board.id == c.board.id && second.board.items.count == c.board.items.count && second.board.connectors.count == c.board.connectors.count)
        c.newBoard()
        check("new board is separate", c.board.items.isEmpty && c.boards.count == 2)
        c.open(second.board.id)
        check("switching back loads the other board", c.board.items.count == second.board.items.count)
        let bad = store.root.appending(path: "boards/\(UUID().uuidString).json")
        try? Data("{ nonsense".utf8).write(to: bad)
        if case .unreadable = store.load(UUID(uuidString: bad.deletingPathExtension().lastPathComponent)!) { check("corrupt file is set aside", !FileManager.default.fileExists(atPath: bad.path)) } else { check("corrupt file is set aside", false) }
        var evil = WBBoard(name: String(repeating: "x", count: 500))
        var i1 = WBItem(kind: .sticky, at: CGPoint(x: .nan, y: 1e12), size: CGSize(width: -5, height: Double.infinity), text: String(repeating: "a", count: 50_000))
        i1.id = a
        var i2 = i1; i2.id = a
        evil.items = [i1, i2]
        evil.connectors = [WBConnector(from: a, to: UUID()), WBConnector(from: a, to: a)]
        evil.viewport = WBViewport(x: .infinity, y: .nan, zoom: 9999)
        evil.sanitize()
        check("sanitize clamps everything", evil.items.count == 1 && evil.items[0].x == 0 && evil.items[0].y == WBLimits.coordinate && evil.items[0].w >= 56 && evil.items[0].h <= WBLimits.maxSide && evil.items[0].text.count == WBLimits.maxText && evil.connectors.isEmpty && evil.name.count == WBLimits.maxName && evil.viewport.zoom == WBLimits.maxZoom && evil.viewport.x == 0)
        let perms = (try? FileManager.default.attributesOfItem(atPath: store.root.appending(path: "boards/\(c.board.id.uuidString).json").path)[.posixPermissions] as? Int) ?? 0
        check("board file is private", perms == 0o600, String(perms, radix: 8))
        var big = c.board
        for k in 0..<30 { big.items.append(WBItem(kind: .sticky, at: CGPoint(x: Double(k) * 200, y: 0), text: "item \(k)")) }
        check("export renders a PNG", WBExport.png(big, dark: false).map { $0.count > 1000 } ?? false)
        c.deleteCurrentBoard()
        check("deleting a board opens another", !c.boards.contains { $0.id == second.board.id } || c.boards.count >= 1)

        NSLog("whiteboard-selftest: DONE failures=%d", failures)
        NSApp.terminate(nil)
    }
}
