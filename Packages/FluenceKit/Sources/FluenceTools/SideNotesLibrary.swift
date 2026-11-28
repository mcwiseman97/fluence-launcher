import Foundation

// Side Notes: the model and its on-disk form. One Markdown file per note (with a small header for the folder, color and
// flags), one JSON file for the folders, pictures in `assets/`. Plain files keep the notes readable anywhere and make
// iCloud Drive sync safe: a change to one note never rewrites another.

public enum SideColor: String, CaseIterable, Codable, Sendable {
    case none, yellow, orange, red, pink, purple, blue, teal, green, gray

    /// `#RRGGBB`, nil for no color.
    public var hex: String? {
        switch self {
        case .none: nil
        case .yellow: "#F5C518"
        case .orange: "#F5871F"
        case .red: "#EF4B4B"
        case .pink: "#EC5FA6"
        case .purple: "#9A6BF0"
        case .blue: "#3E8EF7"
        case .teal: "#25B4B1"
        case .green: "#46B95C"
        case .gray: "#8E8E93"
        }
    }

    public var title: String { self == .none ? "No color" : rawValue.capitalized }
}

public struct SideFolder: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var color: SideColor
    public var pinned: Bool
    public var order: Double

    public init(id: UUID = UUID(), name: String, color: SideColor = .none, pinned: Bool = false, order: Double = 0) {
        self.id = id; self.name = name; self.color = color; self.pinned = pinned; self.order = order
    }
}

public struct SideNote: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var folderID: UUID
    public var text: String
    public var color: SideColor
    public var pinned: Bool
    public var folded: Bool
    public var order: Double
    public var created: Date
    public var modified: Date

    public init(id: UUID = UUID(), folderID: UUID, text: String = "", color: SideColor = .none, pinned: Bool = false,
                folded: Bool = false, order: Double = 0, created: Date = Date(), modified: Date = Date()) {
        self.id = id; self.folderID = folderID; self.text = text; self.color = color; self.pinned = pinned
        self.folded = folded; self.order = order; self.created = created; self.modified = modified
    }

    /// The first line with words, without its Markdown marks.
    public var title: String { SideMarkdown.title(of: text) }
}

// MARK: - File form

public enum SideNoteCodec {
    private static let fence = "---"

    private static func stamp(_ date: Date) -> String { String(format: "%.3f", date.timeIntervalSince1970) }

    public static func encode(_ note: SideNote) -> String {
        """
        ---
        id: \(note.id.uuidString)
        folder: \(note.folderID.uuidString)
        color: \(note.color.rawValue)
        pinned: \(note.pinned)
        folded: \(note.folded)
        order: \(note.order)
        created: \(stamp(note.created))
        modified: \(stamp(note.modified))
        ---

        """ + note.text
    }

    /// Reads a note file. A file without a header (a Markdown file someone dropped into the folder) is a note too.
    public static func decode(_ source: String, fallbackID: UUID, fallbackFolder: UUID, fileDate: Date = Date()) -> SideNote {
        var note = SideNote(id: fallbackID, folderID: fallbackFolder, text: source, created: fileDate, modified: fileDate)
        guard source.hasPrefix(fence + "\n"), let end = source.range(of: "\n" + fence + "\n", range: source.index(source.startIndex, offsetBy: 3)..<source.endIndex) else { return note }
        let header = source[source.index(source.startIndex, offsetBy: 4)..<max(end.lowerBound, source.index(source.startIndex, offsetBy: 4))]
        var fields: [String: String] = [:]
        for line in header.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // Not our header: keep the whole file as the note's text.
        guard fields["folder"] != nil else { return note }
        note.text = String(source[end.upperBound...])
        if let id = fields["id"].flatMap(UUID.init(uuidString:)) { note.id = id }
        if let folder = fields["folder"].flatMap(UUID.init(uuidString:)) { note.folderID = folder }
        note.color = fields["color"].flatMap(SideColor.init(rawValue:)) ?? .none
        note.pinned = fields["pinned"] == "true"
        note.folded = fields["folded"] == "true"
        note.order = fields["order"].flatMap(Double.init) ?? 0
        if let t = fields["created"].flatMap(Double.init) { note.created = Date(timeIntervalSince1970: t) }
        if let t = fields["modified"].flatMap(Double.init) { note.modified = Date(timeIntervalSince1970: t) }
        return note
    }
}

// MARK: - In memory

public struct SideLibrary: Equatable, Sendable {
    public var folders: [SideFolder]
    public var notes: [SideNote]

    public init(folders: [SideFolder] = [], notes: [SideNote] = []) {
        self.folders = folders; self.notes = notes
    }

    /// The folder every library starts with. A fixed id, so two Macs sharing a folder don't each make their own.
    public static let inboxID = UUID(uuidString: "5107E000-0000-4000-8000-000000000001")!

    /// Makes sure there is a folder, and that every note is in one that exists.
    public mutating func repair() {
        if folders.isEmpty { folders = [SideFolder(id: Self.inboxID, name: "Notes")] }
        let ids = Set(folders.map(\.id))
        let home = sortedFolders[0].id
        for index in notes.indices where !ids.contains(notes[index].folderID) { notes[index].folderID = home }
    }

