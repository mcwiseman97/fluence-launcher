import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The state behind the Smart Rename screen. One instance lives for the whole run of the app, so the launcher can
/// close (for a file chooser, say) and come back to exactly the same batch.
@MainActor
@Observable
final class SmartRenameModel {
    static let shared = SmartRenameModel(journal: .shared, persist: true)
    static let maxFiles = 3000
    private static let settingsKey = "smartRename.settings"

    let journal: RenameJournal
    private let persist: Bool

    private(set) var files: [RenameFile] = []
    var excluded: Set<UUID> = []
    var settings = RenameSettings() {
        didSet {
            guard settings != oldValue else { return }
            if persist, let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
            settingsDidChange()
        }
    }

    private(set) var rows: [RenameRow] = []
    private(set) var planning = false
    var banner: Banner?
    private(set) var working = false
    private(set) var ocrProgress: (done: Int, total: Int)?
    private(set) var readingFinder = false

    struct Banner: Equatable {
        enum Kind { case success, warning, failure }
        var kind: Kind
        var text: String
        var detail: String?
        /// The batch this message can undo.
        var undoable: UUID?
        /// Folder to reveal the renamed files in.
        var reveal: [URL] = []
    }

    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var metaTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?

    init(journal: RenameJournal, persist: Bool) {
        self.journal = journal
        self.persist = persist
        if persist, let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode(RenameSettings.self, from: data) {
            settings = saved
        }
    }

    // MARK: Derived

    var problem: RenamePlanner.SettingsProblem? { RenamePlanner.problem(in: settings) }
    var unknownTokens: [String] { RenameTokens.unknown(in: settings.pattern) }
    var readyCount: Int { rows.filter { $0.status.willRename }.count }
    var numberedCount: Int { rows.filter { $0.status == .numbered }.count }
    var unchangedCount: Int { rows.filter { $0.status == .unchanged }.count }
    var skippedCount: Int { rows.filter { if case .problem = $0.status { true } else { false } }.count }
    var conflictCount: Int { rows.filter { if case .conflict = $0.status { true } else { false } }.count }
    var excludedCount: Int { rows.filter { $0.status == .excluded }.count }
    var canApply: Bool { !working && problem == nil && readyCount > 0 }
    var lastBatch: RenameBatch? { journal.batches.first }

    // MARK: Opening

    @ObservationIgnored private var lastTouched = Date.distantPast
    @ObservationIgnored private var choosing = false

    /// Called when the screen shows. A batch left from a while ago is dropped; if Finder was the app in front, its
    /// selection becomes the batch.
    func screenAppeared() {
        if choosing { choosing = false; return }
        if Date().timeIntervalSince(lastTouched) > 600 { clear() }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
        Task {
            let paths = await Task.detached { FinderSelection.paths() }.value
            guard !paths.isEmpty else { return }
            let urls = paths.map { URL(fileURLWithPath: $0) }
            if Set(urls.map(\.path)) != Set(files.map(\.url.path)) { clear() }
            add(urls)
        }
    }

    func screenDisappeared() { lastTouched = Date() }

    // MARK: Adding files

