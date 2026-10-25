import AppKit
import Foundation
import Observation

// MARK: - Projects

struct WDNodeProject: Identifiable, Hashable, Sendable {
    let url: URL
    var name: String
    var scripts: [String: String]
    var dependencies: [String: String]
    var devDependencies: [String: String]
    var id: String { url.path }
    var folderName: String { url.lastPathComponent }
    var isVite: Bool {
        devDependencies["vite"] != nil || dependencies["vite"] != nil || scripts.values.contains { $0.contains("vite") }
    }
    var hasNodeModules: Bool { FileManager.default.fileExists(atPath: url.appending(path: "node_modules").path) }

    /// Scripts in a friendly order: the ones you run all the time first.
    var orderedScripts: [(name: String, command: String)] {
        let priority = ["dev", "start", "serve", "build", "preview", "test", "lint", "format"]
        return scripts.keys.sorted { a, b in
            let ia = priority.firstIndex(of: a) ?? 100, ib = priority.firstIndex(of: b) ?? 100
            return ia == ib ? a < b : ia < ib
        }.map { ($0, scripts[$0] ?? "") }
    }

    /// The script that starts the dev server.
    var devScript: String? { ["dev", "start", "serve"].first { scripts[$0] != nil } }

    /// The port the dev server will ask for: from the script, the Vite config, or Vite's default.
    var intendedPort: Int? {
        if let script = devScript, let command = scripts[script], let port = Self.port(inFlags: command) { return port }
        if let port = Self.portFromViteConfig(url) { return port }
        return isVite ? 5173 : nil
    }

    var strictPort: Bool {
        if let script = devScript, scripts[script]?.contains("--strictPort") == true { return true }
        return Self.viteConfigText(url)?.contains("strictPort: true") == true
    }

    static func port(inFlags command: String) -> Int? {
        let parts = command.split(whereSeparator: { $0 == " " || $0 == "=" }).map(String.init)
        for (i, p) in parts.enumerated() where (p == "--port" || p == "-p") && i + 1 < parts.count {
            if let n = Int(parts[i + 1]), (1...65535).contains(n) { return n }
        }
        return nil
    }

    private static func viteConfigText(_ dir: URL) -> String? {
        for name in ["vite.config.js", "vite.config.ts", "vite.config.mjs", "vite.config.mts", "vite.config.cjs"] {
            if let text = try? String(contentsOf: dir.appending(path: name), encoding: .utf8) { return text }
        }
        return nil
    }

    private static func portFromViteConfig(_ dir: URL) -> Int? {
        guard let text = viteConfigText(dir),
              let regex = try? NSRegularExpression(pattern: #"\bport\s*:\s*(\d{2,5})"#),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text), let n = Int(text[r]), (1...65535).contains(n) else { return nil }
        return n
    }

    static func load(_ dir: URL) -> WDNodeProject? {
        guard let data = try? Data(contentsOf: dir.appending(path: "package.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func strings(_ key: String) -> [String: String] { (obj[key] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:] }
        return WDNodeProject(url: dir, name: obj["name"] as? String ?? dir.lastPathComponent,
                             scripts: strings("scripts"), dependencies: strings("dependencies"), devDependencies: strings("devDependencies"))
    }
}

// MARK: - Listening ports

struct WDListener: Identifiable, Hashable, Sendable {
    var pid: Int32
    var port: Int
    var command: String
    var cwd: String?
    var id: String { "\(pid):\(port)" }
}

enum WDPorts {
    /// Every TCP listener, with the working folder of each so a server can be matched to its project.
    static func listeners() async -> [WDListener] {
        let r = await WDShell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"], timeout: 8)
        guard r.status == 0 || !r.out.isEmpty else { return [] }
        var result: [WDListener] = []
        var pid: Int32 = 0
        var command = ""
        for line in r.out.split(whereSeparator: \.isNewline) {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value
            case "n":
                if let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) {
                    let l = WDListener(pid: pid, port: port, command: command, cwd: nil)
                    if !result.contains(where: { $0.id == l.id }) { result.append(l) }
                }
            default: break
            }
        }
        // Only look up folders for the processes that could be a dev server.
        var enriched: [WDListener] = []
        for var l in result {
            if ["node", "bun", "deno", "npm", "vite", "python3", "python", "ruby", "php"].contains(l.command.lowercased()) {
                let c = await WDShell.run("/usr/sbin/lsof", ["-a", "-p", String(l.pid), "-d", "cwd", "-Fn"], timeout: 5)
                l.cwd = c.out.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("n") }).map { String($0.dropFirst()) }
            }
            enriched.append(l)
        }
        return enriched
    }
}

// MARK: - A running process

