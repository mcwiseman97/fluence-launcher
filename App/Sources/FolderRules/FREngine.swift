import CoreServices
import CryptoKit
import FluenceFiles
import Foundation
import IOKit.ps

/// A file waiting for a person: shown in Preview, unsure, stopped by the loop guard, or part of a batch too big to run
/// without a look.
struct FRPending: Codable, Identifiable, Hashable, Sendable {
    enum Reason: String, Codable, Sendable { case preview, unsure, hopLimit, largeBatch, paused }
    var id = UUID()
    var folderID: UUID
    var folderName: String
    var path: String
    var identity: FRIdentity?
    var plan: FRPlan
    var reason: Reason
    var note: String
    var date = Date()

    var name: String { (path as NSString).lastPathComponent }
    var reasonTitle: String {
        switch reason {
        case .preview: "Preview"
        case .unsure: "Not sure"
        case .hopLimit: "Stopped"
        case .largeBatch: "Big batch"
        case .paused: "Paused"
        }
    }
}

/// What a test of one rule found for one file. Nothing is changed by a test.
struct FRTestResult: Identifiable, Sendable {
    var id = UUID()
    var name: String
    var matched: Bool
    var summary: String
    var note: String?
}

/// What the engine tells the screen.
enum FRUpdate: Sendable {
    case pending([FRPending])
    case batch(FRBatch)
    case working(Int)
    case folderPaused(UUID, String)
    case scanned(UUID, Int)
}

