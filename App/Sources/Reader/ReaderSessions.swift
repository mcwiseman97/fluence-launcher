import AppKit
import Observation
import PDFKit
import SwiftUI
import WebKit

/// What the keyboard (and the toolbar) ask a book to do.
enum ReaderCommand: Equatable {
    case nextPage, prevPage, nextChapter, prevChapter, scrollDown, scrollUp, top, bottom
    case contents, bookmark, highlight, highlights, search, display, focus, help, stats
    case bigger, smaller, resetSize, back, escape, goBack, goTo
    case toggleDirection, toggleSpread, cycleFit
}

enum ReaderPanel: Equatable { case contents, bookmarks, highlights, search, display, help, stats }

struct PendingSelection: Equatable {
    var start: Int
    var end: Int
    var text: String
    var x: Double, y: Double, w: Double, h: Double
}

struct SearchHit: Identifiable, Sendable {
    var id = UUID()
    var chapter: Int?
    var page: Int?
    var label: String
    var snippet: String
    var occurrence: Int
}

struct ContentsItem: Identifiable {
    var id = UUID()
    var title: String
    var level: Int
    var chapter: Int?
    var fragment: String?
    var page: Int?
}

/// One open book. Subclasses know their format; the views only use what is declared here.
@MainActor
@Observable
class ReaderSession {
    let record: Book
    let library = ReaderLibrary.shared
    let stats = ReadingStats.shared
    var progress = 0.0
    var locationLabel = ""
    var subtitle = ""
    var message: String?
    var failure: String?
    var searchQuery = ""
    var searchHits: [SearchHit] = []
    var searching = false
    var contents: [ContentsItem] = []
    /// Where you were before the last jump (a search hit, a contents entry, a link), newest last.
    var history: [BookPosition] = []
    var footnote: FootnoteInfo?
    var look = ReaderLook()
    @ObservationIgnored var panelRequest: ((ReaderPanel) -> Void)?
    @ObservationIgnored var onActivity: (() -> Void)?
    @ObservationIgnored var onToggleChrome: (() -> Void)?
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private var lastStatsProgress: Double?
    @ObservationIgnored private var trailingSave: Task<Void, Never>?

    init(record: Book) {
        self.record = record
        look = ReaderLook.resolve(overrides: record.ownLook == true ? record.overrides : nil)
    }

    var canHighlight: Bool { false }
    var isBookmarked: Bool { false }
    var position: BookPosition { BookPosition() }
    /// "Page 3 of 12", shown in the status bar.
    var pageText: String { "" }
    var chapterText: String { subtitle }
    /// Whether pages (not scrolling) are in use, which decides whether swipes and wheel gestures turn pages.
    var isPaged: Bool { true }
    var totalUnits: Int { record.units }
    var wordsInBook: Int? { record.words }

    func start() {}
    func close() { persist(force: true) }
    func perform(_ command: ReaderCommand) {}
    func toggleBookmark() {}
    func addHighlight(color: Int) {}
    func jump(toHighlight h: HighlightRecord) {}
    func jump(toBookmark b: BookmarkRecord) {}
    func jump(toContents item: ContentsItem) {}
    func jump(toHit hit: SearchHit) {}
    func search(_ query: String) async {}
    func seek(toFraction f: Double) {}
    func applyDisplay() {}
    func goBack() {}
    func tapped(zone: TapZone) {
        switch zone {
        case .previous: perform(.prevPage)
        case .next: perform(.nextPage)
        case .center: onToggleChrome?()
        }
    }

    /// Which part of the page a tap landed on, given the zone width and the swap setting.
    enum TapZone { case previous, next, center }

    static func zone(forX x: Double, rightToLeft: Bool = false) -> TapZone {
        let w = ReaderPrefs.tapZoneFraction
        guard w > 0 else { return .center }
        let swap = ReaderPrefs.defaultBool(ReaderPrefs.tapSwap, false) != rightToLeft
        if x < w { return swap ? .next : .previous }
        if x > 1 - w { return swap ? .previous : .next }
        return .center
    }

    func flash(_ text: String) {
        message = text
        let current = text
        Task { try? await Task.sleep(for: .seconds(2)); if message == current { message = nil } }
    }

    func noteActivity() { onActivity?() }

