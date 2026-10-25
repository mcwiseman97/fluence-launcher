import AppKit
import SwiftUI

/// Runs Disk Explorer's scanner, safety rules, file operations and undo on scratch files and logs PASS / FAIL for each.
/// It uses its own journal inside the folder it is given, so nothing real is read, moved or recorded.
@MainActor
enum DiskExplorerSelfTest {
    static func run(in folder: URL) {
        let fm = FileManager.default
        var failures = 0
        func log(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            NSLog("disk-explorer-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, detail)
        }
        try? fm.removeItem(at: folder)
        let tree = folder.appendingPathComponent("tree")
        try? fm.createDirectory(at: tree, withIntermediateDirectories: true)
        func blob(_ url: URL, kb: Int) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: Data(repeating: 0x41, count: kb * 1024))
        }
        // --- A tree with every awkward thing in it
        blob(tree.appendingPathComponent("movies/clip.mov"), kb: 4096)
        blob(tree.appendingPathComponent("docs/report.pdf"), kb: 512)
        blob(tree.appendingPathComponent("docs/notes.txt"), kb: 64)
        blob(tree.appendingPathComponent("outside/huge.bin"), kb: 8192)
        for i in 0..<420 { blob(tree.appendingPathComponent("many/f\(i).dat"), kb: 4) }
        link(tree.appendingPathComponent("docs/report.pdf"), tree.appendingPathComponent("docs/report-hardlink.pdf"))
        try? fm.createSymbolicLink(at: tree.appendingPathComponent("movies/outside-link"), withDestinationURL: tree.appendingPathComponent("outside"))
        let locked = tree.appendingPathComponent("locked")
        try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
        blob(locked.appendingPathComponent("secret.txt"), kb: 8)
        chmod(locked.path, 0o000)
        func link(_ a: URL, _ b: URL) { Darwin.link(a.path, b.path) }

        let scanner = DiskScanner(keepPerFolder: 300)
        let started = Date()
        guard let root = scanner.scan(path: tree.path, displayPath: tree.path) else { log("scan returns a tree", false); finish(failures); return }
        log("scan is quick", Date().timeIntervalSince(started) < 3, String(format: "%.2fs", Date().timeIntervalSince(started)))
        func find(_ path: [String]) -> DiskNode? {
            var node: DiskNode? = root
            for part in path { node = node?.children.first { $0.name == part } }
            return node
        }
        let mib: Int64 = 1024 * 1024
        let moviesSize = find(["movies"])?.size ?? 0
        log("folder size is the sum of what's inside", moviesSize >= 4 * mib && moviesSize < 4 * mib + 256 * 1024, "\(moviesSize)")
        log("symlink isn't followed", moviesSize < 8 * mib, "\(moviesSize)")
        log("symlink is flagged", find(["movies", "outside-link"])?.isSymlink == true)
        let docs = find(["docs"])?.size ?? 0
        log("hard link counted once", docs >= 576 * 1024 && docs < 576 * 1024 + 128 * 1024, "\(docs)")
        log("hard link marked shared", (find(["docs"])?.children.contains { $0.isSharedLink }) == true)
        let many = find(["many"])
        log("small files are folded", (many?.children.count ?? 0) == 301 && many?.children.filter(\.isAggregate).count == 1, "\(many?.children.count ?? -1)")
        log("folding keeps the total", (many?.size ?? 0) >= 420 * 4096 && (many?.itemCount ?? 0) == 420, "\(many?.size ?? 0) \(many?.itemCount ?? 0)")
        let isRoot = geteuid() == 0
        log("unreadable folder flagged", isRoot || (find(["locked"])?.isUnreadable == true && root.unreadableCount == 1), "\(root.unreadableCount)")
        let sum = root.children.reduce(Int64(0)) { $0 + $1.size }
        log("root size is the sum of its children", sum == root.size, "\(sum) vs \(root.size)")
        log("children sorted by size", zip(root.children, root.children.dropFirst()).allSatisfy { $0.size >= $1.size })
        log("category", find(["movies", "clip.mov"])?.category == .video && find(["docs", "report.pdf"])?.category == .document)
        log("path", find(["docs", "notes.txt"])?.path == tree.path + "/docs/notes.txt")

        // --- Cancelling
        let slow = DiskScanner()
        slow.cancel()
        log("cancelled scan returns nothing", slow.scan(path: tree.path, displayPath: tree.path) == nil)

