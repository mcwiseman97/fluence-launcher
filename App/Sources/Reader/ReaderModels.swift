import AppKit
import FluenceData
import Observation
import PDFKit
import SwiftData

enum BookFormat: String, Codable, Sendable {
    case epub, cbz, pdf
    var title: String { switch self { case .epub: "EPUB"; case .cbz: "Comic"; case .pdf: "PDF" } }
    var symbol: String { switch self { case .epub: "book"; case .cbz: "books.vertical"; case .pdf: "doc.richtext" } }

    static func detect(_ url: URL) -> BookFormat? {
        switch url.pathExtension.lowercased() {
        case "epub": .epub
        case "cbz", "zip": .cbz
        case "pdf": .pdf
        default: nil
        }
    }
}

struct BookPosition: Codable, Equatable, Hashable, Sendable {
    var chapter: Int?
    var within: Double?
    var page: Int?
    /// EPUB: the character offset of the first visible text, which survives a change of font, margins or window size.
    var offset: Int?
}

struct Book: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var path: String
    var format: BookFormat
    var title: String
    var author: String?
    var addedAt = Date()
    var lastOpened: Date?
    var progress = 0.0
    var position = BookPosition()
    var finished = false
    var units = 0                       // chapters (EPUB) or pages (comic, PDF)
    var fileSize: Int64 = 0
    var notesID: UUID?
    var rightToLeft: Bool?
    var hasCover = false
    var finishedAt: Date?
    /// A short description of where the reader is ("Chapter 4 · page 7 of 21"), shown under the cover.
    var positionLabel: String?
    /// True when this book keeps its own typography instead of the global one.
    var ownLook: Bool?
    var overrides: [String: String]?
    var words: Int?

    var url: URL { URL(fileURLWithPath: path) }
    var fileExists: Bool { FileManager.default.fileExists(atPath: path) }
}

struct BookmarkRecord: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var bookID: UUID
    var label: String
    var position: BookPosition
    var progress: Double
    var created = Date()
}

struct HighlightRecord: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var bookID: UUID
    var color = 0
    var text: String
    var note = ""
    var created = Date()
    var label: String                   // chapter title or "Page 12"
    var chapter: Int?
    var start: Int?
    var end: Int?
    var page: Int?
    var rects: [[Double]]?              // PDF: x, y, width, height in page coordinates
    var progress = 0.0
}

enum HighlightPalette {
    static let names = ["Yellow", "Green", "Blue", "Pink"]
    static let colors: [NSColor] = [
        NSColor(red: 1.0, green: 0.86, blue: 0.25, alpha: 1), NSColor(red: 0.45, green: 0.85, blue: 0.5, alpha: 1),
        NSColor(red: 0.45, green: 0.7, blue: 1.0, alpha: 1), NSColor(red: 1.0, green: 0.55, blue: 0.75, alpha: 1),
    ]
    static let css = ["#ffdc40", "#73d980", "#73b3ff", "#ff8cbf"]
}

struct LibraryFile: Codable {
    var books: [Book] = []
    var bookmarks: [BookmarkRecord] = []
    var highlights: [HighlightRecord] = []
}

struct ReaderProblem: Identifiable, Sendable {
    var id = UUID()
    var file: String
    var message: String
}

@MainActor
@Observable
final class ReaderLibrary {
    static let shared = ReaderLibrary()
    static let tool = "Reader"

    private(set) var books: [Book] = []
    private(set) var bookmarks: [BookmarkRecord] = []
    private(set) var highlights: [HighlightRecord] = []
    private(set) var loaded = false
    var problems: [ReaderProblem] = []
    private(set) var adding = false

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    var coversDirectory: URL {
        let url = ToolStorage.directory(Self.tool).appending(path: "covers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    func coverURL(_ book: Book) -> URL { coversDirectory.appending(path: book.id.uuidString + ".jpg") }

    func load() {
        guard !loaded else { return }
        loaded = true
        let file = ToolStorage.load(LibraryFile.self, tool: Self.tool, file: "library.json") ?? LibraryFile()
        books = file.books; bookmarks = file.bookmarks; highlights = file.highlights
    }

    func book(_ id: UUID) -> Book? { books.first { $0.id == id } }
    var recent: [Book] { books.filter { $0.lastOpened != nil && !$0.finished && $0.progress < 0.995 }.sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) } }

    // MARK: Adding

