import AppKit
import Observation

/// What Jarvis just did, newest first, with an Undo for the actions that can be taken back (a timer, the volume,
/// dark mode, music). Kept in memory for this session only; the redacted file log in Application Support is separate.
@MainActor
@Observable
final class JarvisActivity {
    static let shared = JarvisActivity()

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let title: String
        let outcome: String
        var undo: (@MainActor () async -> Void)?
        var undone = false
    }

    private(set) var entries: [Entry] = []

    /// Tools that only look something up, which would only be noise here.
    private static let quiet: Set<String> = ["now", "read_clipboard", "clipboard_history", "notes_search", "snippets_search", "contacts_lookup",
                                             "list_reminders", "calendar_today", "calendar_range", "morning_brief", "search_web"]

    func record(tool: String, args: [String: String], outcome: String, undo: (@MainActor () async -> Void)?) {
        guard !Self.quiet.contains(tool) else { return }
        // Text you typed or copied can be private, so only the length is kept for those.
        let sensitive: Set<String> = ["type_text", "note_add", "snippet_save", "remember", "copy_to_clipboard", "mail_draft", "run_shell"]
        let detail = sensitive.contains(tool) ? "" : args.sorted { $0.key < $1.key }.map { String($0.value.prefix(40)) }.joined(separator: ", ")
        let name = tool.replacingOccurrences(of: "_", with: " ").capitalized
        entries.insert(Entry(date: Date(), title: detail.isEmpty ? name : "\(name): \(detail)", outcome: String(outcome.prefix(160)), undo: undo), at: 0)
        if entries.count > 40 { entries.removeLast(entries.count - 40) }
    }

    func undo(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), let undo = entries[index].undo, !entries[index].undone else { return }
        entries[index].undone = true
        Task { await undo() }
    }

    func clear() { entries = [] }

    /// Reads what an action is about to change, so it can be put back.
    static func prepareUndo(_ tool: String, _ args: [String: String]) async -> (@MainActor () async -> Void)? {
        switch tool {
        case "set_volume":
            let current = await JarvisTools.runProcess("/usr/bin/osascript", ["-e", "output volume of (get volume settings)"])
            guard let value = Int(current.output) else { return nil }
            return { _ = await JarvisTools.runProcess("/usr/bin/osascript", ["-e", "set volume output volume \(value)"]) }
        case "set_brightness":
            guard let before = SystemLevels.brightness else { return nil }
            return { SystemLevels.brightness = before }
        case "set_dark_mode":
            let current = await JarvisTools.runProcess("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to get dark mode"])
            guard current.status == 0 else { return nil }
            let wasDark = current.output.lowercased() == "true"
            return { _ = await JarvisTools.runProcess("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(wasDark)"]) }
        case "lofi":
            switch (args["action"] ?? "").lowercased() {
            case "play": return { LofiPlayer.shared.pause() }
            case "pause": return { LofiPlayer.shared.play() }
            default: return nil
            }
        default:
            return nil
        }
    }
}