/// Folder Rules' engine. Watches, waits for files to settle, decides with the rules, asks the AI only when a rule needs
/// it, then either queues the result for a look (Preview, unsure, big batches) or carries it out and writes it down.
actor FREngine {
    static let shared = FREngine()

    /// `aged` is set for the scheduled check: only these time-based rules are run, as (rule id, key of what was checked).
    private struct Job: Sendable { var folderID: UUID; var path: String; var explicit: Bool; var root: String? = nil; var aged: [UUID: String]? = nil }
    private struct Settle { var folderID: UUID; var stat: FRFileFacts.Stat; var lastChange: Date; var firstSeen: Date; var isDirectory: Bool }
    private struct WaveItem { var plan: FRPlan; var identity: FRIdentity?; var notify: Bool }
    private struct State: Codable { var lastEventID: UInt64?; var seen: [UUID: [String: Date]] = [:]; var cloudDay = ""; var cloudCalls = 0
        /// Files each time-based rule has already had its turn with, so it acts on a file once. Optional: older state files lack it.
        var aged: [String: [String]]? }

    private var config = FRConfig()
    private var pausedAll = false
    private var pausedFolders: Set<UUID> = []
    private var watcher: FRWatcher?
    private var state = State()
    private var settling: [String: Settle] = [:]
    private var queue: [Job] = []
    private var inFlight: [UUID: Int] = [:]
    private var running = 0
    private var wave: [UUID: [WaveItem]] = [:]
    private var waveTotal: [UUID: Int] = [:]
    private var recentActions: [UUID: [Date]] = [:]
    private var insightCache: [String: FRAIResult<FRInsight>] = [:]
    private var answerCache: [String: FRAnswer] = [:]
    private var codeProjectCache: [String: (Bool, Date)] = [:]
    private var tickTask: Task<Void, Never>?
    private var stateDirty = false
    private var usedLocalModel = false
    private var updates: (@MainActor @Sendable (FRUpdate) -> Void)?
    private var ageTask: Task<Void, Never>?
    private var ageRuleKeys: Set<String> = []
    private var started = false

    static let maxParallel = 2
    nonisolated static let debug = ProcessInfo.processInfo.environment["FLUENCE_RULES_DEBUG"] == "1"
    nonisolated static func log(_ text: @autoclosure () -> String) { if debug { FileHandle.standardError.write(Data(("[rules] " + text() + "\n").utf8)) } }
    static let stateFile = "state.json"

    // MARK: Setup

    func setUpdates(_ handler: @escaping @MainActor @Sendable (FRUpdate) -> Void) { updates = handler }

    private func send(_ update: FRUpdate) {
        guard let updates else { return }
        Task { @MainActor in updates(update) }
    }

    /// Takes the current rules and starts (or restarts) watching what they need.
    func apply(_ newConfig: FRConfig, pausedAll paused: Bool) {
        if !started {
            state = ToolStorage.load(State.self, tool: FRJournal.tool, file: Self.stateFile) ?? State()
            started = true
        }
        let oldRoots = watcher?.roots ?? []
        config = newConfig
        pausedAll = paused
        pausedFolders = pausedFolders.filter { id in config.folders.contains { $0.id == id && $0.enabled } }
        let roots = config.folders.filter { $0.enabled && FileManager.default.fileExists(atPath: $0.path) }.map(\.path).sorted()
        if roots != oldRoots.sorted() {
            if watcher == nil { watcher = FRWatcher { events in Task { await FREngine.shared.handle(events) } } }
            let since = state.lastEventID.flatMap { $0 > 0 ? FSEventStreamEventId($0) : nil }
            watcher?.start(roots: roots, since: oldRoots.isEmpty ? since : nil)
            Self.log("watching \(roots)")
        }
        scheduleAgeRules()
        if !paused { pump() }
    }

    /// Takes the rules without watching anything (for testing a rule while Folder Rules is off).
    func use(_ newConfig: FRConfig) { config = newConfig }

    func stop() {
        state.lastEventID = UInt64(watcher?.latestEventID ?? 0)
        watcher?.stop()
        watcher = nil
        tickTask?.cancel(); tickTask = nil
        ageTask?.cancel(); ageTask = nil
        ageRuleKeys = []
        saveState(force: true)
    }

    func resume(folder id: UUID) {
        pausedFolders.remove(id)
        pump()
    }

    // MARK: Events

    private func folder(_ id: UUID) -> FRFolder? { config.folders.first { $0.id == id } }

    private func handle(_ events: [FRWatcher.Event]) {
        Self.log("events: " + events.map { $0.path + ($0.isDirectory ? "/" : "") }.joined(separator: ", "))
        state.lastEventID = UInt64(watcher?.latestEventID ?? 0)
        stateDirty = true
        for raw in events {
            // FSEvents reports real paths (/private/tmp/…); rules compare standard ones (/tmp/…).
            var event = raw
            event.path = FRPaths.standard(raw.path)
            for folder in config.folders where folder.enabled && FRPaths.isUnder(event.path, FRPaths.standard(folder.path)) {
                if event.mustRescan, event.path == FRPaths.standard(folder.path) || !FRPaths.isUnder(event.path, FRPaths.standard(folder.path) + "/") {
                    rescan(folder, explicit: false)
                    continue
                }
                if event.removed && !FRFileOps.exists(event.path) { settling[event.path] = nil; continue }
                guard eligible(event.path, in: folder) else { Self.log("not eligible: \(event.path)"); continue }
                let stat = FRFileFacts.stat(event.path)
                guard stat.exists else { continue }
                let isDir = FRFileOps.isDirectory(event.path) && !isPackage(event.path)
                // A folder dropped in brings its contents with it, and FSEvents reports only the folder.
                if isDir, folder.depth != .topLevel { enumerate(event.path, in: folder) { settle($0, folder: folder, isDirectory: false) } }
                if isDir, !folder.rules.contains(where: Self.targetsFolders) { continue }
                settle(event.path, folder: folder, isDirectory: isDir)
            }
        }
        startTicking()
    }

    private func settle(_ path: String, folder: FRFolder, isDirectory: Bool) {
        let now = Date()
        let stat = FRFileFacts.stat(path)
        if var existing = settling[path] {
            existing.stat = stat; existing.lastChange = now
            settling[path] = existing
        } else {
            settling[path] = Settle(folderID: folder.id, stat: stat, lastChange: now, firstSeen: now, isDirectory: isDirectory)
        }
        // Anything changing inside a folder item keeps that folder unsettled.
        for (p, var s) in settling where s.isDirectory && FRPaths.isUnder(path, p + "/") { s.lastChange = now; settling[p] = s }
    }

    private func startTicking() {
        guard tickTask == nil, !settling.isEmpty else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, await self.tick() else { break }
            }
        }
    }

    /// Moves settled files into the queue. Returns false when there is nothing left to wait for.
    private func tick() -> Bool {
        let now = Date()
        for (path, entry) in settling {
            guard let folder = folder(entry.folderID), folder.enabled else { settling[path] = nil; continue }
            let wait = entry.isDirectory ? max(10, folder.settleSeconds * 2) : folder.settleSeconds
            guard now.timeIntervalSince(entry.lastChange) >= wait else { continue }
            let stat = FRFileFacts.stat(path)
            guard stat.exists else { settling[path] = nil; continue }
            if stat != entry.stat { settling[path]?.stat = stat; settling[path]?.lastChange = now; continue }
            // iCloud: never touch a file halfway through a sync (but don't wait forever).
            let cloud = FRFileFacts.cloudState(path)
            if (cloud == .uploading || cloud == .downloading), now.timeIntervalSince(entry.firstSeen) < 600 {
                settling[path]?.lastChange = now; continue
            }
            settling[path] = nil
            if cloud == .cloudOnly, folder.cloudFiles == .skip { continue }
            guard isNew(path, folder: folder), !isSeen(path, folder: folder) else { Self.log("not new or seen: \(path)"); continue }
            Self.log("queued: \(path)")
            queue.append(Job(folderID: folder.id, path: path, explicit: false))
            waveTotal[folder.id, default: 0] += 1
        }
        if stateDirty { saveState(force: false) }
        pump()
        if settling.isEmpty { tickTask = nil; return false }
        return true
    }

    /// "New" means it arrived after the folder started being watched. Older files are handled only by a run the
    /// person starts.
    private func isNew(_ path: String, folder: FRFolder) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        let added = values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast
        return added >= folder.watchSince.addingTimeInterval(-2)
    }

    private func isSeen(_ path: String, folder: FRFolder) -> Bool {
        guard let id = FRIdentity.of(path) else { return true }
        return state.seen[folder.id]?[id.key] != nil
    }

    private func markSeen(_ identity: FRIdentity?, folder: UUID) {
        guard let identity else { return }
        state.seen[folder, default: [:]][identity.key] = Date()
        if let count = state.seen[folder]?.count, count > 6000, let seen = state.seen[folder] {
            state.seen[folder] = Dictionary(uniqueKeysWithValues: seen.sorted { $0.value > $1.value }.prefix(5000).map { ($0.key, $0.value) })
        }
        stateDirty = true
    }

    private func saveState(force: Bool) {
        guard force || stateDirty else { return }
        stateDirty = false
        ToolStorage.save(state, tool: FRJournal.tool, file: Self.stateFile)
    }

    // MARK: What is looked at

    static func targetsFolders(_ rule: FRRule) -> Bool {
        rule.match.conditions.contains { if case .kind(let k) = $0 { k.contains(.folder) } else { false } }
    }

    private func isPackage(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    }

    /// The destinations of a folder's own rules that sit inside it: files there are already sorted.
    private func ownDestinations(_ folder: FRFolder) -> [String] {
        folder.rules.flatMap { $0.actions }.map { action -> [String] in
            switch action {
            case .move(let f, _, _), .copy(let f, _): [FRPaths.standard(f)]
            case .sort(let spec): spec.choices.map { FRPaths.standard($0.folder) }
                + (spec.subfoldersOf.isEmpty || FRPaths.standard(spec.subfoldersOf) == FRPaths.standard(folder.path) ? [] : [FRPaths.standard(spec.subfoldersOf)])
            default: []
            }
        }.flatMap { $0 }.filter { FRPaths.isUnder($0, FRPaths.standard(folder.path)) && $0 != FRPaths.standard(folder.path) }
    }

    /// Whether rules may look at this path at all: depth, hidden and in-progress names, ignored and code-project
    /// subfolders, and the folder's own sorted destinations.
    private func eligible(_ path: String, in folder: FRFolder) -> Bool {
        let root = FRPaths.standard(folder.path)
        guard let subs = FRPaths.subfolders(of: path, under: root) else { return false }
        guard folder.depth.allows(depth: subs.count) else { return false }
        let name = (path as NSString).lastPathComponent
        if FRPaths.isIgnoredName(name) || subs.contains(where: { $0.hasPrefix(".") }) { return false }
        let relative = String(path.dropFirst(root.count + 1))
        for ignored in folder.ignoredSubfolders.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }) where !ignored.isEmpty {
            if subs.contains(where: { $0.caseInsensitiveCompare(ignored) == .orderedSame }) || relative.lowercased().hasPrefix(ignored.lowercased() + "/") { return false }
        }
        for dest in ownDestinations(folder) where FRPaths.isUnder(path, dest + "/") || path == dest { return false }
        // Inside a package (an .app, a .photoslibrary): never.
        var dir = root
        for sub in subs {
            dir = (dir as NSString).appendingPathComponent(sub)
            if isPackage(dir) { return false }
            if folder.skipCodeProjects, isCodeProject(dir) { return false }
        }
        return true
    }

    private func isCodeProject(_ dir: String) -> Bool {
        if let (value, when) = codeProjectCache[dir], Date().timeIntervalSince(when) < 120 { return value }
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
        let value = !names.isDisjoint(with: FRPaths.codeProjectMarkers) || names.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
        codeProjectCache[dir] = (value, Date())
        if codeProjectCache.count > 2000 { codeProjectCache.removeAll() }
        return value
    }

    /// Every eligible item under `start` within the folder's depth.
    private func enumerate(_ start: String, in folder: FRFolder, _ visit: (String) -> Void) {
        let url = URL(fileURLWithPath: FRPaths.standard(start))
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        var count = 0
        while let next = walker.nextObject() as? URL {
            count += 1
            if count > 50_000 { break }
            let path = FRPaths.standard(next.path)
            let values = try? next.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isDir = values?.isDirectory == true && values?.isPackage != true
            if !eligible(path, in: folder) {
                if isDir { walker.skipDescendants() }
                continue
            }
            if isDir {
                if folder.rules.contains(where: Self.targetsFolders) { visit(path) }
                if let subs = FRPaths.subfolders(of: path + "/x", under: folder.path), !folder.depth.allows(depth: subs.count) { walker.skipDescendants() }
            } else {
                visit(path)
            }
        }
    }

    private func rescan(_ folder: FRFolder, explicit: Bool) {
        var found = 0
        enumerate(folder.path, in: folder) { path in
            if explicit {
                queue.append(Job(folderID: folder.id, path: path, explicit: true))
                found += 1
            } else if isNew(path, folder: folder), !isSeen(path, folder: folder) {
                settle(path, folder: folder, isDirectory: FRFileOps.isDirectory(path))
            }
        }
        if explicit { send(.scanned(folder.id, found)); waveTotal[folder.id, default: 0] += found }
        startTicking()
        pump()
    }

    /// "Run on what's already here": every eligible file goes through the rules in Preview, whatever the folder's mode.
    func runExisting(_ folderID: UUID) {
        guard let folder = folder(folderID) else { return }
        rescan(folder, explicit: true)
    }

    /// Files the person dropped or picked, run through one folder's rules. Always lands in Review first.
    func sortDropped(_ paths: [String], folderID: UUID) {
        var added = 0
        for raw in paths {
            let path = FRPaths.standard(raw)
            let name = (path as NSString).lastPathComponent
            guard FRFileOps.exists(path), !FRPaths.isIgnoredName(name), !FRFileFacts.isSymlink(path),
                  FRPaths.destinationBlockReason((path as NSString).deletingLastPathComponent) == nil else { continue }
            queue.append(Job(folderID: folderID, path: path, explicit: true, root: (path as NSString).deletingLastPathComponent))
            added += 1
        }
        waveTotal[folderID, default: 0] += added
        pump()
    }

    func cancelExisting(_ folderID: UUID) {
        queue.removeAll { $0.folderID == folderID && $0.explicit }
    }

    // MARK: Working through the queue

    private var shouldWait: Bool {
        if pausedAll { return true }
        let info = ProcessInfo.processInfo
        if UserDefaults.standard.object(forKey: "folderRulesPauseOnBattery") as? Bool ?? true {
            if info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical { return true }
            if let level = Self.batteryLevel(), level < 0.2 { return true }
        }
        return false
    }

    /// The battery's charge when running on battery; nil when plugged in or without a battery.
    nonisolated static func batteryLevel() -> Double? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Double(cur) / Double(max)
        }
        return nil
    }

    private func pump() {
        guard !shouldWait else { return }
        while running < Self.maxParallel, let index = queue.firstIndex(where: { !pausedFolders.contains($0.folderID) && (!$0.explicit || !queue.contains { j in !j.explicit && !pausedFolders.contains(j.folderID) }) }) {
            let job = queue.remove(at: index)
            running += 1
            inFlight[job.folderID, default: 0] += 1
            send(.working(running + queue.count))
            Task { await self.run(job) }
        }
        if running == 0 && queue.isEmpty { send(.working(0)) }
    }

    private func run(_ job: Job) async {
        await process(job)
        running -= 1
        inFlight[job.folderID, default: 1] -= 1
        progress(job.folderID)
        if inFlight[job.folderID] == 0, !queue.contains(where: { $0.folderID == job.folderID }),
           !settling.values.contains(where: { $0.folderID == job.folderID }) {
            await closeWave(job.folderID)
        }
        pump()
    }

    private func progress(_ folderID: UUID) {
        guard let folder = folder(folderID), let total = waveTotal[folderID], total > 1 else { return }
        let left = queue.filter { $0.folderID == folderID }.count + (inFlight[folderID] ?? 0)
        let done = max(0, total - left)
        let name = folder.name
        Task { @MainActor in FRNotch.progress(done: done, total: total, folder: name) }
    }

    // MARK: Age rules

    /// One time-based rule as it is now: editing its conditions or actions gives it a new turn with every file.
    private static func ageKey(_ rule: FRRule) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var shape = rule
        shape.name = ""; shape.enabled = true
        let data = (try? encoder.encode(shape)) ?? Data()
        return rule.id.uuidString + ":" + SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private func timeBasedRules(_ folder: FRFolder) -> [FRRule] { folder.rules.filter { $0.enabled && $0.isTimeBased } }

    /// Runs the check every hour while any folder has an age rule, and soon after such a rule is added or changed.
    private func scheduleAgeRules() {
        let keys = Set(config.folders.filter(\.enabled).flatMap { timeBasedRules($0).map(Self.ageKey) })
        guard !keys.isEmpty else { ageTask?.cancel(); ageTask = nil; ageRuleKeys = []; return }
        if ageTask != nil, keys.subtracting(ageRuleKeys).isEmpty { ageRuleKeys = keys; return }
        ageRuleKeys = keys
        ageTask?.cancel()
        ageTask = Task { [weak self] in
            // A short pause first, so a rule being edited isn't run halfway through.
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                guard let self else { return }
                await self.runAgeRules()
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(300))
            }
        }
    }

    /// Queues every file that a time-based rule now matches and hasn't had yet. Files that were in the folder before
    /// it was watched only ever go to Review.
    func runAgeRules() {
        guard !pausedAll else { return }
        var queued = 0
        var liveKeys = Set<String>()
        for folder in config.folders {
            let rules = timeBasedRules(folder)
            for rule in rules { liveKeys.insert(Self.ageKey(rule)) }
            guard folder.enabled, !rules.isEmpty else { continue }
            let done = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, Set(state.aged?[Self.ageKey($0)] ?? [])) })
            enumerate(folder.path, in: folder) { path in
                guard let identity = FRIdentity.of(path), !queue.contains(where: { $0.path == path }), settling[path] == nil,
                      let facts = FRFileFacts.read(path, root: folder.path) else { return }
                var due: [UUID: String] = [:]
                for rule in rules where done[rule.id]?.contains(identity.key) != true && (!facts.isFolder || Self.targetsFolders(rule)) {
                    // Cheap details first: a file that isn't old enough yet is looked at again next time.
                    if FREvaluate.check(rule.match, facts) != .no { due[rule.id] = Self.ageKey(rule) }
                }
                guard !due.isEmpty else { return }
                queue.append(Job(folderID: folder.id, path: path, explicit: false, aged: due))
                waveTotal[folder.id, default: 0] += 1
                queued += 1
            }
        }
        state.aged = state.aged?.filter { liveKeys.contains($0.key) }
        stateDirty = true
        saveState(force: true)
        Self.log("age rules queued \(queued)")
        if queued > 0 { pump() }
    }

    private func markAged(_ keys: [String], identity: FRIdentity?) {
        guard let identity else { return }
        var aged = state.aged ?? [:]
        for key in keys {
            var list = aged[key] ?? []
            list.append(identity.key)
            if list.count > 20_000 { list.removeFirst(list.count - 20_000) }
            aged[key] = list
        }
        state.aged = aged
        stateDirty = true
    }

    // MARK: Deciding

    struct Decision: Sendable {
        var matched: [FRRule] = []
        var plan: FRPlan?
        var unsure: [String] = []
    }

    private func process(_ job: Job) async {
        guard let folder = folder(job.folderID), folder.enabled else { return }
        guard FRFileOps.exists(job.path), let facts = FRFileFacts.read(job.path, root: job.root ?? folder.path) else { return }
        let identity = FRIdentity.of(job.path)
        if let due = job.aged {
            markAged(Array(due.values), identity: identity)
        } else if !job.explicit {
            markSeen(identity, folder: folder.id)
        }

        if FRFileOps.recentHops(job.path) >= 3 {
            add([FRPending(folderID: folder.id, folderName: folder.name, path: job.path, identity: identity,
                           plan: FRPlan(path: job.path, ruleNames: [], steps: []), reason: .hopLimit,
                           note: "Rules moved this file 3 times in an hour, so it was stopped here to avoid a loop between folders.")])
            return
        }
        let rules = folder.rules.filter { $0.enabled && (job.aged == nil || job.aged?[$0.id] != nil) }
        let decision = await decide(folder: folder, rules: rules, facts: facts)
        Self.log("decided \(facts.name) kind=\(facts.kind) matched=\(decision.matched.map(\.name)) plan=\(decision.plan?.summary ?? "none") unsure=\(decision.unsure)")
        guard let plan = decision.plan, !plan.isEmpty else { return }
        let wasHere = job.aged != nil && !isNew(job.path, folder: folder)
        let preview = job.explicit || folder.mode == .preview || wasHere
        if preview || !decision.unsure.isEmpty {
            let note = !decision.unsure.isEmpty ? decision.unsure.joined(separator: " ") :
                (job.root != nil ? "You sent this to \(folder.name)'s rules." : wasHere ? "An age rule matched a file that was here before the folder was watched." : job.explicit ? "Already in the folder before it was watched." : "Preview: nothing changes until you approve.")
            add([FRPending(folderID: folder.id, folderName: folder.name, path: job.path, identity: identity, plan: plan,
                           reason: decision.unsure.isEmpty ? .preview : .unsure, note: note)])
            return
        }
        wave[folder.id, default: []].append(WaveItem(plan: plan, identity: identity, notify: plan.steps.contains(.notify)))
    }

    /// Runs the rules over one item: details first, then content, then the AI, only as far as each rule needs.
    private func decide(folder: FRFolder, rules: [FRRule], facts start: FRFacts) async -> Decision {
        var facts = start
        var decision = Decision()
        var answers: [FRCondition: FRAnswer] = [:]
        var insight: FRAIResult<FRInsight>?
        var category: String?
        var cloud = false
        let settings = await MainActor.run { [state] in FRAISettings.current(cloudCallsToday: state.cloudDay == Self.today ? state.cloudCalls : 0, cloud: folder.aiPolicy != .localOnly) }

        for rule in rules {
            if rule.match.conditions.contains(.duplicate), answers[.duplicate] == nil {
                answers[.duplicate] = FRAnswer(yes: FRFinder.isDuplicate(facts), confidence: 1)
            }
            if facts.isFolder, !Self.targetsFolders(rule) { continue }
            var result = FREvaluate.check(rule.match, facts, answers: answers)
            if result == .unknown, facts.content == nil,
               FREvaluate.pending(rule.match, facts, answers: answers).contains(where: { $0.cost >= .content && $0 != .duplicate }) {
                await loadContent(&facts, folder: folder)
                result = FREvaluate.check(rule.match, facts, answers: answers)
            }
            if result == .unknown {
                for condition in FREvaluate.pending(rule.match, facts, answers: answers) where condition.cost == .ai {
                    let a = await answer(condition, facts: facts, folder: folder, floor: rule.confidenceFloor, description: insight?.value.summary, settings: settings)
                    answers[condition] = a ?? FRAnswer(yes: false, confidence: 0)
                    if a?.cloud == true { cloud = true }
                }
                result = FREvaluate.check(rule.match, facts, answers: answers)
            }
            guard result == .yes else { continue }
            var rule = rule
            if rule.actions.contains(where: { if case .sort = $0 { true } else { false } }) {
                if facts.content == nil { await loadContent(&facts, folder: folder) }
                if insight == nil {
                    insight = await describe(facts, folder: folder, floor: rule.confidenceFloor, settings: settings)
                    if insight?.cloud == true { cloud = true }
                }
                var actions: [FRAction] = []
                for action in rule.actions {
                    guard case .sort(let spec) = action else { actions.append(action); continue }
                    let places = Self.places(spec)
                    guard !places.isEmpty else { continue }
                    let question = FRCondition.aiCategory(places.map(\.label))
                    let a = await answer(question, facts: facts, folder: folder, floor: rule.confidenceFloor, description: insight?.value.summary, settings: settings)
                    if a?.cloud == true { cloud = true }
                    guard let a, let label = a.category, let place = places.first(where: { $0.label == label }) else { continue }
                    if a.confidence < rule.confidenceFloor { decision.unsure.append("The AI was only \(Int(a.confidence * 100))% sure it belongs in “\(label)”.") }
                    if category == nil { category = label }
                    actions.append(.move(folder: place.folder, subfolder: "", nested: spec.nested))
                }
                // Nothing to do for this file (no place fits): the rules below get their turn.
                if actions.isEmpty { continue }
                rule.actions = actions
            }

            for condition in rule.match.conditions where condition.cost == .ai {
                guard let a = answers[condition] else { continue }
                if a.confidence < rule.confidenceFloor {
                    decision.unsure.append("The AI was only \(Int(a.confidence * 100))% sure about “\(Self.describe(condition))”.")
                }
                if case .aiCategory = condition, let c = a.category { category = c }
            }
            if rule.usesAI, insight == nil {
                if facts.content == nil { await loadContent(&facts, folder: folder) }
                insight = await describe(facts, folder: folder, floor: rule.confidenceFloor, settings: settings)
                if insight?.cloud == true { cloud = true }
                if let i = insight?.value, i.confidence < rule.confidenceFloor {
                    decision.unsure.append("The AI was \(Int(i.confidence * 100))% sure of the name.")
                } else if insight == nil {
                    decision.unsure.append("No AI could describe this file, so it has no new name yet.")
                }
            }
            decision.matched.append(rule)
            if !rule.keepChecking { break }
        }
        guard !decision.matched.isEmpty else { return decision }
        decision.plan = FRPlanner.plan(rules: decision.matched, facts: facts, insight: insight?.value, category: category, usedCloud: cloud)
        return decision
    }

    /// The places a sort may use right now: the listed ones, plus existing subfolders when asked.
    static func places(_ spec: FRSortSpec) -> [FRChoice] {
        var out = spec.choices.filter { !$0.label.isEmpty && !$0.folder.isEmpty }
        if !spec.subfoldersOf.isEmpty {
            let parent = FRPaths.standard(spec.subfoldersOf)
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).sorted()
            for name in names where !FRPaths.isIgnoredName(name) && name != "Duplicates" {
                let path = (parent as NSString).appendingPathComponent(name)
                guard FRFileOps.isDirectory(path), (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) != true,
                      !out.contains(where: { FRPaths.standard($0.folder) == path }) else { continue }
                out.append(FRChoice(label: name, folder: path))
            }
        }
        return Array(out.prefix(40))
    }

    static func describe(_ c: FRCondition) -> String {
        switch c {
        case .aiSays(let q): q
        case .aiCategory(let list): "one of " + list.joined(separator: ", ")
        default: ""
        }
    }

    static var today: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }

    private func countCloud(_ used: Bool) {
        guard used else { return }
        if state.cloudDay != Self.today { state.cloudDay = Self.today; state.cloudCalls = 0 }
        state.cloudCalls += 1
        stateDirty = true
    }

    private func describe(_ facts: FRFacts, folder: FRFolder, floor: Double, settings: FRAISettings) async -> FRAIResult<FRInsight>? {
        let key = (facts.content?.digest ?? facts.path) + "|" + folder.aiPolicy.rawValue
        if let cached = insightCache[key] { return cached }
        let result = await FRAI.describe(facts, policy: folder.aiPolicy, floor: floor, settings: settings)
        if !settings.localVisionModel.isEmpty { usedLocalModel = true }
        countCloud(result?.cloud == true)
        if let result, !(facts.content?.digest.isEmpty ?? true) {
            if insightCache.count > 500 { insightCache.removeAll() }
            insightCache[key] = result
        }
        return result
    }

    private func answer(_ condition: FRCondition, facts: FRFacts, folder: FRFolder, floor: Double, description: String?, settings: FRAISettings) async -> FRAnswer? {
        let key = (facts.content?.digest ?? facts.path) + "|" + folder.aiPolicy.rawValue + "|" + String(describing: condition)
        if let cached = answerCache[key] { return cached }
        if facts.content == nil {
            var f = facts
            await loadContent(&f, folder: folder)
            return await answer(condition, facts: f, folder: folder, floor: floor, description: description, settings: settings)
        }
        let result = await FRAI.answer(condition, facts, description: description, policy: folder.aiPolicy, floor: floor, settings: settings)
        countCloud(result?.cloud == true)
        if let result, !(facts.content?.digest.isEmpty ?? true) {
            if answerCache.count > 2000 { answerCache.removeAll() }
            answerCache[key] = result
        }
        return result
    }

    /// Reads what's inside, in the sandboxed helper. iCloud files that are only in the cloud follow the folder's setting.
    private func loadContent(_ facts: inout FRFacts, folder: FRFolder) async {
        let readable: Set<FRKind> = [.image, .screenshot, .pdf, .document, .spreadsheet, .presentation, .text, .code, .audio, .video]
        guard readable.contains(facts.kind) else { facts.content = FRContent(digest: "", note: "Nothing to read inside."); return }
        var evictAfter = false
        if FRFileFacts.cloudState(facts.path) == .cloudOnly {
            guard folder.cloudFiles == .downloadThenEvict else { facts.content = FRContent(digest: "", note: "Only in iCloud; described from its details."); return }
            let url = URL(fileURLWithPath: facts.path)
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            for _ in 0..<120 where FRFileFacts.cloudState(facts.path) != .local {
                try? await Task.sleep(for: .seconds(1))
            }
            guard FRFileFacts.cloudState(facts.path) == .local else { facts.content = FRContent(digest: "", note: "iCloud didn't download it in time."); return }
            evictAfter = true
        }
        let content = await FRAnalysisClient.shared.analyze(path: facts.path, kind: facts.kind, size: facts.size,
                                                            wantPreview: [.image, .screenshot, .pdf, .video].contains(facts.kind))
        if evictAfter { try? FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: facts.path)) }
        facts.content = content ?? FRContent(digest: "", note: "The file couldn't be read.")
        if facts.width == nil { facts.width = content?.width }
        if facts.height == nil { facts.height = content?.height }
        if facts.taken == nil { facts.taken = content?.taken }
        if facts.camera == nil { facts.camera = content?.camera }
    }

    // MARK: Acting

    private func add(_ items: [FRPending]) {
        guard !items.isEmpty else { return }
        send(.pending(items))
    }

    private func closeWave(_ folderID: UUID) async {
        waveTotal[folderID] = nil
        let items = wave[folderID] ?? []
        wave[folderID] = nil
        if usedLocalModel, running == 0, queue.isEmpty {
            usedLocalModel = false
            let settings = await MainActor.run { FRAISettings.current(cloudCallsToday: 0, cloud: false) }
            await FRAI.unloadLocalModel(settings)
        }
        guard !items.isEmpty, let folder = folder(folderID) else { return }
        let lastMinute = (recentActions[folderID] ?? []).filter { $0 > Date().addingTimeInterval(-60) }
        if lastMinute.count + items.count > 200 {
            pausedFolders.insert(folderID)
            add(items.map { FRPending(folderID: folderID, folderName: folder.name, path: $0.plan.path, identity: $0.identity, plan: $0.plan,
                                      reason: .paused, note: "Paused: more than 200 changes in a minute. Approve to carry on.") })
            send(.folderPaused(folderID, "More than 200 changes in a minute, so \(folder.name) was paused. Its files are waiting in Review."))
            return
        }
        if items.count > 100 {
            add(items.map { FRPending(folderID: folderID, folderName: folder.name, path: $0.plan.path, identity: $0.identity, plan: $0.plan,
                                      reason: .largeBatch, note: "Part of a batch of \(items.count) files, which waits for a look first.") })
            Task { @MainActor in FRNotch.bigBatch(count: items.count, folder: folder.name) }
            return
        }
        let batch = execute(items.map { ($0.plan, $0.identity) }, folder: folder)
        let forced = items.contains(where: \.notify)
        Task { @MainActor in FRNotch.finished(batch, forced: forced) }
    }

    /// Carries out plans as one batch, writing the journal before the first change and after each one.
    private func execute(_ plans: [(FRPlan, FRIdentity?)], folder: FRFolder) -> FRBatch {
        var batch = FRBatch(folderID: folder.id, folderName: folder.name)
        FRJournal.save(batch)
        for (plan, identity) in plans {
            var item = FRBatchItem(originalPath: plan.path, finalPath: plan.finalPath, ruleNames: plan.ruleNames, summary: plan.summary,
                                   ops: [], cloud: plan.usedCloud)
            batch.items.append(item)
            let index = batch.items.count - 1
            do {
                try FRFileOps.run(plan, identity: identity, item: &item) { updated in
                    batch.items[index] = updated
                    FRJournal.save(batch)
                }
            } catch {
                item.error = error.localizedDescription
            }
            batch.items[index] = item
            if let id = FRIdentity.of(item.finalPath) { markSeen(id, folder: folder.id) }
            FRJournal.save(batch)
        }
        batch.complete = true
        FRJournal.save(batch)
        recentActions[folder.id, default: []] = (recentActions[folder.id] ?? []).filter { $0 > Date().addingTimeInterval(-60) }
            + Array(repeating: Date(), count: batch.items.count)
        saveState(force: true)
        send(.batch(batch))
        return batch
    }

    /// Carries out items a person approved. Each is checked again: still there, still the same file.
    func approve(_ items: [FRPending]) -> [FRBatch] {
        var batches: [FRBatch] = []
        for (folderID, group) in Dictionary(grouping: items, by: \.folderID) {
            guard let folder = folder(folderID) else { continue }
            let plans = group.filter { !$0.plan.isEmpty }.map { ($0.plan, $0.identity) }
            guard !plans.isEmpty else { continue }
            batches.append(execute(plans, folder: folder))
        }
        return batches
    }

    /// Carries out moves a person picked (groups, duplicate copies) as one journaled, undoable batch.
    func move(_ files: [(path: String, destination: String)], folderID: UUID, label: String) -> FRBatch? {
        guard let folder = folder(folderID), !files.isEmpty else { return nil }
        let plans = files.map { file in
            (FRPlan(path: file.path, ruleNames: [label], steps: [.move(file.destination)]), FRIdentity.of(file.path))
        }
        return execute(plans, folder: folder)
    }

    /// The folder's eligible files, for grouping and the duplicate finder.
    func files(in folderID: UUID, topLevelOnly: Bool, limit: Int) -> [String] {
        guard var folder = folder(folderID) else { return [] }
        if topLevelOnly { folder.depth = .topLevel }
        var out: [(String, Date)] = []
        enumerate(folder.path, in: folder) { path in
            guard !FRFileOps.isDirectory(path) else { return }
            out.append((path, (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate) ?? .distantPast))
        }
        return out.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Undoes a whole batch, or only some of its items.
    func undo(batchID: UUID, items only: Set<UUID>? = nil) -> FRBatch? {
        guard var batch = FRJournal.load(FRJournal.url(batchID)) else { return nil }
        for i in batch.items.indices.reversed() where !batch.items[i].undone && (only == nil || only!.contains(batch.items[i].id)) {
            FRFileOps.undo(&batch.items[i])
            if let id = FRIdentity.of(batch.items[i].finalPath) { markSeen(id, folder: batch.folderID) }
        }
        batch.undone = batch.items.allSatisfy { $0.undone || $0.error != nil || !$0.ops.contains(where: \.done) }
        batch.complete = true
        FRJournal.save(batch)
        saveState(force: true)
        send(.batch(batch))
        return batch
    }

    // MARK: Testing a rule

    /// Runs one rule over the most recently added files of its folder, changing nothing and remembering nothing.
    func test(rule: FRRule, in folderID: UUID, limit: Int = 12) async -> [FRTestResult] {
        guard let folder = folder(folderID) else { return [] }
        var files: [(String, Date)] = []
        enumerate(folder.path, in: folder) { path in
            let added = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate) ?? .distantPast
            files.append((path, added))
        }
        var results: [FRTestResult] = []
        for (path, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(limit) {
            guard let facts = FRFileFacts.read(path, root: folder.path) else { continue }
            let d = await decide(folder: folder, rules: [rule], facts: facts)
            results.append(FRTestResult(name: facts.name, matched: !d.matched.isEmpty, summary: d.plan.map { $0.summary } ?? "Doesn't match",
                                        note: d.unsure.isEmpty ? nil : d.unsure.joined(separator: " ")))
        }
        return results
    }

    /// For the self-test: run a file through a folder's rules right away, skipping the settle wait.
    func processNow(path: String, folderID: UUID) async {
        guard let folder = folder(folderID) else { return }
        if !isSeen(path, folder: folder) {
            waveTotal[folderID, default: 0] += 1
            queue.append(Job(folderID: folderID, path: path, explicit: false))
        }
        pump()
    }

    /// For the self-test: true when nothing is settling, queued or running.
    func isIdle() -> Bool { settling.isEmpty && queue.isEmpty && running == 0 }
}
