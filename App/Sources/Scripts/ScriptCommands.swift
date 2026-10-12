import AppKit
import Foundation
import Observation

/// A script in the Scripts folder that shows up in the launcher as a command. The header of the file says how:
///
///     #!/bin/zsh
///     # @fluence.title Say Hello
///     # @fluence.description Greets someone
///     # @fluence.icon hand.wave
///     # @fluence.mode output          (output, copy or silent)
///     # @fluence.argument1 Name
///     # @fluence.keywords greet, hi
struct ScriptCommand: Identifiable, Hashable {
    enum Mode: String { case output, copy, silent }

    let id: String
    let url: URL
    var title: String
    var summary: String
    var icon: String
    var mode: Mode
    var arguments: [String]
    var keywords: [String]
    /// The folder under the Scripts folder it sits in, shown as a hint.
    var group: String?

    var interpreter: (path: String, args: [String])? {
        switch url.pathExtension.lowercased() {
        case "sh", "zsh", "bash": ("/bin/zsh", [url.path])
        case "py": ("/usr/bin/python3", [url.path])
        case "applescript", "scpt": ("/usr/bin/osascript", [url.path])
        case "js": ("/usr/bin/osascript", ["-l", "JavaScript", url.path])
        case "rb": ("/usr/bin/ruby", [url.path])
        case "": FileManager.default.isExecutableFile(atPath: url.path) ? (url.path, []) : ("/bin/zsh", [url.path])
        default: nil
        }
    }
}

@MainActor
@Observable
final class ScriptLibrary {
    static let shared = ScriptLibrary()

    private(set) var commands: [ScriptCommand] = []
    @ObservationIgnored private var lastScan = Date.distantPast

    static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/Scripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Reads the folder again when it is stale. Cheap: a directory listing and the first lines of each file.
    func refresh(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastScan) > 3 else { return }
        lastScan = Date()
        var found: [ScriptCommand] = []
        let root = Self.folder
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey]
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                guard (try? url.resourceValues(forKeys: Set(keys)))?.isRegularFile == true,
                      let command = Self.parse(url, root: root) else { continue }
                found.append(command)
            }
        }
        commands = found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func parse(_ url: URL, root: URL) -> ScriptCommand? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 4096)
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(40) {
            guard let range = line.range(of: "@fluence.") else { continue }
            let rest = line[range.upperBound...]
            let key = String(rest.prefix { !$0.isWhitespace })
            let value = rest.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            fields[key] = value
        }
        let probe = ScriptCommand(id: url.path, url: url, title: "", summary: "", icon: "terminal", mode: .output,
                                  arguments: [], keywords: [], group: nil)
        guard probe.interpreter != nil else { return nil }
        // Only files that declare themselves are commands, so helper files beside them stay out of the list.
        guard !fields.isEmpty else { return nil }
        let relative = url.deletingLastPathComponent().path.replacingOccurrences(of: root.path, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ScriptCommand(
            id: url.path, url: url,
            title: fields["title"].flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent,
            summary: fields["description"] ?? "",
            icon: fields["icon"].flatMap { $0.isEmpty ? nil : $0 } ?? "terminal",
            mode: ScriptCommand.Mode(rawValue: (fields["mode"] ?? "output").lowercased()) ?? .output,
            arguments: ["argument1", "argument2", "argument3"].compactMap { fields[$0] }.filter { !$0.isEmpty },
            keywords: (fields["keywords"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            group: relative.isEmpty ? nil : relative
        )
    }

    func command(id: String) -> ScriptCommand? { commands.first { $0.id == id } }

    /// A starting point in the folder, so the format is visible.
    @discardableResult
    func createSamples() -> URL? {
        let url = Self.folder.appendingPathComponent("hello.sh")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        let body = """
        #!/bin/zsh
        # @fluence.title Say Hello
        # @fluence.description Greets the name you give it, with the time
        # @fluence.icon hand.wave
        # @fluence.mode output
        # @fluence.argument1 Name
        # @fluence.keywords greet, hello

        echo "Hello, ${1:-world}! It is $(date '+%H:%M')."
        """
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch { return nil }
        let copy = Self.folder.appendingPathComponent("copy-uuid.sh")
        if !FileManager.default.fileExists(atPath: copy.path) {
            try? """
            #!/bin/zsh
            # @fluence.title Copy a New UUID
            # @fluence.description Puts a fresh UUID on the clipboard
            # @fluence.icon number
            # @fluence.mode copy

            uuidgen | tr 'A-Z' 'a-z'
            """.write(to: copy, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: copy.path)
        }
        refresh(force: true)
        return url
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Runs scripts without blocking the app, with a time limit.
enum ScriptRunner {
    struct Result: Sendable {
        var output: String
        var errorOutput: String
        var status: Int32
        var timedOut: Bool
    }

    static func run(_ command: ScriptCommand, arguments: [String], timeout: TimeInterval = 60) async -> Result {
        guard let interpreter = command.interpreter else {
            return Result(output: "", errorOutput: "Can't run this kind of file.", status: -1, timedOut: false)
        }
        let url = command.url
        return await Task.detached(priority: .userInitiated) { () -> Result in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: interpreter.path)
            process.arguments = interpreter.args + arguments
            process.currentDirectoryURL = url.deletingLastPathComponent()
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
            environment["FLUENCE_SCRIPT"] = url.lastPathComponent
            process.environment = environment
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                return Result(output: "", errorOutput: error.localizedDescription, status: -1, timedOut: false)
            }
            let flag = TimeoutFlag()
            let killer = DispatchWorkItem {
                flag.set()
                process.terminate()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            // Drain both pipes while it runs so a chatty script can't fill a pipe and hang.
            async let outData = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
            async let errData = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
            let (o, e) = await (outData, errData)
            process.waitUntilExit()
            killer.cancel()
            let didTimeOut = flag.isSet
            func text(_ data: Data) -> String { String(decoding: data.prefix(1_000_000), as: UTF8.self) }
            return Result(output: text(o).trimmingCharacters(in: .whitespacesAndNewlines),
                          errorOutput: text(e).trimmingCharacters(in: .whitespacesAndNewlines),
                          status: process.terminationStatus, timedOut: didTimeOut)
        }.value
    }
}