    /// Reads each file's details and cover off the main thread, then adds the ones that opened.
    func add(_ urls: [URL]) async {
        load()
        adding = true
        defer { adding = false }
        for url in urls {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            if books.contains(where: { $0.path == resolved.path }) { continue }
            guard let format = BookFormat.detect(resolved) else {
                let ext = resolved.pathExtension.lowercased()
                problems.append(ReaderProblem(file: resolved.lastPathComponent, message: ext == "cbr" || ext == "rar" ? "CBR (RAR) comics aren't supported. Convert it to CBZ and add that." : "Only EPUB, CBZ and PDF files can be added."))
                continue
            }
            let result = await Task.detached(priority: .userInitiated) { Self.inspect(resolved, format: format) }.value
            switch result {
            case .failure(let error):
                problems.append(ReaderProblem(file: resolved.lastPathComponent, message: error.localizedDescription))
            case .success(let info):
                var book = Book(path: resolved.path, format: format, title: info.title, author: info.author)
                book.units = info.units
                book.rightToLeft = info.rightToLeft
                book.fileSize = (try? FileManager.default.attributesOfItem(atPath: resolved.path)[.size] as? Int64) ?? 0
                if let cover = info.cover {
                    do { try cover.write(to: coverURL(book), options: .atomic); book.hasCover = true } catch { book.hasCover = false }
                }
                books.insert(book, at: 0)
            }
        }
        scheduleSave()
    }

    struct Inspection: Sendable {
        var title: String
        var author: String?
        var units: Int
        var cover: Data?
        var rightToLeft: Bool
    }

