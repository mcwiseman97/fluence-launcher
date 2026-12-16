import Foundation

/// Turns what agents record about a session (prompts wrapped in markup, markdown replies) into plain readable lines,
/// and finds the title Claude itself gave a session. Pure and thread-safe.
enum AgentText {
    /// Blocks that are the harness talking to the model: removed with everything inside them.
    private static let hiddenBlocks = ["system-reminder", "system-note", "environment_context", "app-context", "timestamp",
                                       "local-command-stdout", "local-command-caveat", "bash-stdout", "bash-stderr", "task-notification",
                                       "side-sessions-event", "ci-monitor-event", "additional_data", "attached_files", "user_info",
                                       "external_codex_apps_open_page", "codex_apps_client_time_context", "INSTRUCTIONS"]

    /// Wrappers whose inside is the person's own words, in the order they are preferred.
    private static let humanBlocks = ["user_query", "message", "cited", "note", "command-args", "pasted_content"]

    /// Plain text with no markup, on one line. Empty when there was nothing a person wrote.
    static func clean(_ raw: String, limit: Int = 160) -> String {
        var text = String(raw.prefix(20_000))
        guard !text.isEmpty else { return "" }
        let command = inner(of: "command-name", in: text)
        for tag in hiddenBlocks {
            // An unclosed block (a clipped record) runs to the end.
            text = replace(text, "<\(tag)\\b[^>]*>[\\s\\S]*?(</\(tag)\\b[^>]*>|\\z)", " ")
        }
        if let command {
            text = command + " " + (inner(of: "command-args", in: text) ?? "")
        } else if text.contains("<") {
            for tag in humanBlocks {
                if let found = inner(of: tag, in: text), !found.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = found; break }
            }
        }
        text = replace(text, "<!--[\\s\\S]*?-->", " ")
        text = replace(text, "</?[A-Za-z][A-Za-z0-9_:.-]*(\\s[^<>]*)?/?>", " ")
        text = replace(text, "<[/?!]?[A-Za-z][^>\\n]*\\z", " ")
        text = replace(text, "!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1")
        text = replace(text, "(?m)^\\s*(#{1,6}|>|[-*+]|\\d+\\\\?\\.)\\s+", "")
        text = replace(text, "\\*\\*|__|`|\\\\(?=[.\\-_*#\\[\\]()]|\\s|\\z)", "")
        for (entity, plain) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: plain)
        }
        text = replace(text, "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > limit ? String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    private static func inner(of tag: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<\(tag)(?:\\s[^>]*)?>([\\s\\S]*?)(?:</\(tag)\\s*>|\\z)"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func replace(_ text: String, _ pattern: String, _ with: String) -> String {
        text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }

    // MARK: Claude's own titles

    /// The title Claude shows for a session: the desktop app's, else the one written into the transcript.
    static func claudeTitle(sessionID: String, transcript: String?) -> String? {
        if let title = desktopTitles.title(for: sessionID) { return title }
        guard let transcript, let tail = tail(of: URL(fileURLWithPath: transcript), bytes: 512 * 1024) else { return nil }
        var found: [String: String] = [:]
        let keys = ["custom-title": "customTitle", "ai-title": "aiTitle", "summary": "summary", "agent-name": "agentName"]
        for line in tail.split(separator: "\n") {
            for (type, key) in keys where line.hasPrefix("{\"type\":\"\(type)\"") {
                if let object = json(String(line)), let value = object[key] as? String { found[type] = value }
            }
        }
        let title = ["custom-title", "ai-title", "agent-name", "summary"].lazy.compactMap { found[$0] }.first
        let cleaned = clean(title ?? "", limit: 80)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static let desktopTitles = DesktopTitles()

    /// The Claude desktop app keeps one small JSON file per Code session with its title. Files are re-read only when they change.
    private final class DesktopTitles: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [String: (modified: Date, id: String, title: String)] = [:]

        func title(for sessionID: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
            for case let url as URL in walker where url.pathExtension == "json" {
                guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      files[url.path]?.modified != modified,
                      let data = try? Data(contentsOf: url), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                files[url.path] = (modified, object["cliSessionId"] as? String ?? "", AgentText.clean(object["title"] as? String ?? "", limit: 80))
            }
            return files.values.filter { $0.id == sessionID && !$0.title.isEmpty }.max { $0.modified < $1.modified }?.title
        }
    }

    // MARK: Files

    static func json(_ line: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    /// The last `bytes` of a file as text, starting at a whole line.
    static func tail(of url: URL, bytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > bytes ? size - bytes : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        return text
    }
}
