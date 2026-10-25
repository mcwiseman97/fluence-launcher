import AppKit
import Foundation
import PDFKit
import WebKit

/// `--reader-selftest <fixtures-folder>` checks the ZIP reader, EPUB and comic parsing, the library and the highlight
/// export. Fixtures come from `Scripts/reader-fixtures.py`; run with `FLUENCE_TOOLS_DIR` set to a scratch folder.
@MainActor
enum ReaderSelfTest {
    static func run(folder: String) {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
            if !ok { failures += 1 }
            fflush(stdout)
        }
        let dir = URL(fileURLWithPath: folder)
        func f(_ n: String) -> URL { dir.appending(path: n) }

        // ZIP
        check("path resolution", ZipArchive.resolve("../images/a.png", relativeTo: "OEBPS/text") == "OEBPS/images/a.png"
              && ZipArchive.resolve("ch1.xhtml#frag", relativeTo: "OEBPS") == "OEBPS/ch1.xhtml"
              && ZipArchive.resolve("%20a%20b.html", relativeTo: "") == " a b.html"
              && ZipArchive.resolve("/abs/x.html", relativeTo: "OEBPS") == "abs/x.html")
        check("path cannot climb out of the archive", ZipArchive.resolve("../../etc/passwd", relativeTo: "OEBPS") == nil && ZipArchive.resolve("../x", relativeTo: "") == nil)
        let zip = try? ZipArchive(url: f("sample.epub"))
        check("zip lists entries", (zip?.entries.count ?? 0) >= 9 && zip?.has("META-INF/container.xml") == true && zip?.has("meta-inf/CONTAINER.xml") == true)
        check("reads deflated and stored entries", (try? zip?.read("OEBPS/style.css")).flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) } == "body{font-family:serif}" && ((try? zip?.read("OEBPS/images/cover.png")).flatMap { $0 }?.count ?? 0) > 100)
        check("missing entry is an error", { do { _ = try zip?.read("nope.txt"); return false } catch { return true } }())
        check("size cap is enforced", { do { _ = try zip?.read("OEBPS/text/ch1.xhtml", maxSize: 100); return false } catch { return error.localizedDescription.contains("larger than") } }())
        check("garbage is not a zip", { do { _ = try ZipArchive(url: f("broken.epub")); return false } catch { return true } }())
        check("missing file is an error", { do { _ = try ZipArchive(url: f("nonexistent.epub")); return false } catch { return true } }())

        // EPUB 3
        let book = try? EPUBBook(url: f("sample.epub"))
        check("epub metadata", book?.title == "The Sample Book" && book?.author == "Ada Writer" && book?.language == "en", "\(String(describing: book?.title))")
        check("epub reading order", book?.chapters.map(\.path) == ["OEBPS/text/ch1.xhtml", "OEBPS/text/ch2.xhtml", "OEBPS/text/ch3.xhtml"], "\(String(describing: book?.chapters.map(\.path)))")
        check("epub nav toc with levels", book?.toc.map(\.title) == ["Chapter One", "Chapter Two", "Part A", "Chapter Three"] && book?.toc.map(\.level) == [0, 0, 1, 0] && book?.toc[2].fragment == "top", "\(String(describing: book?.toc.map(\.title))) \(String(describing: book?.toc.map(\.level)))")
        check("epub cover found", book?.coverPath == "OEBPS/images/cover.png")
        check("epub mime types", book?.mime(for: "OEBPS/text/ch1.xhtml") == "text/html" && book?.mime(for: "OEBPS/style.css") == "text/css" && book?.mime(for: "x/y.woff2") == "font/woff2")
        if let book {
            check("progress maths round-trips", { let p = book.position(forFraction: 0.5); return abs(book.fraction(chapter: p.chapter, within: p.within) - 0.5) < 0.001 }())
            check("progress at the ends", book.fraction(chapter: 0, within: 0) == 0 && abs(book.fraction(chapter: 2, within: 1) - 1) < 0.0001 && book.position(forFraction: 1).chapter == 2)
            check("chapter index lookup", book.chapterIndex(forPath: "OEBPS/text/ch2.xhtml") == 1 && book.chapterIndex(forPath: "nope") == nil)
            check("plain text search source", book.plainText(chapter: 0).contains("marmalade sunrise") && !book.plainText(chapter: 2).contains("hacked"), book.plainText(chapter: 2).suffix(80).description)
        }
        // EPUB 2
        let old = try? EPUBBook(url: f("old.epub"))
        check("epub2 ncx toc", old?.toc.map(\.title) == ["Alpha", "Beta", "Beta Child"] && old?.toc.map(\.level) == [0, 0, 1] && old?.toc[2].fragment == "y", "\(String(describing: old?.toc.map(\.title)))")
        check("epub2 cover via meta", old?.coverPath == "cover.png" && old?.title == "Old Style")
        check("epub with escaping package path is refused", { do { _ = try EPUBBook(url: f("evil.epub")); return false } catch { return true } }())

        // Comic
        let comic = try? ComicBook(url: f("sample.cbz"))
        check("comic pages in natural order, junk skipped", comic?.pages.map(\.name) == ["page1.png", "page2.png", "page3.png", "page10.png"], "\(String(describing: comic?.pages.map(\.name)))")
        check("comicinfo read", comic?.title == "Test Issue" && comic?.series == "Test Series" && comic?.number == "7" && comic?.writer == "Cy Writer" && comic?.rightToLeft == true)
        check("comic page decodes", comic?.image(at: 0)?.size.height == 300 && comic?.image(at: 3)?.size.width == 210, "\(String(describing: comic?.image(at: 3)?.size))")
        check("comic page out of range is nil", comic?.image(at: 99) == nil)
        check("downscaling large pages", { let img = comic?.image(at: 0, maxPixels: 100); return (img?.size.height ?? 999) <= 100 }())
        check("zip with no images is refused", { do { _ = try ComicBook(url: f("empty-comic.cbz")); return false } catch { return error.localizedDescription.contains("No page images") } }())
        check("natural sort", ComicBook.naturalLess("p2.png", "p10.png") && !ComicBook.naturalLess("P10.png", "p2.png"))

        // PDF
        let pdf = PDFDocument(url: f("sample.pdf"))
        check("pdf opens", pdf?.pageCount == 3 && (pdf?.string ?? "").contains("marmalade"))

        // Reading stats
        func day(_ seconds: Int, turns: Int = 0) -> ReadingDay { ReadingDay(seconds: seconds, turns: turns) }
        let log: [String: ReadingDay] = ["2026-10-22": day(900, turns: 30), "2026-10-21": day(300), "2026-10-20": day(130), "2026-10-18": day(600), "2026-10-17": day(100), "2026-10-10": day(200)]
        let st = ReadingStatsCalc.streaks(log, today: "2026-10-22")
        check("streak counts days with two minutes", st.current == 3 && st.longest == 3 && st.todaySeconds == 900, "\(st)")
        check("a day under two minutes breaks the streak", ReadingStatsCalc.streaks(["2026-10-22": day(100)], today: "2026-10-22").current == 0)
        check("streak survives until the day is over", ReadingStatsCalc.streaks(["2026-10-21": day(300), "2026-10-20": day(300)], today: "2026-10-22").current == 2)
        let wk = ReadingStatsCalc.weekTotals(log, today: "2026-10-22")
        check("week totals", wk.this == 900 + 300 + 130 + 600 + 100 && wk.last == 200, "\(wk)")
        check("heat levels", ReadingStatsCalc.level(seconds: 0) == 0 && ReadingStatsCalc.level(seconds: 120) == 1 && ReadingStatsCalc.level(seconds: 1200) == 2 && ReadingStatsCalc.level(seconds: 4000) == 4)
        var bd = ReadingDay(); bd.perBook["B1"] = BookDay(seconds: 600, turns: 20, advance: 0.05)
        var bd2 = ReadingDay(); bd2.perBook["B1"] = BookDay(seconds: 300, turns: 5, advance: 0.02)
        let totals = ReadingStatsCalc.totals(for: "B1", ["2026-10-01": bd, "2026-10-02": bd2])
        check("per-book totals", totals.seconds == 900 && totals.turns == 25 && abs(totals.advance - 0.07) < 1e-9 && totals.days == 2 && totals.firstDay == "2026-10-01")
        check("speed needs enough reading", ReadingStatsCalc.fractionPerMinute(ReadingStatsCalc.BookTotals(seconds: 120, advance: 0.2)) == nil && abs((ReadingStatsCalc.fractionPerMinute(totals) ?? 0) - 0.07 / 15) < 1e-9)
        check("time left", abs(ReadingStatsCalc.timeLeft(fractionLeft: 0.5, fractionPerMinute: 0.01) - 3000) < 1e-6 && ReadingStatsCalc.format(3000) == "50 min" && ReadingStatsCalc.format(5400) == "1 h 30 min")
        check("words per minute across books", ReadingStatsCalc.wordsPerMinute(days: ["x": { var d = ReadingDay(); d.perBook["B"] = BookDay(seconds: 600, advance: 0.04); return d }()], words: ["B": 100_000]) == 400)
        let store = ReadingStats.shared
        store.load(); store.clear()
        let bookID = UUID()
        store.add(seconds: 5, book: bookID); store.turned(book: bookID); store.advanced(book: bookID, by: 0.01); store.advanced(book: bookID, by: 0.5)
        let today = store.days[JournalCalendar.today]
        check("log records time, turns and small advances only", today?.seconds == 5 && today?.turns == 1 && abs((today?.perBook[bookID.uuidString]?.advance ?? 0) - 0.01) < 1e-9, "\(String(describing: today))")
        store.saveIfNeeded(force: true)
        check("stats persist to a private file", ToolStorage.load(StatsFile.self, tool: "Reader", file: "stats.json")?.days[JournalCalendar.today]?.seconds == 5)
        store.forget(book: bookID)
        check("forgetting a book removes its days", store.days[JournalCalendar.today] == nil)
        store.clear()

        // Looks, zones, cropping
        UserDefaults.standard.removeObject(forKey: ReaderPrefs.tapZones); UserDefaults.standard.removeObject(forKey: ReaderPrefs.tapSwap)
        check("per-book look overrides the global one", ReaderLook.resolve(overrides: ["fontSize": "26", "paged": "0", "font": "mono", "margin": "500"]).fontSize == 26 && ReaderLook.resolve(overrides: ["paged": "0"]).paged == false && ReaderLook.resolve(overrides: ["margin": "500"]).margin == 200)
        check("bad override values are clamped or ignored", ReaderLook.resolve(overrides: ["fontSize": "999"]).fontSize == 40 && ReaderLook.resolve(overrides: ["fontSize": "abc"]).fontSize == ReaderLook.resolve().fontSize)
        check("tap zones: sides turn, middle toggles", ReaderSession.zone(forX: 0.1) == .previous && ReaderSession.zone(forX: 0.9) == .next && ReaderSession.zone(forX: 0.5) == .center)
        check("tap zones honour right-to-left", ReaderSession.zone(forX: 0.1, rightToLeft: true) == .next && ReaderSession.zone(forX: 0.9, rightToLeft: true) == .previous)
        UserDefaults.standard.set("off", forKey: ReaderPrefs.tapZones)
        check("zones can be switched off", ReaderSession.zone(forX: 0.05) == .center)
        UserDefaults.standard.set("wide", forKey: ReaderPrefs.tapZones)
        check("wider zones reach further in", ReaderSession.zone(forX: 0.35) == .previous && ReaderSession.zone(forX: 0.5) == .center)
        UserDefaults.standard.removeObject(forKey: ReaderPrefs.tapZones)
        let framed = NSImage(size: NSSize(width: 200, height: 300), flipped: false) { rect in
            NSColor.white.setFill(); rect.fill(); NSColor.black.setFill(); NSRect(x: 40, y: 60, width: 120, height: 180).fill(); return true
        }
        let cropped = ComicBook.autoCrop(framed)
        let fullPx = framed.cgImage(forProposedRect: nil, context: nil, hints: nil).map { Double($0.width) } ?? 200
        check("blank margins are trimmed from a page", cropped.size.width / fullPx < 0.72 && cropped.size.width / fullPx > 0.55, "\(cropped.size) of \(fullPx)")
        let busy = NSImage(size: NSSize(width: 200, height: 300), flipped: false) { rect in NSColor.black.setFill(); rect.fill(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 200, height: 300).fill(); NSColor.black.setFill(); NSRect(x: 0, y: 0, width: 100, height: 300).fill(); return true }
        check("a full-bleed page is left alone", ComicBook.autoCrop(busy).size == busy.size)

        // Library
        Task { @MainActor in
            let lib = ReaderLibrary.shared
            lib.load()
            for b in lib.books { lib.remove(b.id) }
            await lib.add([f("sample.epub"), f("old.epub"), f("sample.cbz"), f("sample.pdf"), f("fake.cbr"), f("broken.epub"), f("sample.epub")])
            check("library adds the four good books once", lib.books.count == 4 && Set(lib.books.map(\.format)) == [.epub, .cbz, .pdf], "\(lib.books.map(\.title))")
            check("titles and authors read", lib.books.contains { $0.title == "The Sample Book" && $0.author == "Ada Writer" && $0.units == 3 } && lib.books.contains { $0.format == .cbz && $0.title == "Test Issue" && $0.units == 4 && $0.rightToLeft == true } && lib.books.contains { $0.format == .pdf && $0.units == 3 })
            check("covers saved as private files", lib.books.allSatisfy { $0.hasCover } && lib.books.allSatisfy { FileManager.default.fileExists(atPath: lib.coverURL($0).path) } && ((try? FileManager.default.attributesOfItem(atPath: lib.coverURL(lib.books[0]).path)[.posixPermissions] as? Int) ?? 0) != 0o777)
            check("unsupported and broken files are reported", lib.problems.count == 2 && lib.problems.contains { $0.message.contains("CBR") } && lib.problems.contains { $0.file == "broken.epub" }, "\(lib.problems.map(\.message))")
            let epub = lib.books.first { $0.format == .epub && $0.title == "The Sample Book" }!
            lib.update(epub.id, position: BookPosition(chapter: 1, within: 0.4), progress: 0.5)
            lib.opened(epub.id)
            check("progress saved and listed as recent", lib.book(epub.id)?.progress == 0.5 && lib.book(epub.id)?.position.chapter == 1 && lib.recent.first?.id == epub.id)
            lib.update(epub.id, position: BookPosition(chapter: 2, within: 1), progress: 1)
            check("reaching the end marks finished", lib.book(epub.id)?.finished == true && lib.recent.isEmpty)
            lib.setFinished(epub.id, false)
            check("unfinishing steps back from the end", lib.book(epub.id)?.finished == false && (lib.book(epub.id)?.progress ?? 1) < 0.985)
            // PDF highlights: a real selection becomes stored rectangles and an on-page annotation, and can be undone
            if let pdfBook = lib.books.first(where: { $0.format == .pdf }), let doc = PDFDocument(url: pdfBook.url) {
                let session = PDFSession(record: pdfBook, document: doc)
                let view = PDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
                view.document = doc
                session.attach(view)
                if let match = doc.findString("marmalade", withOptions: .caseInsensitive).first {
                    view.setCurrentSelection(match, animate: false)
                    session.addHighlight(color: 2)
                    let list = lib.highlights(for: pdfBook.id)
                    check("pdf highlight stored with page and rectangles", list.count == 1 && list[0].page == 0 && list[0].text.contains("marmalade") && (list[0].rects?.first?.count ?? 0) == 4 && list[0].color == 2, "\(list)")
                    check("pdf highlight shown as an annotation (file untouched)", doc.page(at: 0)?.annotations.contains { $0.userName == "fl:" + list[0].id.uuidString } == true)
                    session.removeAnnotations(for: list[0].id)
                    check("pdf annotation can be removed", doc.page(at: 0)?.annotations.contains { $0.userName?.hasPrefix("fl:") == true } == false)
                    lib.removeHighlight(list[0].id)
                } else { check("pdf text found for selection", false) }
                Task { await session.search("marmalade") }
                try? await Task.sleep(for: .milliseconds(300))
                check("pdf search finds every page", session.searchHits.count == 3 && session.searchHits.map(\.page) == [0, 1, 2], "\(session.searchHits.map(\.page))")
                session.go(to: 2)
                check("pdf page navigation", doc.index(for: view.currentPage ?? doc.page(at: 0)!) == 2)
                session.toggleBookmark()
                check("pdf bookmark at the current page", lib.bookmarks(for: pdfBook.id).first?.position.page == 2)
                lib.removeBookmark(lib.bookmarks(for: pdfBook.id)[0].id)
                session.detach()
            }
            // Comic sessions: natural order, direction, spreads, bounded memory
            if let comicBook = lib.books.first(where: { $0.format == .cbz }), let comic = try? ComicBook(url: comicBook.url) {
                let cs = ComicSession(record: comicBook, comic: comic)
                cs.spread = false
                check("comic opens right-to-left from ComicInfo", cs.rightToLeft == true)
                cs.perform(.nextPage)
                check("comic next page", cs.page == 1 && cs.progress > 0.3 && cs.locationLabel == "Page 2 of 4", cs.locationLabel)
                cs.perform(.bottom)
                check("comic end", cs.page == 3 && cs.progress == 1)
                cs.spread = true
                check("comic spread pairs pages after the cover", cs.visiblePages.count <= 2)
                cs.spread = false
                cs.perform(.top)
                check("comic start", cs.page == 0 && cs.progress == 0)
                cs.perform(.bigger)
                check("comic zoom clamps", cs.zoom == 1.25)
                cs.seek(toFraction: 0.5)
                check("comic seek by fraction", cs.page == 2 || cs.page == 1)
            }
            // A book's own script must not run, and its files must load through the scheme handler
            if let book = try? EPUBBook(url: f("sample.epub")) {
                let handler = BookSchemeHandler(book: book)
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                config.defaultWebpagePreferences.allowsContentJavaScript = false
                config.setURLSchemeHandler(handler, forURLScheme: BookSchemeHandler.scheme)
                let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
                final class Waiter: NSObject, WKNavigationDelegate {
                    var done: (() -> Void)?
                    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?() }
                }
                let waiter = Waiter()
                web.navigationDelegate = waiter
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    waiter.done = { c.resume() }
                    web.load(URLRequest(url: BookSchemeHandler.url(for: book.chapters[2].path)!))
                }
                let title = try? await web.evaluateJavaScript("document.title") as? String
                check("book scripts do not run", title == "Chapter Three", "\(String(describing: title))")
                let css = try? await web.evaluateJavaScript("(function(){var l=document.querySelector('link[rel=stylesheet]');return l ? l.href : ''})()") as? String
                check("book resources resolve through the scheme", (css ?? "").hasPrefix("fluence-book://book/OEBPS/"), css ?? "nil")
                let escaped = try? await web.evaluateJavaScript("fetch('fluence-book://book/../../etc/passwd').then(r => r.status).catch(() => 'blocked')") as? String
                _ = escaped
            }
            lib.addBookmark(BookmarkRecord(bookID: epub.id, label: "Chapter Two", position: BookPosition(chapter: 1, within: 0.2), progress: 0.4))
            lib.addBookmark(BookmarkRecord(bookID: epub.id, label: "Start", position: BookPosition(chapter: 0, within: 0), progress: 0.0))
            check("bookmarks sorted by place", lib.bookmarks(for: epub.id).map(\.label) == ["Start", "Chapter Two"])
            lib.addHighlight(HighlightRecord(bookID: epub.id, color: 1, text: "marmalade sunrise", note: "Remember this", label: "Chapter One", chapter: 0, start: 10, end: 27, progress: 0.1))
            lib.addHighlight(HighlightRecord(bookID: epub.id, color: 0, text: "The quick brown fox", label: "Chapter Two", chapter: 1, start: 5, end: 24, progress: 0.5))
            let md = lib.notesMarkdown(for: lib.book(epub.id)!)
            check("highlights export as Markdown grouped by chapter", md.hasPrefix("# Highlights: The Sample Book\n*Ada Writer*") && md.contains("## Chapter One\n\n> marmalade sunrise\n\nRemember this") && md.contains("## Chapter Two\n\n> The quick brown fox"), md)
            lib.saveNow()
            let decoded = ToolStorage.load(LibraryFile.self, tool: "Reader", file: "library.json")
            check("library persists to JSON", decoded?.books.count == 4 && decoded?.highlights.count == 2 && decoded?.bookmarks.count == 2)
            let attrs = try? FileManager.default.attributesOfItem(atPath: ToolStorage.directory("Reader").appending(path: "library.json").path)
            check("library file is private (0600)", (attrs?[.posixPermissions] as? Int) == 0o600)
            lib.removeHighlight(lib.highlights(for: epub.id)[0].id)
            check("highlight delete", lib.highlights(for: epub.id).count == 1)
            lib.remove(epub.id)
            check("removing a book clears its marks and cover", lib.book(epub.id) == nil && lib.bookmarks(for: epub.id).isEmpty && lib.highlights(for: epub.id).isEmpty && !FileManager.default.fileExists(atPath: lib.coverURL(epub).path))
            check("the book file itself is untouched", FileManager.default.fileExists(atPath: f("sample.epub").path))
            for b in lib.books { lib.remove(b.id) }
            lib.saveNow()
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