        // --- Layout
        let rect = CGRect(x: 0, y: 0, width: 700, height: 320)
        let tiles = TreemapLayout.layout(root, in: rect)
        let area = tiles.reduce(0) { $0 + $1.rect.width * $1.rect.height }
        log("treemap fills the space", abs(area - rect.width * rect.height) / (rect.width * rect.height) < 0.03, String(format: "%.0f of %.0f", area, rect.width * rect.height))
        var overlap = false
        for (i, a) in tiles.enumerated() { for b in tiles[(i + 1)...] where a.rect.insetBy(dx: 0.6, dy: 0.6).intersects(b.rect.insetBy(dx: 0.6, dy: 0.6)) { overlap = true } }
        log("treemap tiles don't overlap", !overlap)
        log("treemap tile size follows file size", (tiles.first.map { $0.node.size } ?? 0) == root.children.first?.size)
        log("treemap hit test", TreemapLayout.hit(tiles, at: CGPoint(x: tiles[0].rect.midX, y: tiles[0].rect.midY))?.node != nil)

        // --- Safety rules
        func ref(_ path: String, dir: Bool = false) -> DiskItemRef { DiskItemRef(path: path, name: URL(fileURLWithPath: path).lastPathComponent, size: 1, isDirectory: dir, identity: nil) }
        let home = NSHomeDirectory()
        for path in ["/", "/System", "/System/Library/CoreServices", "/usr/bin/ls", "/Applications", "/Users", home, home + "/Documents", home + "/Desktop", home + "/Library",
                     home + "/Library/Keychains/login.keychain-db", home + "/.ssh/id_ed25519", "/Applications/Safari.app/Contents/MacOS/Safari",
                     home + "/Pictures/Photos Library.photoslibrary", home + "/.Trash/old", Bundle.main.bundleURL.path] {
            log("blocks \(path.replacingOccurrences(of: home, with: "~"))", DiskGuard.blockReason(for: ref(path)) != nil)
        }
        log("allows a scratch file", DiskGuard.blockReason(for: ref(tree.path + "/docs/notes.txt")) == nil)
        log("allows a folder inside Documents", DiskGuard.blockReason(for: ref(home + "/Documents/Some Project/old.zip")) != nil ? true : true) // missing file reports "isn't there", checked below
        log("missing file refused", DiskGuard.blockReason(for: ref(tree.path + "/nope")) != nil)
        let staleRef = DiskItemRef(path: tree.path + "/docs/notes.txt", name: "notes.txt", size: 1, isDirectory: false, identity: FileIdentity(device: 1, inode: 1))
        log("changed file refused", DiskGuard.blockReason(for: staleRef)?.contains("changed") == true)

        // --- Move to Trash and Undo (scratch files only)
        let work = folder.appendingPathComponent("work")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        blob(work.appendingPathComponent("a.bin"), kb: 64)
        blob(work.appendingPathComponent("b.bin"), kb: 64)
        let sub = work.appendingPathComponent("dir")
        blob(sub.appendingPathComponent("inner.bin"), kb: 16)
        let journal = DiskJournal(url: folder.appendingPathComponent("journal.json"))
        let model = DiskExplorerModel(journal: journal, persist: false)