    func persist(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastSaved) > 2 else {
            // Too soon after the last save: save once more shortly, so the final place is never lost.
            trailingSave?.cancel()
            trailingSave = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.2))
                if !Task.isCancelled { self?.persist(force: true) }
            }
            return
        }
        lastSaved = Date()
        trailingSave?.cancel()
        library.update(record.id, position: position, progress: progress, label: locationLabel)
    }

    /// Records forward movement for the reading log. Anything that is not a small step forward (a search, the slider) is
    /// a jump, not reading.
    func setProgress(_ new: Double) {
        if let last = lastStatsProgress { stats.advanced(book: record.id, by: new - last) }
        lastStatsProgress = new
        progress = new
    }

    func countTurn(forward: Bool) {
        noteActivity()
        if forward { stats.turned(book: record.id) }
    }

    func pushHistory() {
        history.append(position)
        if history.count > 25 { history.removeFirst() }
    }

    var bookmarksHere: [BookmarkRecord] { library.bookmarks(for: record.id) }
    var highlightList: [HighlightRecord] { library.highlights(for: record.id) }

    // MARK: Time left

    /// The fraction of this book read per minute: your own pace on this book once there is enough to go on, otherwise your
    /// average pace in words per minute, otherwise a typical reading speed.
    func fractionPerMinute() -> Double {
        let totals = ReadingStatsCalc.totals(for: record.id.uuidString, stats.days)
        if let own = ReadingStatsCalc.fractionPerMinute(totals) { return own }
        let wordsByBook = Dictionary(uniqueKeysWithValues: library.books.compactMap { b in b.words.map { (b.id.uuidString, $0) } })
        let wpm = ReadingStatsCalc.wordsPerMinute(days: stats.days, words: wordsByBook) ?? 238
        switch record.format {
        case .epub: return wpm / Double(max(wordsInBook ?? max(record.units, 1) * 4500, 1))
        case .pdf: return 1.2 / Double(max(totalUnits, 1))
        case .cbz: return 6 / Double(max(totalUnits, 1))
        }
    }

    var timeLeftBook: TimeInterval { ReadingStatsCalc.timeLeft(fractionLeft: 1 - progress, fractionPerMinute: fractionPerMinute()) }
    /// Time to the end of the chapter (books) or of the volume's remaining pages (others).
    var timeLeftChapter: TimeInterval? { nil }
}

struct FootnoteInfo: Equatable {
    var text: String
    var path: String
    var fragment: String?
    var x: Double
    var y: Double
}

// MARK: - EPUB

@MainActor
@Observable
final class EPUBSession: ReaderSession {
    let epub: EPUBBook
    let handler: BookSchemeHandler
    let world = WKContentWorld.world(name: "fluence-reader")
    @ObservationIgnored weak var web: WKWebView?
    var chapter = 0
    var within = 0.0
    var page = 0
    var pages = 1
    var selection: PendingSelection?
    var editingHighlight: UUID?
    var editAnchor = CGPoint.zero
    var flip: FlipState?
    var chapterWords: [Int] = []
    @ObservationIgnored private var pendingFraction: Double?
    @ObservationIgnored private var pendingFragment: String?
    @ObservationIgnored private var pendingOffset: Int?
    @ObservationIgnored private var anchorOffset: Int?
    @ObservationIgnored private var textCache: [Int: String] = [:]
    @ObservationIgnored private var loadedPath = ""
    @ObservationIgnored private var chapterPages: [Int: Int] = [:]

    struct FlipState: Equatable { var image: NSImage; var forward: Bool; var id = UUID() }

    init(record: Book, epub: EPUBBook) {
        self.epub = epub
        handler = BookSchemeHandler(book: epub)
        super.init(record: record)
        contents = epub.toc.map { ContentsItem(title: $0.title, level: $0.level, chapter: epub.chapterIndex(forPath: $0.path), fragment: $0.fragment) }
        chapter = min(max(record.position.chapter ?? 0, 0), epub.chapters.count - 1)
        within = record.position.within ?? 0
        anchorOffset = record.position.offset
        progress = epub.fraction(chapter: chapter, within: within)
        subtitle = chapterTitle(chapter)
        updateLabel()
        Task { await loadWordCounts() }
    }

    override var canHighlight: Bool { true }
    override var isPaged: Bool { look.paged }
    override var position: BookPosition { BookPosition(chapter: chapter, within: within, offset: anchorOffset) }
    override var isBookmarked: Bool { bookmarksHere.contains { $0.position.chapter == chapter && abs(($0.position.within ?? 0) - within) < (look.paged ? 0.5 / Double(max(pages, 2)) : 0.04) } }
    override var pageText: String { look.paged ? "Page \(page + 1) of \(pages)" : "Chapter \(chapter + 1) of \(epub.chapters.count)" }
    override var chapterText: String { chapterTitle(chapter) }
    override var wordsInBook: Int? { chapterWords.isEmpty ? record.words : chapterWords.reduce(0, +) }

    override var timeLeftChapter: TimeInterval? {
        guard let total = wordsInBook, total > 0, chapterWords.indices.contains(chapter) else { return nil }
        let chapterFraction = Double(chapterWords[chapter]) / Double(total)
        return ReadingStatsCalc.timeLeft(fractionLeft: chapterFraction * (1 - within), fractionPerMinute: fractionPerMinute())
    }

    func chapterTitle(_ index: Int) -> String {
        guard epub.chapters.indices.contains(index) else { return "" }
        let path = epub.chapters[index].path
        let hits = contents.filter { $0.chapter == index }
        if let first = hits.first(where: { $0.fragment == nil }) ?? hits.first { return first.title }
        if let prior = contents.last(where: { ($0.chapter ?? -1) <= index && $0.chapter != nil }) { return prior.title }
        return (path as NSString).lastPathComponent
    }

    private func updateLabel() {
        locationLabel = "\(look.paged ? "Page \(page + 1) of \(pages) · " : "")Chapter \(chapter + 1) of \(epub.chapters.count) · \(Int((progress * 100).rounded()))%"
    }