    nonisolated static func inspect(_ url: URL, format: BookFormat) -> Result<Inspection, ZipError> {
        do {
            switch format {
            case .epub:
                let book = try EPUBBook(url: url)
                var cover: Data?
                if let path = book.coverPath, let data = try? book.archive.read(path, maxSize: 30_000_000), let image = ComicBook.decode(data, maxPixels: 600) { cover = jpeg(image) }
                return .success(Inspection(title: book.title, author: book.author, units: book.chapters.count, cover: cover, rightToLeft: book.rightToLeft))
            case .cbz:
                let comic = try ComicBook(url: url)
                let title = [comic.series, comic.number.map { "#" + $0 }].compactMap { $0 }.joined(separator: " ")
                return .success(Inspection(title: comic.title.isEmpty ? title : comic.title, author: comic.writer, units: comic.pages.count,
                                           cover: comic.image(at: 0, maxPixels: 600).flatMap(jpeg), rightToLeft: comic.rightToLeft))
            case .pdf:
                guard let doc = PDFDocument(url: url) else { throw ZipError(message: "This PDF couldn't be opened.") }
                if doc.isLocked { throw ZipError(message: "This PDF is password-protected, which isn't supported.") }
                guard doc.pageCount > 0 else { throw ZipError(message: "This PDF has no pages.") }
                let attrs = doc.documentAttributes
                let title = (attrs?[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
                let cover = doc.page(at: 0).map { $0.thumbnail(of: CGSize(width: 480, height: 640), for: .mediaBox) }.flatMap(jpeg)
                return .success(Inspection(title: title, author: attrs?[PDFDocumentAttribute.authorAttribute] as? String, units: doc.pageCount, cover: cover, rightToLeft: false))
            }
        } catch let error as ZipError { return .failure(error) } catch { return .failure(ZipError(message: error.localizedDescription)) }
    }

    nonisolated static func jpeg(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    // MARK: Progress

    func update(_ id: UUID, position: BookPosition, progress: Double, label: String? = nil) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].position = position
        books[i].progress = min(1, max(0, progress))
        if let label { books[i].positionLabel = label }
        if books[i].progress >= 0.985, !books[i].finished { books[i].finished = true; books[i].finishedAt = Date() }
        scheduleSave()
    }

    func setWords(_ id: UUID, _ words: Int) {
        guard let i = books.firstIndex(where: { $0.id == id }), books[i].words != words else { return }
        books[i].words = words
        scheduleSave()
    }

    /// The typography in force for a book.
    func look(for id: UUID) -> ReaderLook {
        let book = book(id)
        return ReaderLook.resolve(overrides: book?.ownLook == true ? book?.overrides : nil)
    }

    func setOwnLook(_ id: UUID, _ on: Bool) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].ownLook = on
        if on, books[i].overrides == nil { books[i].overrides = [:] }
        scheduleSave()
    }

    /// Writes one typography choice to the book (when it keeps its own look) or to the global defaults.
    func setLook(_ id: UUID, key: String, value: String) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        if books[i].ownLook == true {
            var o = books[i].overrides ?? [:]
            o[key] = value
            books[i].overrides = o
            scheduleSave()
            return
        }
        let d = UserDefaults.standard
        switch key {
        case "theme": d.set(value, forKey: ReaderPrefs.theme)
        case "font": d.set(value, forKey: ReaderPrefs.font)
        case "fontSize": d.set(Int(value) ?? 19, forKey: ReaderPrefs.fontSize)
        case "lineHeight": d.set(Double(value) ?? 1.6, forKey: ReaderPrefs.lineHeight)
        case "margin": d.set(Int(value) ?? 56, forKey: ReaderPrefs.margin)
        case "justify": d.set(value == "1", forKey: ReaderPrefs.justify)
        case "hyphenate": d.set(value == "1", forKey: ReaderPrefs.hyphenate)
        case "paraSpacing": d.set(Double(value) ?? 0.6, forKey: ReaderPrefs.paraSpacing)
        case "indent": d.set(value == "1", forKey: ReaderPrefs.indent)
        case "paged": d.set(value == "1", forKey: ReaderPrefs.paged)
        case "columns": d.set(Int(value) ?? 0, forKey: ReaderPrefs.columns)
        case "animation": d.set(value, forKey: ReaderPrefs.animation)
        default: break
        }
    }

    func opened(_ id: UUID) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].lastOpened = Date()
        scheduleSave()
    }

    func setFinished(_ id: UUID, _ finished: Bool) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].finished = finished
        books[i].finishedAt = finished ? (books[i].finishedAt ?? Date()) : nil
        if !finished && books[i].progress >= 0.985 { books[i].progress = 0.98 }
        scheduleSave()
    }

    func setDirection(_ id: UUID, rightToLeft: Bool) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].rightToLeft = rightToLeft
        scheduleSave()
    }

    func remove(_ id: UUID) {
        guard let book = book(id) else { return }
        try? FileManager.default.removeItem(at: coverURL(book))
        books.removeAll { $0.id == id }
        bookmarks.removeAll { $0.bookID == id }
        highlights.removeAll { $0.bookID == id }
        scheduleSave()
    }

    // MARK: Bookmarks and highlights

    func bookmarks(for id: UUID) -> [BookmarkRecord] { bookmarks.filter { $0.bookID == id }.sorted { $0.progress < $1.progress } }
    func highlights(for id: UUID) -> [HighlightRecord] { highlights.filter { $0.bookID == id }.sorted { ($0.progress, $0.start ?? 0) < ($1.progress, $1.start ?? 0) } }

    /// Adds a book from a backup (its file may not exist on this Mac; the library shows that).
    func addImported(_ book: Book) { books.append(book); scheduleSave() }

    func addBookmark(_ b: BookmarkRecord) { bookmarks.append(b); scheduleSave() }
    func removeBookmark(_ id: UUID) { bookmarks.removeAll { $0.id == id }; scheduleSave() }
    func addHighlight(_ h: HighlightRecord) { highlights.append(h); scheduleSave() }
    func removeHighlight(_ id: UUID) { highlights.removeAll { $0.id == id }; scheduleSave() }

    func updateHighlight(_ id: UUID, color: Int? = nil, note: String? = nil) {
        guard let i = highlights.firstIndex(where: { $0.id == id }) else { return }
        if let color { highlights[i].color = color }
        if let note { highlights[i].note = note }
        scheduleSave()
    }

    // MARK: Notes

    /// The book's highlights as a Markdown note.
    func notesMarkdown(for book: Book) -> String {
        var out = "# Highlights: \(book.title)\n"
        if let author = book.author { out += "*\(author)*\n" }
        let list = highlights(for: book.id)
        guard !list.isEmpty else { return out + "\nNo highlights yet.\n" }
        var lastLabel = ""
        for h in list {
            if h.label != lastLabel { out += "\n## \(h.label)\n\n"; lastLabel = h.label }
            let quote = h.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "\n> ")
            out += "> \(quote)\n"
            if !h.note.trimmingCharacters(in: .whitespaces).isEmpty { out += "\n\(h.note)\n" }
            out += "\n"
        }
        return out
    }

    /// Creates, or refreshes, one Fluence note holding this book's highlights.
    @discardableResult
    func sendToNotes(_ book: Book) -> Bool {
        guard let context = AppDelegate.shared?.dataContainer.mainContext, let i = books.firstIndex(where: { $0.id == book.id }) else { return false }
        let markdown = notesMarkdown(for: book)
        if let id = books[i].notesID, let existing = try? context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })).first {
            existing.update(body: markdown)
        } else {
            let note = Note(body: markdown)
            context.insert(note)
            books[i].notesID = note.id
            scheduleSave()
        }
        try? context.save()
        return true
    }

    // MARK: Saving

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        guard loaded else { return }
        ToolStorage.save(LibraryFile(books: books, bookmarks: bookmarks, highlights: highlights), tool: Self.tool, file: "library.json")
    }
}