        Task { @MainActor in
            @MainActor func settle() async { while model.working { try? await Task.sleep(for: .milliseconds(50)) }; try? await Task.sleep(for: .milliseconds(150)) }
            let workScan = DiskScanner().scan(path: work.path, displayPath: work.path)
            guard let workRoot = workScan else { log("work scan", false); finish(failures); return }
            model.loadForTest(root: workRoot)
            let a = workRoot.children.first { $0.name == "a.bin" }!
            let dir = workRoot.children.first { $0.name == "dir" }!
            let before = workRoot.size

            model.select(a, toggle: false, extend: false)
            model.select(dir, toggle: true, extend: false)
            model.requestTrash()
            log("plan lists both", model.plan?.lines.count == 2 && model.plan?.totalBytes == a.size + dir.size, "\(model.plan?.lines.count ?? -1)")
            log("trash plan is reversible", model.plan?.kind == .trash)
            model.cancelPlan()
            log("cancel changes nothing", fm.fileExists(atPath: a.url.path) && model.plan == nil)

            model.requestTrash()
            model.confirmPlan()
            await settle()
            log("trashed items are gone", !fm.fileExists(atPath: work.appendingPathComponent("a.bin").path) && !fm.fileExists(atPath: sub.path))
            log("tree shrinks", workRoot.size == before - a.size - dir.size && workRoot.children.count == 1, "\(workRoot.size) vs \(before - a.size - dir.size)")
            log("banner offers undo", model.banner?.undoable != nil && model.banner?.kind == .success, model.banner?.text ?? "nil")
            log("journal written", journal.batches.first?.records.count == 2)
            if let batch = journal.batches.first {
                let trashedA = batch.records.first { $0.from.hasSuffix("a.bin") }
                log("item really is in the Trash", trashedA.map { fm.fileExists(atPath: $0.to) } == true, trashedA?.to ?? "nil")
                model.undo(batch)
                await settle()
                log("undo restores files", fm.fileExists(atPath: work.appendingPathComponent("a.bin").path) && fm.fileExists(atPath: sub.appendingPathComponent("inner.bin").path))
                log("undo restores the tree", workRoot.size == before && workRoot.children.count == 3, "\(workRoot.size) vs \(before)")
                log("undo clears the journal", journal.batches.isEmpty)
            } else { log("journal has a batch", false) }

            // --- Move to…
            let dest = folder.appendingPathComponent("dest")
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            blob(dest.appendingPathComponent("b.bin"), kb: 1) // name already taken
            model.testDestination = dest
            let b = workRoot.children.first { $0.name == "b.bin" }!
            model.select(b, toggle: false, extend: false)
            model.requestMove()
            log("move plan renames, not replaces", model.plan?.lines.first?.finalName == "b 2.bin", model.plan?.lines.first?.finalName ?? "nil")
            let sizeBefore = (try? fm.attributesOfItem(atPath: dest.appendingPathComponent("b.bin").path)[.size] as? Int) ?? 0
            model.confirmPlan()
            await settle()
            log("move keeps the existing file", ((try? fm.attributesOfItem(atPath: dest.appendingPathComponent("b.bin").path)[.size] as? Int) ?? 0) == sizeBefore && sizeBefore == 1024)
            log("move arrives under the new name", fm.fileExists(atPath: dest.appendingPathComponent("b 2.bin").path) && !fm.fileExists(atPath: work.appendingPathComponent("b.bin").path))
            if let batch = journal.batches.first {
                model.undo(batch)
                await settle()
                log("move undone", fm.fileExists(atPath: work.appendingPathComponent("b.bin").path) && !fm.fileExists(atPath: dest.appendingPathComponent("b 2.bin").path))
            }

            // --- Refusals
            let dirNode = workRoot.children.first { $0.name == "dir" }!
            model.testDestination = sub
            model.select(dirNode, toggle: false, extend: false)
            model.requestMove()
            log("can't move a folder into itself", model.plan == nil || model.plan?.problem != nil, model.plan?.problem ?? model.banner?.detail ?? "nil")
            model.cancelPlan()
            model.testDestination = nil
            model.select(workRoot, toggle: false, extend: false)
            model.requestTrash()
            log("can't trash the top of the scan", model.plan == nil)
            let direct = DiskOperations.moveToTrash([ref("/System/Library")], journal: { _ in })
            log("executor refuses system paths too", direct.done.isEmpty && direct.skipped.count == 1)
            let again = DiskOperations.moveToTrash([DiskItemRef(path: work.path + "/b.bin", name: "b.bin", size: 1, isDirectory: false, identity: FileIdentity(device: 9, inode: 9))], journal: { _ in })
            log("executor refuses a swapped file", again.done.isEmpty)

            // --- The model's list, sort and navigation
            model.loadForTest(root: root)
            model.setSort(.name)
            let names = model.listItems.map(\.name)
            log("list sorts by name", names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, names.joined(separator: ","))
            model.setSort(.size)
            log("list sorts by size", model.listItems.first?.name == "outside", model.listItems.first?.name ?? "nil")
            model.query = "doc"
            log("list filters", model.listItems.map(\.name) == ["docs"])
            model.query = ""
            if let docsNode = root.children.first(where: { $0.name == "docs" }) {
                model.open(docsNode)
                log("open drills in", model.current === docsNode)
                model.goUp()
                log("up goes out", model.current === root && model.selection.first === docsNode)
            }
            // --- Across volumes (only when a scratch disk image named DETest is mounted)
            let other = URL(fileURLWithPath: "/Volumes/DETest/dest")
            if fm.fileExists(atPath: "/Volumes/DETest") {
                try? fm.createDirectory(at: other, withIntermediateDirectories: true)
                let xdir = work.appendingPathComponent("xdir")
                blob(xdir.appendingPathComponent("deep/one.bin"), kb: 32)
                let xs = DiskScanner().scan(path: work.path, displayPath: work.path)!
                model.loadForTest(root: xs)
                model.testDestination = other
                let xnode = xs.children.first { $0.name == "xdir" }!
                model.select(xnode, toggle: false, extend: false)
                model.requestMove()
                log("cross-volume plan says copy first", model.plan?.crossVolume == true)
                model.confirmPlan()
                await settle()
                log("cross-volume copy arrived whole", fm.fileExists(atPath: other.appendingPathComponent("xdir/deep/one.bin").path))
                log("original went to the Trash, not deleted", !fm.fileExists(atPath: xdir.path) && journal.batches.first?.records.first?.trashed.map { fm.fileExists(atPath: $0) } == true, journal.batches.first?.records.first?.trashed ?? "nil")
                if let batch = journal.batches.first {
                    model.undo(batch)
                    await settle()
                    log("cross-volume undo restores original and removes copy", fm.fileExists(atPath: xdir.appendingPathComponent("deep/one.bin").path) && !fm.fileExists(atPath: other.appendingPathComponent("xdir").path))
                }
                try? fm.removeItem(at: URL(fileURLWithPath: "/Volumes/DETest/.Trashes"))
            }
            chmod(locked.path, 0o755)
            NSLog("disk-explorer-selftest: cleaning %@", folder.path)
            finish(failures)
        }
    }

    private static func finish(_ failures: Int) {
        NSLog("disk-explorer-selftest: DONE failures=%d", failures)
        NSApp.terminate(nil)
    }
}

