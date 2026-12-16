import AppKit
import FluenceFiles
import Foundation
import Observation
import SwiftUI

/// The notch side of Folder Rules: a ring while a wave is sorted, and one notification per batch, never one per file.
@MainActor
enum FRNotch {
    static let summariesKey = "folderRulesSummaries"

    static func progress(done: Int, total: Int, folder: String) {
        let activity = NotchActivity(id: "folder-rules", leading: .ring(progress: Double(done) / Double(max(total, 1)), symbol: "folder.badge.gearshape"),
                                     trailing: .text("Sorting \(total - done)"), tint: .teal, module: nil,
                                     accessibilityText: "Folder Rules is sorting \(total - done) files in \(folder)")
        NotchActivityCenter.shared.show(activity, for: 3, animated: done == 0)
    }

    static func finished(_ batch: FRBatch, forced: Bool) {
        let done = batch.items.filter { $0.error == nil && $0.ops.contains(where: \.done) }
        let failed = batch.items.filter { $0.error != nil }
        guard !done.isEmpty || !failed.isEmpty else { return }
        guard forced || UserDefaults.standard.object(forKey: summariesKey) as? Bool ?? true else { return }
        let renamed = done.filter { $0.ops.contains { $0.kind == .rename || ($0.kind == .move && ($0.from as NSString).lastPathComponent != ($0.to as NSString).lastPathComponent) } }.count
        let moved = done.filter { $0.ops.contains { $0.kind == .move } }.count
        var parts: [String] = []
        if renamed > 0 { parts.append("renamed \(renamed)") }
        if moved > 0 { parts.append("moved \(moved)") }
        if !failed.isEmpty { parts.append("\(failed.count) couldn't be changed") }
        let title = done.count == 1 ? "Sorted “\(done[0].finalName)” in \(batch.folderName)" : "Sorted \(done.count) files in \(batch.folderName)"
        let body = (parts.isEmpty ? "Tagged and noted." : parts.joined(separator: ", ").capitalizedFirst + ".") + " Undo it from Folder Rules."
        NotificationHub.shared.post(app: "Folder Rules", title: title, body: body, symbol: "folder.badge.gearshape")
    }

    static func waiting(count: Int, folder: String) {
        guard UserDefaults.standard.object(forKey: summariesKey) as? Bool ?? true else { return }
        NotificationHub.shared.post(app: "Folder Rules", title: count == 1 ? "1 file waiting in \(folder)" : "\(count) files waiting in \(folder)",
                                    body: "Review them in Folder Rules: nothing changes until you approve.", symbol: "checklist")
    }