    public var sortedFolders: [SideFolder] {
        folders.sorted { ($0.pinned ? 0 : 1, $0.order, $0.name) < ($1.pinned ? 0 : 1, $1.order, $1.name) }
    }

    /// Pinned notes first, then by position. `folder` nil is every note.
    public func notes(in folder: UUID?) -> [SideNote] {
        notes.filter { folder == nil || $0.folderID == folder }
            .sorted { ($0.pinned ? 0 : 1, $0.order, -$0.created.timeIntervalSince1970) < ($1.pinned ? 0 : 1, $1.order, -$1.created.timeIntervalSince1970) }
    }

    public func note(_ id: UUID) -> SideNote? { notes.first { $0.id == id } }
    public func folder(_ id: UUID) -> SideFolder? { folders.first { $0.id == id } }

    public func folder(named name: String) -> SideFolder? {
        folders.first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    /// The position that puts a new note above everything else in its folder.
    public func topOrder(in folder: UUID) -> Double { (notes.filter { $0.folderID == folder }.map(\.order).min() ?? 1) - 1 }
    public func bottomOrder(in folder: UUID) -> Double { (notes.filter { $0.folderID == folder }.map(\.order).max() ?? -1) + 1 }
    public var nextFolderOrder: Double { (folders.map(\.order).max() ?? -1) + 1 }

    /// Drops `id` where `target` is: above it when moving up, below it when moving down. The note takes the target's
    /// folder and pinned group, so the list shows it exactly where it was let go.
    public mutating func move(note id: UUID, onto target: UUID) {
        guard id != target, let from = notes.firstIndex(where: { $0.id == id }), let to = note(target) else { return }
        let list = self.notes(in: to.folderID).map(\.id)
        let movingDown = (list.firstIndex(of: id) ?? Int.max) < (list.firstIndex(of: target) ?? 0)
        notes[from].folderID = to.folderID
        notes[from].pinned = to.pinned
        var ordered = list.filter { $0 != id }
        let at = (ordered.firstIndex(of: target) ?? 0) + (movingDown ? 1 : 0)
        ordered.insert(id, at: min(at, ordered.count))
        renumber(ordered)
    }

    private mutating func renumber(_ ids: [UUID]) {
        let position = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, Double($0)) })
        for index in notes.indices {
            if let order = position[notes[index].id] { notes[index].order = order }
        }
    }

    public mutating func move(folder id: UUID, onto target: UUID) {
        var ordered = sortedFolders.map(\.id)
        guard id != target, let from = ordered.firstIndex(of: id), let to = ordered.firstIndex(of: target),
              let pinned = folder(target)?.pinned else { return }
        ordered.remove(at: from)
        ordered.insert(id, at: min(to, ordered.count))
        for index in folders.indices {
            if folders[index].id == id { folders[index].pinned = pinned }
            if let order = ordered.firstIndex(of: folders[index].id) { folders[index].order = Double(order) }
        }
    }

    /// Every word must appear, in any order, ignoring case and accents. Best matches (in the title) come first.
    public func search(_ query: String, in folder: UUID? = nil) -> [SideNote] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let pool = notes(in: folder)
        guard !words.isEmpty else { return pool }
        func has(_ text: String, _ word: String) -> Bool { text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let matches = pool.filter { note in words.allSatisfy { has(note.text, $0) } }
        let inTitle = matches.filter { note in words.allSatisfy { has(note.title, $0) } }
        return inTitle + matches.filter { note in !inTitle.contains { $0.id == note.id } }
    }
}

// MARK: - Disk

