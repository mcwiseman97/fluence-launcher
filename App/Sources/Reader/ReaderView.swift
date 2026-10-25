import AppKit
import PDFKit
import SwiftUI
import IOKit.ps
import Translation
import UniformTypeIdentifiers

extension LauncherTool {
    @MainActor static let reader = LauncherTool(
        id: "reader", title: "Reader",
        summary: "Read EPUB books, CBZ comics and PDFs with a library, progress, bookmarks and highlights that flow into your notes",
        symbol: "books.vertical", tint: .purple,
        keywords: ["reader", "epub", "ebook", "e-book", "book", "books", "comic", "comics", "cbz", "manga", "pdf", "kindle", "library", "highlights", "bookmarks", "reading"],
        screen: { dismiss in AnyView(ReaderView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(ReaderOptions()) }
    )
}

@MainActor
enum ReaderWindow {
    private static let window = ToolWindow(
        title: ReaderController.windowTitle, size: NSSize(width: 1180, height: 820), minSize: NSSize(width: 760, height: 520),
        autosaveName: "FluenceReaderWindow"
    ) { close in AnyView(ReaderView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show(opening book: Book? = nil) {
        window.show()
        guard let book else { return }
        Task { await ReaderController.shared.open(book) }
    }
}

struct ReaderOptions: View {
    @AppStorage(ReaderPrefs.paged) private var paged = true
    @AppStorage(ReaderPrefs.animation) private var animation = "slide"
    @AppStorage(ReaderPrefs.columns) private var columns = 0
    @AppStorage(ReaderPrefs.theme) private var theme = "auto"
    @AppStorage(ReaderPrefs.font) private var font = "serif"
    @AppStorage(ReaderPrefs.fontSize) private var size = 19
    @AppStorage(ReaderPrefs.lineHeight) private var lineHeight = 1.6
    @AppStorage(ReaderPrefs.margin) private var margin = 56
    @AppStorage(ReaderPrefs.paraSpacing) private var paraSpacing = 0.6
    @AppStorage(ReaderPrefs.indent) private var indent = false
    @AppStorage(ReaderPrefs.justify) private var justify = false
    @AppStorage(ReaderPrefs.hyphenate) private var hyphenate = true
    @AppStorage(ReaderPrefs.comicFit) private var fit = "page"
    @AppStorage(ReaderPrefs.comicSpread) private var spread = false
    @AppStorage(ReaderPrefs.comicCrop) private var comicCrop = false
    @AppStorage(ReaderPrefs.pdfCrop) private var pdfCrop = false
    @AppStorage(ReaderPrefs.tapZones) private var tapZones = "normal"
    @AppStorage(ReaderPrefs.tapSwap) private var tapSwap = false
    @AppStorage(ReaderPrefs.swipeTurns) private var swipeTurns = true
    @AppStorage(ReaderPrefs.keepAwake) private var keepAwake = true
    @AppStorage(ReaderPrefs.autoTurn) private var autoTurn = 0
    @AppStorage(ReaderPrefs.goalMinutes) private var goalMinutes = 20
    @AppStorage(ReaderPrefs.goalPages) private var goalPages = 20

    var body: some View {
        Section {
            Picker("Reading", selection: $paged) { Text("Turn pages").tag(true); Text("Scroll").tag(false) }.accessibilityIdentifier("rd-setting-paged")
            Picker("Page turn animation", selection: $animation) { Text("Slide").tag("slide"); Text("Fade").tag("fade"); Text("Flip").tag("flip"); Text("None").tag("none") }
            Picker("Pages on screen", selection: $columns) { Text("Automatic (two in wide windows)").tag(0); Text("One").tag(1); Text("Two").tag(2) }
        } header: { Text("Pages") } footer: {
            Text("Books are split into pages that fit the window. Your place is remembered by the sentence you were on, so it survives a change of font size or window size.")
        }
        Section {
            Picker("Tap zones", selection: $tapZones) { Text("Off").tag("off"); Text("Narrow").tag("narrow"); Text("Normal").tag("normal"); Text("Wide").tag("wide") }.accessibilityIdentifier("rd-setting-zones")
            Toggle("Swap the zones (left goes forward)", isOn: $tapSwap)
            Toggle("Swipes and scroll gestures turn pages", isOn: $swipeTurns)
        } header: { Text("Turning pages") } footer: {
            Text("Click or tap the left or right side of the page to turn it; the middle shows or hides the bars. The zones are invisible. Space, arrows, J and K work too, and links and text selection still work everywhere.")
        }
        Section("Text (EPUB)") {
            Picker("Theme", selection: $theme) { Text("Match the Mac").tag("auto"); Text("Paper").tag("paper"); Text("Sepia").tag("sepia"); Text("Dark").tag("dark"); Text("Black").tag("black"); Text("Custom").tag("custom") }
            Picker("Typeface", selection: $font) { ForEach(ReaderLook.fontChoices, id: \.0) { Text($0.1).tag($0.0) } }
            Stepper("Text size: \(size) pt", value: $size, in: 10...40)
            Stepper("Margins: \(margin) pt", value: $margin, in: 16...200, step: 4)
            Picker("Line spacing", selection: $lineHeight) { Text("Tight").tag(1.4); Text("Normal").tag(1.6); Text("Relaxed").tag(1.85); Text("Airy").tag(2.1) }
            Picker("Paragraph spacing", selection: $paraSpacing) { Text("None").tag(0.0); Text("Small").tag(0.4); Text("Normal").tag(0.6); Text("Large").tag(1.0) }
            Toggle("Indent paragraphs instead", isOn: $indent)
            Toggle("Justify text", isOn: $justify)
            Toggle("Hyphenate words", isOn: $hyphenate)
        }
        Section("Comics and PDFs") {
            Picker("Comic pages fit", selection: $fit) { Text("Whole page").tag("page"); Text("Width").tag("width"); Text("Height").tag("height"); Text("Actual size").tag("actual") }
            Toggle("Show two comic pages at a time", isOn: $spread)
            Toggle("Trim blank margins from comic pages", isOn: $comicCrop)
            Toggle("Crop PDF margins", isOn: $pdfCrop)
        }
        Section {
            Toggle("Keep the screen awake while reading", isOn: $keepAwake)
            Picker("Turn pages automatically", selection: $autoTurn) { Text("Off").tag(0); Text("Every 15 seconds").tag(15); Text("Every 30 seconds").tag(30); Text("Every minute").tag(60); Text("Every 2 minutes").tag(120) }
        } header: { Text("While reading") } footer: {
            Text("Automatic turning pauses whenever you touch the book or open a panel.")
        }
        Section {
            Stepper("Daily goal: \(goalMinutes) minutes", value: $goalMinutes, in: 5...300, step: 5)
            Stepper("Daily goal: \(goalPages) page turns", value: $goalPages, in: 5...500, step: 5)
        } header: { Text("Goals") } footer: {
            Text("Reading time counts only while the Reader window is in front and you've turned a page, scrolled or clicked in the last minute and a half. A day extends your streak after two minutes. Everything is kept on this Mac.")
        }
        Section("Keys") {
            Label("Space, → or ↓ next page; ⇧Space, ← or ↑ previous (swapped for right-to-left books). [ ] chapters. G / ⇧G start and end.", systemImage: "arrow.left.arrow.right")
            Label("T contents, B bookmark, H highlight, N highlights, I stats, / search, ⌘G go to, U go back, F focus mode, D display, ? all shortcuts, Esc back.", systemImage: "keyboard")
            Label("+ and − change text size (or zoom in comics). R flips comic direction, S toggles two pages, W cycles fit.", systemImage: "textformat.size")
        }
        Section("Privacy and safety") {
            Label("Books open from where they are; Fluence keeps only a list, covers, your place, bookmarks, highlights and reading time. It never changes a book file, even for PDF highlights.", systemImage: "lock.shield")
            Label("Scripts and network requests inside a book are blocked, so a book can't phone home or run code. Links open in your browser only when you click them. Look Up and Translate use macOS on this Mac.", systemImage: "network.slash")
        }
    }
}

// MARK: - Root

struct ReaderView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var controller = ReaderController.shared
    @State private var library = ReaderLibrary.shared

    var body: some View {
        VStack(spacing: 10) {
            if !embedded, let session = controller.session { ReaderStage(controller: controller, session: session) }
            else { ReaderLibraryView(controller: controller, library: library, embedded: embedded) }
        }
        .wdRoot()
        .toolbar(.hidden)
        .onAppear { controller.start() }
        .onDisappear { if !embedded { controller.closeBook() } else { library.saveNow() } }
    }
}

// MARK: - Library

struct ReaderLibraryView: View {
    let controller: ReaderController
    let library: ReaderLibrary
    let embedded: Bool
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var query = ""
    @State private var sort = Sort.recent
    @State private var filter = Filter.all
    @State private var targeted = false
    @State private var tab = LibraryTab.books
    @State private var stats = ReadingStats.shared

