import AppKit
import CoreGraphics
import Observation

/// Quits an app when its last window closes, the way Windows and Linux do. Off by default.
///
/// An app counts as having a window while any ordinary window of it exists anywhere (other Spaces, full screen
/// and minimized included). Once an app that had windows has none for a couple of seconds, it is asked to quit
/// politely, so "Save changes?" still appears. Apps that normally live without windows (menu bar apps, agents)
/// are never touched, and neither is anything on the exceptions list or the built-in protected list.
@MainActor
@Observable
final class QuitOnLastWindow {
    static let shared = QuitOnLastWindow()

    static let enabledKey = "quitOnLastWindowEnabled"
    static let exceptionsKey = "quitOnLastWindowExceptions"

    /// Apps that are never quit and can't be removed from the list: the Finder and system pieces.
    static let protected: [String] = [
        Bundle.main.bundleIdentifier ?? "com.mcwiseman.FluenceLauncher",   // this app: it must always stay running
        "com.apple.finder",
        "com.apple.ScreenContinuity",   // iPhone Mirroring ("Phone")
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
    ]

    /// The protected apps worth showing in the Exceptions list.
    static var listedProtected: [String] {
        [protected[0], "com.apple.finder", "com.apple.ScreenContinuity"]
    }

    /// Consecutive checks an app must have been empty before it is quit (about two seconds).
    private static let emptyChecksNeeded = 3
    private static let interval: TimeInterval = 0.7

    private(set) var exceptions: [String]

    /// What this feature quit, newest first, so a surprise quit can be explained and the app added to the exceptions.
    struct QuitRecord: Codable, Identifiable, Equatable {
        var id = UUID()
        var bundleID: String
        var name: String
        var date: Date
    }
    static let logKey = "quitOnLastWindowLog"
    private(set) var quitLog: [QuitRecord] = []

    func clearLog() {
        quitLog = []
        UserDefaults.standard.removeObject(forKey: Self.logKey)
    }

    private func record(_ app: NSRunningApplication) {
        guard let id = app.bundleIdentifier else { return }
        quitLog.insert(QuitRecord(bundleID: id, name: app.localizedName ?? id, date: Date()), at: 0)
        if quitLog.count > 30 { quitLog.removeLast(quitLog.count - 30) }
        if let data = try? JSONEncoder().encode(quitLog) { UserDefaults.standard.set(data, forKey: Self.logKey) }
    }

    /// `--quitonclose-log <file>`: record "would quit" lines instead of quitting (testing only).
    private static let dryRunLog: String? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--quitonclose-log"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }()

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var scanInFlight = false
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    /// Whether each pid is an ordinary (regular-policy) app. `activationPolicy` is a LaunchServices round trip, so it is asked once per process.
    @ObservationIgnored private var regularPids: [pid_t: Bool] = [:]
    private static let scanQueue = DispatchQueue(label: "quitOnLastWindow.scan", qos: .utility)
    @ObservationIgnored private var hadWindows: Set<pid_t> = []
    @ObservationIgnored private var emptyChecks: [pid_t: Int] = [:]

