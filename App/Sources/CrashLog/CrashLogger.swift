import AppKit
import Foundation

/// Notices when Fluence did not close normally and keeps a record of it, in a folder the user can open.
///
/// While the app runs it keeps a small marker file in Application Support (one per process, so a Restart, which
/// starts the new copy before the old one quits, never confuses the two). A normal quit deletes the marker and
/// writes one line to `quit-history.log` saying where the quit came from. If a marker is left behind by a process
/// that is gone, the next launch writes a note to the log folder, copies in any macOS crash report made since, and
/// shows a small notice. Everything stays on this Mac.
@MainActor
final class CrashLogger {
    static let shared = CrashLogger()

    static let enabledKey = "crashLogEnabled"
    static let folderBookmarkKey = "crashLogFolderBookmark"
    /// How many files the log folder keeps; older ones are removed.
    nonisolated static let keepCount = 50
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    struct Marker: Codable {
        var pid: Int32
        var started: Date
        var heartbeat: Date
        var version: String
        var build: String
        var os: String
        var screen: String
    }

    /// Set by Restart so its quit isn't reported as something else.
    var restarting = false
    private(set) var systemShutdown = false
    /// Set once the user has said yes to the "Quit Fluence?" question, so the quit that follows goes through.
    var quitConfirmed = false
    private var marker: Marker
    private var heartbeat: Timer?