public struct SideNotesDisk: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var notesFolder: URL { root.appendingPathComponent("notes", isDirectory: true) }
    public var assetsFolder: URL { root.appendingPathComponent("assets", isDirectory: true) }
    public var trashFolder: URL { root.appendingPathComponent("trash", isDirectory: true) }
    public var foldersFile: URL { root.appendingPathComponent("folders.json") }

    public func noteFile(_ id: UUID) -> URL { notesFolder.appendingPathComponent(id.uuidString + ".md") }

    public func prepare() throws {
        for folder in [root, notesFolder, assetsFolder, trashFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    public func load() -> SideLibrary {
        var library = SideLibrary()
        if let data = try? Data(contentsOf: foldersFile), let folders = try? JSONDecoder().decode([SideFolder].self, from: data) {
            library.folders = folders
        }
        let home = library.sortedFolders.first?.id ?? SideLibrary.inboxID
        var seen: [UUID: Int] = [:]
        for url in files(in: notesFolder) {
            guard let note = read(url, home: home) else { continue }
            // iCloud conflict copies carry the same id: keep both, as two notes.
            if seen[note.id] != nil {
                var copy = note
                copy.id = UUID()
                if (try? save(copy)) != nil { try? FileManager.default.removeItem(at: url) }
                library.notes.append(copy)
            } else {
                seen[note.id] = library.notes.count
                library.notes.append(note)
            }
        }
        library.repair()
        return library
    }

    private func files(in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        // The note's own file sorts before a conflict copy ("id 2.md"), so the copy is the one that gets a new id.
        return all.filter { $0.pathExtension == "md" }.sorted { ($0.lastPathComponent.count, $0.lastPathComponent) < ($1.lastPathComponent.count, $1.lastPathComponent) }
    }

    private func read(_ url: URL, home: UUID) -> SideNote? {
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let named = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
        var note = SideNoteCodec.decode(source, fallbackID: named ?? UUID(), fallbackFolder: home, fileDate: date)
        // A plain file someone added gets a proper note file, once.
        if named == nil, !source.hasPrefix("---\n") {
            note.id = UUID()
            if (try? save(note)) != nil { try? FileManager.default.removeItem(at: url) }
        }
        return note
    }

    public func save(_ note: SideNote) throws {
        try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
        try Data(SideNoteCodec.encode(note).utf8).write(to: noteFile(note.id), options: .atomic)
    }

    public func save(_ folders: [SideFolder]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(folders).write(to: foldersFile, options: .atomic)
    }

    // MARK: Recently deleted

    /// Deleting moves the note's file aside; it can be brought back for 30 days.
    public func trash(_ id: UUID, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        let target = trashFolder.appendingPathComponent(id.uuidString + ".md")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: noteFile(id), to: target)
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
    }

    public func restore(_ id: UUID) throws -> SideNote? {
        let source = trashFolder.appendingPathComponent(id.uuidString + ".md")
        try FileManager.default.moveItem(at: source, to: noteFile(id))
        return read(noteFile(id), home: SideLibrary.inboxID)
    }

    /// Deleted notes, newest first.
    public func trashed() -> [(note: SideNote, deleted: Date)] {
        files(in: trashFolder).compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return nil }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            return (SideNoteCodec.decode(text, fallbackID: id, fallbackFolder: SideLibrary.inboxID, fileDate: date), date)
        }.sorted { $0.deleted > $1.deleted }
    }

    public func emptyOldTrash(olderThan days: Int = 30, now: Date = Date()) {
        for item in trashed() where now.timeIntervalSince(item.deleted) > Double(days) * 86_400 {
            try? FileManager.default.removeItem(at: trashFolder.appendingPathComponent(item.note.id.uuidString + ".md"))
        }
    }

    // MARK: Pictures

    /// Stores picture data and returns the path a note refers to it by ("assets/name.png").
    public func addAsset(_ data: Data, extension ext: String) throws -> String {
        try FileManager.default.createDirectory(at: assetsFolder, withIntermediateDirectories: true)
        let name = UUID().uuidString + "." + (ext.isEmpty ? "png" : ext.lowercased())
        try data.write(to: assetsFolder.appendingPathComponent(name), options: .atomic)
        return "assets/" + name
    }

    /// The file a note's picture path points at: relative ones stay inside the library.
    public func assetURL(_ path: String) -> URL? {
        if path.hasPrefix("file:") { return URL(string: path) }
        guard path.hasPrefix("assets/") else { return nil }
        let url = root.appendingPathComponent(path).standardizedFileURL
        return url.path.hasPrefix(assetsFolder.standardizedFileURL.path + "/") ? url : nil
    }

    // MARK: Moving and backing up

    /// Copies everything `other` has that this library lacks or has an older copy of. Nothing is removed from either.
    public func merge(from other: SideNotesDisk) throws {
        try prepare()
        let mine = load()
        let theirs = other.load()
        for note in theirs.notes where (mine.note(note.id)?.modified ?? .distantPast) < note.modified { try save(note) }
        var folders = mine.folders
        for folder in theirs.folders where !folders.contains(where: { $0.id == folder.id }) { folders.append(folder) }
        // A fresh library's starter folder gives way to the one that has the real name and settings.
        if mine.notes.isEmpty, let incoming = theirs.folder(SideLibrary.inboxID), let at = folders.firstIndex(where: { $0.id == SideLibrary.inboxID }) {
            folders[at] = incoming
        }
        try save(folders)
        for url in (try? FileManager.default.contentsOfDirectory(at: other.assetsFolder, includingPropertiesForKeys: nil)) ?? [] {
            let target = assetsFolder.appendingPathComponent(url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: url, to: target) }
        }
    }

    /// One dated copy per day, the newest `keep` of them kept. Returns the copy's folder when one was made.
    @discardableResult
    public func backUp(into backups: URL, now: Date = Date(), keep: Int = 14, force: Bool = false) throws -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = force ? "yyyy-MM-dd HHmmss" : "yyyy-MM-dd"
        let target = backups.appendingPathComponent(formatter.string(from: now), isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path), !load().notes.isEmpty else { return nil }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for name in ["folders.json", "notes", "assets"] {
            let source = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: target.appendingPathComponent(name))
            }
        }
        let all = Self.backups(in: backups)
        for old in all.dropFirst(max(keep, 1)) { try? FileManager.default.removeItem(at: old) }
        return target
    }

    /// Backup folders, newest first.
    public static func backups(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