    enum LibraryTab: Hashable { case books, stats }
    enum Sort: Hashable { case recent, title, author, progress }
    enum Filter: Hashable { case all, reading, finished }

    private var shown: [Book] {
        var list = library.books.filter { b in
            switch filter {
            case .all: true
            case .reading: !b.finished && b.progress > 0
            case .finished: b.finished
            }
        }
        if !query.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(query) || ($0.author ?? "").localizedCaseInsensitiveContains(query) } }
        switch sort {
        case .recent: list.sort { ($0.lastOpened ?? $0.addedAt) > ($1.lastOpened ?? $1.addedAt) }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: list.sort { ($0.author ?? "~").localizedStandardCompare($1.author ?? "~") == .orderedAscending }
        case .progress: list.sort { $0.progress > $1.progress }
        }
        return list
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            if let error = controller.openError { banner(error, id: "rd-open-error") { controller.openError = nil } }
            ForEach(library.problems) { p in banner("\(p.file): \(p.message)", id: "rd-problem") { library.problems.removeAll { $0.id == p.id } } }
            if !embedded && !library.books.isEmpty {
                WDSegmented(options: [(LibraryTab.books, "Library"), (.stats, "Reading stats")], selection: $tab, identifier: "rd-tab").frame(maxWidth: .infinity, alignment: .leading)
            }
            if library.books.isEmpty { emptyState }
            else if !embedded && tab == .stats { ReaderStatsView(library: library, embedded: false) }
            else {
                if embedded { statsStrip }
                controls
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if query.isEmpty, filter == .all, !library.recent.isEmpty { continueReading }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: embedded ? 104 : 140), spacing: 14, alignment: .top)], spacing: 16) {
                            ForEach(shown) { book in card(book) }
                        }
                        if shown.isEmpty { Text("No books match.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).frame(maxWidth: .infinity).padding(40) }
                    }
                    .padding(.bottom, embedded ? 44 : 6)
                }
                .scrollIndicators(.never)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in await library.add([url]) }
                }
            }
            return true
        }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(WDStyle.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(WDStyle.accent.opacity(0.06)).overlay(Label("Drop books to add them", systemImage: "arrow.down.doc").font(.headline)).allowsHitTesting(false)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Reader").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("rd-subtitle")
            }
            Spacer(minLength: 6)
            if library.adding || controller.opening { ProgressView().controlSize(.small) }
            if embedded { OpenInWindowButton(title: "Open Reader", identifier: "rd-open-window") { ReaderWindow.show() } }
            WDButton(title: "Add Books", symbol: "plus", prominent: true, id: "rd-add") { addBooks() }
        }
    }

    private var subtitle: String {
        let n = library.books.count
        if n == 0 { return "EPUB, CBZ and PDF" }
        let reading = library.books.filter { !$0.finished && $0.progress > 0 }.count
        return "\(wdPlural(n, "book")) · \(reading) in progress · \(library.books.filter(\.finished).count) finished"
    }

    private var controls: some View {
        HStack(spacing: 8) {
            WDSegmented(options: [(Filter.all, "All"), (.reading, "Reading"), (.finished, "Finished")], selection: $filter, identifier: "rd-filter")
            Menu {
                Picker("Sort by", selection: $sort) { Text("Recently read").tag(Sort.recent); Text("Title").tag(Sort.title); Text("Author").tag(Sort.author); Text("Progress").tag(Sort.progress) }
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down").font(.system(size: 12, weight: .semibold)) }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("rd-sort")
            WDField(prompt: "Search title or author", text: $query, identifier: "rd-search").frame(maxWidth: 240)
            Spacer(minLength: 0)
        }
    }

    private func banner(_ text: String, id: String, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WDStyle.warn)
            Text(text).font(.system(size: 12)).textSelection(.enabled)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(9).background(WDStyle.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous)).accessibilityIdentifier(id)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical").font(.system(size: 38, weight: .light)).foregroundStyle(WDStyle.tertiary)
            Text("Your library is empty").font(.system(size: 16, weight: .semibold))
            Text("Add EPUB books, CBZ comics or PDFs, or drop files here. Fluence keeps your place, bookmarks and highlights, and leaves the files where they are.")
                .font(.system(size: 12.5)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            WDButton(title: "Add Books…", symbol: "plus", prominent: true, id: "rd-add-empty") { addBooks() }.padding(.top, 4)
            HStack(spacing: 6) { ForEach(["EPUB", "CBZ", "PDF"], id: \.self) { WDBadge(text: $0, tint: WDStyle.accent) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Stats strip (launcher)

    private var statsStrip: some View {
        let streak = stats.streaks
        let goal = ReaderPrefs.defaultInt(ReaderPrefs.goalMinutes, 20)
        return HStack(spacing: 12) {
            GoalRing(value: Double(streak.todaySeconds) / 60, goal: Double(goal)).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(streak.todaySeconds >= 60 ? "\(streak.todaySeconds / 60) min today" : "Not yet today").font(.system(size: 12.5, weight: .semibold))
                Text("goal \(goal) min").font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
            }
            Divider().frame(height: 26)
            Label("\(streak.current)-day streak", systemImage: "flame.fill").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(streak.current > 0 ? WDStyle.warn : WDStyle.tertiary)
                .accessibilityIdentifier("rd-streak")
            Text("best \(streak.longest)").font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
            Spacer()
            Button { ReaderWindow.show() } label: { Text("All stats").font(.system(size: 11.5, weight: .medium)) }.buttonStyle(.plain).foregroundStyle(WDStyle.accent)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityElement(children: .contain).accessibilityIdentifier("rd-stats-strip")
    }

    // MARK: Continue reading

    private var continueReading: some View {
        VStack(alignment: .leading, spacing: 6) {
            WDLabel("Continue reading")
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(library.recent.prefix(5)) { book in
                        Button { openBook(book) } label: {
                            HStack(spacing: 10) {
                                CoverView(book: book, library: library, compact: true).frame(width: 52)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(book.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(book.author ?? book.format.title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                                    ProgressView(value: book.progress).frame(width: 130).tint(WDStyle.accent)
                                    Text("\(Int((book.progress * 100).rounded()))% · \(wdRelative(book.lastOpened ?? book.addedAt))").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary)
                                }
                            }
                            .padding(8).frame(width: 270, alignment: .leading)
                            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("rd-continue-" + book.title)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Cards

    private func card(_ book: Book) -> some View {
        Button { openBook(book) } label: {
            VStack(alignment: .leading, spacing: 5) {
                CoverView(book: book, library: library, compact: false)
                Text(book.title).font(.system(size: 12, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Text(book.author ?? book.format.title).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if book.finished { Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(WDStyle.good) }
                    else if book.progress > 0 { Text("\(Int((book.progress * 100).rounded()))%").font(.system(size: 10.5, weight: .medium)).foregroundStyle(WDStyle.accent) }
                }
                if !book.finished, book.progress > 0, let label = book.positionLabel {
                    Text(label.split(separator: "·").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? label).font(.system(size: 10)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(book.title + (book.author.map { ", " + $0 } ?? ""))
        .accessibilityIdentifier("rd-book-" + book.title)
        .contextMenu {
            Button("Open") { openBook(book) }
            Button(book.finished ? "Mark as Unread" : "Mark as Finished") { library.setFinished(book.id, !book.finished) }
            if !library.highlights(for: book.id).isEmpty {
                Button("Send Highlights to Notes") { if library.sendToNotes(book) { navigation.show("Highlights sent to Notes") } }
                Button("Copy Highlights as Markdown") { wdCopy(library.notesMarkdown(for: book), navigation, message: "Copied") }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([book.url]) }.disabled(!book.fileExists)
            Divider()
            Button("Remove from Library…", role: .destructive) {
                wdConfirm(navigation, windowed: windowed, title: "Remove “\(book.title)”?",
                          message: "The book file stays where it is. Its bookmarks, highlights and place are forgotten.", confirmTitle: "Remove") { ReadingStats.shared.forget(book: book.id); library.remove(book.id) }
            }
        }
    }

    // MARK: Actions

    private func openBook(_ book: Book) {
        if embedded { ReaderWindow.show(opening: book) } else { Task { await controller.open(book) } }
    }

    private func addBooks() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "epub"), UTType(filenameExtension: "cbz"), UTType.pdf, UTType(filenameExtension: "zip")].compactMap { $0 }
        panel.prompt = "Add"
        panel.message = "Choose EPUB books, CBZ comics or PDFs. They stay where they are."
        AppDelegate.shared?.suspendLauncher()
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        AppDelegate.shared?.resumeLauncher()
        guard response == .OK else { return }
        let urls = panel.urls
        Task { await library.add(urls) }
    }
}

struct CoverView: View {
    let book: Book
    let library: ReaderLibrary
    let compact: Bool

    @ViewBuilder private var art: some View {
        if book.hasCover, let image = NSImage(contentsOf: library.coverURL(book)) {
            Image(nsImage: image).resizable().scaledToFill()
        } else {
            let hue = Double(abs(book.title.hashValue % 360)) / 360
            LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.55), Color(hue: hue, saturation: 0.55, brightness: 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(VStack(spacing: 6) {
                    Image(systemName: book.format.symbol).font(.system(size: compact ? 14 : 22, weight: .light))
                    if !compact { Text(book.title).font(.system(size: 11, weight: .semibold, design: .serif)).multilineTextAlignment(.center).lineLimit(4).padding(.horizontal, 8) }
                }.foregroundStyle(.white.opacity(0.9)))
        }
    }

    var body: some View {
        // A fixed 2:3 frame first, with the picture filling it and clipped to it, so a wide cover can't push the grid sideways.
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { art }
            .overlay(alignment: .bottom) {
                if !compact, book.progress > 0, !book.finished {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.black.opacity(0.35))
                            Rectangle().fill(WDStyle.accent).frame(width: geo.size.width * book.progress)
                        }
                    }.frame(height: 4)
                }
            }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: compact ? 6 : 9, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75))
        .overlay(alignment: .topTrailing) {
            if !compact && !book.fileExists { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WDStyle.warn).padding(5).help("This file has moved") }
            else if !compact { WDBadge(text: book.format.title, tint: .white).padding(4).opacity(0.85) }
        }
        .shadow(color: .black.opacity(0.18), radius: compact ? 2 : 5, y: 2)
    }
}

// MARK: - Reading stage

struct ReaderStage: View {
    let controller: ReaderController
    let session: ReaderSession
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ReaderPrefs.theme) private var theme = "auto"
    @AppStorage(ReaderPrefs.brightness) private var brightness = 0.0
    @AppStorage(ReaderPrefs.warmth) private var warmth = 0.0
    @State private var goText = ""

    private var palette: ReaderPalette {
        let own = session.record.ownLook == true ? session.record.overrides?["theme"] : nil
        return .resolve(theme: own ?? theme, systemDark: scheme == .dark)
    }

    var body: some View {
        VStack(spacing: 8) {
            if !controller.focusMode { topBar }
            HStack(spacing: 0) {
                content
                if let panel = controller.panel {
                    ReaderPanelView(controller: controller, session: session, panel: panel)
                        .frame(width: 340).transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75))
            .overlay(alignment: .top) {
                if let message = session.message {
                    Text(message).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial, in: Capsule()).padding(.top, 10)
                        .transition(.opacity).accessibilityIdentifier("rd-toast")
                }
            }
            .overlay(alignment: .topTrailing) {
                if controller.goToPresented { goToCard.padding(14) }
            }
            ReaderFooter(session: session, compact: controller.focusMode)
        }
        .animation(.smooth(duration: 0.18), value: controller.panel)
        .animation(.smooth(duration: 0.18), value: controller.focusMode)
        .animation(.smooth(duration: 0.15), value: session.message)
    }

    @ViewBuilder private var content: some View {
        ZStack {
            Color(nsColor: palette.nsBackground)
            if let epub = session as? EPUBSession {
                EPUBWebHost(session: epub)
                EPUBOverlays(session: epub, palette: palette)
            } else if let comic = session as? ComicStage.Session {
                ComicStage(session: comic, palette: palette)
            } else if let pdf = session as? PDFSession {
                PDFHost(session: pdf)
            }
            // Dimming and a warm tint for reading in the dark, on top of everything but never in the way of clicks.
            if brightness > 0 { Color.black.opacity(brightness).allowsHitTesting(false) }
            if warmth > 0 { Color(red: 1, green: 0.62, blue: 0.2).opacity(warmth * 0.32).blendMode(.multiply).allowsHitTesting(false) }
            if let failure = session.failure {
                VStack { Label(failure, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)); Spacer() }.padding(12)
            }
        }
        .accessibilityIdentifier("rd-stage")
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 6) {
            WDIconButton(symbol: "chevron.left", label: "Back to Library") { controller.perform(.back) }
            VStack(alignment: .leading, spacing: 0) {
                Text(session.record.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).accessibilityIdentifier("rd-title")
                Text(session.subtitle == session.record.title ? "" : session.subtitle).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("rd-chapter")
            }
            Spacer(minLength: 8)
            if !session.history.isEmpty {
                WDIconButton(symbol: "arrow.uturn.backward", label: "Go Back to Where You Were (U)") { session.goBack() }.accessibilityIdentifier("rd-goback")
            }
            tool("list.bullet", "Contents (T)", .contents, "rd-contents")
            Button { session.toggleBookmark() } label: { Image(systemName: session.isBookmarked ? "bookmark.fill" : "bookmark").font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26) }
                .buttonStyle(WDChipStyle(tint: session.isBookmarked ? WDStyle.warn : nil)).help("Bookmark (B)").accessibilityLabel("Bookmark").accessibilityIdentifier("rd-bookmark")
            tool("highlighter", "Highlights (N)", .highlights, "rd-highlights")
            tool("magnifyingglass", "Search (/)", .search, "rd-search-button")
            tool("chart.bar", "Reading stats (I)", .stats, "rd-stats")
            tool("textformat.size", "Display (D)", .display, "rd-display")
            WDIconButton(symbol: "arrow.up.forward.and.arrow.down.backward", label: "Go to… (⌘G)") { controller.perform(.goTo) }.accessibilityIdentifier("rd-goto-button")
            WDIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Focus Mode (F)") { controller.perform(.focus) }
            tool("keyboard", "Shortcuts (?)", .help, "rd-help")
        }
    }

    private func tool(_ symbol: String, _ help: String, _ panel: ReaderPanel, _ id: String) -> some View {
        Button { controller.toggle(panel) } label: { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26) }
            .buttonStyle(WDChipStyle(prominent: controller.panel == panel)).help(help).accessibilityLabel(help).accessibilityIdentifier(id)
    }

    private var goToCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Go to").font(.system(size: 13, weight: .semibold))
            WDField(prompt: session is EPUBSession ? "42%  or  page in chapter" : "Page number (1–\(session.totalUnits))", text: $goText, identifier: "rd-goto-field")
                .frame(width: 210).onSubmit(submitGoTo)
            Text(session is EPUBSession ? "A percentage of the whole book, or a page of this chapter." : "A page number.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).frame(width: 210, alignment: .leading)
            HStack { Spacer(); WDButton(title: "Go", prominent: true, id: "rd-goto-go", action: submitGoTo) }
        }
        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75)).shadow(radius: 8, y: 3)
    }

    private func submitGoTo() {
        let text = goText.trimmingCharacters(in: .whitespaces)
        defer { goText = ""; controller.goToPresented = false }
        if let epub = session as? EPUBSession {
            if text.hasSuffix("%"), let v = Double(text.dropLast().trimmingCharacters(in: .whitespaces)) { epub.go(toPercent: v) }
            else if let n = Int(text) { epub.go(toPageInChapter: n) }
        } else if let n = Int(text) {
            (session as? ComicSession)?.go(toPage: n)
            (session as? PDFSession)?.go(toPage: n)
        }
    }
}