    /// Whole-book progress. Chapters are weighted by word count once it is known, otherwise by file size.
    private func bookFraction(chapter c: Int, within w: Double) -> Double {
        let total = chapterWords.reduce(0, +)
        guard total > 0, chapterWords.indices.contains(c) else { return epub.fraction(chapter: c, within: w) }
        let before = chapterWords[..<c].reduce(0, +)
        return min(1, max(0, (Double(before) + w * Double(chapterWords[c])) / Double(total)))
    }

    private func loadWordCounts() async {
        let book = epub
        let counts = await Task.detached(priority: .utility) { book.wordCounts() }.value
        chapterWords = counts
        library.setWords(record.id, counts.reduce(0, +))
        setProgress(bookFraction(chapter: chapter, within: within))
        updateLabel()
    }

    // MARK: Loading

    func installRules(on view: WKWebView) async {
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        if let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "fluence-reader-block-network", encodedContentRuleList: rules) {
            view.configuration.userContentController.add(list)
        }
    }

    override func start() { load(chapter: chapter, fraction: anchorOffset == nil ? (within == 0 ? nil : within) : nil, offset: anchorOffset, remember: false) }

    func load(chapter index: Int, fraction: Double? = nil, fragment: String? = nil, offset: Int? = nil, remember: Bool = true) {
        guard epub.chapters.indices.contains(index), let url = BookSchemeHandler.url(for: epub.chapters[index].path), let web else { return }
        if remember { pushHistory() }
        selection = nil; editingHighlight = nil; footnote = nil
        pendingFraction = fraction; pendingFragment = fragment; pendingOffset = offset
        chapter = index
        within = fraction ?? 0
        anchorOffset = offset
        subtitle = chapterTitle(index)
        if loadedPath == epub.chapters[index].path, web.url != nil {
            Task { await restorePlace() }
            return
        }
        web.load(URLRequest(url: url))
    }

    func chapterDidLoad(url: URL?) {
        guard let url else { return }
        let decoded = url.path.removingPercentEncoding ?? url.path
        let path = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : decoded
        if let index = epub.chapterIndex(forPath: path) { chapter = index; loadedPath = epub.chapters[index].path }
        subtitle = chapterTitle(chapter)
        Task {
            await configure(anchor: pendingOffset)
            await applyHighlights()
            await restorePlace(skipOffset: true)
            if let web, let window = web.window, !(window.firstResponder is NSText) { window.makeFirstResponder(web) }
        }
    }

    func loadFailed(_ text: String) { failure = "This chapter couldn't be opened: \(text)" }

    private func restorePlace(skipOffset: Bool = false) async {
        if let fragment = pendingFragment {
            pendingFragment = nil
            let escaped = fragment.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            _ = await js("window.__fl.gotoId('\(escaped)')")
        } else if let offset = pendingOffset, !skipOffset {
            pendingOffset = nil
            _ = await js("window.__fl.goOffset(\(offset))")
        } else if let f = pendingFraction {
            pendingFraction = nil
            _ = await js("window.__fl.goFraction(\(f))")
        }
        pendingOffset = nil
    }

    // MARK: Page-side calls

    @discardableResult
    func js(_ script: String) async -> Any? {
        guard let web else { return nil }
        return try? await web.evaluateJavaScript(script, in: nil, contentWorld: world)
    }

    var palette: ReaderPalette {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return .resolve(theme: look.theme, systemDark: dark)
    }

    /// Sends the typography and layout to the page, keeping the reader on the same sentence.
    func configure(anchor: Int? = nil) async {
        look = library.look(for: record.id)
        let cfg: [String: Any] = ["css": ReaderCSS.make(palette: palette, look: look), "paged": look.paged, "columns": look.columns,
                                  "margin": look.margin, "vpad": 44, "anim": look.animation, "textWidth": 780]
        guard let data = try? JSONSerialization.data(withJSONObject: cfg), let json = String(data: data, encoding: .utf8) else { return }
        let keep = anchor.map(String.init) ?? "null"
        _ = await js("window.__fl && window.__fl.configure(\(json), \(keep))")
    }

    override func applyDisplay() {
        Task { await configure(anchor: anchorOffset) }
    }

    func applyHighlights() async {
        let list = highlightList.filter { $0.chapter == chapter && $0.start != nil }.map { h -> [String: Any] in
            ["id": h.id.uuidString, "start": h.start ?? 0, "end": h.end ?? 0, "color": h.color, "quote": h.text]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: list), let json = String(data: data, encoding: .utf8) else { return }
        _ = await js("window.__fl.apply(\(json))")
    }

    // MARK: Events from the page

    func positionChanged(_ body: [String: Any]) {
        let f = body["f"] as? Double ?? 0
        if let p = body["page"] as? Int { page = p }
        if let n = body["pages"] as? Int { pages = max(1, n); chapterPages[chapter] = pages }
        if let o = body["offset"] as? Int { anchorOffset = o }
        within = f
        setProgress(bookFraction(chapter: chapter, within: f))
        updateLabel()
        noteActivity()
        persist()
    }

    func layoutChanged(pages count: Int) { pages = max(1, count); chapterPages[chapter] = pages; updateLabel() }

    func selectionChanged(_ raw: [String: Any]?) {
        guard let raw, let start = raw["start"] as? Int, let end = raw["end"] as? Int, let text = raw["text"] as? String else { selection = nil; return }
        selection = PendingSelection(start: start, end: end, text: text, x: raw["x"] as? Double ?? 0, y: raw["y"] as? Double ?? 0, w: raw["w"] as? Double ?? 0, h: raw["h"] as? Double ?? 0)
    }

    func highlightClicked(_ id: UUID, x: Double, y: Double) {
        editingHighlight = id
        editAnchor = CGPoint(x: x, y: y)
    }

    func tapped(x: Double) { noteActivity(); tapped(zone: Self.zone(forX: x, rightToLeft: epub.rightToLeft)) }

    /// A link in the book: external ones open in the browser, notes pop up, the rest navigate.
    func linkClicked(href: String, note: Bool, text: String, x: Double, y: Double) {
        noteActivity()
        let lower = href.lowercased()
        if lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("mailto:") {
            if let url = URL(string: href) { NSWorkspace.shared.open(url) }
            return
        }
        let base = epub.chapters.indices.contains(chapter) ? ZipArchive.directory(of: epub.chapters[chapter].path) : ""
        let fragment = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init)
        let path = href.hasPrefix("#") || href.split(separator: "#").first == nil ? epub.chapters[chapter].path : (ZipArchive.resolve(href, relativeTo: base) ?? "")
        guard let target = epub.chapterIndex(forPath: path) else { return }
        if note, let text = epub.noteText(path: epub.chapters[target].path, fragment: fragment) {
            footnote = FootnoteInfo(text: text, path: epub.chapters[target].path, fragment: fragment, x: x, y: y)
            return
        }
        load(chapter: target, fraction: fragment == nil ? 0 : nil, fragment: fragment)
    }

    func closeFootnote() { footnote = nil }
    func goToFootnote() {
        guard let f = footnote, let target = epub.chapterIndex(forPath: f.path) else { return }
        footnote = nil
        load(chapter: target, fraction: f.fragment == nil ? 0 : nil, fragment: f.fragment)
    }

    // MARK: Commands

    override func perform(_ command: ReaderCommand) {
        noteActivity()
        switch command {
        case .nextPage: Task { await turn(1) }
        case .prevPage: Task { await turn(-1) }
        case .nextChapter: step(1)
        case .prevChapter: step(-1)
        case .scrollDown: Task { _ = await js("window.__fl.nudge(70)") }
        case .scrollUp: Task { _ = await js("window.__fl.nudge(-70)") }
        case .top: load(chapter: 0, fraction: 0)
        case .bottom: load(chapter: epub.chapters.count - 1, fraction: 1)
        case .bigger: adjustSize(1)
        case .smaller: adjustSize(-1)
        case .resetSize: library.setLook(record.id, key: "fontSize", value: "19"); applyDisplay()
        case .goBack: goBack()
        default: break
        }
    }

    private func turn(_ direction: Int) async {
        if look.animation == "flip", look.paged, let web, let image = await snapshot(web) { flip = FlipState(image: image, forward: direction > 0) }
        guard let result = await js("window.__fl.turn(\(direction))") as? [String: Any] else { return }
        if result["moved"] as? Bool == true { countTurn(forward: direction > 0); return }
        flip = nil
        if direction > 0, result["atEnd"] as? Bool == true { step(1) }
        if direction < 0, result["atStart"] as? Bool == true, chapter > 0 { load(chapter: chapter - 1, fraction: 1, remember: false) }
    }

    private func snapshot(_ web: WKWebView) async -> NSImage? {
        let config = WKSnapshotConfiguration()
        return try? await web.takeSnapshot(configuration: config)
    }

    private func step(_ direction: Int) {
        let next = chapter + direction
        guard epub.chapters.indices.contains(next) else { flash(direction > 0 ? "That's the end of the book" : "That's the start"); return }
        countTurn(forward: direction > 0)
        load(chapter: next, fraction: 0, remember: false)
    }

    private func adjustSize(_ delta: Int) {
        let size = min(40, max(10, look.fontSize + delta))
        library.setLook(record.id, key: "fontSize", value: String(size))
        look.fontSize = size
        applyDisplay()
        flash("Text size \(size)")
    }

    override func seek(toFraction f: Double) {
        let total = chapterWords.reduce(0, +)
        if total > 0 {
            var target = f * Double(total)
            for (i, w) in chapterWords.enumerated() {
                if target < Double(w) || i == chapterWords.count - 1 { load(chapter: i, fraction: w == 0 ? 0 : min(1, target / Double(w))); return }
                target -= Double(w)
            }
        }
        let p = epub.position(forFraction: f)
        load(chapter: p.chapter, fraction: p.within)
    }

    override func goBack() {
        guard let previous = history.popLast() else { flash("Nowhere to go back to"); return }
        load(chapter: previous.chapter ?? 0, fraction: previous.offset == nil ? previous.within : nil, offset: previous.offset, remember: false)
        flash("Back")
    }

    // MARK: Bookmarks, highlights, jumping

    override func toggleBookmark() {
        if let existing = bookmarksHere.first(where: { $0.position.chapter == chapter && abs(($0.position.within ?? 0) - within) < (look.paged ? 0.5 / Double(max(pages, 2)) : 0.04) }) {
            library.removeBookmark(existing.id); flash("Bookmark removed")
        } else {
            library.addBookmark(BookmarkRecord(bookID: record.id, label: look.paged ? "\(chapterTitle(chapter)) · page \(page + 1)" : chapterTitle(chapter), position: position, progress: progress))
            flash("Bookmarked")
        }
    }

    override func addHighlight(color: Int) {
        Task {
            if let raw = await js("window.__fl.selection()") as? [String: Any] { selectionChanged(raw) }
            guard let s = selection else { flash("Select some text first"); return }
            let h = HighlightRecord(bookID: record.id, color: color, text: s.text, label: chapterTitle(chapter), chapter: chapter, start: s.start, end: s.end, progress: progress)
            library.addHighlight(h)
            UserDefaults.standard.set(color, forKey: ReaderPrefs.lastColor)
            selection = nil
            _ = await js("window.__fl.clearSelection()")
            await applyHighlights()
            flash("Highlighted")
        }
    }

    func deleteHighlight(_ id: UUID) {
        library.removeHighlight(id); editingHighlight = nil
        Task { await applyHighlights() }
    }

    func recolor(_ id: UUID, _ color: Int) {
        library.updateHighlight(id, color: color); editingHighlight = nil
        Task { await applyHighlights() }
    }

    override func jump(toHighlight h: HighlightRecord) {
        guard let c = h.chapter else { return }
        load(chapter: c, offset: h.start)
    }

    override func jump(toBookmark b: BookmarkRecord) {
        load(chapter: b.position.chapter ?? 0, fraction: b.position.offset == nil ? b.position.within : nil, offset: b.position.offset)
    }

    override func jump(toContents item: ContentsItem) {
        guard let c = item.chapter else { return }
        load(chapter: c, fraction: item.fragment == nil ? 0 : nil, fragment: item.fragment)
    }

    /// "Go to": a percentage of the book, or a page within the chapter.
    func go(toPercent percent: Double) { seek(toFraction: min(1, max(0, percent / 100))) }
    func go(toPageInChapter n: Int) {
        guard look.paged, pages > 1 else { return }
        pushHistory()
        let f = Double(min(max(n, 1), pages) - 1) / Double(pages - 1)
        Task { _ = await js("window.__fl.goFraction(\(f))") }
    }

    // MARK: Search

    override func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = query
        guard q.count >= 2 else { searchHits = []; return }
        searching = true
        let book = epub
        var cache = textCache
        let found: ([SearchHit], [Int: String]) = await Task.detached(priority: .userInitiated) {
            var hits: [SearchHit] = []
            for chapter in book.chapters {
                if Task.isCancelled { break }
                let text = cache[chapter.index] ?? book.plainText(chapter: chapter.index)
                cache[chapter.index] = text
                var occurrence = 0
                var searchRange = text.startIndex..<text.endIndex
                while let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange), hits.count < 300 {
                    occurrence += 1
                    let start = text.index(r.lowerBound, offsetBy: -45, limitedBy: text.startIndex) ?? text.startIndex
                    let end = text.index(r.upperBound, offsetBy: 70, limitedBy: text.endIndex) ?? text.endIndex
                    hits.append(SearchHit(chapter: chapter.index, label: "Chapter \(chapter.index + 1)", snippet: text[start..<end].replacingOccurrences(of: "\n", with: " "), occurrence: occurrence))
                    searchRange = r.upperBound..<text.endIndex
                }
            }
            return (hits, cache)
        }.value
        textCache = found.1
        guard searchQuery == query else { return }
        searchHits = found.0
        searching = false
    }

    override func jump(toHit hit: SearchHit) {
        guard let c = hit.chapter else { return }
        let q = searchQuery
        load(chapter: c, fraction: 0)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard let web else { return }
            let config = WKFindConfiguration()
            config.caseSensitive = false; config.wraps = false
            for _ in 0..<hit.occurrence { _ = try? await web.find(q, configuration: config) }
        }
    }

    /// Shows the macOS definition for the selected text.
    func lookUp(_ text: String) {
        guard let web else { return }
        let rect = selection.map { NSPoint(x: $0.x, y: $0.y + $0.h) } ?? NSPoint(x: web.bounds.midX, y: web.bounds.midY)
        let y = web.isFlipped ? rect.y : web.bounds.height - rect.y
        web.showDefinition(for: NSAttributedString(string: text), at: NSPoint(x: rect.x, y: y))
    }
}