    private init() {
        exceptions = UserDefaults.standard.stringArray(forKey: Self.exceptionsKey) ?? []
        quitLog = UserDefaults.standard.data(forKey: Self.logKey).flatMap { try? JSONDecoder().decode([QuitRecord].self, from: $0) } ?? []
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var isRunning: Bool { running }

    // MARK: Exceptions

    func addException(_ bundleID: String) {
        guard !exceptions.contains(bundleID), !Self.protected.contains(bundleID) else { return }
        exceptions.append(bundleID)
        exceptions.sort { name(for: $0).localizedCaseInsensitiveCompare(name(for: $1)) == .orderedAscending }
        UserDefaults.standard.set(exceptions, forKey: Self.exceptionsKey)
    }

    func removeException(_ bundleID: String) {
        exceptions.removeAll { $0 == bundleID }
        UserDefaults.standard.set(exceptions, forKey: Self.exceptionsKey)
    }

    func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    // MARK: Lifecycle

    func sync() {
        if isEnabled, !running {
            running = true
            hadWindows = []
            emptyChecks = [:]
            regularPids = [:]
            startInputMonitor()
            startWorkspaceObservers()
            schedule()
        } else if !isEnabled, running {
            running = false
            timer?.invalidate()
            timer = nil
            stopInputMonitor()
            stopWorkspaceObservers()
            hadWindows = []
            emptyChecks = [:]
            regularPids = [:]
        }
    }

    /// One-shot scheduling: no repeating wake while nothing is happening. Quick follow-ups only while a click, key
    /// press or app switch just happened (or an app is counting down); a slow safety pass otherwise.
    private func schedule(after delay: TimeInterval? = nil) {
        guard running else { return }
        let now = Date()
        let busy = emptyChecks.values.contains { $0 > 0 } || now < fastUntil
        let wait = delay ?? (Self.dryRunLog != nil ? 0.1 : (busy ? Self.interval : Self.idleInterval))
        if let timer, timer.isValid, timer.fireDate <= now.addingTimeInterval(wait) { return }
        timer?.invalidate()
        let t = Timer(timeInterval: wait, repeats: false) { _ in
            MainActor.assumeIsolated { QuitOnLastWindow.shared.timerFired() }
        }
        t.tolerance = wait * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func timerFired() {
        timer = nil
        FeatureMeter.shared.time(.quitOnLastWindow) { check() }
    }

    private func startWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
                                          NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification]
        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    let q = QuitOnLastWindow.shared
                    q.fastUntil = Date().addingTimeInterval(6)
                    q.schedule(after: Self.interval)
                }
            }
        }
    }

    private func stopWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers = []
    }

    // MARK: Watching

    /// Processes that currently own at least one ordinary window.
    nonisolated private static func pidsWithWindows() -> Set<pid_t> {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var pids: Set<pid_t> = []
        for window in list {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 40, (bounds["Height"] ?? 0) >= 40 else { continue }
            pids.insert(pid)
        }
        return pids
    }

    /// Reading every window on the Mac is the expensive part, so it runs at full pace only for a few seconds after
    /// a click, a key press or an app switch (the ways a window gets closed), and slowly otherwise.
    private var fastUntil = Date.distantPast
    private var lastFull = Date.distantPast
    private var inputMonitor: Any?
    private static let idleInterval: TimeInterval = 5

    private func startInputMonitor() {
        guard inputMonitor == nil else { return }
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .keyDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fastUntil = Date().addingTimeInterval(6)
                self.schedule(after: Self.interval)
            }
        }
    }

    private func stopInputMonitor() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    private func check() {
        defer { schedule() }
        let now = Date()
        let pending = emptyChecks.values.contains { $0 > 0 }
        if !pending, now > fastUntil, now.timeIntervalSince(lastFull) < Self.idleInterval { return }
        guard !scanInFlight else { return }
        scanInFlight = true
        lastFull = now
        Self.scanQueue.async {
            let withWindows = Self.pidsWithWindows()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let q = QuitOnLastWindow.shared
                    q.scanInFlight = false
                    guard q.running else { return }
                    q.evaluate(withWindows)
                    q.schedule()
                }
            }
        }
    }

    private func isRegular(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        if let cached = regularPids[pid] { return cached }
        let regular = app.activationPolicy == .regular
        regularPids[pid] = regular
        return regular
    }

    private func evaluate(_ withWindows: Set<pid_t>) {
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications
        let allPids = Set(running.map(\.processIdentifier))
        let apps = running.filter { $0.processIdentifier != me && !$0.isTerminated && isRegular($0) }
        var live: Set<pid_t> = []
        for app in apps {
            let pid = app.processIdentifier
            live.insert(pid)
            if withWindows.contains(pid) {
                if Self.dryRunLog != nil, !hadWindows.contains(pid) { Self.trace("watching \(app.bundleIdentifier ?? "?")") }
                hadWindows.insert(pid)
                emptyChecks[pid] = 0
                continue
            }
            // Never had a window while watched (still launching, or it simply has none): leave it alone.
            guard hadWindows.contains(pid), app.isFinishedLaunching else { continue }
            let count = (emptyChecks[pid] ?? 0) + 1
            emptyChecks[pid] = count
            if Self.dryRunLog != nil, count == 1 { Self.trace("no windows: \(app.bundleIdentifier ?? "?")") }
            guard count >= (Self.dryRunLog == nil ? Self.emptyChecksNeeded : 1) else { continue }
            hadWindows.remove(pid)
            emptyChecks[pid] = nil
            if shouldQuit(app) {
                if let log = Self.dryRunLog {
                    // Test runs record the decision instead of quitting anything.
                    let line = "would quit \(app.bundleIdentifier ?? "?")\n"
                    if let handle = FileHandle(forWritingAtPath: log) ?? { FileManager.default.createFile(atPath: log, contents: nil); return FileHandle(forWritingAtPath: log) }() {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                } else {
                    record(app)
                    app.terminate()
                }
            }
        }
        hadWindows.formIntersection(live)
        emptyChecks = emptyChecks.filter { live.contains($0.key) }
        regularPids = regularPids.filter { allPids.contains($0.key) }
    }

    private static func trace(_ line: String) {
        guard let log = dryRunLog else { return }
        if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: log) {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
            try? handle.close()
        }
    }

    private func shouldQuit(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        if Self.protected.contains(id) || exceptions.contains(id) { return false }
        return !app.isTerminated
    }
}