/// The status line under the page: what to show is chosen in Settings.
struct ReaderFooter: View {
    let session: ReaderSession
    let compact: Bool
    @AppStorage(ReaderPrefs.showClock) private var clock = true
    @AppStorage(ReaderPrefs.showBattery) private var battery = true
    @AppStorage(ReaderPrefs.showPage) private var showPage = true
    @AppStorage(ReaderPrefs.showPercent) private var percent = true
    @AppStorage(ReaderPrefs.showChapter) private var chapter = true
    @AppStorage(ReaderPrefs.showTimeLeft) private var timeLeft = true
    @AppStorage(ReaderPrefs.showBar) private var bar = true

    var body: some View {
        HStack(spacing: 10) {
            if showPage { Text(session.pageText.isEmpty ? session.locationLabel : session.pageText).monospacedDigit().accessibilityIdentifier("rd-location") }
            if chapter, !(session is ComicStage.Session), !session.chapterText.isEmpty, session.chapterText != session.record.title {
                Text(session.chapterText).lineLimit(1).truncationMode(.tail).frame(maxWidth: 240, alignment: .leading)
            }
            if bar && !compact {
                Slider(value: Binding(get: { session.progress }, set: { session.progress = $0 }), in: 0...1) { editing in
                    if !editing { session.seek(toFraction: session.progress) }
                }
                .controlSize(.small).accessibilityLabel("Reading progress").accessibilityIdentifier("rd-progress")
            } else { Spacer(minLength: 0) }
            if percent { Text("\(Int((session.progress * 100).rounded()))%").monospacedDigit().accessibilityIdentifier("rd-percent") }
            if timeLeft { timeLeftText }
            if battery { BatteryView() }
            if clock { TimelineView(.periodic(from: .now, by: 20)) { _ in Text(Date().formatted(date: .omitted, time: .shortened)).monospacedDigit() } }
        }
        .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
        .padding(.horizontal, 6)
        .opacity(compact ? 0.55 : 1)
    }