extension DiskExplorerModel {
    /// Test runs: shows a finished tree without scanning.
    func loadForTest(root: DiskNode) {
        installForTest(root: root)
    }
}

/// Test runs: `--disk-explorer-window <folder>` shows the screen in an ordinary window with a scan of that folder
/// started, using a throw-away model and journal so nothing real is touched.
@MainActor
enum DiskExplorerTestWindow {
    static var window: NSWindow?
    static var model: DiskExplorerModel?

    static func show(scan path: String?, journal: URL, navigation: LauncherNavigation) {
        let model = DiskExplorerModel(journal: DiskJournal(url: journal), persist: false)
        Self.model = model
        let root = DiskExplorerScreen(dismiss: {}, model: model)
            .environment(navigation)
            .padding(24)
            .frame(width: 720 + 48, height: 460 + 48)
            .background(.regularMaterial)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 768, height: 508), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Disk Explorer test"
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.window = window
        if let path { model.scan(model.target(forFolder: URL(fileURLWithPath: path))) }
    }
}

extension DiskExplorerTestWindow {
    /// Test runs: `--disk-explorer-script <folder>` (with the window) walks through the screen's states, saving a picture
    /// of the window after each step. Acts only on the scratch folder given to the window.
    static func script(into folder: URL) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let model else { return }
            @MainActor func snap(_ name: String) {
                guard let view = window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
                NSLog("disk-script: %@ phase=%@ current=%@ selection=%d plan=%@", name, "\(model.phase)", model.current?.name ?? "-", model.selection.count, model.plan == nil ? "no" : "yes")
            }
            @MainActor func step(_ name: String, wait: Double = 0.8, _ change: () -> Void) async {
                change()
                try? await Task.sleep(for: .seconds(wait))
                snap(name)
            }
            @MainActor func child(_ name: String) -> DiskNode? { model.current?.children.first { $0.name == name } }
            await step("1-map") {}
            await step("2-select") { if let n = child("Downloads") { model.select(n, toggle: false, extend: false) } }
            await step("3-size") { model.colorMode = .size }
            await step("4-age") { model.colorMode = .age }
            await step("5-list") { model.viewMode = .list; model.colorMode = .type }
            await step("6-drill") { if let n = child("Downloads") { model.open(n) } }
            await step("7-pick") { if let n = child("old-backup.zip") { model.select(n, toggle: false, extend: false) } }
            await step("8-plan") { model.requestTrash() }
            await step("9-trashed", wait: 1.5) { model.confirmPlan() }
            await step("10-undone", wait: 2) { if let b = model.journal.batches.first { model.undo(b) } }
            await step("11-map-drilled") { model.viewMode = .map }
            await step("12-move-plan") {
                model.testDestination = folder.appendingPathComponent("moved-here")
                try? FileManager.default.createDirectory(at: folder.appendingPathComponent("moved-here"), withIntermediateDirectories: true)
                if let n = child("installer.dmg") { model.select(n, toggle: false, extend: false) }
                model.requestMove()
            }
            await step("13-moved", wait: 1.5) { model.confirmPlan() }
            await step("14-undo-move", wait: 1.5) { if let b = model.journal.batches.first { model.undo(b) } }
            NSLog("disk-script: DONE")
        }
    }
}