/// Wraps Process, delivering output a line at a time.
final class WDLiveProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var buffers: [Bool: Data] = [false: Data(), true: Data()]
    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    init(executable: String, arguments: [String], directory: URL, env: [String: String] = [:]) {
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = WDShell.environment(env)
        process.standardInput = FileHandle.nullDevice
    }

    func start(onLine: @escaping @Sendable (String, Bool) -> Void, onExit: @escaping @Sendable (Int32) -> Void) throws {
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        func pump(_ pipe: Pipe, isErr: Bool) {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard let self, !data.isEmpty else { return }
                self.lock.lock()
                var buffer = self.buffers[isErr] ?? Data()
                buffer.append(data)
                var lines: [String] = []
                while let nl = buffer.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                    buffer = Data(buffer[buffer.index(after: nl)...])
                }
                self.buffers[isErr] = buffer
                self.lock.unlock()
                for line in lines { onLine(line, isErr) }
            }
        }
        pump(out, isErr: false)
        pump(err, isErr: true)
        process.terminationHandler = { [weak self] p in
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            if let self {
                for isErr in [false, true] {
                    let pipe = isErr ? err : out
                    if let rest = try? pipe.fileHandleForReading.readToEnd(), !rest.isEmpty {
                        self.lock.lock(); self.buffers[isErr, default: Data()].append(rest); self.lock.unlock()
                    }
                    self.lock.lock(); let tail = self.buffers[isErr] ?? Data(); self.lock.unlock()
                    if !tail.isEmpty { for l in String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline) { onLine(String(l), isErr) } }
                }
            }
            onExit(p.terminationStatus)
        }
        try process.run()
    }

    func stop() {
        let pid = process.processIdentifier
        guard process.isRunning else { return }
        WDShell.killTree(pid)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { WDShell.killTree(pid, signal: SIGKILL) }
        }
    }
}

// MARK: - Per-project run state

struct WDLogLine: Identifiable, Sendable {
    enum Kind: Sendable { case output, error, warn, system, highlight }
    let id: Int
    let text: String
    let kind: Kind
}

@MainActor
@Observable
final class WDProjectRun {
    enum Phase { case idle, installing, starting, running, stopping }
    let projectID: String
    var phase: Phase = .idle
    var url: URL?
    var port: Int?
    var lines: [WDLogLine] = []
    var taskName: String?
    var note: String?
    fileprivate var server: WDLiveProcess?
    fileprivate var task: WDLiveProcess?
    private var counter = 0

    init(projectID: String) { self.projectID = projectID }

    var serverActive: Bool { phase == .starting || phase == .running || phase == .stopping }
    var busy: Bool { phase != .idle || taskName != nil }

    func append(_ raw: String, isErr: Bool, tag: String? = nil) {
        let text = WDRunnerModel.clean(raw)
        guard !text.wdTrimmed.isEmpty else { return }
        let lower = text.lowercased()
        var kind: WDLogLine.Kind = isErr ? .output : .output
        if lower.contains("error") || lower.hasPrefix("err!") || lower.contains("npm err") || lower.contains("failed to") { kind = .error }
        else if lower.contains("warn") { kind = .warn }
        else if lower.contains("ready in") || lower.contains("local:") || lower.contains("vite v") { kind = .highlight }
        push(WDLogLine(id: nextID(), text: (tag.map { "[\($0)] " } ?? "") + text, kind: kind))
    }

    func system(_ text: String) { push(WDLogLine(id: nextID(), text: text, kind: .system)) }

    private func nextID() -> Int { counter += 1; return counter }

    private func push(_ line: WDLogLine) {
        lines.append(line)
        if lines.count > 3000 { lines.removeFirst(500) }
    }

    func clear() { lines.removeAll() }
}

// MARK: - Model

@MainActor
@Observable
final class WDRunnerModel {
    static let shared = WDRunnerModel()

    var projects: [WDNodeProject] = []
    var runs: [String: WDProjectRun] = [:]
    var selectedID: String? { didSet { if oldValue != selectedID { WDPrefs.shared.set(selectedID, for: "runner.project"); onSelectionChanged() } } }
    var listeners: [WDListener] = []
    var scanned = false
    var clash: WDClash?
    var npmMissing = false

    struct WDClash: Identifiable {
        var id = UUID()
        var projectID: String
        var port: Int
        var listener: WDListener?
        var ownerProject: String?
        var freePort: Int
    }

