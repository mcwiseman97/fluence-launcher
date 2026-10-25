import AppKit
import Foundation
import Observation

/// Checks Homebrew, npm globals, pipx and the Mac App Store (via `mas`) for newer versions and updates them on request.
/// Only the managers found on this Mac are used. Nothing here ever asks for, stores or types a password: every command
/// runs without a terminal, so anything that needs administrator rights fails fast and is shown as "Needs admin".
@MainActor
@Observable
final class UpdateService {
    static let shared = UpdateService()

    enum Source: String, CaseIterable, Codable {
        case brewFormula, brewCask, npm, pipx, appStore
        var title: String {
            switch self {
            case .brewFormula: "Homebrew formulae"
            case .brewCask: "Homebrew casks"
            case .npm: "npm globals"
            case .pipx: "pipx"
            case .appStore: "Mac App Store"
            }
        }
        var symbol: String {
            switch self {
            case .brewFormula: "shippingbox"
            case .brewCask: "macwindow"
            case .npm: "chevron.left.forwardslash.chevron.right"
            case .pipx: "terminal"
            case .appStore: "bag"
            }
        }
    }

    struct Item: Identifiable, Codable, Hashable {
        let source: Source
        let name: String
        /// What the package manager calls it when updating (an App Store id, otherwise the same as `name`).
        let key: String
        let current: String
        let latest: String
        /// Known before trying: the install location is not writable by this user.
        var needsAdmin = false
        var id: String { source.rawValue + "/" + key }
    }

    enum State: Equatable {
        case queued, running, done
        case needsAdmin
        /// A Homebrew cask whose app was deleted by hand: it can't be upgraded, only forgotten.
        case appMissing
        case forgotten
        case failed(String)
    }

    // MARK: State

    private(set) var items: [Item] = []
    private(set) var states: [String: State] = [:]
    private(set) var checking = false
    private(set) var lastChecked: Date?
    /// Managers that were found on the last check.
    private(set) var detected: [Source] = []
    private(set) var checkError: String?
    private(set) var batchRunning = false
    private(set) var stopRequested = false
    private(set) var cleaning = false
    /// What the last Homebrew cleanup did, e.g. "Freed 823 MB".
    private(set) var cleanupResult: String?

    var autoCheck: Bool {
        didSet { defaults.set(autoCheck, forKey: Keys.auto); reschedule() }
    }

    /// Items still to update, not counting those that need an administrator.
    var pending: [Item] { items.filter { states[$0.id] != .done && states[$0.id] != .forgotten } }
    var pendingCount: Int { pending.count }
    var hasBrew: Bool { Tool.brew != nil }
    var busy: Bool { checking || batchRunning || cleaning || states.values.contains(.running) }

    // MARK: Plumbing

    private enum Keys {
        static let auto = "updatesAutoCheck"
        static let cache = "updatesCache"
        static let last = "updatesLastChecked"
    }
    private let defaults = UserDefaults.standard
    static let interval: TimeInterval = 3 * 3600
    private var scheduler: NSBackgroundActivityScheduler?
    private var task: Task<Void, Never>?
    private var started = false

    private init() {
        autoCheck = defaults.object(forKey: Keys.auto) as? Bool ?? true
        lastChecked = defaults.object(forKey: Keys.last) as? Date
        if let data = defaults.data(forKey: Keys.cache), let cached = try? JSONDecoder().decode([Item].self, from: data) {
            items = cached
        }
    }

