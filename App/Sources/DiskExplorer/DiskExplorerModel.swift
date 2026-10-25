import AppKit
import Observation
import SwiftUI

/// Somewhere that can be scanned.
struct DiskTarget: Identifiable, Hashable {
    var id: String { displayPath }
    var title: String
    var symbol: String
    /// What is read.
    var scanPath: String
    /// What the user sees and acts on. Differs from `scanPath` only for the startup disk.
    var displayPath: String
    var isVolume = false
    var total: Int64?
    var free: Int64?

    var used: Int64? { total.flatMap { t in free.map { max(0, t - $0) } } }
}

/// What is about to happen, spelled out for the confirmation card.
struct DiskPlan {
    enum Kind: Equatable { case trash, move(URL) }
    struct Line: Identifiable { var id: String { item.path }; var item: DiskItemRef; var node: DiskNode?; var warnings: [String]; var finalName: String }
    struct Blocked: Identifiable { var id = UUID(); var name: String; var reason: String }

    var kind: Kind
    var lines: [Line]
    var blocked: [Blocked]
    var crossVolume = false
    var totalBytes: Int64 { lines.reduce(0) { $0 + $1.item.size } }
    var problem: String?
}

@MainActor
@Observable
final class DiskExplorerModel {
    static let shared = DiskExplorerModel(journal: .shared, persist: true)

    enum Phase: Equatable { case choosing, scanning, ready }
    enum ViewMode: String, CaseIterable, Identifiable { case map = "Map", list = "List"; var id: String { rawValue } }
    enum SortKey: String, CaseIterable { case name, size, items, modified, kind }

    let journal: DiskJournal
    private let persist: Bool

    private(set) var phase: Phase = .choosing
    private(set) var targets: [DiskTarget] = []
    private(set) var target: DiskTarget?
    private(set) var root: DiskNode?
    private(set) var current: DiskNode?
    /// Bumped whenever the tree changes under the screen, so views redraw.
    private(set) var revision = 0
    private(set) var scanSnapshot = DiskScanner.Snapshot()
    private(set) var topLevel: [DiskScanner.TopLevel] = []
    private(set) var scanStarted = Date()
    private(set) var scanFinished: Date?
    private(set) var capacity: (total: Int64, free: Int64)?

    var selection: [DiskNode] = []
    private(set) var focus: DiskNode?
    private(set) var hovered: DiskNode?
    var plan: DiskPlan?
    private(set) var working = false
    private(set) var workingText = ""
    var banner: Banner?

    var viewMode: ViewMode = .map { didSet { remember() } }
    var colorMode: DiskColorMode = .type { didSet { remember(); revision += 1 } }
    var sortKey: SortKey = .size
    var sortAscending = false
    var query = ""

    struct Banner: Equatable {
        enum Kind { case success, warning, failure }
        var kind: Kind
        var text: String
        var detail: String?
        var undoable: UUID?
        var openTrash = false
    }

    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    @ObservationIgnored private var detached: [UUID: [(node: DiskNode, parent: DiskNode)]] = [:]
    /// Where tests send "Move to…" instead of asking with a file panel.
    @ObservationIgnored var testDestination: URL?
    @ObservationIgnored var navigation: LauncherNavigation?

    init(journal: DiskJournal, persist: Bool) {
        self.journal = journal
        self.persist = persist
        if persist {
            let d = UserDefaults.standard
            if let v = d.string(forKey: "diskExplorer.view"), let m = ViewMode(rawValue: v) { viewMode = m }
            if let c = d.string(forKey: "diskExplorer.color"), let m = DiskColorMode(rawValue: c) { colorMode = m }
        }
        refreshTargets()
    }

    private func remember() {
        guard persist else { return }
        UserDefaults.standard.set(viewMode.rawValue, forKey: "diskExplorer.view")
        UserDefaults.standard.set(colorMode.rawValue, forKey: "diskExplorer.color")
    }