    var selected: WDNodeProject? { projects.first { $0.id == selectedID } }

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WDRunnerModel.shared.stopAll() }
        }
    }

    func run(for id: String) -> WDProjectRun {
        if let r = runs[id] { return r }
        let r = WDProjectRun(projectID: id)
        runs[id] = r
        return r
    }

    nonisolated static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r", with: "")
        t = t.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\u{1B}\\][^\u{07}]*\u{07}", with: "", options: .regularExpression)
        return t
    }

    func reload() async {
        let roots = WDWorkspace.shared.folders
        let found = await Task.detached {
            WDWorkspace.discoverProjects(in: roots, marker: { FileManager.default.fileExists(atPath: $0.appending(path: "package.json").path) })
                .compactMap { WDNodeProject.load($0) }
        }.value
        projects = found
        scanned = true
        npmMissing = WDShell.which("npm") == nil
        if selectedID == nil || !found.contains(where: { $0.id == selectedID }) {
            let remembered = WDPrefs.shared.string("runner.project")
            selectedID = found.first(where: { $0.id == remembered })?.id ?? found.first?.id
        }
        await scanPorts()
    }

    func refreshSelectedProject() {
        guard let sel = selected, let fresh = WDNodeProject.load(sel.url), let i = projects.firstIndex(where: { $0.id == sel.id }) else { return }
        projects[i] = fresh
    }

    private func onSelectionChanged() {
        clash = nil
        packages = nil; audit = nil; env = nil
        Task { await scanPorts() }
    }

    func scanPorts() async {
        listeners = await WDPorts.listeners()
    }

    /// A dev server for this project that something else (a terminal) started.
    func externalServer(for project: WDNodeProject) -> WDListener? {
        let ownPIDs = Set([runs[project.id]?.server?.pid].compactMap { $0 })
        return listeners.first { l in
            guard let cwd = l.cwd else { return false }
            return (cwd == project.url.path || cwd.hasPrefix(project.url.path + "/")) && !ownPIDs.contains(l.pid) && !isDescendant(l.pid, of: ownPIDs)
        }
    }

    private func isDescendant(_ pid: Int32, of roots: Set<Int32>) -> Bool {
        guard !roots.isEmpty else { return false }
        var current = pid
        for _ in 0..<8 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            let parent = Int32(info.pbi_ppid)
            if roots.contains(parent) { return true }
            if parent <= 1 { return false }
            current = parent
        }
        return false
    }

    // MARK: Start / stop

    func startServer(_ project: WDNodeProject, portOverride: Int? = nil) async {
        let run = self.run(for: project.id)
        guard !run.serverActive, run.taskName == nil else { return }
        guard let npm = WDShell.which("npm") else { npmMissing = true; return }
        guard let script = project.devScript else { run.system("This project has no dev, start or serve script."); return }
        clash = nil

        if !project.hasNodeModules {
            run.system("node_modules is missing, so running npm install first.")
            let ok = await runTask(project, name: "install", args: ["install"])
            guard ok else { run.system("Install failed. Fix that, then start again."); return }
        }

        await scanPorts()
        var args = ["run", script]
        if let port = portOverride {
            args += ["--", "--port", String(port)]
            run.system("Starting on port \(port) instead.")
        } else if let intended = project.intendedPort, let owner = listeners.first(where: { $0.port == intended }) {
            // Vite would quietly move to the next port unless the project demands this one; either way, say so.
            let ownerName = ownerProjectName(owner)
            clash = WDClash(projectID: project.id, port: intended, listener: owner, ownerProject: ownerName, freePort: await freePort(after: intended))
            if project.strictPort || !project.isVite { return }   // it would fail or collide; let the user choose
            clash = nil   // Vite moves to the next free port by itself; the note after it starts says so
        }

        run.phase = .starting
        run.url = nil; run.port = nil; run.note = nil
        run.system("$ npm run \(script)" + (portOverride.map { " -- --port \($0)" } ?? ""))
        let proc = WDLiveProcess(executable: npm, arguments: args, directory: project.url)
        run.server = proc
        let id = project.id
        do {
            try proc.start(onLine: { line, isErr in
                Task { @MainActor in WDRunnerModel.shared.serverLine(id, line, isErr) }
            }, onExit: { status in
                Task { @MainActor in WDRunnerModel.shared.serverExited(id, status) }
            })
        } catch {
            run.phase = .idle
            run.system("Could not start npm: \(error.localizedDescription)")
        }
    }

    private func serverLine(_ id: String, _ line: String, _ isErr: Bool) {
        let run = self.run(for: id)
        run.append(line, isErr: isErr)
        let text = Self.clean(line)
        if run.url == nil, let (url, port) = Self.detectURL(text) {
            run.url = url; run.port = port; run.phase = .running
            if clash?.projectID == id { clash = nil }
            if let intended = projects.first(where: { $0.id == id })?.intendedPort, intended != port {
                run.note = "Port \(intended) was busy, so the server is on \(port)."
            }
            Task { await scanPorts() }
        }
    }

    nonisolated static func detectURL(_ text: String) -> (URL, Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"https?://(?:localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0):(\d{2,5})[^\s]*"#),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text), let pr = Range(m.range(at: 1), in: text), let port = Int(text[pr]) else { return nil }
        let raw = String(text[r]).replacingOccurrences(of: "0.0.0.0", with: "localhost")
        guard let url = URL(string: raw) else { return nil }
        return (url, port)
    }

    private func serverExited(_ id: String, _ status: Int32) {
        let run = self.run(for: id)
        let wasStopping = run.phase == .stopping
        run.server = nil
        run.phase = .idle
        run.url = nil; run.port = nil
        run.system(wasStopping ? "Server stopped." : "Server exited with code \(status).")
        if !wasStopping && status != 0 { run.note = "The server stopped with an error. See the log." }
        Task { await scanPorts() }
    }

    func stopServer(_ project: WDNodeProject) {
        let run = self.run(for: project.id)
        guard let server = run.server, run.serverActive else { return }
        run.phase = .stopping
        run.note = nil
        server.stop()
    }

    func stopAll() {
        for run in runs.values { run.server?.stop(); run.task?.stop() }
    }

    func stopExternal(_ l: WDListener) {
        kill(l.pid, SIGTERM)
        Task { try? await Task.sleep(for: .milliseconds(800)); await scanPorts() }
    }

    func restart(_ project: WDNodeProject) async {
        stopServer(project)
        let run = self.run(for: project.id)
        for _ in 0..<40 where run.serverActive { try? await Task.sleep(for: .milliseconds(150)) }
        await startServer(project)
    }

    // MARK: One-off tasks (npm install, build, other scripts)

    @discardableResult
    func runTask(_ project: WDNodeProject, name: String, args: [String]) async -> Bool {
        let run = self.run(for: project.id)
        guard run.taskName == nil, let npm = WDShell.which("npm") else { return false }
        run.taskName = name
        run.system("$ npm " + args.joined(separator: " "))
        let proc = WDLiveProcess(executable: npm, arguments: args, directory: project.url)
        run.task = proc
        let id = project.id
        let status: Int32 = await withCheckedContinuation { cont in
            do {
                try proc.start(onLine: { line, isErr in
                    Task { @MainActor in WDRunnerModel.shared.run(for: id).append(line, isErr: isErr) }
                }, onExit: { status in cont.resume(returning: status) })
            } catch {
                cont.resume(returning: 127)
            }
        }
        run.task = nil
        run.taskName = nil
        run.system(status == 0 ? "\(name) finished." : "\(name) failed (exit code \(status)).")
        refreshSelectedProject()
        return status == 0
    }

    func runScript(_ project: WDNodeProject, _ script: String) async {
        guard project.scripts[script] != nil else { return }   // only names that exist in package.json
        await runTask(project, name: script, args: ["run", script])
    }

    func cancelTask(_ project: WDNodeProject) { runs[project.id]?.task?.stop() }

    // MARK: Ports

    private func ownerProjectName(_ l: WDListener) -> String? {
        guard let cwd = l.cwd else { return nil }
        return projects.first { cwd == $0.url.path || cwd.hasPrefix($0.url.path + "/") }?.name
    }

    private func freePort(after start: Int) async -> Int {
        let used = Set(listeners.map(\.port))
        var p = start + 1
        while used.contains(p) && p < 65535 { p += 1 }
        return p
    }

    // MARK: Package and env data (loaded on demand)

    var packages: [WDOutdated]?
    var audit: WDAudit?
    var env: WDEnvReport?
    var packagesLoading = false
    var auditLoading = false

    func loadOutdated() async {
        guard let project = selected, let npm = WDShell.which("npm") else { return }
        packagesLoading = true
        defer { packagesLoading = false }
        let r = await WDShell.run(npm, ["outdated", "--json"], in: project.url, timeout: 90)
        guard project.id == selectedID else { return }
        packages = WDOutdated.parse(r.out)
    }

    func loadAudit() async {
        guard let project = selected, let npm = WDShell.which("npm") else { return }
        auditLoading = true
        defer { auditLoading = false }
        let r = await WDShell.run(npm, ["audit", "--json"], in: project.url, timeout: 90)
        guard project.id == selectedID else { return }
        audit = WDAudit.parse(r.out)
    }

    func loadEnv() async {
        guard let project = selected else { return }
        let report = await WDEnvReport.build(for: project)
        if project.id == selectedID { env = report }
    }

    func updatePackage(_ item: WDOutdated, toLatest: Bool) async {
        guard let project = selected, WDOutdated.validName(item.name) else { return }
        let spec = toLatest ? [item.name + "@latest"] : [item.name + "@" + item.wanted]
        _ = await runTask(project, name: "update " + item.name, args: ["install"] + spec)
        packages = nil
        await loadOutdated()
    }
}

import Darwin