    /// Called once at launch. A first check runs shortly after, unless one ran within the interval.
    func start() {
        guard !started else { return }
        started = true
        reschedule()
        guard autoCheck else { return }
        let age = lastChecked.map { Date().timeIntervalSince($0) } ?? .infinity
        let wait = age >= Self.interval ? 45 : min(Self.interval - age, Self.interval)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.backgroundCheck()
        }
    }

    /// The system decides the exact moment, batching with other work and holding off on low power or heavy load.
    private func reschedule() {
        scheduler?.invalidate()
        scheduler = nil
        guard autoCheck, started else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "com.mcwiseman.FluenceLauncher.updates")
        scheduler.repeats = true
        scheduler.interval = Self.interval
        scheduler.tolerance = 30 * 60
        scheduler.qualityOfService = .utility
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                if let self, self.autoCheck { await self.backgroundCheck() }
                completion(.finished)
            }
        }
        self.scheduler = scheduler
    }

    private func backgroundCheck() async {
        guard !busy, autoCheck else { return }
        await check(refreshIndexes: true)
    }

    // MARK: Checking

    /// Looks for updates now. `refreshIndexes` also fetches Homebrew's package list first (network).
    func check(refreshIndexes: Bool = true) async {
        guard !checking, !batchRunning else { return }
        checking = true
        checkError = nil
        defer { checking = false }

        let found = await Task.detached(priority: .utility) { await Self.scan(refreshIndexes: refreshIndexes) }.value
        detected = found.detected
        checkError = found.error
        // Anything still running or finished keeps its status; the rest is replaced by what was found.
        let keep = Set(states.filter { $0.value == .running }.map(\.key))
        items = found.items
        let ids = Set(items.map(\.id))
        states = states.filter { keep.contains($0.key) || ids.contains($0.key) }
        for item in items where item.needsAdmin && states[item.id] == nil { states[item.id] = .needsAdmin }
        if found.error == nil || !found.items.isEmpty || !found.detected.isEmpty {
            lastChecked = Date()
            defaults.set(lastChecked, forKey: Keys.last)
        }
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Keys.cache) }
    }

    private struct Scan: Sendable {
        var items: [Item] = []
        var detected: [Source] = []
        var error: String?
    }

    private nonisolated static func scan(refreshIndexes: Bool) async -> Scan {
        var scan = Scan()
        var errors: [String] = []

        if let brew = Tool.brew {
            if refreshIndexes { _ = await Shell.run(brew, ["update", "--quiet"], timeout: 180) }
            let result = await Shell.run(brew, ["outdated", "--json=v2"], timeout: 90)
            if result.status == 0, let parsed = parseBrew(result.output) {
                scan.detected += [.brewFormula, .brewCask]
                scan.items += parsed
            } else {
                errors.append("Homebrew: " + (result.output.isEmpty ? "couldn't be checked" : lastLine(result.output)))
            }
        }
        if let npm = Tool.npm {
            let result = await Shell.run(npm, ["outdated", "-g", "--json"], timeout: 90)
            // npm exits 1 when something is outdated.
            if result.status == 0 || result.status == 1 {
                scan.detected.append(.npm)
                let writable = await npmWritable(npm)
                scan.items += parseNpm(result.output, needsAdmin: !writable)
            }
        }
        if let pipx = Tool.pipx {
            let list = await Shell.run(pipx, ["list", "--json"], timeout: 30)
            if list.status == 0 {
                scan.detected.append(.pipx)
                scan.items += await pipxOutdated(pipx, listing: list.output)
            }
        }
        if let mas = Tool.mas {
            let result = await Shell.run(mas, ["outdated"], timeout: 90)
            if result.status == 0 {
                scan.detected.append(.appStore)
                scan.items += parseMas(result.output)
            }
        }
        scan.error = errors.first
        scan.items.sort { ($0.source.rawValue, $0.name.lowercased()) < ($1.source.rawValue, $1.name.lowercased()) }
        return scan
    }

    // MARK: Parsing (command output is data; names are checked before they reach an argument list)

    nonisolated static func isSafeName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, CharacterSet.alphanumerics.contains(first), name.count <= 200 else { return false }
        return name.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "@._+-/".unicodeScalars.contains($0) }
    }

    nonisolated static func errorLine(_ output: String) -> String {
        let line = output.split(whereSeparator: \.isNewline).last { $0.hasPrefix("Error:") || $0.contains("npm ERR!") || $0.contains("ERROR:") }
        let message = line.map { String($0.prefix(160)) } ?? lastLine(output)
        return message.isEmpty ? "Update failed" : message
    }

    private nonisolated static func lastLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(140)) } ?? ""
    }

    private nonisolated static func versionText(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let list = value as? [String] { return list.joined(separator: ", ") }
        return ""
    }

    private nonisolated static func parseBrew(_ output: String) -> [Item]? {
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var items: [Item] = []
        for (field, source) in [("formulae", Source.brewFormula), ("casks", .brewCask)] {
            for entry in root[field] as? [[String: Any]] ?? [] {
                guard let name = entry["name"] as? String, isSafeName(name) else { continue }
                if entry["pinned"] as? Bool == true { continue }
                items.append(Item(source: source, name: name, key: name, current: versionText(entry["installed_versions"]),
                                  latest: versionText(entry["current_version"])))
            }
        }
        return items
    }

    private nonisolated static func parseNpm(_ output: String, needsAdmin: Bool) -> [Item] {
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [] }
        return root.compactMap { name, info in
            guard isSafeName(name), let latest = info["latest"] as? String else { return nil }
            let current = info["current"] as? String ?? "?"
            guard current != latest else { return nil }
            return Item(source: .npm, name: name, key: name, current: current, latest: latest, needsAdmin: needsAdmin)
        }
    }

    private nonisolated static func parseMas(_ output: String) -> [Item] {
        // "497799835 Xcode (16.0 -> 16.1)"
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let text = String(line)
            guard let space = text.firstIndex(of: " "), let id = Int(text[..<space]) else { return nil }
            var rest = text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
            var current = "", latest = ""
            if let open = rest.lastIndex(of: "("), rest.hasSuffix(")") {
                let versions = rest[rest.index(after: open)..<rest.index(before: rest.endIndex)]
                let parts = versions.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { current = parts[0]; latest = parts[1] }
                rest = rest[..<open].trimmingCharacters(in: .whitespaces)
            }
            return Item(source: .appStore, name: rest.isEmpty ? "App \(id)" : rest, key: String(id), current: current, latest: latest)
        }
    }

    private nonisolated static func npmWritable(_ npm: String) async -> Bool {
        let result = await Shell.run(npm, ["prefix", "-g"], timeout: 20)
        guard result.status == 0 else { return false }
        let prefix = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return FileManager.default.isWritableFile(atPath: prefix + "/lib/node_modules")
    }

    private nonisolated static func pipxOutdated(_ pipx: String, listing: String) async -> [Item] {
        guard let data = listing.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let venvs = root["venvs"] as? [String: [String: Any]] else { return [] }
        var items: [Item] = []
        for (name, info) in venvs.sorted(by: { $0.key < $1.key }) where isSafeName(name) {
            let main = ((info["metadata"] as? [String: Any])?["main_package"] as? [String: Any])
            let current = main?["package_version"] as? String ?? "?"
            let result = await Shell.run(pipx, ["runpip", name, "list", "--outdated", "--format=json"], timeout: 60)
            guard result.status == 0, let out = result.output.data(using: .utf8),
                  let rows = try? JSONSerialization.jsonObject(with: out) as? [[String: Any]] else { continue }
            let normalized = name.lowercased().replacingOccurrences(of: "_", with: "-")
            if let row = rows.first(where: { (($0["name"] as? String) ?? "").lowercased().replacingOccurrences(of: "_", with: "-") == normalized }),
               let latest = row["latest_version"] as? String {
                items.append(Item(source: .pipx, name: name, key: name, current: current, latest: latest))
            }
        }
        return items
    }

    // MARK: Updating

    func state(of item: Item) -> State? { states[item.id] }

    /// `brew cleanup`: old downloads and superseded versions. Nothing that is installed and current is touched.
    func cleanUp() {
        guard !busy, let brew = Tool.brew else { return }
        cleaning = true
        cleanupResult = nil
        Task { [weak self] in
            let result = await Shell.run(brew, ["cleanup", "--prune=all"], timeout: 600)
            guard let self else { return }
            self.cleaning = false
            if result.status != 0 { self.cleanupResult = Self.errorLine(result.output); return }
            let freed = result.output.split(whereSeparator: \.isNewline).last { $0.contains("freed approximately") }
            self.cleanupResult = freed.flatMap { line in
                line.components(separatedBy: "approximately ").last.map { "Freed " + $0.replacingOccurrences(of: " of disk space.", with: "") }
            } ?? "Already clean"
        }
    }

    /// Drops Homebrew's record of a cask whose app is already gone. Nothing in /Applications is touched.
    func forget(_ item: Item) {
        guard !busy, item.source == .brewCask, UpdateService.isSafeName(item.key), let brew = Tool.brew else { return }
        states[item.id] = .running
        batchRunning = true
        task = Task { [weak self] in
            let result = await Shell.run(brew, ["uninstall", "--cask", "--force", item.key], timeout: 120)
            guard let self else { return }
            self.states[item.id] = result.status == 0 ? .forgotten : .failed(Self.errorLine(result.output))
            self.batchRunning = false
        }
    }

    func update(_ item: Item) {
        guard !busy, !item.needsAdmin else { return }
        run([item])
    }

    func updateAll() {
        guard !busy else { return }
        run(pending.filter { !$0.needsAdmin && states[$0.id] != .needsAdmin && states[$0.id] != .appMissing })
    }

    /// Lets the update in progress finish, then stops.
    func stop() { stopRequested = true }

    private func run(_ list: [Item]) {
        guard !list.isEmpty else { return }
        batchRunning = true
        stopRequested = false
        for item in list { states[item.id] = .queued }
        task = Task { [weak self] in
            guard let self else { return }
            for item in list {
                if self.stopRequested {
                    for rest in list where self.states[rest.id] == .queued { self.states[rest.id] = nil }
                    break
                }
                self.states[item.id] = .running
                let outcome = await Task.detached(priority: .utility) { await Self.upgrade(item) }.value
                self.states[item.id] = outcome
            }
            self.batchRunning = false
            self.stopRequested = false
            if let data = try? JSONEncoder().encode(self.items.filter { self.states[$0.id] != .done && self.states[$0.id] != .forgotten }) {
                self.defaults.set(data, forKey: Keys.cache)
            }
        }
    }

    private nonisolated static func upgrade(_ item: Item) async -> State {
        guard isSafeName(item.key) else { return .failed("Unexpected name") }
        let tool: String?
        let args: [String]
        switch item.source {
        case .brewFormula: tool = Tool.brew; args = ["upgrade", "--formula", item.key]
        case .brewCask: tool = Tool.brew; args = ["upgrade", "--cask", item.key]
        case .npm: tool = Tool.npm; args = ["install", "-g", item.key + "@latest"]
        case .pipx: tool = Tool.pipx; args = ["upgrade", item.key]
        case .appStore: tool = Tool.mas; args = ["upgrade", item.key]
        }
        guard let tool else { return .failed("\(item.source.title) isn't installed") }
        let result = await Shell.run(tool, args, timeout: 1200)
        if result.status == 0 { return .done }
        let text = result.output.lowercased()
        let adminMarkers = ["sudo:", "password is required", "a terminal is required", "permission denied", "eacces", "operation not permitted"]
        if result.timedOut { return .failed("Took too long") }
        if item.source == .brewCask, text.contains("is not there") || text.contains("no such file or directory") { return .appMissing }
        if adminMarkers.contains(where: text.contains) { return .needsAdmin }
        // The cause is usually an "Error:" line, not the last line (brew ends with cleanup chatter).
        return .failed(errorLine(result.output))
    }
}

