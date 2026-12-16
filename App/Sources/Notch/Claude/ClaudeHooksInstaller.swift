import Foundation
import Observation

/// The switches for agents in the notch. Off until you turn it on in Settings.
@MainActor
@Observable
final class ClaudeAgentSettings {
    static let shared = ClaudeAgentSettings()
    private static let defaults = UserDefaults.standard

    /// Listen for Claude Code's hooks and show them in the notch. Turning it on installs the hooks.
    var enabled: Bool { didSet { Self.defaults.set(enabled, forKey: "claudeNotchEnabled") } }
    /// Flash the strip when Claude needs you or finishes.
    var alerts: Bool { didSet { Self.defaults.set(alerts, forKey: "claudeNotchAlerts") } }
    var sound: Bool { didSet { Self.defaults.set(sound, forKey: "claudeNotchSound") } }
    /// Hold Claude's Stop hook open for a short while so a reply typed in the notch can carry the turn on.
    var allowReplies: Bool { didSet { Self.defaults.set(allowReplies, forKey: "claudeNotchReplies") } }
    /// List Codex and Cursor sessions too, read from their own files.
    var codex: Bool { didSet { Self.defaults.set(codex, forKey: "agentsNotchCodex"); ClaudeAgentCenter.shared.apply() } }
    var cursor: Bool { didSet { Self.defaults.set(cursor, forKey: "agentsNotchCursor"); ClaudeAgentCenter.shared.apply() } }

    private init() {
        let d = Self.defaults
        enabled = d.bool(forKey: "claudeNotchEnabled")
        alerts = d.object(forKey: "claudeNotchAlerts") as? Bool ?? true
        sound = d.object(forKey: "claudeNotchSound") as? Bool ?? false
        allowReplies = d.bool(forKey: "claudeNotchReplies")
        codex = d.object(forKey: "agentsNotchCodex") as? Bool ?? true
        cursor = d.object(forKey: "agentsNotchCursor") as? Bool ?? true
    }
}

