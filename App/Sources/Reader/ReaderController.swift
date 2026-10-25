import AppKit
import Observation
import PDFKit

/// The one open book, the panel beside it, and the keyboard. Reading is keyboard-first: while the Reader window is key,
/// keys are read here (unless you are typing in a field), so they work whatever has the focus. The same place counts
/// reading time, but only while you are actually doing something with the book.
@MainActor
@Observable
final class ReaderController {
    static let shared = ReaderController()
    static let windowTitle = "Reader"
    static let idleSeconds: TimeInterval = 90

    private(set) var session: ReaderSession?
    private(set) var opening = false
    var panel: ReaderPanel?
    var focusMode = false
    var openError: String?
    var goToPresented = false
    let library = ReaderLibrary.shared
    let stats = ReadingStats.shared

    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var scrollMonitor: Any?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastActivity = Date.distantPast
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var scrollAccumulator = 0.0
    @ObservationIgnored private var scrollLocked = false
    @ObservationIgnored private var awakeToken: NSObjectProtocol?
    @ObservationIgnored private var autoTurnElapsed = 0

    func start() {
        library.load()
        stats.load()
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let pressed = event
            let handled = MainActor.assumeIsolated { self?.handle(pressed) ?? false }
            return handled ? nil : event
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            nonisolated(unsafe) let wheel = event
            let handled = MainActor.assumeIsolated { self?.scrolled(wheel) ?? false }
            return handled ? nil : event
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: Opening and closing

    func open(_ book: Book) async {
        guard !opening else { return }
        guard book.fileExists else { openError = "“\(book.title)” can't be found at \(book.path). Remove it from the library and add it again from its new place."; return }
        opening = true; openError = nil
        defer { opening = false }
        closeBook()
        do {
            let new: ReaderSession
            switch book.format {
            case .epub:
                let epub = try await Task.detached(priority: .userInitiated) { try EPUBBook(url: book.url) }.value
                new = EPUBSession(record: book, epub: epub)
            case .cbz:
                let comic = try await Task.detached(priority: .userInitiated) { try ComicBook(url: book.url) }.value
                new = ComicSession(record: book, comic: comic)
            case .pdf:
                guard let doc = PDFDocument(url: book.url), !doc.isLocked, doc.pageCount > 0 else { throw ZipError(message: "This PDF couldn't be opened.") }
                new = PDFSession(record: book, document: doc)
            }
            new.onActivity = { [weak self] in self?.noteActivity() }
            new.onToggleChrome = { [weak self] in self?.focusMode.toggle(); if self?.focusMode == true { self?.panel = nil } }
            library.opened(book.id)
            panel = nil; focusMode = false; goToPresented = false
            lastActivity = Date()
            session = new
            updateWakeLock()
        } catch {
            openError = error.localizedDescription
        }
    }

    func closeBook() {
        guard let session else { return }
        session.close()
        (session as? PDFSession)?.detach()
        library.saveNow()
        stats.saveIfNeeded(force: true)
        self.session = nil
        panel = nil; focusMode = false; goToPresented = false
        updateWakeLock()
    }

    func noteActivity() { lastActivity = Date(); autoTurnElapsed = 0 }

    // MARK: Time and wake lock

    private func windowIsKey() -> Bool { NSApp.isActive && NSApp.keyWindow?.title == Self.windowTitle }

    private func tick() {
        guard let session else { return }
        ticks += 1
        if windowIsKey(), Date().timeIntervalSince(lastActivity) < Self.idleSeconds {
            stats.add(seconds: 1, book: session.record.id)
            let seconds = ReaderPrefs.defaultInt(ReaderPrefs.autoTurn, 0)
            if seconds > 0 {
                autoTurnElapsed += 1
                if autoTurnElapsed >= seconds { autoTurnElapsed = 0; if panel == nil { session.perform(.nextPage); lastActivity = Date() } }
            }
        }
        if ticks % 20 == 0 { stats.saveIfNeeded(); library.saveNow() }
        if ticks % 30 == 0 { updateWakeLock() }
    }

    private func updateWakeLock() {
        let want = session != nil && ReaderPrefs.defaultBool(ReaderPrefs.keepAwake, true)
        if want, awakeToken == nil {
            awakeToken = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Reading a book")
        } else if !want, let token = awakeToken {
            ProcessInfo.processInfo.endActivity(token); awakeToken = nil
        }
    }

    // MARK: Commands

    func perform(_ command: ReaderCommand) {
        guard let session else { return }
        noteActivity()
        switch command {
        case .back: closeBook()
        case .escape:
            if goToPresented { goToPresented = false }
            else if session.footnote != nil { session.footnote = nil }
            else if panel != nil { panel = nil }
            else if focusMode { focusMode = false }
            else if let epub = session as? EPUBSession, epub.selection != nil || epub.editingHighlight != nil { epub.selection = nil; epub.editingHighlight = nil }
            else { closeBook() }
        case .contents: toggle(.contents)
        case .search: toggle(.search)
        case .highlights: toggle(.highlights)
        case .display: toggle(.display)
        case .help: toggle(.help)
        case .stats: toggle(.stats)
        case .goTo: goToPresented.toggle()
        case .focus: focusMode.toggle(); if focusMode { panel = nil }
        case .bookmark: session.toggleBookmark()
        case .highlight:
            guard session.canHighlight else { session.flash("Highlighting works in books and PDFs"); return }
            session.addHighlight(color: min(ReaderPrefs.defaultInt(ReaderPrefs.lastColor, 0), 3))
        default: session.perform(command)
        }
    }

    func toggle(_ p: ReaderPanel) { panel = panel == p ? nil : p }

    /// Maps a key press to a command, or nil when the key is not Reader's.
    static func command(for event: NSEvent, session: ReaderSession?) -> ReaderCommand? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers ?? ""
        let rtl = (session as? ComicSession)?.rightToLeft ?? (session as? EPUBSession)?.epub.rightToLeft ?? false
        let isPDFScroll = (session as? PDFSession).map { !$0.look.paged } ?? false
        let pagedEPUB = (session as? EPUBSession)?.look.paged ?? false
        if flags == .command {
            switch chars {
            case "l": return .back
            case "f": return .search
            case "g": return .goTo
            case "[": return .goBack
            case "]": return .nextChapter
            case "d": return .bookmark
            case "=", "+": return .bigger
            case "-": return .smaller
            case "0": return .resetSize
            default: return nil
            }
        }
        guard flags.isEmpty || flags == .shift else { return nil }
        switch event.keyCode {
        case 49: return flags == .shift ? .prevPage : .nextPage                // space
        case 124: return rtl ? .prevPage : .nextPage                           // →
        case 123: return rtl ? .nextPage : .prevPage                           // ←
        case 125: return isPDFScroll ? nil : (pagedEPUB || !(session is EPUBSession) ? .nextPage : .scrollDown)   // ↓
        case 126: return isPDFScroll ? nil : (pagedEPUB || !(session is EPUBSession) ? .prevPage : .scrollUp)     // ↑
        case 121: return .nextPage                                             // page down
        case 116: return .prevPage                                             // page up
        case 115: return .top                                                  // home
        case 119: return .bottom                                               // end
        case 51: return .goBack                                                // delete
        case 53: return .escape
        default: break
        }
        switch chars {
        case "j": return .nextPage
        case "k": return .prevPage
        case "g": return .top
        case "G": return .bottom
        case "]": return .nextChapter
        case "[": return .prevChapter
        case "u": return .goBack
        case "t": return .contents
        case "b": return .bookmark
        case "h": return .highlight
        case "n": return .highlights
        case "i": return .stats
        case "/": return .search
        case "f": return .focus
        case "d": return .display
        case "?": return .help
        case "+", "=": return .bigger
        case "-": return .smaller
        case "0": return .resetSize
        case "r": return .toggleDirection
        case "s": return .toggleSpread
        case "w": return .cycleFit
        default: return nil
        }
    }

