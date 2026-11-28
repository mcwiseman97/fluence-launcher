import AppKit
import FluenceTools
import Observation
import UniformTypeIdentifiers

/// The notes in memory, saved a moment after each change, and reloaded when the files change underneath (iCloud Drive,
/// another Mac, or an edit in another app).
@MainActor
@Observable
final class SideNotesStore {
    static let shared = SideNotesStore()
    private static var loaded = false
    /// Saves what is waiting, without reading the notes just to find there is nothing.
    static func flushIfLoaded() { if loaded { shared.flush() } }
    static let iCloudKey = "sidenotesICloud"

    private(set) var library = SideLibrary()
    private(set) var disk: SideNotesDisk
    /// The last note deleted, for Undo.
    private(set) var lastDeleted: UUID?
    var problem: String?

    @ObservationIgnored private var dirty: Set<UUID> = []
    @ObservationIgnored private var foldersDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var watchers: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var backedUpDay = ""

    // MARK: Where the notes live

    private static var supportFolder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Fluence Launcher", isDirectory: true)
    }

    /// Test copies point this at a scratch folder, so testing never touches real notes.
    private static var testFolder: URL? {
        ProcessInfo.processInfo.environment["FLUENCE_SIDENOTES_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var localFolder: URL { testFolder ?? supportFolder.appendingPathComponent("SideNotes", isDirectory: true) }

    static var iCloudDrive: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }
    static var iCloudFolder: URL { iCloudDrive.appendingPathComponent("Fluence Launcher/Side Notes", isDirectory: true) }
    static var iCloudAvailable: Bool { testFolder == nil && FileManager.default.fileExists(atPath: iCloudDrive.path) }
    static var usesICloud: Bool { UserDefaults.standard.bool(forKey: iCloudKey) && iCloudAvailable }

    static var backupsFolder: URL {
        testFolder.map { URL(fileURLWithPath: $0.path + "-backups", isDirectory: true) }
            ?? supportFolder.appendingPathComponent("SideNotesBackups", isDirectory: true)
    }

    private init() {
        disk = SideNotesDisk(root: Self.usesICloud ? Self.iCloudFolder : Self.localFolder)
        open()
        Self.loaded = true
    }

    private func open() {
        do {
            try disk.prepare()
        } catch {
            problem = "Can't use the notes folder: \(error.localizedDescription)"
        }
        library = disk.load()
        if library.notes.isEmpty, !FileManager.default.fileExists(atPath: disk.foldersFile.path) { welcome() }
        disk.emptyOldTrash()
        backUpDaily()
        watch()
    }

    private func welcome() {
        let folder = library.sortedFolders[0].id
        let text = """
        # Welcome to Side Notes
        - [ ] Press ⌘N for a new note
        - [ ] Drag text, links, pictures or files onto this panel
        - [x] Click a box to tick it off
        Write in **Markdown**, and paste a color like #3E8EF7 to see it.
        Right-click the bar at the screen edge to switch sides.
        """
        let note = SideNote(folderID: folder, text: text, color: .blue)
        library.notes = [note]
        write { try disk.save(note); try disk.save(library.folders) }
    }

    private func write(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            problem = "Couldn't save: \(error.localizedDescription)"
            NSLog("sidenotes: save failed: %@", String(describing: error))
        }
    }

    // MARK: Saving

    private func touch(_ id: UUID) {
        dirty.insert(id)
        scheduleSave()
    }

    private func touchFolders() {
        foldersDirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes everything waiting to be saved, now.
    func flush() {
        saveTask?.cancel()
        let ids = dirty
        dirty = []
        for id in ids {
            guard let note = library.note(id) else { continue }
            do {
                try disk.save(note)
            } catch {
                dirty.insert(id)
                problem = "Couldn't save: \(error.localizedDescription)"
            }
        }
        if foldersDirty {
            write { try disk.save(library.folders); foldersDirty = false }
        }
        backUpDaily()
    }

    // MARK: Notes

    private func index(_ id: UUID) -> Int? { library.notes.firstIndex { $0.id == id } }

    @discardableResult
    func newNote(_ text: String = "", in folder: UUID? = nil, color: SideColor = .none) -> UUID {
        let home = folder.flatMap { library.folder($0)?.id } ?? library.sortedFolders[0].id
        let note = SideNote(folderID: home, text: text, color: color, order: library.topOrder(in: home))
        library.notes.append(note)
        touch(note.id)
        return note.id
    }

    func setText(_ id: UUID, _ text: String) {
        guard let i = index(id), library.notes[i].text != text else { return }
        library.notes[i].text = text
        library.notes[i].modified = Date()
        touch(id)
    }

    private func change(_ id: UUID, _ body: (inout SideNote) -> Void) {
        guard let i = index(id) else { return }
        body(&library.notes[i])
        library.notes[i].modified = Date()
        touch(id)
    }

    func setColor(_ id: UUID, _ color: SideColor) { change(id) { $0.color = color } }
    func togglePin(_ id: UUID) { change(id) { $0.pinned.toggle() } }
    func setFolded(_ id: UUID, _ folded: Bool) { change(id) { $0.folded = folded } }
    func foldAll(_ folded: Bool, in folder: UUID?) {
        for note in library.notes(in: folder) where note.folded != folded { setFolded(note.id, folded) }
    }

    func move(_ id: UUID, toFolder folder: UUID) {
        guard library.folder(folder) != nil, library.note(id)?.folderID != folder else { return }
        let order = library.topOrder(in: folder)
        change(id) { $0.folderID = folder; $0.order = order }
    }

    /// Dragging one note onto another.
    func move(_ id: UUID, onto target: UUID) {
        let before = Dictionary(uniqueKeysWithValues: library.notes.map { ($0.id, $0) })
        library.move(note: id, onto: target)
        for note in library.notes where before[note.id] != note { touch(note.id) }
    }

    @discardableResult
    func duplicate(_ id: UUID) -> UUID? {
        guard let note = library.note(id) else { return nil }
        let copy = newNote(note.text, in: note.folderID, color: note.color)
        library.move(note: copy, onto: id)
        for other in library.notes(in: note.folderID) { touch(other.id) }
        return copy
    }

    /// Moves the note to Recently Deleted. An empty one is simply dropped.
    func delete(_ id: UUID) {
        guard let note = library.note(id) else { return }
        dirty.remove(id)
        library.notes.removeAll { $0.id == id }
        if note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? FileManager.default.removeItem(at: disk.noteFile(id))
            return
        }
        write {
            try disk.save(note)
            try disk.trash(id)
            lastDeleted = id
        }
    }

    func restore(_ id: UUID) {
        write {
            guard var note = try disk.restore(id) else { return }
            if library.folder(note.folderID) == nil { note.folderID = library.sortedFolders[0].id; try disk.save(note) }
            library.notes.removeAll { $0.id == note.id }
            library.notes.append(note)
        }
        if lastDeleted == id { lastDeleted = nil }
    }

    func forgetLastDeleted() { lastDeleted = nil }

    // MARK: Folders

    @discardableResult
    func newFolder(_ name: String, color: SideColor = .none) -> UUID {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = SideFolder(name: trimmed.isEmpty ? "New folder" : String(trimmed.prefix(60)), color: color, order: library.nextFolderOrder)
        library.folders.append(folder)
        touchFolders()
        return folder.id
    }

    func updateFolder(_ id: UUID, _ body: (inout SideFolder) -> Void) {
        guard let i = library.folders.firstIndex(where: { $0.id == id }) else { return }
        body(&library.folders[i])
        touchFolders()
    }

    func move(folder id: UUID, onto target: UUID) {
        library.move(folder: id, onto: target)
        touchFolders()
    }

    /// The folder goes; its notes go to Recently Deleted. The last folder stays.
    func deleteFolder(_ id: UUID) {
        guard library.folders.count > 1 else { return }
        for note in library.notes(in: id) { delete(note.id) }
        library.folders.removeAll { $0.id == id }
        touchFolders()
    }

    // MARK: Things from outside

    static let textExtensions: Set<String> = ["txt", "md", "markdown", "mdown", "mkd", "text", "csv", "log", "json", "yaml", "yml"]
    private static let largestImport = 400_000

    /// Markdown for whatever is on a pasteboard: files become links (pictures are copied in), a picture is copied in, and
    /// anything else comes as its text. `importingTextFiles` brings a text file's words instead of a link to it.
    func markdown(from board: NSPasteboard, importingTextFiles: Bool = false) -> [String] {
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            var notes: [String] = []
            var lines: [String] = []
            for url in urls {
                if importingTextFiles, let text = textOfFile(url) { notes.append(text) } else { lines.append(markdown(for: url)) }
            }
            if !lines.isEmpty { notes.append(lines.joined(separator: "\n")) }
            return notes
        }
        let words = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let onlyAddress = words.map { !$0.contains(where: \.isWhitespace) && ($0.hasPrefix("http") || $0.hasPrefix("data:")) } ?? true
        if onlyAddress, let line = imageLine(from: board) { return [line] }
        if let text = board.string(forType: .string), !text.isEmpty { return [String(text.prefix(Self.largestImport))] }
        if let url = board.string(forType: .URL) { return [url] }
        if let line = imageLine(from: board) { return [line] }
        return []
    }

    private func textOfFile(_ url: URL) -> String? {
        guard Self.textExtensions.contains(url.pathExtension.lowercased()),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.largestImport else { return nil }
        var encoding = String.Encoding.utf8
        return (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, usedEncoding: &encoding))
    }

    func markdown(for url: URL) -> String {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 30_000_000,
           let data = try? Data(contentsOf: url), let path = try? disk.addAsset(data, extension: url.pathExtension) {
            return SideMarkdown.imageLine(alt: url.deletingPathExtension().lastPathComponent, path: path)
        }
        return SideMarkdown.fileLine(for: url)
    }

    func imageLine(from board: NSPasteboard) -> String? {
        let data: Data
        let ext: String
        if let png = board.data(forType: .png) {
            data = png; ext = "png"
        } else if let tiff = board.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            data = png; ext = "png"
        } else {
            return nil
        }
        guard let path = try? disk.addAsset(data, extension: ext) else { return nil }
        return SideMarkdown.imageLine(alt: "Picture", path: path)
    }

    /// New notes from the clipboard or a drop. Returns the new ids.
    @discardableResult
    func addNotes(from board: NSPasteboard, in folder: UUID?) -> [UUID] {
        markdown(from: board, importingTextFiles: true).reversed().map { newNote($0, in: folder) }
    }

    // MARK: Watching the files

    private func watch() {
        watchers.forEach { $0.cancel() }
        watchers = [disk.root, disk.notesFolder].compactMap { url in
            let fd = Darwin.open(url.path, O_EVTONLY)
            guard fd >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleReload() } }
            source.setCancelHandler { Darwin.close(fd) }
            source.resume()
            return source
        }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    /// Takes in changes from disk. Notes with unsaved edits keep what was typed here.
    func reload() {
        var fresh = disk.load()
        for id in dirty {
            guard let mine = library.note(id) else { continue }
            fresh.notes.removeAll { $0.id == id }
            fresh.notes.append(mine)
        }
        if foldersDirty { fresh.folders = library.folders }
        fresh.repair()
        // Unchanged notes keep their in-memory value, so saving our own file doesn't redraw anything.
        let old = Dictionary(library.notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        fresh.notes = fresh.notes.map { note in
            guard let was = old[note.id], was.text == note.text, was.folderID == note.folderID, was.color == note.color,
                  was.pinned == note.pinned, was.folded == note.folded, was.order == note.order else { return note }
            return was
        }
        let sorted: ([SideNote]) -> [SideNote] = { $0.sorted { $0.id.uuidString < $1.id.uuidString } }
        if sorted(fresh.notes) != sorted(library.notes) || Set(fresh.folders.map { "\($0)" }) != Set(library.folders.map { "\($0)" }) {
            library = fresh
        }
    }

    // MARK: iCloud and backups

    /// Moves between this Mac and iCloud Drive by copying; the notes left behind stay where they are.
    func setICloud(_ on: Bool) {
        guard on != Self.usesICloud, !on || Self.iCloudAvailable else { return }
        flush()
        let target = SideNotesDisk(root: on ? Self.iCloudFolder : Self.localFolder)
        do {
            try target.merge(from: disk)
        } catch {
            problem = "Couldn't copy the notes: \(error.localizedDescription)"
            return
        }
        UserDefaults.standard.set(on, forKey: Self.iCloudKey)
        disk = target
        library = disk.load()
        watch()
    }

    private func backUpDaily() {
        let day = Date().formatted(.iso8601.year().month().day())
        guard day != backedUpDay else { return }
        do {
            try disk.backUp(into: Self.backupsFolder)
            backedUpDay = day
        } catch {
            NSLog("sidenotes: backup failed: %@", String(describing: error))
        }
    }

    func backUpNow() -> Bool {
        flush()
        return (try? disk.backUp(into: Self.backupsFolder, force: true)) != nil
    }

    /// Brings back whatever a backup has that is missing or newer there. Nothing here is removed or overwritten by an older note.
    func restoreBackup(_ folder: URL) {
        flush()
        let backup = SideNotesDisk(root: folder)
        let current = library
        var added = 0
        for note in backup.load().notes {
            if let mine = current.note(note.id) {
                if mine.text != note.text { newNote(note.text, in: note.folderID, color: note.color); added += 1 }
            } else {
                write { try disk.save(note) }
                added += 1
            }
        }
        for folder in backup.load().folders where library.folder(folder.id) == nil {
            library.folders.append(folder)
            touchFolders()
        }
        for url in (try? FileManager.default.contentsOfDirectory(at: backup.assetsFolder, includingPropertiesForKeys: nil)) ?? [] {
            let target = disk.assetsFolder.appendingPathComponent(url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) { write { try FileManager.default.copyItem(at: url, to: target) } }
        }
        flush()
        reload()
        problem = added == 0 ? "That backup has nothing new." : "Brought back \(added) note\(added == 1 ? "" : "s")."
    }
}