/// Adds and removes Fluence's entries in Claude Code's `~/.claude/settings.json`, leaving every other hook and setting
/// as it was. A copy of the file is kept before each change. Entries are recognised by the hook script's path.
enum ClaudeHooksInstaller {
    enum Failure: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self { case .unreadable(let why): why }
        }
    }

    /// Events reported to the notch. The permission event is the one that waits for an answer.
    private static let events: [(name: String, matcher: String?, timeout: Int, async: Bool)] = [
        ("SessionStart", nil, 5, true), ("SessionEnd", nil, 5, true), ("UserPromptSubmit", nil, 5, true),
        ("PreToolUse", "*", 5, true), ("Notification", nil, 5, true), ("Stop", nil, 600, false),
        ("PermissionRequest", "*", 600, false),
    ]

    static var settingsURL: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json") }
    static var scriptURL: URL { ClaudeHookServer.supportDirectory.appendingPathComponent("claude-hook") }
    private static var marker: String { "ClaudeNotch/claude-hook" }

    /// Whether the settings file currently has Fluence's hooks.
    static var isInstalled: Bool {
        guard let root = try? loadSettings(), let hooks = root["hooks"] as? [String: Any] else { return false }
        return hooks.values.contains { ($0 as? [[String: Any]])?.contains(where: containsOurs) == true }
    }

    // MARK: Install

    static func install() throws {
        try writeScript()
        let url = resolvedSettingsURL()
        var root = try loadSettings()
        let original = root
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        let command = "'\(scriptURL.path)'"
        for event in events {
            var groups = hooks[event.name] as? [[String: Any]] ?? []
            groups.removeAll(where: containsOurs)   // refresh a stale entry (a moved script path)
            var handler: [String: Any] = ["type": "command", "command": command, "timeout": event.timeout]
            if event.async { handler["async"] = true }
            var group: [String: Any] = ["hooks": [handler]]
            if let matcher = event.matcher { group["matcher"] = matcher }
            groups.append(group)
            hooks[event.name] = groups
        }
        root["hooks"] = hooks
        if NSDictionary(dictionary: root).isEqual(to: original) { return }
        try save(root, to: url)
    }

    static func uninstall() throws {
        let url = resolvedSettingsURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var root = try loadSettings()
        guard var hooks = root["hooks"] as? [String: Any] else { return }
        var changed = false
        for (name, value) in hooks {
            guard var groups = value as? [[String: Any]] else { continue }
            let before = groups.count
            // Remove only our handler from a mixed group; drop a group that held nothing else.
            groups = groups.compactMap { group in
                guard var inner = group["hooks"] as? [[String: Any]] else { return group }
                let count = inner.count
                inner.removeAll { ($0["command"] as? String)?.contains(marker) == true }
                if inner.count == count { return group }
                changed = true
                if inner.isEmpty { return nil }
                var copy = group
                copy["hooks"] = inner
                return copy
            }
            if groups.count != before { changed = true }
            if groups.isEmpty { hooks.removeValue(forKey: name) } else { hooks[name] = groups }
        }
        guard changed else { return }
        if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
        try save(root, to: url)
    }

    // MARK: File handling

    private static func containsOurs(_ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains(marker) == true } == true
    }

    /// Follows a symlinked settings file (a dotfiles setup) so the link itself is kept.
    private static func resolvedSettingsURL() -> URL { settingsURL.resolvingSymlinksInPath() }

    private static func loadSettings() throws -> [String: Any] {
        let url = resolvedSettingsURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw Failure.unreadable(String(localized: "Claude's settings file could not be read.")) }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        // Refuse to touch a file that is not plain JSON (comments, a typo), rather than risk losing what is in it.
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure.unreadable(String(localized: "Claude's settings file isn't valid JSON, so Fluence left it alone. Fix it and try again."))
        }
        return object
    }

    private static func save(_ root: [String: Any], to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var permissions: NSNumber = 0o600
        if fm.fileExists(atPath: url.path) {
            permissions = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber) ?? 0o600
            try backup(url)
        }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Write a sibling and swap it in, so a crash never leaves half a file.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".settings.json.fluence-tmp")
        try data.write(to: temporary, options: .atomic)
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: url)
        }
    }

    /// Keeps a dated copy next to the file, and the last five.
    private static func backup(_ url: URL) throws {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let copy = url.deletingLastPathComponent().appendingPathComponent("settings.json.fluence-backup-\(stamp)")
        if !fm.fileExists(atPath: copy.path) { try fm.copyItem(at: url, to: copy) }
        let siblings = (try? fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        let backups = siblings.filter { $0.hasPrefix("settings.json.fluence-backup-") }.sorted()
        for old in backups.dropLast(5) { try? fm.removeItem(at: url.deletingLastPathComponent().appendingPathComponent(old)) }
    }

    // MARK: Script

    /// The program Claude Code runs for each event. It hands the event to the notch over the private socket and prints
    /// whatever the notch answers. If Fluence is not running, or anything goes wrong, it exits 0 with no output, which
    /// Claude Code treats as "carry on as usual".
    private static func writeScript() throws {
        let socket = ClaudeHookServer.socketURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/bash
        # Fluence Launcher: sends Claude Code hook events to the Fluence notch. Fails open: no Fluence, no effect.
        SOCK='\(socket)'
        [ -S "$SOCK" ] || exit 0
        payload=$(/bin/cat | /usr/bin/tr -d '\\r\\n')
        [ -n "$payload" ] || exit 0
        /usr/bin/nc -U "$SOCK" 2>/dev/null <<< "$payload" &
        child=$!
        trap 'kill "$child" 2>/dev/null; exit 0' TERM INT HUP
        wait "$child"
        exit 0

        """
        let fm = FileManager.default
        try fm.createDirectory(at: ClaudeHookServer.supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
    }
}

/// Turns Claude in the notch on or off: installs or removes the hooks, then starts or stops listening.
@MainActor
@Observable
final class ClaudeAgentControl {
    static let shared = ClaudeAgentControl()
    private(set) var error: String?
    private(set) var hooksPresent = ClaudeHooksInstaller.isInstalled

    static func setEnabled(_ on: Bool) {
        let control = shared
        control.error = nil
        do {
            if on { try ClaudeHooksInstaller.install() } else { try ClaudeHooksInstaller.uninstall() }
            ClaudeAgentSettings.shared.enabled = on
        } catch {
            control.error = error.localizedDescription
            // A failed install leaves nothing half-listening.
            if on { ClaudeAgentSettings.shared.enabled = false }
        }
        control.hooksPresent = ClaudeHooksInstaller.isInstalled
        ClaudeAgentCenter.shared.apply()
    }

    func refresh() { hooksPresent = ClaudeHooksInstaller.isInstalled }
}