    // MARK: Targets

    func refreshTargets() {
        let home = NSHomeDirectory()
        var list: [DiskTarget] = []
        let rootName = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "Macintosh HD"
        var startup = DiskTarget(title: rootName, symbol: "internaldrive", scanPath: "/System/Volumes/Data", displayPath: "/", isVolume: true)
        (startup.total, startup.free) = Self.capacity(of: "/System/Volumes/Data")
        list.append(startup)
        var homeTarget = DiskTarget(title: "Home Folder", symbol: "house", scanPath: home, displayPath: home)
        (homeTarget.total, homeTarget.free) = (nil, nil)
        list.append(homeTarget)
        for (title, symbol, folder) in [("Downloads", "arrow.down.circle", "Downloads"), ("Documents", "doc", "Documents"), ("Desktop", "menubar.dock.rectangle", "Desktop"),
                                        ("Movies", "film", "Movies"), ("Library", "books.vertical", "Library")] {
            let path = home + "/" + folder
            if FileManager.default.fileExists(atPath: path) { list.append(DiskTarget(title: title, symbol: symbol, scanPath: path, displayPath: path)) }
        }
        if FileManager.default.fileExists(atPath: "/Applications") { list.append(DiskTarget(title: "Applications", symbol: "square.grid.2x2", scanPath: "/Applications", displayPath: "/Applications")) }
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey, .volumeIsBrowsableKey]
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            guard url.path.hasPrefix("/Volumes/"), let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsRootFileSystem != true else { continue }
            var target = DiskTarget(title: values.volumeName ?? url.lastPathComponent, symbol: values.volumeIsLocal == true ? "externaldrive" : "network",
                                    scanPath: url.path, displayPath: url.path, isVolume: true)
            (target.total, target.free) = Self.capacity(of: url.path)
            list.append(target)
        }
        targets = list
    }

    nonisolated static func capacity(of path: String) -> (Int64?, Int64?) {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let total = values?.volumeTotalCapacity.map(Int64.init)
        let free = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
        return (total, free)
    }

    func target(forFolder url: URL) -> DiskTarget {
        let path = url.standardizedFileURL.path
        var target = DiskTarget(title: url.lastPathComponent.isEmpty ? path : url.lastPathComponent, symbol: "folder", scanPath: path, displayPath: path)
        if path == "/" { target = targets.first { $0.displayPath == "/" } ?? target }
        return target
    }

    // MARK: Scanning

    func scan(_ target: DiskTarget) {
        cancelScan()
        self.target = target
        root = nil
        current = nil
        selection = []
        focus = nil
        plan = nil
        banner = nil
        scanSnapshot = .init()
        topLevel = []
        scanStarted = Date()
        scanFinished = nil
        phase = .scanning
        revision += 1
        let scanner = DiskScanner()
        self.scanner = scanner
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.scanner === scanner, self.phase == .scanning else { return }
                let (snapshot, top) = scanner.progress()
                self.scanSnapshot = snapshot
                self.topLevel = top.sorted { $0.size > $1.size }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        let scanPath = target.scanPath, displayPath = target.displayPath
        Task.detached(priority: .utility) { [weak self] in
            let result = scanner.scan(path: scanPath, displayPath: displayPath)
            await MainActor.run { self?.finish(result, scanner: scanner, target: target) }
        }
    }

    func cancelScan() {
        scanner?.cancel()
        scanner = nil
        pollTask?.cancel()
        if phase == .scanning { phase = root == nil ? .choosing : .ready }
    }

    func chooseFolder() {
        AppDelegate.shared?.suspendLauncher()
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "Scan"
            panel.message = "Choose a folder or drive to see what's using its space."
            NSApp.activate(ignoringOtherApps: true)
            let response = await panel.begin()
            AppDelegate.shared?.resumeLauncher()
            if response == .OK, let url = panel.url { scan(target(forFolder: url)) }
        }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier("public.file-url") }) else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { self.scan(self.target(forFolder: url)) }
            }
        }
        return true
    }

    func rescan() { if let target { scan(target) } }

    func chooseAnother() {
        cancelScan()
        root = nil
        current = nil
        selection = []
        plan = nil
        phase = .choosing
        refreshTargets()
        revision += 1
    }

    private func finish(_ result: DiskNode?, scanner: DiskScanner, target: DiskTarget) {
        guard self.scanner === scanner else { return }
        self.scanner = nil
        pollTask?.cancel()
        guard let result else {
            phase = .choosing
            return
        }
        scanFinished = Date()
        scanSnapshot = scanner.progress().0
        root = result
        current = result
        let (total, free) = Self.capacity(of: target.scanPath)
        capacity = target.isVolume ? total.flatMap { t in free.map { (t, $0) } } : nil
        phase = .ready
        revision += 1
    }

    func installForTest(root: DiskNode) {
        self.root = root
        current = root
        target = DiskTarget(title: "Test", symbol: "folder", scanPath: root.name, displayPath: root.name)
        selection = []
        focus = nil
        phase = .ready
        revision += 1
    }

    // MARK: Moving around

    var breadcrumbs: [DiskNode] { current?.ancestors() ?? [] }
    var canGoUp: Bool { current?.parent != nil }

    func goUp() {
        guard let parent = current?.parent else { return }
        let from = current
        navigate(to: parent)
        if let from { select(from, toggle: false, extend: false) }
    }

    func navigate(to folder: DiskNode) {
        guard folder.isDirectory, folder.isInside(root ?? folder) else { return }
        current = folder
        selection = []
        focus = nil
        query = ""
        revision += 1
    }

    /// Opens a folder; a file gets its Quick Look.
    func open(_ node: DiskNode) {
        if node.isAggregate { return }
        if node.isDirectory, !node.isUnreadable, !node.isOtherVolume { navigate(to: node) } else if !node.isDirectory { select(node, toggle: false, extend: false); quickLookSelection() }
    }

    func openSelection() { if let node = focus ?? selection.first { open(node) } }

    func hover(_ node: DiskNode?) { hovered = node }

    func select(_ node: DiskNode, toggle: Bool, extend: Bool) {
        if toggle {
            if let i = selection.firstIndex(of: node) { selection.remove(at: i) } else { selection.append(node) }
        } else if extend, let anchor = focus, anchor.parent === node.parent, let siblings = node.parent?.children,
                  let a = siblings.firstIndex(of: anchor), let b = siblings.firstIndex(of: node) {
            selection = Array(siblings[min(a, b)...max(a, b)]).filter { !$0.isAggregate }
        } else {
            selection = [node]
        }
        focus = node
    }

    func clearSelection() { selection = []; focus = nil }

    var selectionIDs: Set<ObjectIdentifier> { Set(selection.map(\.id)) }
    var selectedBytes: Int64 { selection.reduce(0) { $0 + $1.size } }

    // MARK: The list

    var listItems: [DiskNode] {
        guard let current else { return [] }
        var items = current.children
        let needle = query.trimmingCharacters(in: .whitespaces)
        if !needle.isEmpty { items = items.filter { $0.name.localizedCaseInsensitiveContains(needle) } }
        let ascending = sortAscending
        func ordered<T: Comparable>(_ key: (DiskNode) -> T) -> [DiskNode] {
            items.sorted { a, b in
                if a.isAggregate != b.isAggregate { return b.isAggregate }
                let x = key(a), y = key(b)
                return x == y ? a.name.localizedStandardCompare(b.name) == .orderedAscending : (ascending ? x < y : x > y)
            }
        }
        switch sortKey {
        case .name: return items.sorted { a, b in
            if a.isAggregate != b.isAggregate { return b.isAggregate }
            let r = a.name.localizedStandardCompare(b.name)
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
        case .size: return ordered { $0.size }
        case .items: return ordered { $0.itemCount }
        case .modified: return ordered { $0.newest }
        case .kind: return ordered { Self.kindName(of: $0) }
        }
    }

    func setSort(_ key: SortKey) {
        if sortKey == key { sortAscending.toggle() } else { sortKey = key; sortAscending = key == .name || key == .kind }
    }

    nonisolated static func kindName(of node: DiskNode) -> String {
        if node.isAggregate { return "Smaller items" }
        if node.isDirectory { return node.isPackage ? (node.name.hasSuffix(".app") ? "Application" : "Package") : "Folder" }
        if node.isSymlink { return "Alias" }
        let ext = (node.name as NSString).pathExtension
        return ext.isEmpty ? node.category.title : ext.uppercased() + " file"
    }

    // MARK: Actions on the selection

    private var actionable: [DiskNode] { selection.filter { !$0.isAggregate && !$0.isRoot && !$0.isOtherVolume } }

    func revealSelection() {
        let urls = actionable.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func copyPath(_ nodes: [DiskNode]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(nodes.map(\.path).joined(separator: "\n"), forType: .string)
        navigation?.show("Copied the path")
    }

    func quickLookSelection() {
        guard let node = (focus ?? selection.first), !node.isAggregate, RenameFileOps.exists(node.path) else { return }
        navigation?.quickLookURL = node.url
    }

    func contextMenu(for node: DiskNode) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let isFolder = node.isDirectory && !node.isUnreadable && !node.isOtherVolume
        if isFolder { add("Open Folder", "folder") { [weak self] in self?.navigate(to: node) } }
        if !node.isAggregate {
            add("Quick Look", "eye", enabled: !node.isDirectory || node.isPackage) { [weak self] in self?.quickLookSelection() }
            add("Reveal in Finder", "magnifyingglass") { [weak self] in self?.revealSelection() }
            add(selection.count > 1 ? "Copy Paths" : "Copy Path", "doc.on.doc") { [weak self] in self?.copyPath(self?.selection ?? [node]) }
            menu.addItem(.separator())
            add(selection.count > 1 ? "Move \(selection.count) Items to…" : "Move to…", "folder.badge.plus") { [weak self] in self?.requestMove() }
            add(selection.count > 1 ? "Move \(selection.count) Items to Trash" : "Move to Trash", "trash") { [weak self] in self?.requestTrash() }
        }
        return menu
    }

    // MARK: Planning

    private func ref(_ node: DiskNode) -> DiskItemRef {
        DiskItemRef(path: node.path, name: node.name, size: node.size, isDirectory: node.isDirectory, identity: DiskOperations.identity(of: node.path))
    }

    func requestTrash() {
        let nodes = actionable
        guard !nodes.isEmpty, !working else { return }
        makePlan(nodes, kind: .trash)
    }

    func requestMove() {
        let nodes = actionable
        guard !nodes.isEmpty, !working else { return }
        if let destination = testDestination { makePlan(nodes, kind: .move(destination)); return }
        AppDelegate.shared?.suspendLauncher()
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "Move Here"
            panel.message = nodes.count == 1 ? "Choose where to move “\(nodes[0].name)”." : "Choose where to move these \(nodes.count) items."
            NSApp.activate(ignoringOtherApps: true)
            let response = await panel.begin()
            AppDelegate.shared?.resumeLauncher()
            if response == .OK, let url = panel.url { makePlan(nodes, kind: .move(url)) }
        }
    }

    func makePlan(_ nodes: [DiskNode], kind: DiskPlan.Kind) {
        var lines: [DiskPlan.Line] = []
        var blocked: [DiskPlan.Blocked] = []
        // A folder and something inside it chosen together: only the folder moves.
        let top = nodes.filter { n in !nodes.contains { $0 !== n && n.isInside($0) } }
        var problem: String?
        var cross = false
        if case .move(let folder) = kind {
            problem = DiskOperations.destinationProblem(folder, for: top.map(ref))
        }
        for node in top {
            let item = ref(node)
            if let reason = DiskGuard.blockReason(for: item) { blocked.append(.init(name: node.name, reason: reason)); continue }
            var finalName = node.name
            if case .move(let folder) = kind {
                finalName = DiskOperations.freeName(node.name, in: folder)
                if !DiskOperations.sameVolume(item.path, folder.path) { cross = true }
            }
            lines.append(.init(item: item, node: node, warnings: DiskGuard.warnings(for: item), finalName: finalName))
        }
        if lines.isEmpty {
            show(Banner(kind: .failure, text: blocked.count == 1 ? "“\(blocked[0].name)” can't be removed" : "Nothing here can be removed",
                        detail: blocked.first?.reason ?? problem))
            return
        }
        plan = DiskPlan(kind: kind, lines: lines, blocked: blocked, crossVolume: cross, problem: problem)
    }

    func cancelPlan() { plan = nil }

    // MARK: Doing it

    func confirmPlan() {
        guard let plan, plan.problem == nil, !working else { return }
        self.plan = nil
        let items = plan.lines.map(\.item)
        let nodeByPath = Dictionary(plan.lines.compactMap { l in l.node.map { (l.item.path, $0) } }, uniquingKeysWith: { a, _ in a })
        let batchID = UUID()
        working = true
        workingText = items.count == 1 ? "Moving “\(items[0].name)”…" : "Moving \(items.count) items…"
        let journal = self.journal
        let kind = plan.kind
        Task.detached(priority: .userInitiated) { [weak self] in
            let box = RecordBox()
            let outcome: DiskOperations.Outcome
            let save: ([DiskRecord]) -> Void = { done in
                // Written as each item finishes, so a crash mid-way still leaves everything undoable.
                box.set(done)
                Task { @MainActor in journal.record(DiskBatch(id: batchID, records: box.get())) }
            }
            switch kind {
            case .trash: outcome = DiskOperations.moveToTrash(items, journal: save)
            case .move(let folder): outcome = DiskOperations.moveItems(items, to: folder, journal: save)
            }
            await MainActor.run { self?.finishAction(outcome, batchID: batchID, kind: kind, nodes: nodeByPath) }
        }
    }

    private func finishAction(_ outcome: DiskOperations.Outcome, batchID: UUID, kind: DiskPlan.Kind, nodes: [String: DiskNode]) {
        working = false
        journal.record(DiskBatch(id: batchID, records: outcome.done))
        var memory: [(DiskNode, DiskNode)] = []
        for record in outcome.done {
            if let node = nodes[record.from], let parent = node.parent {
                memory.append((node, parent))
                node.detach()
            }
        }
        if !memory.isEmpty { detached[batchID] = memory.map { (node: $0.0, parent: $0.1) } }
        selection.removeAll { node in memory.contains { $0.0 === node } }
        if let f = focus, memory.contains(where: { $0.0 === f }) { focus = nil }
        revision += 1
        let freed = ExplorerFormat.bytes(outcome.movedBytes)
        let n = outcome.done.count
        let skipped = outcome.skipped
        var detail: String?
        if !skipped.isEmpty { detail = skipped.prefix(2).map { "\($0.name): \($0.reason)" }.joined(separator: " · ") }
        if n == 0 {
            show(Banner(kind: .failure, text: "Nothing was moved", detail: detail))
            return
        }
        let name = n == 1 ? "“\(URL(fileURLWithPath: outcome.done[0].from).lastPathComponent)”" : "\(n) items"
        switch kind {
        case .trash:
            show(Banner(kind: skipped.isEmpty ? .success : .warning, text: "Moved \(name) to the Trash",
                        detail: skipped.isEmpty ? "\(freed) is freed once the Trash is emptied" : detail, undoable: batchID, openTrash: true))
        case .move(let folder):
            let cross = outcome.done.contains { $0.kind == .copyThenTrash }
            show(Banner(kind: skipped.isEmpty ? .success : .warning, text: "Moved \(name) to \(folder.lastPathComponent)",
                        detail: skipped.isEmpty ? (cross ? "Originals are in the Trash. Empty it to free \(freed)" : "\(freed) moved") : detail, undoable: batchID, openTrash: cross))
        }
    }

    func undo(_ batch: DiskBatch) {
        guard !working else { return }
        working = true
        workingText = "Putting things back…"
        let records = batch.records
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = DiskOperations.undo(records)
            await MainActor.run { self?.finishUndo(batch, outcome) }
        }
    }

    private func finishUndo(_ batch: DiskBatch, _ outcome: DiskOperations.UndoOutcome) {
        working = false
        if outcome.problems.isEmpty {
            journal.forget(batch.id)
            var restoredInPlace = false
            if let memory = detached.removeValue(forKey: batch.id) {
                restoredInPlace = true
                for (node, parent) in memory where parent.isInside(root ?? parent) && node.parent == nil { node.reattach(to: parent) }
            }
            revision += 1
            show(Banner(kind: .success, text: outcome.restored == 1 ? "Put it back" : "Put \(outcome.restored) items back",
                        detail: restoredInPlace ? nil : "Scan again to refresh the map"))
        } else {
            show(Banner(kind: .warning, text: "Put \(outcome.restored) back; \(outcome.problems.count) couldn't be", detail: outcome.problems.prefix(2).joined(separator: " · ")))
        }
    }

    func show(_ banner: Banner) {
        self.banner = banner
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(banner.kind == .success ? 12 : 20))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    func dismissBanner() { banner = nil }

    func screenAppeared(navigation: LauncherNavigation) {
        releaseTask?.cancel()
        self.navigation = navigation
        navigation.escapeHandler = { [weak self] in
            guard let self, self.plan != nil, !self.working else { return false }
            self.plan = nil
            return true
        }
        refreshTargets()
    }

    func screenDisappeared() {
        navigation?.escapeHandler = nil
        // A big tree is tens of megabytes: let it go if the screen stays closed, and stop a scan nobody is watching.
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self, self.plan == nil, !self.working else { return }
            self.cancelScan()
            self.root = nil
            self.current = nil
            self.selection = []
            self.focus = nil
            self.hovered = nil
            self.detached = [:]
            self.phase = .choosing
            self.revision += 1
        }
    }
}