// MARK: - Comic

@MainActor
@Observable
final class ComicSession: ReaderSession {
    let comic: ComicBook
    var page = 0
    var rightToLeft: Bool
    var images: [Int: NSImage] = [:]
    var spread: Bool { didSet { UserDefaults.standard.set(spread, forKey: ReaderPrefs.comicSpread); images = [:]; load() } }
    var fit: String { didSet { UserDefaults.standard.set(fit, forKey: ReaderPrefs.comicFit) } }
    var crop: Bool { didSet { UserDefaults.standard.set(crop, forKey: ReaderPrefs.comicCrop); images = [:]; load() } }
    var zoom = 1.0
    /// +1 after a forward turn, -1 after a backward one, for the direction of the page animation.
    var direction = 1
    @ObservationIgnored private var loading = Set<Int>()

    init(record: Book, comic: ComicBook) {
        self.comic = comic
        rightToLeft = record.rightToLeft ?? comic.rightToLeft
        spread = UserDefaults.standard.bool(forKey: ReaderPrefs.comicSpread)
        fit = ReaderPrefs.defaultString(ReaderPrefs.comicFit, "page")
        crop = UserDefaults.standard.bool(forKey: ReaderPrefs.comicCrop)
        super.init(record: record)
        page = min(max(record.position.page ?? 0, 0), comic.pages.count - 1)
        contents = comic.pages.enumerated().map { ContentsItem(title: "Page \($0.offset + 1)", level: 0, page: $0.offset) }
        update()
    }