// MARK: - Tools and process runner

private enum Tool {
    private static let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", NSHomeDirectory() + "/.local/bin"]

    static func find(_ name: String) -> String? {
        dirs.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var brew: String? { find("brew") }
    static var npm: String? { find("npm") }
    static var pipx: String? { find("pipx") }
    static var mas: String? { find("mas") }
}

private enum Shell {
    struct Result: Sendable { var status: Int32; var output: String; var timedOut: Bool }

    /// Output is capped (the tail is kept), there is no terminal and no stdin, and the process is killed at `timeout`.
    static func run(_ launch: String, _ arguments: [String], timeout: TimeInterval) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runSync(launch, arguments, timeout: timeout))
            }
        }
    }

    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private static let limit = 128 * 1024
        func add(_ chunk: Data) {
            lock.lock(); defer { lock.unlock() }
            data.append(chunk)
            if data.count > Self.limit { data = data.suffix(Self.limit) }
        }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    private static func runSync(_ launch: String, _ arguments: [String], timeout: TimeInterval) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = arguments
        process.qualityOfService = .utility
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + NSHomeDirectory() + "/.local/bin",
            "HOME": NSHomeDirectory(),
            "LANG": "en_US.UTF-8",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
            "HOMEBREW_NO_ENV_HINTS": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "NONINTERACTIVE": "1",
            "NO_COLOR": "1",
            "npm_config_update_notifier": "false",
            "npm_config_fund": "false",
            "npm_config_audit": "false",
        ]
        if let tmp = ProcessInfo.processInfo.environment["TMPDIR"] { env["TMPDIR"] = tmp }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let capture = Capture()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty { capture.add(chunk) }
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Result(status: -1, output: error.localizedDescription, timedOut: false)
        }
        let timedOut = TimeoutFlag()
        let killer = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty { capture.add(rest) }
        return Result(status: process.terminationStatus, output: capture.text, timedOut: timedOut.value)
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }
}