    private let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let id = Bundle.main.bundleIdentifier ?? "Fluence"
        return base.appendingPathComponent(id, isDirectory: true).appendingPathComponent("CrashLog", isDirectory: true)
    }()
    private var markerURL: URL { support.appendingPathComponent("running-\(marker.pid).json") }

    private init() {
        let info = Bundle.main.infoDictionary
        marker = Marker(pid: ProcessInfo.processInfo.processIdentifier, started: .now, heartbeat: .now,
                        version: info?["CFBundleShortVersionString"] as? String ?? "?", build: info?["CFBundleVersion"] as? String ?? "?",
                        os: ProcessInfo.processInfo.operatingSystemVersionString, screen: "launcher")
    }

    // MARK: Lifecycle

    /// Call once at launch: reports earlier unclean exits, then starts watching this run.
    func start() {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let leftovers = Self.deadMarkers(in: support)
        writeMarker()
        let timer = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { CrashLogger.shared.beat() } }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CrashLogger.shared.systemShutdown = true }
        }
        if Self.isEnabled { for old in leftovers { report(unclean: old.marker, file: old.file) } }
        else { for old in leftovers { try? FileManager.default.removeItem(at: old.file) } }
    }

    /// The screen the user is on, so a note can say what was open.
    func noteScreen(_ name: String) {
        guard marker.screen != name else { return }
        marker.screen = name
        writeMarker()
    }

    /// Call as the app quits. `reason` says where the quit came from.
    func noteQuit(_ reason: String) {
        heartbeat?.invalidate()
        heartbeat = nil
        try? FileManager.default.removeItem(at: markerURL)
        guard Self.isEnabled else { return }
        appendHistory("\(Self.stamp(.now))  quit: \(reason)  (screen: \(marker.screen), up \(Self.duration(Date.now.timeIntervalSince(marker.started))))")
    }

    /// True for a quit the user caused inside Fluence (⌘Q, the Quit menu item), as opposed to Restart, a shutdown,
    /// or another app or the Dock asking Fluence to quit.
    var isUserQuit: Bool {
        if restarting || systemShutdown { return false }
        if let apple = NSAppleEventManager.shared().currentAppleEvent, apple.eventID == AEEventID(kAEQuitApplication) { return false }
        return true
    }

    /// True when the quit being handled is the ⌘Q key (not the menu bar's Quit, a click, Restart or another app).
    var isCommandQ: Bool {
        guard isUserQuit, let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "q"
    }

    /// Notes in the quit history that the quit question was shown.
    func noteGuard(_ text: String) {
        guard Self.isEnabled else { return }
        appendHistory("\(Self.stamp(.now))  \(text)")
    }

    /// Where the quit being handled right now came from.
    func describeQuit() -> String {
        if quitConfirmed { return "confirmed \"Quit Fluence?\" after ⌘Q" }
        if restarting { return "Restart (from the launcher or menu bar)" }
        if systemShutdown { return "Mac shutting down, restarting or logging out" }
        if let event = NSApp.currentEvent, event.type == .keyDown {
            let keys = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let option = keys.contains(.option) ? "⌥" : ""
            if event.charactersIgnoringModifiers?.lowercased() == "q", keys.contains(.command) { return "⌘\(option)Q key press" }
            return "key press (\(event.charactersIgnoringModifiers ?? "?"))"
        }
        if let apple = NSAppleEventManager.shared().currentAppleEvent, apple.eventID == AEEventID(kAEQuitApplication) {
            let pid = apple.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
            let who = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.localizedName : nil
            return "quit request from \(who ?? "the Dock or another app")"
        }
        if let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown { return "Quit button or menu (mouse click)" }
        return "Quit menu item or code (no key press or event)"
    }

    private func beat() {
        marker.heartbeat = .now
        writeMarker()
    }

    private func writeMarker() {
        guard let data = try? JSONEncoder().encode(marker) else { return }
        try? data.write(to: markerURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: markerURL.path)
    }

    /// Markers whose process is gone: runs that ended without a normal quit.
    private nonisolated static func deadMarkers(in folder: URL) -> [(marker: Marker, file: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("running-") && $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            // Still running: another copy, or the old one while Restart is under way.
            let running = NSRunningApplication(processIdentifier: marker.pid)
            if let running, running.bundleIdentifier == Bundle.main.bundleIdentifier, !running.isTerminated { return nil }
            return (marker, file)
        }
    }

    // MARK: Report

    private func report(unclean marker: Marker, file: URL) {
        let folder = Self.logFolder
        Task.detached(priority: .utility) {
            let stampTime = marker.heartbeat
            let name = "Fluence-unclean-exit-" + Self.fileStamp(stampTime)
            let note = folder.appendingPathComponent(name + ".txt")
            // Reports can take a while to appear after a crash, so look again a little later.
            var copied: [String] = []
            for (index, wait) in [0, 45, 150].enumerated() {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                let fresh = Self.copyReports(since: marker.started, into: folder, prefix: name, already: copied)
                copied += fresh
                if index == 0 || !fresh.isEmpty {
                    let lines = index == 0 ? Self.lastLogLines(for: marker) : (Self.cachedLines ?? [])
                    if index == 0 { Self.cachedLines = lines }
                    let last = Self.lastQuitLine(in: folder)
                    let text = Self.noteText(marker: marker, reports: copied, lastQuit: last, lines: lines)
                    Self.write(text, to: note)
                    if index == 0 {
                        try? FileManager.default.removeItem(at: file)
                        await MainActor.run { CrashLogger.shared.announce(folder: folder, crashed: !copied.isEmpty) }
                    }
                }
                if !copied.isEmpty { break }
            }
            Self.trim(folder)
        }
    }

    private func announce(folder: URL, crashed: Bool) {
        DockToast.shared.show(crashed ? "Fluence crashed last time. Log saved to \(folder.lastPathComponent)."
                                      : "Fluence closed unexpectedly. Log saved to \(folder.lastPathComponent).",
                              actionTitle: "Show in Finder", duration: 20) {
            NSWorkspace.shared.open(folder)
        }
    }

    private nonisolated(unsafe) static var cachedLines: [String]?

    private nonisolated static func noteText(marker: Marker, reports: [String], lastQuit: String?, lines: [String]) -> String {
        var out = "Fluence closed unexpectedly\n"
        out += reports.isEmpty
            ? "Result: no crash report was found. It was force-quit, killed, lost power, or macOS has not written the report yet.\n"
            : "Result: crash. macOS crash report copied next to this note: \(reports.joined(separator: ", "))\n"
        out += "\nStarted:        \(stamp(marker.started))\n"
        out += "Last seen alive: \(stamp(marker.heartbeat))  (checked once a minute, so it ended within about a minute after this)\n"
        out += "Version:        \(marker.version) (\(marker.build))\n"
        out += "macOS:          \(marker.os)\n"
        out += "Last screen:    \(marker.screen)\n"
        if let lastQuit { out += "Last normal quit before this run: \(lastQuit)\n" }
        out += "\n--- Last log lines from that run (up to 50) ---\n"
        out += lines.isEmpty ? "(none available)\n" : lines.joined(separator: "\n") + "\n"
        return out
    }

    /// Crash reports for Fluence made since `date`, copied into the folder. Returns the new file names.
    private nonisolated static func copyReports(since date: Date, into folder: URL, prefix: String, already: [String]) -> [String] {
        let reports = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/DiagnosticReports", isDirectory: true)
        let appName = (Bundle.main.infoDictionary?["CFBundleName"] as? String) ?? "Fluence Launcher"
        let files = (try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var copied: [String] = []
        for file in files where file.lastPathComponent.hasPrefix(appName) && ["ips", "crash"].contains(file.pathExtension) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard modified >= date else { continue }
            let target = prefix + "-" + file.lastPathComponent.replacingOccurrences(of: " ", with: "-")
            guard !already.contains(target), let data = try? Data(contentsOf: file) else { continue }
            write(data, to: folder.appendingPathComponent(target))
            copied.append(target)
        }
        return copied
    }

    /// The last ~50 meaningful lines Fluence logged around the time it was last seen alive.
    private nonisolated static func lastLogLines(for marker: Marker) -> [String] {
        let end = marker.heartbeat.addingTimeInterval(120)
        let start = marker.heartbeat.addingTimeInterval(-600)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = ["show", "--style", "compact", "--start", formatter.string(from: start), "--end", formatter.string(from: end),
                             "--predicate", "processID == \(marker.pid)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        let noise = ["IASignalAnalytics", "CoreAnalytics", "scheduleUpdateCursorLocation", "CampoLightweightUI", "sendAction:", "com.apple.network", "CFNetwork:Default", "(Security)"]
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix("Timestamp") && !$0.hasPrefix("Filtering") && !noise.contains(where: $0.contains) }
        return Array(lines.suffix(50))
    }

    // MARK: Folder

    /// The folder logs go to: the one chosen in Settings, else `~/Documents/FluenceLogs`. Created when needed.
    static var logFolder: URL {
        var url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("FluenceLogs", isDirectory: true)
        if let data = UserDefaults.standard.data(forKey: folderBookmarkKey) {
            var stale = false
            if let chosen = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = chosen.startAccessingSecurityScopedResource()
                url = chosen
                if stale, let fresh = try? chosen.bookmarkData(options: .withSecurityScope) { UserDefaults.standard.set(fresh, forKey: folderBookmarkKey) }
            }
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    static func chooseFolder(_ url: URL?) {
        if let url, let data = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(data, forKey: folderBookmarkKey)
        } else {
            UserDefaults.standard.removeObject(forKey: folderBookmarkKey)
        }
    }

    private nonisolated static func write(_ text: String, to url: URL) { write(Data(text.utf8), to: url) }

    private nonisolated static func write(_ data: Data, to url: URL) {
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Keeps the newest `keepCount` Fluence files in the folder.
    private nonisolated static func trim(_ folder: URL) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Fluence-unclean-exit-") }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(keepCount) { try? FileManager.default.removeItem(at: old) }
    }

    // MARK: Quit history

    private static var historyURL: URL { logFolder.appendingPathComponent("quit-history.log") }

    /// One line per normal quit, newest last, capped at 200.
    private func appendHistory(_ line: String) {
        let url = Self.historyURL
        var lines = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        lines.append(line)
        Self.write(lines.suffix(200).joined(separator: "\n") + "\n", to: url)
    }

    /// The most recent normal quit recorded, as text.
    nonisolated static func lastQuitLine(in folder: URL) -> String? {
        let text = try? String(contentsOf: folder.appendingPathComponent("quit-history.log"), encoding: .utf8)
        return text?.split(separator: "\n").last.map(String.init)
    }

    private nonisolated static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private nonisolated static func fileStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private nonisolated static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