    @ViewBuilder private var timeLeftText: some View {
        let book = session.timeLeftBook
        HStack(spacing: 4) {
            Image(systemName: "hourglass").font(.system(size: 10))
            if let chapterLeft = session.timeLeftChapter { Text("\(ReadingStatsCalc.format(chapterLeft)) in chapter · ") }
            Text("\(ReadingStatsCalc.format(book)) left")
        }
        .lineLimit(1).accessibilityIdentifier("rd-timeleft")
    }
}

private struct BatteryView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            if let level = BatteryReader.level() {
                HStack(spacing: 3) {
                    Image(systemName: level.charging ? "battery.100.bolt" : (level.percent > 60 ? "battery.75" : (level.percent > 25 ? "battery.50" : "battery.25")))
                    Text("\(level.percent)%").monospacedDigit()
                }
            }
        }
    }
}

enum BatteryReader {
    static func level() -> (percent: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (current * 100 / max, (d[kIOPSIsChargingKey] as? Bool) == true)
        }
        return nil
    }
}

// MARK: - EPUB overlays (selection palette, highlight editor, footnotes, page flip)

private struct EPUBOverlays: View {
    let session: EPUBSession
    let palette: ReaderPalette
    @State private var translating = false
    @State private var translateText = ""

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let flip = session.flip { FlipOverlay(flip: flip, size: geo.size) { if session.flip?.id == flip.id { session.flip = nil } } }
                if let s = session.selection {
                    palettePill(s)
                        .position(x: min(max(s.x + s.w / 2, 140), geo.size.width - 140), y: max(s.y - 26, 24))
                }
                if let id = session.editingHighlight, let h = session.library.highlights.first(where: { $0.id == id }) {
                    editor(h).position(x: min(max(session.editAnchor.x, 150), geo.size.width - 150), y: min(session.editAnchor.y + 70, geo.size.height - 60))
                }
                if let note = session.footnote {
                    footnoteCard(note).position(x: min(max(note.x, 190), geo.size.width - 190), y: min(max(note.y + 90, 100), geo.size.height - 110))
                }
            }
        }
        .translationPresentation(isPresented: $translating, text: translateText)
    }

    private func palettePill(_ s: PendingSelection) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { i in
                Button { session.addHighlight(color: i) } label: {
                    Circle().fill(Color(nsColor: HighlightPalette.colors[i])).frame(width: 20, height: 20).overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5))
                }
                .buttonStyle(.plain).help("Highlight \(HighlightPalette.names[i].lowercased()) (H)").accessibilityLabel("Highlight \(HighlightPalette.names[i])").accessibilityIdentifier("rd-hl-color-\(i)")
            }
            Divider().frame(height: 16)
            pill("book", "Look Up") { session.lookUp(s.text) }
            pill("character.bubble", "Translate") { translateText = s.text; translating = true }
            pill("doc.on.doc", "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.text, forType: .string); session.flash("Copied"); session.selection = nil }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75)).shadow(radius: 6, y: 2)
        .accessibilityIdentifier("rd-selection-palette")
    }

    private func pill(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier("rd-sel-" + label.lowercased().replacingOccurrences(of: " ", with: ""))
    }

    private func editor(_ h: HighlightRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(h.text).font(.system(size: 11.5)).lineLimit(3).frame(maxWidth: 280, alignment: .leading)
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { i in
                    Button { session.recolor(h.id, i) } label: { Circle().fill(Color(nsColor: HighlightPalette.colors[i])).frame(width: 18, height: 18).overlay(Circle().strokeBorder(i == h.color ? Color.primary : Color.clear, lineWidth: 1.5)) }.buttonStyle(.plain)
                }
                Spacer()
                Button(role: .destructive) { session.deleteHighlight(h.id) } label: { Label("Remove", systemImage: "trash").font(.system(size: 11.5)) }.buttonStyle(.plain).foregroundStyle(WDStyle.danger)
                    .accessibilityIdentifier("rd-hl-remove")
            }
            Text(h.note.isEmpty ? "Add a note in the Highlights panel (N)." : h.note).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(maxWidth: 280, alignment: .leading)
        }
        .padding(10).frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75)).shadow(radius: 8, y: 3)
    }

    private func footnoteCard(_ note: FootnoteInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Note").font(.system(size: 10.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
            ScrollView { Text(note.text).font(.system(size: 13, design: .serif)).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
            HStack {
                WDButton(title: "Go to note", symbol: "arrow.right", id: "rd-note-go") { session.goToFootnote() }
                Spacer()
                WDButton(title: "Close", id: "rd-note-close") { session.closeFootnote() }
            }
        }
        .padding(12).frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75)).shadow(radius: 10, y: 4)
        .accessibilityIdentifier("rd-footnote")
    }
}