    static func bigBatch(count: Int, folder: String) {
        NotificationHub.shared.post(app: "Folder Rules", title: "\(count) files ready to sort in \(folder)",
                                    body: "A batch this big waits for a look first. Review it in Folder Rules.", symbol: "exclamationmark.triangle")
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// What the screens show and change: the rules file, files waiting for a look, and history.
@MainActor
@Observable
final class FRStore {
    static let shared = FRStore()
    static let pausedKey = "folderRulesPausedAll"

    private(set) var config = FRConfig()
    private(set) var pending: [FRPending] = []
    private(set) var history: [FRBatch] = []
    private(set) var working = 0
    private(set) var notice: String?
    private(set) var loops: [String] = []
    private(set) var scanCounts: [UUID: Int] = [:]
    var pausedAll: Bool {
        didSet { UserDefaults.standard.set(pausedAll, forKey: Self.pausedKey); push() }
    }
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var pendingNotice: [UUID: Int] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init() { pausedAll = UserDefaults.standard.bool(forKey: Self.pausedKey) }

    @ObservationIgnored private var historyLoaded = false

    /// The rules and waiting files. History is read only when a screen shows it.
    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        config = ToolStorage.load(FRConfig.self, tool: FRJournal.tool, file: "rules.json") ?? FRConfig()
        pending = ToolStorage.load([FRPending].self, tool: FRJournal.tool, file: "pending.json") ?? []
        loops = FRPaths.loops(in: config)
    }

    func loadHistoryIfNeeded() {
        guard !historyLoaded else { return }
        reloadHistory()
    }

    func reloadHistory() {
        historyLoaded = true
        let fresh = FRJournal.all(limit: 200)
        // Batches that arrived while reading stay.
        history = (history.filter { b in !fresh.contains { $0.id == b.id } } + fresh).sorted { $0.date > $1.date }
    }

    /// Starts watching (at launch, when the tool is on).
    func start() {
        loadIfNeeded()
        guard !running else { return }
        running = true
        Task.detached(priority: .utility) { FRJournal.prune() }
        // Timers don't run while the Mac sleeps, so age rules are checked again on waking.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task {
                try? await Task.sleep(for: .seconds(30))
                await FREngine.shared.runAgeRules()
            }
        }
        Task {
            await FREngine.shared.setUpdates { update in FRStore.shared.receive(update) }
            await FREngine.shared.apply(config, pausedAll: pausedAll)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver); self.wakeObserver = nil }
        Task { await FREngine.shared.stop() }
    }

    private func push() {
        guard running else { return }
        let c = config, p = pausedAll
        Task { await FREngine.shared.apply(c, pausedAll: p) }
    }

    private func save() {
        ToolStorage.save(config, tool: FRJournal.tool, file: "rules.json")
        loops = FRPaths.loops(in: config)
        push()
    }

    private func savePending() { ToolStorage.save(pending, tool: FRJournal.tool, file: "pending.json") }

    func receive(_ update: FRUpdate) {
        switch update {
        case .pending(let items):
            // A file already waiting is replaced by its newer plan.
            pending.removeAll { old in items.contains { $0.path == old.path && $0.folderID == old.folderID } }
            pending.insert(contentsOf: items, at: 0)
            if pending.count > 2000 { pending = Array(pending.prefix(2000)) }
            savePending()
            for item in items where item.reason != .largeBatch && item.reason != .paused { pendingNotice[item.folderID, default: 0] += 1 }
            scheduleWaitingNotice()
        case .batch(let batch):
            history.removeAll { $0.id == batch.id }
            history.insert(batch, at: 0)
        case .working(let n):
            working = n
        case .folderPaused(_, let message):
            notice = message
            NotificationHub.shared.post(app: "Folder Rules", title: "Folder Rules paused a folder", body: message, symbol: "pause.circle")
        case .scanned(let id, let n):
            scanCounts[id] = n
        }
    }

    /// One "files waiting" notification per quiet spell, not one per file.
    private func scheduleWaitingNotice() {
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            for (id, count) in pendingNotice where count > 0 {
                if let folder = folder(id) { FRNotch.waiting(count: count, folder: folder.name) }
            }
            pendingNotice = [:]
        }
    }

    // MARK: Folders

    func folder(_ id: UUID) -> FRFolder? { config.folders.first { $0.id == id } }

    /// Adds a folder in Preview with the chosen starting rules. Returns an error message when it can't be watched.
    @discardableResult
    func addFolder(_ rawPath: String, preset: FRPreset) -> String? {
        let path = FRPaths.standard(URL(fileURLWithPath: FRPaths.standard(rawPath)).resolvingSymlinksInPath().path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return "That folder isn't there." }
        if let why = FRPaths.watchBlockReason(path) { return why }
        if config.folders.contains(where: { $0.path == path }) { return "That folder is already watched." }
        var folder = FRFolder(path: path, mode: .preview, depth: FRPaths.isInICloud(path) ? .allSubfolders : .topLevel)
        folder.rules = preset.rules(for: path)
        config.folders.append(folder)
        save()
        return nil
    }

    func update(_ folder: FRFolder) {
        guard let i = config.folders.firstIndex(where: { $0.id == folder.id }) else { return }
        config.folders[i] = folder
        save()
    }

    /// Stops watching a folder. Its files and history are untouched.
    func removeFolder(_ id: UUID) {
        config.folders.removeAll { $0.id == id }
        pending.removeAll { $0.folderID == id }
        savePending()
        save()
    }

    func setRule(_ rule: FRRule, in folderID: UUID) {
        guard var folder = folder(folderID) else { return }
        if let i = folder.rules.firstIndex(where: { $0.id == rule.id }) { folder.rules[i] = rule } else { folder.rules.append(rule) }
        update(folder)
    }

    func deleteRule(_ ruleID: UUID, in folderID: UUID) {
        guard var folder = folder(folderID) else { return }
        folder.rules.removeAll { $0.id == ruleID }
        update(folder)
    }

    func moveRule(in folderID: UUID, from: IndexSet, to: Int) {
        guard var folder = folder(folderID) else { return }
        folder.rules.move(fromOffsets: from, toOffset: to)
        update(folder)
    }

    func runExisting(_ folderID: UUID) {
        scanCounts[folderID] = nil
        Task { await FREngine.shared.runExisting(folderID) }
    }

    func resume(_ folderID: UUID) {
        notice = nil
        Task { await FREngine.shared.resume(folder: folderID) }
    }

    // MARK: Waiting files

    func pending(in folderID: UUID?) -> [FRPending] { folderID.map { id in pending.filter { $0.folderID == id } } ?? pending }

    func approve(_ ids: Set<UUID>) {
        let items = pending.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }
        pending.removeAll { ids.contains($0.id) }
        savePending()
        for (folderID, group) in Dictionary(grouping: items, by: \.folderID) where group.contains(where: { $0.reason == .preview }) {
            if var folder = folder(folderID) {
                folder.approvedInPreview += group.filter { $0.reason == .preview }.count
                if let i = config.folders.firstIndex(where: { $0.id == folderID }) { config.folders[i] = folder }
            }
        }
        ToolStorage.save(config, tool: FRJournal.tool, file: "rules.json")
        Task {
            let batches = await FREngine.shared.approve(items)
            for batch in batches { FRNotch.finished(batch, forced: false) }
        }
    }

    /// Leaves files as they are and stops showing them.
    func skip(_ ids: Set<UUID>) {
        pending.removeAll { ids.contains($0.id) }
        savePending()
    }

    func undo(_ batch: FRBatch, items: Set<UUID>? = nil) {
        Task { _ = await FREngine.shared.undo(batchID: batch.id, items: items) }
    }

    func test(_ rule: FRRule, in folderID: UUID) async -> [FRTestResult] {
        // The engine needs the folder's current rules, without starting to watch anything.
        await FREngine.shared.use(config)
        return await FREngine.shared.test(rule: rule, in: folderID)
    }

    var todayCount: [UUID: Int] {
        let start = Calendar.current.startOfDay(for: Date())
        var counts: [UUID: Int] = [:]
        for batch in history where batch.date >= start { counts[batch.folderID, default: 0] += batch.activeItems.count }
        return counts
    }

    var interrupted: [FRBatch] { history.filter { !$0.complete } }
}