private final class RecordBox: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [DiskRecord] = []
    func set(_ r: [DiskRecord]) { lock.lock(); records = r; lock.unlock() }
    func get() -> [DiskRecord] { lock.lock(); defer { lock.unlock() }; return records }
}

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private var handler: (@MainActor () -> Void)?
    convenience init(title: String, action: @escaping @MainActor () -> Void) {
        self.init(title: title, action: #selector(run), keyEquivalent: "")
        handler = action
        target = self
    }
    @objc private func run() { handler?() }
}

extension DiskNode {
    /// Puts a node taken out by `detach` back, adding its size to every folder above.
    func reattach(to parent: DiskNode) {
        guard self.parent == nil else { return }
        self.parent = parent
        parent.children.append(self)
        parent.children.sort { $0.size > $1.size }
        var node: DiskNode? = parent
        while let n = node {
            n.size += size
            n.itemCount += itemCount + 1
            n.unreadableCount += unreadableCount
            if isDirectory, n.categoryBytes.count == categoryBytes.count {
                for i in categoryBytes.indices { n.categoryBytes[i] += categoryBytes[i] }
            } else if n.categoryBytes.indices.contains(category.rawValue) {
                n.categoryBytes[category.rawValue] += size
            }
            node = n.parent
        }
    }
}