    /// True when the key was Reader's and has been acted on.
    private func handle(_ event: NSEvent) -> Bool {
        guard session != nil, let window = event.window, window.title == Self.windowTitle else { return false }
        if let responder = window.firstResponder, responder is NSText {
            if event.keyCode == 53 { window.makeFirstResponder(nil); return true }
            return false
        }
        guard let command = Self.command(for: event, session: session) else { return false }
        perform(command)
        return true
    }

    /// A swipe or wheel flick turns one page. Only while pages (not scrolling) are in use, and never over the panel.
    private func scrolled(_ event: NSEvent) -> Bool {
        guard let session, session.isPaged, ReaderPrefs.defaultBool(ReaderPrefs.swipeTurns, true),
              let window = event.window, window.title == Self.windowTitle, panel == nil || (event.locationInWindow.x < window.frame.width - 340) else { return false }
        noteActivity()
        if event.phase == .began || event.phase == .mayBegin { scrollAccumulator = 0; scrollLocked = false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        // Horizontal swipes always turn; plain vertical scrolling turns only in books and comics (PDFs scroll themselves).
        let horizontal = abs(dx) > abs(dy)
        if !horizontal && session is PDFSession { return false }
        scrollAccumulator += horizontal ? -dx : -dy
        if !scrollLocked, abs(scrollAccumulator) > 45 {
            scrollLocked = true
            session.perform(scrollAccumulator > 0 ? .nextPage : .prevPage)
            scrollAccumulator = 0
        }
        if event.phase == .ended || event.phase == .cancelled || (event.phase == [] && event.momentumPhase == .ended) { scrollLocked = false; scrollAccumulator = 0 }
        // A classic wheel has no phases; release the lock after a short pause.
        if event.phase == [] && event.momentumPhase == [] { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.scrollLocked = false } }
        return true
    }
}