    override var position: BookPosition { BookPosition(page: page) }
    override var isBookmarked: Bool { bookmarksHere.contains { $0.position.page == page } }
    override var isPaged: Bool { zoom <= 1 }
    var pageCount: Int { comic.pages.count }
    override var pageText: String { locationLabel }
    override var timeLeftChapter: TimeInterval? { nil }

    /// The pages on screen: one, or two when spreads are on (the cover stands alone; wide pages stand alone).
    var visiblePages: [Int] {
        guard spread else { return [page] }
        if page == 0 { return [0] }
        let first = page % 2 == 1 ? page : page - 1
        let second = first + 1
        guard second < pageCount else { return [first] }
        if let a = images[first], let b = images[second], a.size.width > a.size.height || b.size.width > b.size.height { return [page] }
        return [first, second]
    }

    override func start() { load() }

    private func update() {
        setProgress(pageCount <= 1 ? 1 : Double(page) / Double(pageCount - 1))
        let shown = visiblePages
        subtitle = comic.title
        locationLabel = shown.count == 2 ? "Pages \(shown[0] + 1)–\(shown[1] + 1) of \(pageCount)" : "Page \(page + 1) of \(pageCount)"
        persist()
    }

    func load() {
        let want = Set(visiblePages + [page + 1, page + 2, page + 3, page - 1])
        let crop = self.crop
        for i in want where comic.pages.indices.contains(i) && images[i] == nil && !loading.contains(i) {
            loading.insert(i)
            let comic = comic
            Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                    guard let raw = comic.image(at: i) else { return nil }
                    return crop ? ComicBook.autoCrop(raw) : raw
                }.value
                guard let self else { return }
                self.loading.remove(i)
                if let image { self.images[i] = image } else { self.failure = "Page \(i + 1) couldn't be read." }
                for key in self.images.keys where key < self.page - 2 || key > self.page + 4 { self.images[key] = nil }
                self.update()
            }
        }
        update()
    }

    func go(to index: Int, forward: Bool? = nil) {
        let clamped = min(max(0, index), pageCount - 1)
        guard clamped != page else { return }
        direction = forward ?? (clamped > page) ? 1 : -1
        page = clamped; zoom = 1; load()
    }

    override func perform(_ command: ReaderCommand) {
        noteActivity()
        let step = spread && page > 0 ? 2 : 1
        switch command {
        case .nextPage:
            if page >= pageCount - 1 { flash("That's the last page") } else { countTurn(forward: true); go(to: page + (page == 0 && spread ? 1 : step), forward: true) }
        case .prevPage: countTurn(forward: false); go(to: page - (spread && page > 1 ? 2 : 1), forward: false)
        case .nextChapter: go(to: page + 10)
        case .prevChapter: go(to: page - 10)
        case .top: go(to: 0)
        case .bottom: go(to: pageCount - 1)
        case .bigger: zoom = min(4, zoom + 0.25); flash("Zoom \(Int(zoom * 100))%")
        case .smaller: zoom = max(0.5, zoom - 0.25); flash("Zoom \(Int(zoom * 100))%")
        case .resetSize: zoom = 1; flash("Zoom 100%")
        case .toggleDirection: rightToLeft.toggle(); library.setDirection(record.id, rightToLeft: rightToLeft); flash(rightToLeft ? "Right to left (manga)" : "Left to right")
        case .toggleSpread: spread.toggle(); flash(spread ? "Two pages" : "One page")
        case .cycleFit:
            let all = ["page", "width", "height", "actual"]
            fit = all[((all.firstIndex(of: fit) ?? 0) + 1) % all.count]
            flash("Fit: " + ["page": "whole page", "width": "width", "height": "height", "actual": "actual size"][fit]!)
        case .goBack: goBack()
        default: break
        }
    }

    override func goBack() {
        guard let previous = history.popLast() else { flash("Nowhere to go back to"); return }
        go(to: previous.page ?? 0); flash("Back")
    }

    override func tapped(zone: TapZone) {
        switch zone {
        case .previous: perform(rightToLeft ? .nextPage : .prevPage)
        case .next: perform(rightToLeft ? .prevPage : .nextPage)
        case .center: onToggleChrome?()
        }
    }

    override func seek(toFraction f: Double) { pushHistory(); go(to: Int((f * Double(pageCount - 1)).rounded())) }
    override func jump(toBookmark b: BookmarkRecord) { pushHistory(); go(to: b.position.page ?? 0) }
    override func jump(toContents item: ContentsItem) { pushHistory(); go(to: item.page ?? 0) }

    func go(toPage n: Int) { pushHistory(); go(to: n - 1) }

    override func toggleBookmark() {
        if let existing = bookmarksHere.first(where: { $0.position.page == page }) { library.removeBookmark(existing.id); flash("Bookmark removed") }
        else { library.addBookmark(BookmarkRecord(bookID: record.id, label: "Page \(page + 1)", position: position, progress: progress)); flash("Bookmarked page \(page + 1)") }
    }
}