/// A snapshot of the page that swings away like a turning leaf while the new page is already in place underneath.
private struct FlipOverlay: View {
    let flip: EPUBSession.FlipState
    let size: CGSize
    let done: () -> Void
    @State private var angle = 0.0

    var body: some View {
        Image(nsImage: flip.image).resizable().frame(width: size.width, height: size.height)
            .overlay(LinearGradient(colors: [.clear, .black.opacity(min(0.5, abs(angle) / 160))], startPoint: flip.forward ? .leading : .trailing, endPoint: flip.forward ? .trailing : .leading))
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: flip.forward ? .leading : .trailing, perspective: 0.45)
            .shadow(color: .black.opacity(0.3), radius: 12, x: flip.forward ? 6 : -6)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeIn(duration: 0.38)) { angle = flip.forward ? -100 : 100 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { done() }
            }
    }
}

// MARK: - Comic stage

private struct ComicStage: View {
    typealias Session = ComicSession
    let session: ComicSession
    let palette: ReaderPalette
    @AppStorage(ReaderPrefs.animation) private var animation = "slide"

    private var transition: AnyTransition {
        switch animation {
        case "none": return .identity
        case "fade": return .opacity
        default: return .asymmetric(insertion: .move(edge: session.direction > 0 ? .trailing : .leading).combined(with: .opacity),
                                    removal: .move(edge: session.direction > 0 ? .leading : .trailing).combined(with: .opacity))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let shown = session.visiblePages
            let ordered = session.rightToLeft ? Array(shown.reversed()) : shown
            ZStack {
                content(ordered, geo.size)
                    .id(session.page)
                    .transition(transition)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .animation(animation == "none" ? nil : .easeInOut(duration: 0.24), value: session.page)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                session.noteActivity()
                session.tapped(zone: ReaderSession.zone(forX: tap.location.x / max(geo.size.width, 1)))
            })
        }
        .accessibilityIdentifier("rd-comic")
    }

    @ViewBuilder private func content(_ ordered: [Int], _ size: CGSize) -> some View {
        switch session.fit {
        case "actual":
            ScrollView([.horizontal, .vertical]) { pages(ordered).scaleEffect(session.zoom, anchor: .topLeading) }
        case "width":
            ScrollView(.vertical) { pages(ordered, fitWidth: size.width).scaleEffect(session.zoom, anchor: .top) }
        case "height":
            ScrollView(.horizontal) { pages(ordered, fitHeight: size.height).scaleEffect(session.zoom, anchor: .leading) }
        default:
            if session.zoom > 1 {
                ScrollView([.horizontal, .vertical]) {
                    pages(ordered, fitSize: size).scaleEffect(session.zoom, anchor: .topLeading).frame(width: size.width * session.zoom, height: size.height * session.zoom, alignment: .topLeading)
                }
            } else { pages(ordered, fitSize: size).scaleEffect(session.zoom) }
        }
    }

    @ViewBuilder private func pages(_ indices: [Int], fitSize: CGSize? = nil, fitWidth: CGFloat? = nil, fitHeight: CGFloat? = nil) -> some View {
        HStack(spacing: 0) {
            ForEach(indices, id: \.self) { i in
                if let image = session.images[i] {
                    if let size = fitSize { Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: size.width / CGFloat(indices.count), maxHeight: size.height) }
                    else if let width = fitWidth { Image(nsImage: image).resizable().scaledToFit().frame(width: width / CGFloat(indices.count)) }
                    else if let height = fitHeight { Image(nsImage: image).resizable().scaledToFit().frame(height: height) }
                    else { Image(nsImage: image) }
                } else { ProgressView().frame(width: 200, height: 300) }
            }
        }
    }
}

// MARK: - PDF host

/// A PDF view that turns pages when you click in the left or right zone, without getting in the way of selecting text.
final class ReaderPDFView: PDFView {
    var onTap: ((Double) -> Void)?
    private var downPoint: NSPoint?

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard let start = downPoint, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) < 4, currentSelection == nil || (currentSelection?.string ?? "").isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        // Clicking a link follows it; only plain page area turns pages.
        if let page = page(for: point, nearest: false), page.annotation(at: convert(point, to: page))?.url != nil || page.annotation(at: convert(point, to: page))?.destination != nil { return }
        onTap?(Double(point.x / max(bounds.width, 1)))
    }
}

private struct PDFHost: NSViewRepresentable {
    let session: PDFSession

    func makeNSView(context: Context) -> ReaderPDFView {
        let view = ReaderPDFView()
        view.document = session.document
        view.onTap = { [weak session] x in
            guard let session else { return }
            session.noteActivity()
            session.tapped(zone: ReaderSession.zone(forX: x))
        }
        session.attach(view)
        return view
    }

    func updateNSView(_ view: ReaderPDFView, context: Context) {}

    static func dismantleNSView(_ view: ReaderPDFView, coordinator: ()) {}
}