    /// Adds files and folders (a folder is renamed itself, not opened). Duplicates and unreadable items are ignored.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        var known = Set(files.map { $0.url.standardizedFileURL.path })
        var added = 0
        var added_files: [RenameFile] = []
        for raw in urls where raw.isFileURL {
            guard files.count + added_files.count < Self.maxFiles else {
                setBanner(.init(kind: .warning, text: "Only \(Self.maxFiles) files at a time."))
                break
            }
            let url = raw.standardizedFileURL
            guard known.insert(url.path).inserted else { continue }
            guard let file = Self.describe(url) else { continue }
            added_files.append(file)
            added += 1
        }
        guard added > 0 else { return 0 }
        lastTouched = Date()
        files.append(contentsOf: added_files)
        banner = nil
        didChangeFiles()
        return added
    }

    nonisolated static func describe(_ url: URL) -> RenameFile? {
        guard RenameFileOps.exists(url.path) else { return nil }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey, .isPackageKey])
        let isDirectory = (values?.isDirectory ?? false)
        return RenameFile(url: url, isDirectory: isDirectory, created: values?.creationDate, modified: values?.contentModificationDate,
                          size: Int64(values?.fileSize ?? 0), identity: RenameFileOps.identity(of: url.path),
                          blocked: RenameFileOps.blockReason(for: url))
    }

    /// Adds what is inside a folder (visible items, one level).
    func addContents(of folder: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if add(items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) == 0 {
            setBanner(.init(kind: .warning, text: "Nothing new to add from \(folder.lastPathComponent)."))
        }
    }

    func remove(_ id: UUID) {
        files.removeAll { $0.id == id }
        excluded.remove(id)
        didChangeFiles()
    }

    func clear() {
        files = []
        excluded = []
        banner = nil
        rows = []
        metaTask?.cancel()
        ocrProgress = nil
    }

    func toggle(_ id: UUID) {
        if excluded.contains(id) { excluded.remove(id) } else { excluded.insert(id) }
        schedulePlan()
    }

    func includeAll() { excluded = []; schedulePlan() }

    /// Takes the files selected in Finder. The first time, macOS asks whether Fluence may control Finder.
    func addFinderSelection(announceEmpty: Bool = true) {
        guard !readingFinder else { return }
        readingFinder = true
        Task {
            let paths = await Task.detached { FinderSelection.paths() }.value
            readingFinder = false
            if paths.isEmpty {
                if announceEmpty {
                    setBanner(.init(kind: .warning, text: "Nothing is selected in Finder.",
                                    detail: "Select files in a Finder window first. If macOS asked to let Fluence Launcher control Finder and it was declined, allow it in System Settings › Privacy & Security › Automation."), seconds: 9)
                }
                return
            }
            add(paths.map { URL(fileURLWithPath: $0) })
        }
    }

    func addShelf() {
        let urls = ShelfModel.shared.items.map(\.url)
        if urls.isEmpty { setBanner(.init(kind: .warning, text: "The Shelf is empty.")); return }
        add(urls)
    }

    /// The system file chooser. The launcher steps aside while it is open and comes back with the same batch.
    func choose(folders: Bool = false) {
        choosing = true
        AppDelegate.shared?.suspendLauncher()
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            let panel = NSOpenPanel()
            panel.canChooseFiles = !folders
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = true
            panel.resolvesAliases = false
            panel.prompt = folders ? "Add Contents" : "Add"
            panel.message = folders ? "Choose folders whose contents you want to rename." : "Choose the files (or folders) to rename."
            NSApp.activate(ignoringOtherApps: true)
            let response = await panel.begin()
            if response == .OK {
                if folders { for folder in panel.urls { addContents(of: folder) } } else { add(panel.urls) }
            }
            AppDelegate.shared?.resumeLauncher()
            try? await Task.sleep(for: .milliseconds(600))
            choosing = false
        }
    }

    /// Accepts files dragged in from elsewhere.
    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        for provider in wanted {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                Task { @MainActor in self.add([url]) }
            }
        }
        return true
    }

    // MARK: Planning

    private func settingsDidChange() {
        banner = banner?.undoable == nil ? nil : banner
        loadExtras()
        schedulePlan()
    }

    private func didChangeFiles() {
        loadExtras()
        schedulePlan()
    }

    /// Recomputes the before/after rows shortly after the last change, off the main thread.
    func schedulePlan() {
        generation += 1
        let mine = generation
        let files = self.files, settings = self.settings, excluded = self.excluded
        planTask?.cancel()
        planning = true
        planTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                RenamePlanner.plan(files: files, settings: settings, excluded: excluded)
            }.value
            guard mine == generation else { return }
            rows = result
            planning = false
        }
    }

    // MARK: Metadata and text

    /// Reads dates, camera data and text for the files the current pattern or sort needs them for.
    private func loadExtras() {
        let needMeta = RenameTokens.needsMetadata(settings.pattern) || settings.sort == .taken
        let needOCR = RenameTokens.needsOCR(settings.pattern)
        let metaTargets = needMeta ? files.filter { !$0.meta.loaded }.map { ($0.id, $0.url) } : []
        let ocrTargets = needOCR ? files.filter { !$0.meta.ocrDone && $0.blocked == nil }.map { ($0.id, $0.url) } : []
        metaTask?.cancel()
        ocrProgress = nil
        guard !metaTargets.isEmpty || !ocrTargets.isEmpty else { return }
        if !ocrTargets.isEmpty { ocrProgress = (0, ocrTargets.count) }
        metaTask = Task {
            // Metadata is quick; read several at once.
            for chunk in metaTargets.chunked(8) {
                if Task.isCancelled { return }
                let results = await withTaskGroup(of: (UUID, RenameMetadata).self) { group in
                    for (id, url) in chunk { group.addTask { (id, await RenameMetadataReader.read(url)) } }
                    var out: [(UUID, RenameMetadata)] = []
                    for await item in group { out.append(item) }
                    return out
                }
                for (id, meta) in results {
                    guard let index = files.firstIndex(where: { $0.id == id }) else { continue }
                    var merged = meta
                    merged.ocrTitle = files[index].meta.ocrTitle; merged.ocrText = files[index].meta.ocrText; merged.ocrDone = files[index].meta.ocrDone
                    files[index].meta = merged
                }
                schedulePlan()
            }
            // Text is slow; one at a time, and the preview fills in as each finishes.
            var done = 0
            for (id, url) in ocrTargets {
                if Task.isCancelled { return }
                let text = await Task.detached(priority: .userInitiated) { RenameMetadataReader.readText(url) }.value
                done += 1
                if let index = files.firstIndex(where: { $0.id == id }) {
                    files[index].meta.ocrTitle = text?.title
                    files[index].meta.ocrText = text?.all
                    files[index].meta.ocrDone = true
                }
                ocrProgress = (done, ocrTargets.count)
                schedulePlan()
            }
            ocrProgress = nil
        }
    }

    // MARK: Renaming and undoing

    func apply() {
        guard canApply else { return }
        let active = rows.filter { $0.status.willRename }
        let jobs = active.map { row in
            RenameFileOps.Job(from: row.file.url, to: row.file.folder.appendingPathComponent(row.newName), identity: row.file.identity)
        }
        let batchID = journal.begin(jobs.map { RenameRecord(from: $0.from.path, to: $0.to.path, identity: $0.identity) })
        working = true
        banner = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { RenameFileOps.run(jobs, journal: { _ in }) }.value
            journal.finish(batchID, records: outcome.done)
            working = false
            if let failure = outcome.failure {
                setBanner(.init(kind: .failure, text: "Nothing was renamed.", detail: failure + " Everything was put back."), seconds: 12)
            } else {
                refresh(after: outcome.done)
                let count = outcome.done.count
                var detail: String?
                if !outcome.skipped.isEmpty {
                    detail = "\(outcome.skipped.count) skipped: " + outcome.skipped.prefix(2).map { "\($0.name) (\($0.reason.lowercased()))" }.joined(separator: ", ")
                }
                setBanner(.init(kind: outcome.skipped.isEmpty ? .success : .warning,
                                text: "Renamed \(count) \(count == 1 ? "file" : "files").", detail: detail,
                                undoable: outcome.done.isEmpty ? nil : batchID,
                                reveal: outcome.done.map { URL(fileURLWithPath: $0.to) }), seconds: 20)
            }
            schedulePlan()
        }
    }

    func undo(_ batch: RenameBatch) {
        guard !working else { return }
        working = true
        let records = batch.records
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { RenameFileOps.undo(records) }.value
            journal.settle(batch.id, remaining: outcome.left)
            working = false
            // Files still in the list follow their names back.
            for record in outcome.restored {
                if let index = files.firstIndex(where: { $0.url.path == record.to }),
                   var updated = Self.describe(URL(fileURLWithPath: record.from)) {
                    updated.id = files[index].id
                    updated.meta = files[index].meta
                    files[index] = updated
                }
            }
            let restored = outcome.restored.count
            if let failure = outcome.failure {
                setBanner(.init(kind: .failure, text: "Couldn't undo.", detail: failure), seconds: 12)
            } else if outcome.left.isEmpty {
                setBanner(.init(kind: .success, text: "Put \(restored) \(restored == 1 ? "file" : "files") back."), seconds: 8)
            } else {
                let why = outcome.skipped.prefix(2).map { "\($0.name): \($0.reason.lowercased())" }.joined(separator: "; ")
                setBanner(.init(kind: .warning, text: "Put \(restored) back; \(outcome.left.count) left alone.", detail: why), seconds: 12)
            }
            schedulePlan()
        }
    }

    /// Points the list at the files' new names, so the batch can be refined or undone from here.
    private func refresh(after done: [RenameRecord]) {
        let moved = Dictionary(uniqueKeysWithValues: done.map { ($0.from, $0.to) })
        for index in files.indices {
            guard let new = moved[files[index].url.path] else { continue }
            guard var updated = Self.describe(URL(fileURLWithPath: new)) else { continue }
            updated.id = files[index].id
            updated.meta = files[index].meta
            files[index] = updated
        }
    }

    private func setBanner(_ value: Banner, seconds: Double = 6) {
        banner = value
        bannerTask?.cancel()
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, banner == value { banner = nil }
        }
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