// MARK: - PDF

@MainActor
@Observable
final class PDFSession: ReaderSession {
    let document: PDFDocument
    @ObservationIgnored weak var pdfView: PDFView?
    var page = 0
    var cropped = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var originalBoxes: [Int: CGRect] = [:]

    init(record: Book, document: PDFDocument) {
        self.document = document
        super.init(record: record)
        page = min(max(record.position.page ?? 0, 0), max(0, document.pageCount - 1))
        func flatten(_ node: PDFOutline?, level: Int, into out: inout [ContentsItem]) {
            guard let node else { return }
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                let pageIndex = child.destination?.page.map { document.index(for: $0) }
                out.append(ContentsItem(title: child.label ?? "Untitled", level: level, page: pageIndex))
                flatten(child, level: level + 1, into: &out)
            }
        }
        var items: [ContentsItem] = []
        flatten(document.outlineRoot, level: 0, into: &items)
        contents = items
        update()
    }

    override var canHighlight: Bool { true }
    override var isPaged: Bool { look.paged }
    override var position: BookPosition { BookPosition(page: page) }
    override var isBookmarked: Bool { bookmarksHere.contains { $0.position.page == page } }
    var pageCount: Int { document.pageCount }
    override var pageText: String { "Page \(page + 1) of \(pageCount)" }

    func attach(_ view: PDFView) {
        pdfView = view
        observers.append(NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageChanged() }
        })
        applyDisplay()
        view.go(to: document.page(at: page) ?? document.page(at: 0)!)
        restoreAnnotations()
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }

    func detach() { for o in observers { NotificationCenter.default.removeObserver(o) }; observers.removeAll(); setCrop(false) }

    private func pageChanged() {
        guard let view = pdfView, let current = view.currentPage else { return }
        let new = document.index(for: current)
        if new != page { noteActivity() }
        page = new
        update()
    }

    private func update() {
        setProgress(pageCount <= 1 ? 1 : Double(page) / Double(pageCount - 1))
        subtitle = record.title
        locationLabel = "Page \(page + 1) of \(pageCount)"
        persist()
    }

    override func applyDisplay() {
        guard let view = pdfView else { return }
        look = library.look(for: record.id)
        let wide = view.bounds.width > 1100
        if look.paged { view.displayMode = (look.columns == 2 || (look.columns == 0 && wide)) ? .twoUp : .singlePage }
        else { view.displayMode = look.columns == 2 ? .twoUpContinuous : .singlePageContinuous }
        view.displayDirection = .vertical
        view.autoScales = true
        view.displaysPageBreaks = !look.paged
        view.pageBreakMargins = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        view.backgroundColor = palette.nsBackground.blended(withFraction: 0.12, of: .gray) ?? .underPageBackgroundColor
        setCrop(ReaderPrefs.defaultBool(ReaderPrefs.pdfCrop, false))
    }

    var palette: ReaderPalette {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return .resolve(theme: look.theme, systemDark: dark)
    }

    /// Trims each page's visible area to its content. Only the on-screen view changes; the file is never written.
    func setCrop(_ on: Bool) {
        guard on != cropped else { return }
        cropped = on
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            if on {
                originalBoxes[i] = page.bounds(for: .cropBox)
                let media = page.bounds(for: .mediaBox)
                if let text = page.selection(for: media)?.bounds(for: page), text.width > 20, text.height > 20 {
                    page.setBounds(text.insetBy(dx: -14, dy: -14).intersection(media), for: .cropBox)
                }
            } else if let box = originalBoxes[i] {
                page.setBounds(box, for: .cropBox)
            }
        }
        if !on { originalBoxes = [:] }
        pdfView?.layoutDocumentView()
    }

    override func perform(_ command: ReaderCommand) {
        noteActivity()
        guard let view = pdfView else { return }
        switch command {
        case .nextPage:
            if view.canGoToNextPage { transition(); view.goToNextPage(nil); countTurn(forward: true) } else { flash("That's the last page") }
        case .prevPage: if view.canGoToPreviousPage { transition(reverse: true); view.goToPreviousPage(nil) }
        case .nextChapter: go(to: page + 10)
        case .prevChapter: go(to: page - 10)
        case .top: view.goToFirstPage(nil)
        case .bottom: view.goToLastPage(nil)
        case .bigger: view.autoScales = false; view.zoomIn(nil)
        case .smaller: view.autoScales = false; view.zoomOut(nil)
        case .resetSize: view.autoScales = true
        case .goBack: goBack()
        default: break
        }
    }

    /// Slide or fade the page change with a Core Animation transition on the view's layer.
    private func transition(reverse: Bool = false) {
        guard look.paged, let layer = pdfView?.layer else { return }
        let t = CATransition()
        switch look.animation {
        case "none": return
        case "fade": t.type = .fade
        default: t.type = .push; t.subtype = reverse ? .fromLeft : .fromRight
        }
        t.duration = 0.22
        t.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(t, forKey: "fluence-page-turn")
    }

    func go(to index: Int) {
        let i = min(max(0, index), pageCount - 1)
        if let p = document.page(at: i) { pdfView?.go(to: p) }
    }

    override func goBack() {
        guard let previous = history.popLast() else { flash("Nowhere to go back to"); return }
        go(to: previous.page ?? 0); flash("Back")
    }

    func go(toPage n: Int) { pushHistory(); go(to: n - 1) }
    override func seek(toFraction f: Double) { pushHistory(); go(to: Int((f * Double(pageCount - 1)).rounded())) }
    override func jump(toBookmark b: BookmarkRecord) { pushHistory(); go(to: b.position.page ?? 0) }
    override func jump(toContents item: ContentsItem) { pushHistory(); go(to: item.page ?? 0) }

    override func jump(toHighlight h: HighlightRecord) {
        guard let p = h.page, let page = document.page(at: p) else { return }
        pushHistory()
        if let r = h.rects?.first, r.count == 4 { pdfView?.go(to: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), on: page) } else { pdfView?.go(to: page) }
    }

    override func toggleBookmark() {
        if let existing = bookmarksHere.first(where: { $0.position.page == page }) { library.removeBookmark(existing.id); flash("Bookmark removed") }
        else { library.addBookmark(BookmarkRecord(bookID: record.id, label: "Page \(page + 1)", position: position, progress: progress)); flash("Bookmarked page \(page + 1)") }
    }

    // MARK: Highlights (kept in Fluence's library; the PDF file itself is never modified)

    override func addHighlight(color: Int) {
        guard let view = pdfView, let selection = view.currentSelection, let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            flash("Select some text first"); return
        }
        var byPage: [Int: [[Double]]] = [:]
        for line in selection.selectionsByLine() {
            for p in line.pages {
                let r = line.bounds(for: p)
                byPage[document.index(for: p), default: []].append([r.origin.x, r.origin.y, r.width, r.height])
            }
        }
        for (pageIndex, rects) in byPage.sorted(by: { $0.key < $1.key }) {
            let h = HighlightRecord(bookID: record.id, color: color, text: text, label: "Page \(pageIndex + 1)", page: pageIndex, rects: rects,
                                    progress: pageCount <= 1 ? 0 : Double(pageIndex) / Double(pageCount - 1))
            library.addHighlight(h)
            annotate(h)
        }
        UserDefaults.standard.set(color, forKey: ReaderPrefs.lastColor)
        view.clearSelection()
        flash("Highlighted")
    }

    private func annotate(_ h: HighlightRecord) {
        guard let pageIndex = h.page, let page = document.page(at: pageIndex), let rects = h.rects else { return }
        for r in rects where r.count == 4 {
            let a = PDFAnnotation(bounds: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), forType: .highlight, withProperties: nil)
            a.color = HighlightPalette.colors[min(h.color, 3)].withAlphaComponent(0.4)
            a.userName = "fl:" + h.id.uuidString
            page.addAnnotation(a)
        }
    }

    func restoreAnnotations() { for h in highlightList where h.page != nil { annotate(h) } }

    func removeAnnotations(for id: UUID) {
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            for a in page.annotations where a.userName == "fl:" + id.uuidString { page.removeAnnotation(a) }
        }
    }

    // MARK: Search

    override func search(_ query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = query
        guard q.count >= 2 else { searchHits = []; pdfView?.highlightedSelections = nil; return }
        let matches = document.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
        searchHits = matches.prefix(300).enumerated().map { i, s in
            let page = s.pages.first.map { document.index(for: $0) }
            let context = s.copy() as? PDFSelection
            context?.extendForLineBoundaries()
            let snippet = (context?.string ?? s.string ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return SearchHit(page: page, label: "Page \((page ?? 0) + 1)", snippet: String(snippet.prefix(140)), occurrence: i)
        }
        for m in matches { m.color = NSColor.systemYellow.withAlphaComponent(0.5) }
        pdfView?.highlightedSelections = Array(matches.prefix(300))
    }

    override func jump(toHit hit: SearchHit) {
        let matches = document.findString(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines), withOptions: [.caseInsensitive, .diacriticInsensitive])
        guard matches.indices.contains(hit.occurrence) else { return }
        pushHistory()
        pdfView?.setCurrentSelection(matches[hit.occurrence], animate: true)
        pdfView?.go(to: matches[hit.occurrence])
    }
}
