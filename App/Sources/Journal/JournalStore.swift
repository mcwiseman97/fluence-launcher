import AppKit
import Observation

/// The journal on disk: one Markdown file per day, `Journal/entries/YYYY/YYYY-MM-DD.md`, readable only by the user.
/// Plain files on purpose: they open in any editor, back up with the rest of Application Support, and never lock the
/// writing in.
@MainActor
@Observable
final class JournalStore {
    static let shared = JournalStore()
    static let tool = "Journal"

    private(set) var days: [JournalDay] = []
    private(set) var stats = JournalStats()
    private(set) var loaded = false
    private(set) var lastError: String?
    private(set) var customTemplates: [JournalTemplate] = []

    @ObservationIgnored private var byDay: [String: JournalDay] = [:]
    @ObservationIgnored private var root: URL?

    var directory: URL {
        if let root { return root }
        let url = ToolStorage.directory(Self.tool).appending(path: "entries", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        root = url
        return url
    }

    var templates: [JournalTemplate] { JournalTemplates.builtIn + customTemplates }

    func day(_ key: String) -> JournalDay? { byDay[key] }
    var dayKeys: [String] { days.map(\.day) }

    // MARK: Files

    func url(for day: String) -> URL {
        directory.appending(path: String(day.prefix(4)), directoryHint: .isDirectory).appending(path: day + ".md")
    }

    /// Reads the folder (cheap: only front matter and a word count per file are kept in memory).
    func reload() {
        let base = directory
        var found: [JournalDay] = []
        let fm = FileManager.default
        for year in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] where year.count == 4 && Int(year) != nil {
            let folder = base.appending(path: year, directoryHint: .isDirectory)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".md") {
                let key = String(name.dropLast(3))
                guard JournalCalendar.isValid(key), let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else { continue }
                found.append(summary(JournalFile.parse(day: key, text)))
            }
        }
        found.sort { $0.day > $1.day }
        days = found
        byDay = Dictionary(uniqueKeysWithValues: found.map { ($0.day, $0) })
        customTemplates = ToolStorage.load([JournalTemplate].self, tool: Self.tool, file: "templates.json") ?? []
        recompute()
        loaded = true
    }

    private func summary(_ e: JournalEntry) -> JournalDay {
        JournalDay(day: e.day, mood: e.mood, words: e.wordCount, preview: JournalText.preview(e.body), tags: e.tags)
    }

    private func recompute() { stats = JournalStats.compute(days) }

    func entry(for day: String) -> JournalEntry {
        guard JournalCalendar.isValid(day), let text = try? String(contentsOf: url(for: day), encoding: .utf8) else {
            return JournalEntry(day: day, body: "")
        }
        return JournalFile.parse(day: day, text)
    }

    /// Writes the day, or removes its file when there is nothing left in it (no text and no mood).
    @discardableResult
    func save(_ entry: JournalEntry) -> Bool {
        guard JournalCalendar.isValid(entry.day) else { return false }
        var entry = entry
        let target = url(for: entry.day)
        if !entry.hasContent && entry.mood == nil && entry.tags.isEmpty {
            try? FileManager.default.removeItem(at: target)
            byDay[entry.day] = nil
            days.removeAll { $0.day == entry.day }
            recompute()
            return true
        }
        // Keep what an existing file already says about when it was started and any keys we don't use.
        if let existing = try? String(contentsOf: target, encoding: .utf8) {
            let old = JournalFile.parse(day: entry.day, existing)
            if entry.created == nil { entry.created = old.created }
            if entry.extra.isEmpty { entry.extra = old.extra }
        }
        if entry.created == nil { entry.created = Date() }
        do {
            let folder = target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JournalFile.compose(entry).write(to: target, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            lastError = nil
        } catch {
            lastError = "Could not save \(entry.day): \(error.localizedDescription)"
            return false
        }
        let meta = summary(entry)
        byDay[entry.day] = meta
        if let i = days.firstIndex(where: { $0.day == entry.day }) { days[i] = meta }
        else { days.append(meta); days.sort { $0.day > $1.day } }
        recompute()
        return true
    }

    func delete(_ day: String) {
        try? FileManager.default.removeItem(at: url(for: day))
        byDay[day] = nil
        days.removeAll { $0.day == day }
        recompute()
    }

    // MARK: Templates

    func saveTemplate(name: String, body: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let id = "custom-" + UUID().uuidString
        customTemplates.append(JournalTemplate(id: id, name: clean, body: body))
        ToolStorage.save(customTemplates, tool: Self.tool, file: "templates.json")
    }

    func deleteTemplate(_ id: String) {
        customTemplates.removeAll { $0.id == id }
        ToolStorage.save(customTemplates, tool: Self.tool, file: "templates.json")
    }

    // MARK: Search

    struct Hit: Identifiable, Sendable {
        var day: String
        var snippet: String
        var id: String { day }
    }

    /// Full-text search over every entry, off the main thread.
    func search(_ query: String) async -> [Hit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let keys = dayKeys
        let urls = Dictionary(uniqueKeysWithValues: keys.map { ($0, url(for: $0)) })
        return await Task.detached(priority: .userInitiated) {
            var hits: [Hit] = []
            for key in keys {
                if Task.isCancelled { break }
                guard let url = urls[key], let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let body = JournalFile.parse(day: key, text)
                let hay = body.body + (body.tags.isEmpty ? "" : "\n#" + body.tags.joined(separator: " #"))
                guard let range = hay.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                let start = hay.index(range.lowerBound, offsetBy: -40, limitedBy: hay.startIndex) ?? hay.startIndex
                let end = hay.index(range.upperBound, offsetBy: 80, limitedBy: hay.endIndex) ?? hay.endIndex
                let snippet = hay[start..<end].replacingOccurrences(of: "\n", with: " ")
                hits.append(Hit(day: key, snippet: (start > hay.startIndex ? "…" : "") + snippet + (end < hay.endIndex ? "…" : "")))
            }
            return hits
        }.value
    }

    // MARK: Export

    /// One Markdown document for a span of days, oldest first.
    func exportMarkdown(from: String? = nil, to: String? = nil) -> (text: String, count: Int) {
        let keys = dayKeys.sorted().filter { (from == nil || $0 >= from!) && (to == nil || $0 <= to!) }
        var out = "# Journal\n"
        var count = 0
        for key in keys {
            let entry = entry(for: key)
            guard entry.hasContent || entry.mood != nil else { continue }
            count += 1
            out += "\n---\n\n## \(key) · \(JournalCalendar.date(key).map { $0.formatted(.dateTime.weekday(.wide)) } ?? "")\n\n"
            var meta: [String] = []
            if let mood = entry.mood { meta.append("Mood: \(mood)/5") }
            if !entry.tags.isEmpty { meta.append("Tags: " + entry.tags.map { "#" + $0 }.joined(separator: " ")) }
            if !meta.isEmpty { out += "*" + meta.joined(separator: " · ") + "*\n\n" }
            // Headings inside an entry sit one level below the day's heading.
            out += entry.body.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.hasPrefix("#") && !line.hasPrefix("####") ? "#" + line : String(line)
            }.joined(separator: "\n") + "\n"
        }
        return (out, count)
    }

    /// Copies every entry file into a folder (their plain Markdown, front matter included).
    func exportFiles(to folder: URL) -> Int {
        var count = 0
        for key in dayKeys {
            guard let text = try? String(contentsOf: url(for: key), encoding: .utf8) else { continue }
            let target = folder.appending(path: key + ".md")
            if (try? text.write(to: target, atomically: true, encoding: .utf8)) != nil { count += 1 }
        }
        return count
    }
}
