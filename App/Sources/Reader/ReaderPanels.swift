import AppKit
import SwiftUI

/// The drawer beside the page: contents, bookmarks, highlights, search, display settings, shortcuts.
struct ReaderPanelView: View {
    let controller: ReaderController
    let session: ReaderSession
    let panel: ReaderPanel
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var library = ReaderLibrary.shared
    @State private var query = ""
    @State private var goTo = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).accessibilityIdentifier("rd-panel-title")
                Spacer()
                Button { controller.panel = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }.buttonStyle(.plain).accessibilityLabel("Close panel")
            }
            switch panel {
            case .contents: contents
            case .bookmarks: bookmarks
            case .highlights: highlights
            case .search: search
            case .display: display
            case .help: help
            case .stats: ReaderStatsPanel(session: session)
            }
        }
        .padding(12)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rd-panel")
    }

    private var title: String {
        switch panel {
        case .contents: session is ComicSession ? "Pages" : "Contents"
        case .bookmarks: "Bookmarks"
        case .highlights: "Highlights"
        case .search: "Search"
        case .display: "Display"
        case .help: "Keyboard shortcuts"
        case .stats: "Reading"
        }
    }

    // MARK: Contents

    @ViewBuilder private var contents: some View {
        if let comic = session as? ComicSession {
            HStack(spacing: 6) {
                WDField(prompt: "Go to page (1–\(comic.pageCount))", text: $goTo, identifier: "rd-goto").onSubmit { if let n = Int(goTo) { comic.go(to: n - 1); goTo = "" } }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 4)], spacing: 4) {
                    ForEach(0..<comic.pageCount, id: \.self) { i in
                        Button { comic.go(to: i) } label: {
                            Text("\(i + 1)").font(.system(size: 11.5, weight: i == comic.page ? .bold : .regular)).frame(maxWidth: .infinity).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 6).fill(i == comic.page ? WDStyle.accent.opacity(0.25) : Color.primary.opacity(0.06)))
                        }.buttonStyle(.plain)
                    }
                }
            }
        } else if session.contents.isEmpty {
            Text("This book has no table of contents.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(session.contents) { item in
                        Button { session.jump(toContents: item); if windowed || true { controller.panel = nil } } label: {
                            Text(item.title).font(.system(size: 12.5, weight: item.level == 0 ? .medium : .regular)).lineLimit(2).multilineTextAlignment(.leading)
                                .padding(.leading, CGFloat(item.level) * 14).padding(.vertical, 5).padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("rd-toc-" + item.title)
                    }
                }
            }
        }
    }

    // MARK: Bookmarks

    private var bookmarks: some View {
        VStack(alignment: .leading, spacing: 8) {
            WDButton(title: session.isBookmarked ? "Remove bookmark here" : "Bookmark this place", symbol: "bookmark", id: "rd-add-bookmark") { session.toggleBookmark() }
            let list = session.bookmarksHere
            if list.isEmpty { Text("No bookmarks yet. Press B to add one.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(list) { b in
                        HStack {
                            Button { session.jump(toBookmark: b); controller.panel = nil } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(b.label).font(.system(size: 12.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                                    Text("\(Int((b.progress * 100).rounded()))% · \(b.created.formatted(date: .abbreviated, time: .omitted))").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button { library.removeBookmark(b.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }.buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).accessibilityLabel("Delete bookmark")
                        }
                        .padding(8).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("rd-bookmark-" + b.label)
                    }
                }
            }
        }
    }

    // MARK: Highlights

    private var highlights: some View {
        let list = session.highlightList
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                WDButton(title: "Send to Notes", symbol: "note.text", id: "rd-send-notes") {
                    if library.sendToNotes(session.record) { navigation.show("Highlights sent to Notes") } else { navigation.show("Couldn't reach Notes") }
                }.disabled(list.isEmpty)
                WDButton(title: "Copy", symbol: "doc.on.doc", id: "rd-copy-highlights") { wdCopy(library.notesMarkdown(for: session.record), navigation, message: "Highlights copied") }.disabled(list.isEmpty)
                WDButton(title: "Save…", symbol: "square.and.arrow.up", id: "rd-save-highlights") { saveMarkdown() }.disabled(list.isEmpty)
            }
            if list.isEmpty { Text(session.canHighlight ? "Select text and press H, or pick a color, to highlight it." : "Highlighting is available in books and PDFs.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(list) { h in highlightRow(h) }
                }
            }
        }
    }

    private func highlightRow(_ h: HighlightRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                Menu {
                    ForEach(0..<4, id: \.self) { i in Button(HighlightPalette.names[i]) { library.updateHighlight(h.id, color: i); (session as? EPUBSession).map { s in Task { await s.applyHighlights() } }; (session as? PDFSession).map { s in s.removeAnnotations(for: h.id); s.restoreAnnotations() } } }
                } label: { Circle().fill(Color(nsColor: HighlightPalette.colors[min(h.color, 3)])).frame(width: 14, height: 14) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Button { session.jump(toHighlight: h); if h.start == nil { controller.panel = nil } } label: {
                    Text(h.text).font(.system(size: 12)).lineLimit(4).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { (session as? EPUBSession)?.deleteHighlight(h.id); (session as? PDFSession).map { $0.removeAnnotations(for: h.id); library.removeHighlight(h.id) } } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).accessibilityLabel("Delete highlight")
            }
            Text(h.label).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
            TextField("Add a note", text: Binding(get: { library.highlights.first { $0.id == h.id }?.note ?? "" }, set: { library.updateHighlight(h.id, note: $0) }), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 11.5)).padding(6).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("rd-note-field")
        }
        .padding(8).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain).accessibilityIdentifier("rd-highlight-row")
    }

    private func saveMarkdown() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = session.record.title.replacingOccurrences(of: "/", with: "-") + " highlights.md"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? library.notesMarkdown(for: session.record).write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: Search

    private var search: some View {
        VStack(alignment: .leading, spacing: 8) {
            WDField(prompt: "Search this book", text: $query, identifier: "rd-search-field")
                .onChange(of: query) { Task { await session.search(query) } }
                .onSubmit { if let first = session.searchHits.first { session.jump(toHit: first) } }
            if session.searching { ProgressView().controlSize(.small) }
            else if query.count >= 2 { Text(wdPlural(session.searchHits.count, "result").replacingOccurrences(of: "results", with: session.searchHits.count == 300 ? "results (first 300)" : "results")).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary).accessibilityIdentifier("rd-search-count") }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(session.searchHits.enumerated()), id: \.element.id) { offset, hit in
                        Button { session.jump(toHit: hit) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hit.label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(WDStyle.accent)
                                Text(hit.snippet).font(.system(size: 11.5)).lineLimit(3).multilineTextAlignment(.leading)
                            }
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("rd-hit-\(offset)")
                    }
                }
            }
        }
        .onAppear { query = session.searchQuery }
    }

    // MARK: Display

    private var look: ReaderLook { library.look(for: session.record.id) }
    private var ownLook: Bool { library.book(session.record.id)?.ownLook == true }

    private func set(_ key: String, _ value: String) {
        library.setLook(session.record.id, key: key, value: value)
        session.look = look
        session.applyDisplay()
    }

    private func flag(_ key: String, _ label: String, _ value: Bool) -> some View {
        Toggle(label, isOn: Binding(get: { value }, set: { set(key, $0 ? "1" : "0") })).font(.system(size: 12.5)).accessibilityIdentifier("rd-opt-" + key)
    }

    @ViewBuilder private var display: some View {
        let l = look
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if session is EPUBSession || session is PDFSession {
                    Toggle("Keep these settings for this book only", isOn: Binding(get: { ownLook }, set: { on in
                        library.setOwnLook(session.record.id, on)
                        if on { for k in ["theme", "font", "fontSize", "lineHeight", "margin", "justify", "hyphenate", "paraSpacing", "indent", "paged", "columns", "animation"] { library.setLook(session.record.id, key: k, value: current(k, l)) } }
                        session.look = look; session.applyDisplay()
                    })).font(.system(size: 12.5)).accessibilityIdentifier("rd-own-look")
                }
                labelled("Theme") {
                    VStack(alignment: .leading, spacing: 6) {
                        WDSegmented(options: [("auto", "Auto"), ("paper", "Paper"), ("sepia", "Sepia"), ("dark", "Dark"), ("black", "Black"), ("custom", "Custom")], selection: Binding(get: { l.theme }, set: { set("theme", $0) }), identifier: "rd-theme")
                        if l.theme == "custom" { customColors }
                    }
                }
                labelled("Pages") {
                    WDSegmented(options: [(true, "Turn pages"), (false, "Scroll")], selection: Binding(get: { l.paged }, set: { set("paged", $0 ? "1" : "0") }), identifier: "rd-paged")
                }
                if l.paged {
                    labelled("Page turn animation") {
                        WDSegmented(options: [("slide", "Slide"), ("fade", "Fade"), ("flip", "Flip"), ("none", "None")], selection: Binding(get: { l.animation }, set: { set("animation", $0) }), identifier: "rd-anim")
                    }
                    labelled("Pages on screen") {
                        WDSegmented(options: [(0, "Auto"), (1, "One"), (2, "Two")], selection: Binding(get: { l.columns }, set: { set("columns", String($0)) }), identifier: "rd-columns")
                    }
                }
                if session is EPUBSession {
                    labelled("Typeface") {
                        Picker("", selection: Binding(get: { l.font }, set: { set("font", $0) })) { ForEach(ReaderLook.fontChoices, id: \.0) { Text($0.1).tag($0.0) } }
                            .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityIdentifier("rd-font")
                    }
                    labelled("Text size · \(l.fontSize) pt") { Slider(value: Binding(get: { Double(l.fontSize) }, set: { set("fontSize", String(Int($0))) }), in: 10...40, step: 1).accessibilityIdentifier("rd-size") }
                    labelled("Line spacing · \(String(format: "%.2f", l.lineHeight))") { Slider(value: Binding(get: { l.lineHeight }, set: { set("lineHeight", String(format: "%.2f", $0)) }), in: 1.1...2.6).accessibilityIdentifier("rd-spacing") }
                    labelled("Margins · \(l.margin) pt") { Slider(value: Binding(get: { Double(l.margin) }, set: { set("margin", String(Int($0))) }), in: 16...200, step: 4).accessibilityIdentifier("rd-margin") }
                    labelled("Paragraph spacing · \(String(format: "%.1f", l.paraSpacing)) em") { Slider(value: Binding(get: { l.paraSpacing }, set: { set("paraSpacing", String(format: "%.2f", $0)) }), in: 0...2).disabled(l.indent) }
                    flag("indent", "Indent paragraphs instead of spacing them", l.indent)
                    flag("justify", "Justify text", l.justify)
                    flag("hyphenate", "Hyphenate words", l.hyphenate)
                }
                if session is PDFSession {
                    Toggle("Crop margins", isOn: Binding(get: { (session as? PDFSession)?.cropped ?? false }, set: { UserDefaults.standard.set($0, forKey: ReaderPrefs.pdfCrop); (session as? PDFSession)?.setCrop($0) })).font(.system(size: 12.5)).accessibilityIdentifier("rd-pdfcrop")
                }
                if let comic = session as? ComicSession {
                    labelled("Fit") {
                        WDSegmented(options: [("page", "Page"), ("width", "Width"), ("height", "Height"), ("actual", "Actual")], selection: Binding(get: { comic.fit }, set: { comic.fit = $0 }), identifier: "rd-fit")
                    }
                    labelled("Page turn animation") {
                        WDSegmented(options: [("slide", "Slide"), ("fade", "Fade"), ("none", "None")], selection: Binding(get: { ReaderPrefs.defaultString(ReaderPrefs.animation, "slide") == "flip" ? "slide" : ReaderPrefs.defaultString(ReaderPrefs.animation, "slide") }, set: { UserDefaults.standard.set($0, forKey: ReaderPrefs.animation); session.look = look }), identifier: "rd-anim")
                    }
                    Toggle("Two pages at a time", isOn: Binding(get: { comic.spread }, set: { comic.spread = $0 })).font(.system(size: 12.5)).accessibilityIdentifier("rd-spread")
                    Toggle("Right to left (manga)", isOn: Binding(get: { comic.rightToLeft }, set: { if $0 != comic.rightToLeft { comic.perform(.toggleDirection) } })).font(.system(size: 12.5)).accessibilityIdentifier("rd-rtl")
                    Toggle("Trim blank page margins", isOn: Binding(get: { comic.crop }, set: { comic.crop = $0 })).font(.system(size: 12.5)).accessibilityIdentifier("rd-crop")
                }
                screenControls
                statusBarControls
            }
        }
    }

    private func current(_ key: String, _ l: ReaderLook) -> String {
        switch key {
        case "theme": l.theme; case "font": l.font; case "fontSize": String(l.fontSize); case "lineHeight": String(l.lineHeight); case "margin": String(l.margin)
        case "justify": l.justify ? "1" : "0"; case "hyphenate": l.hyphenate ? "1" : "0"; case "paraSpacing": String(l.paraSpacing); case "indent": l.indent ? "1" : "0"
        case "paged": l.paged ? "1" : "0"; case "columns": String(l.columns); default: l.animation
        }
    }

    private var customColors: some View {
        HStack(spacing: 10) {
            ColorPicker("Page", selection: colorBinding(ReaderPrefs.customBackground, "#fbfaf7"), supportsOpacity: false)
            ColorPicker("Text", selection: colorBinding(ReaderPrefs.customText, "#1d1d1f"), supportsOpacity: false)
            ColorPicker("Links", selection: colorBinding(ReaderPrefs.customLink, "#0a5fd0"), supportsOpacity: false)
        }
        .font(.system(size: 11.5))
    }

    private func colorBinding(_ key: String, _ fallback: String) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(hex: ReaderPrefs.defaultString(key, fallback)) ?? .white) },
                set: { UserDefaults.standard.set(NSColor($0).hexString, forKey: key); session.look = look; session.applyDisplay() })
    }

    private var screenControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            labelled("Brightness (dim the page)") { Slider(value: Binding(get: { ReaderPrefs.defaultDouble(ReaderPrefs.brightness, 0) }, set: { UserDefaults.standard.set($0, forKey: ReaderPrefs.brightness) }), in: 0...0.6).accessibilityIdentifier("rd-brightness") }
            labelled("Warmth (reduce blue light)") { Slider(value: Binding(get: { ReaderPrefs.defaultDouble(ReaderPrefs.warmth, 0) }, set: { UserDefaults.standard.set($0, forKey: ReaderPrefs.warmth) }), in: 0...1).accessibilityIdentifier("rd-warmth") }
        }
    }

    private var statusBarControls: some View {
        VStack(alignment: .leading, spacing: 5) {
            WDLabel("Status bar")
            statusToggle(ReaderPrefs.showPage, "Page number", true)
            statusToggle(ReaderPrefs.showPercent, "Percent read", true)
            statusToggle(ReaderPrefs.showChapter, "Chapter title", true)
            statusToggle(ReaderPrefs.showTimeLeft, "Time left", true)
            statusToggle(ReaderPrefs.showBar, "Progress bar", true)
            statusToggle(ReaderPrefs.showClock, "Clock", true)
            statusToggle(ReaderPrefs.showBattery, "Battery", true)
        }
    }

    private func statusToggle(_ key: String, _ label: String, _ fallback: Bool) -> some View {
        Toggle(label, isOn: Binding(get: { ReaderPrefs.defaultBool(key, fallback) }, set: { UserDefaults.standard.set($0, forKey: key) })).font(.system(size: 12.5))
    }

    private func labelled<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) { WDLabel(title); content() }
    }

    // MARK: Help

    private var help: some View {
        let rows: [(String, String)] = [
            ("Space  →  ↓  J", "Next page"), ("⇧Space  ←  ↑  K", "Previous page"), ("[   ]", "Previous / next chapter"), ("G   ⇧G", "Start / end"),
            ("Click either side", "Turn the page (invisible zones)"), ("Swipe", "Turn the page"), ("T", "Contents"), ("B", "Bookmark this place"), ("H", "Highlight the selection"),
            ("N", "Highlights and notes"), ("/   ⌘F", "Search the book"), ("F", "Focus mode (hide the bars)"), ("D", "Display settings"),
            ("+  −  0", "Text size or zoom"), ("R", "Comic: reading direction"), ("S", "Comic: one or two pages"), ("W", "Comic: fit"),
            ("U  ⌫  ⌘[", "Go back to where you were"), ("⌘G", "Go to a percent or page"), ("I", "Reading stats and goals"), ("Esc", "Close panel, leave focus mode, back to library"), ("⌘L", "Back to library"), ("?", "This list"),
        ]
        return ScrollView {
            VStack(spacing: 4) {
                ForEach(rows, id: \.0) { key, what in
                    HStack {
                        Text(key).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).padding(.horizontal, 7).padding(.vertical, 3).background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                        Text(what).font(.system(size: 12))
                        Spacer()
                    }
                }
            }
        }
    }
}
