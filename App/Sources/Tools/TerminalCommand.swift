import AppKit

/// Runs a typed shell command in the user's default terminal app.
///
/// The command never passes through AppleScript, a URL, or a shell argument. It is written verbatim
/// into a private, single-use `.command` script, and the terminal that macOS reports as the handler
/// for `.command` files opens it (Terminal.app, iTerm2, and others register for this). Nothing is
/// escaped because nothing is interpolated.
enum TerminalCommand {
    /// The command to run when the query is `> something`, or nil for any other text.
    static func parse(_ query: String) -> String? {
        guard query.hasPrefix("> ") else { return nil }
        let command = query.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    static let fallbackTerminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    /// The app that opens `.command` files; Terminal.app when none is registered.
    static var terminalApp: URL {
        let probe = URL(fileURLWithPath: "/tmp/probe.command")
        return NSWorkspace.shared.urlForApplication(toOpen: probe) ?? fallbackTerminal
    }

    static var terminalName: String {
        let url = terminalApp
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Returns an error message on failure, nil once the terminal was asked to open the script.
    @discardableResult
    static func run(_ command: String) -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fluence-terminal", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            sweep(directory)
            let script = directory.appendingPathComponent("run-\(UUID().uuidString).command")
            // The script deletes itself first, then runs the command in the user's login shell
            // (so PATH matches a normal terminal).
            let body = """
            #!/bin/zsh -l
            rm -f -- "$0"
            clear
            \(command)
            exec "${SHELL:-/bin/zsh}" -l
            """
            guard let data = body.data(using: .utf8),
                  FileManager.default.createFile(atPath: script.path, contents: data, attributes: [.posixPermissions: 0o700])
            else { return "Couldn’t prepare the command." }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([script], withApplicationAt: terminalApp, configuration: configuration) { _, error in
                if error != nil { try? FileManager.default.removeItem(at: script) }
            }
            return nil
        } catch {
            return "Couldn’t prepare the command."
        }
    }

    /// Scripts delete themselves when they start; remove any that never ran.
    private static func sweep(_ directory: URL) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for url in urls {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > 300 { try? FileManager.default.removeItem(at: url) }
        }
    }
}
