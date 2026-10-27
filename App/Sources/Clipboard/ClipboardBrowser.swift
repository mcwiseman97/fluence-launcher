import AppKit
import FluenceData
import SwiftData
import SwiftUI

// MARK: - A list of items (one column, one tab, or the compact list)

/// Owns how many items its list has loaded; the list itself (below) is rebuilt with a bigger page when "Load more" is
/// pressed, because a query's fetch limit is fixed when it is made.
private struct ClipList: View {
    let filter: ClipFilter
    let style: ClipStyle
    var compact = false
    let model: ClipboardBrowserModel

    @State private var limit = 60

    var body: some View {
        ClipListBody(filter: filter, style: style, compact: compact, model: model, needle: model.needle, limit: limit) { limit += 60 }
    }
}

/// Reads one page of recent items (pinned ones always), and searches in the database rather than in memory, so a long
/// history of large pastes costs the same to open as a short one. Rows load without their full text or image bytes;
/// those are read only for the cards that are drawn.
private struct ClipListBody: View {
    let filter: ClipFilter
    let style: ClipStyle
    let compact: Bool
    let model: ClipboardBrowserModel
    let limit: Int
    let loadMore: () -> Void
    let searching: Bool

    @Query private var pinned: [ClipboardEntry]
    @Query private var recent: [ClipboardEntry]

    init(filter: ClipFilter, style: ClipStyle, compact: Bool, model: ClipboardBrowserModel, needle: String, limit: Int, loadMore: @escaping () -> Void) {
        self.filter = filter; self.style = style; self.compact = compact; self.model = model
        self.limit = limit; self.loadMore = loadMore
        searching = !needle.isEmpty
        let category = filter.category?.rawValue ?? ""
        let n = needle
        let fetched: [PartialKeyPath<ClipboardEntry>] = [\.id, \.kind, \.preview, \.sourceApp, \.isPinned, \.createdAt, \.byteCount, \.contentHash, \.copyCount,
                                                         \.firstCopiedAt, \.imageWidth, \.imageHeight, \.category, \.language, \.filePaths, \.colorHex, \.mediaKind, \.cleanedParams]

        var pinnedDescriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { e in
            e.isPinned && (category.isEmpty || e.category == category)
                && (n.isEmpty || e.preview.localizedStandardContains(n) || (e.text?.localizedStandardContains(n) ?? false) || (e.sourceApp?.localizedStandardContains(n) ?? false))
        }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        pinnedDescriptor.propertiesToFetch = fetched
        _pinned = Query(pinnedDescriptor)

        let showRecent = filter != .pinned
        var recentDescriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { e in
            showRecent && !e.isPinned && (category.isEmpty || e.category == category)
                && (n.isEmpty || e.preview.localizedStandardContains(n) || (e.text?.localizedStandardContains(n) ?? false) || (e.sourceApp?.localizedStandardContains(n) ?? false))
        }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        recentDescriptor.fetchLimit = limit
        recentDescriptor.propertiesToFetch = fetched
        _recent = Query(recentDescriptor)
    }

    private var gridColumns: [GridItem] {
        let minimum: CGFloat = filter.category == .color ? 120 : (filter.category == .media ? 130 : 150)
        return [GridItem(.adaptive(minimum: minimum), spacing: 8, alignment: .top)]
    }

    private func section(_ title: String, _ items: [ClipboardEntry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !pinned.isEmpty, filter != .pinned { ThemeListLabel(text: title, count: items.count).padding(.horizontal, 2) }
            if style == .grid && !compact {
                LazyVGrid(columns: gridColumns, spacing: 8) { cards(items) }
            } else {
                LazyVStack(spacing: compact ? 4 : 8) { cards(items) }
            }
        }
    }

    private func cards(_ items: [ClipboardEntry]) -> some View {
        ForEach(items) { entry in
            ClipCard(entry: entry, style: style, isSelected: entry.id == model.selection, compact: compact, model: model)
        }
    }

    var body: some View {
        let all = pinned + recent
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !pinned.isEmpty { section("Pinned", pinned) }
                    if !recent.isEmpty { section("Recent", recent) }
                    if recent.count >= limit {
                        Button("Load older") { loadMore() }.buttonStyle(.borderless).font(.caption).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("clip-load-older-" + filter.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selection) { _, id in
                if let id, all.contains(where: { $0.id == id }) { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
        }
        .overlay {
            if all.isEmpty {
                ThemedEmptyState(symbol: filter.symbol, message: searching ? "No matches" : emptyMessage)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: all.map(\.id), initial: true) { _, ids in model.report(filter.id, ids: ids) }
        .accessibilityIdentifier("clip-list-" + filter.id)
    }

    private var emptyMessage: String {
        switch filter {
        case .all: "Nothing copied yet"
        case .pinned: "Pin an item to keep it here"
        case .category(let c): c.emptyMessage
        }
    }
}

// MARK: - Column

/// One of the six columns, with its own list or grid choice.
private struct ClipColumn: View {
    let category: ClipCategory
    let model: ClipboardBrowserModel
    @AppStorage private var styleName: String
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed

    init(category: ClipCategory, model: ClipboardBrowserModel) {
        self.category = category
        self.model = model
        _styleName = AppStorage(wrappedValue: (category == .media || category == .color) ? ClipStyle.grid.rawValue : ClipStyle.list.rawValue, "clipboardStyle.\(category.rawValue)")
    }

    private var style: ClipStyle { ClipStyle(rawValue: styleName) ?? .list }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: category.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(WDStyle.accent)
                Text(category.title).font(.system(size: 13.5, weight: .semibold))
                Text("\(model.counts.count(.category(category)))").font(.system(size: 11, weight: .medium)).foregroundStyle(WDStyle.tertiary)
                    .accessibilityIdentifier("clip-count-" + category.rawValue)
                Spacer(minLength: 2)
                Button {
                    styleName = (style == .list ? ClipStyle.grid : ClipStyle.list).rawValue
                } label: {
                    Image(systemName: style == .list ? "square.grid.2x2" : "list.bullet").font(.system(size: 11.5, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(WDStyle.secondary)
                .help(style == .list ? "Show as a grid" : "Show as a list")
                .accessibilityLabel(style == .list ? "Show \(category.title) as a grid" : "Show \(category.title) as a list")
                .accessibilityIdentifier("clip-style-" + category.rawValue)
                Menu {
                    Button("Clear \(category.title)…", role: .destructive) {
                        wdConfirm(navigation, windowed: windowed, title: "Clear \(category.title)?",
                                  message: "Everything in this column is deleted except pinned items.", confirmTitle: "Clear") { ClipboardActions.clear(category) }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11.5, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(WDStyle.secondary)
                .accessibilityLabel("More for \(category.title)")
                .accessibilityIdentifier("clip-more-" + category.rawValue)
            }
            .padding(.horizontal, 4)
            ClipList(filter: .category(category), style: style, model: model)
        }
        .padding(10)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .themedCard(radius: 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(category.title)
        .accessibilityIdentifier("clip-column-" + category.rawValue)
    }
}

// MARK: - The screen

/// The clipboard manager. In its own window it is the full thing in any of three layouts; inside the launcher it is
/// the glanceable version (search, the column chips, a list and the selected item), with a button to open the window.
struct ClipboardBrowser: View {
    let embedded: Bool
    let dismiss: () -> Void

    @State private var model: ClipboardBrowserModel
    @State private var monitor = ClipboardMonitor.shared
    @State private var keys = ClipboardKeys()
    @Environment(\.modelContext) private var context
    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var searchFocused: Bool

    init(embedded: Bool, dismiss: @escaping () -> Void) {
        self.embedded = embedded
        self.dismiss = dismiss
        // The launcher widens for the clipboard, so it always shows the columns.
        let saved = ClipLayout.saved
        let layout: ClipLayout = embedded ? .column : saved
        _model = State(initialValue: ClipboardBrowserModel(host: embedded ? .launcher(dismiss: dismiss) : .window, layout: layout))
    }

    private var style: ClipStyle {
        _ = model.styleToken
        guard case .category(let category) = model.filter else { return .list }
        return ClipStyle(rawValue: UserDefaults.standard.string(forKey: "clipboardStyle.\(category.rawValue)") ?? "")
            ?? ((category == .media || category == .color) ? .grid : .list)
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            Group {
                switch model.layout {
                case .column: columns
                case .tab: tabs
                case .compact: compactList
                }
            }
            .frame(maxHeight: .infinity)
            .transaction { $0.animation = nil }
            footer
        }
        .toolbar(.hidden)
        // While the panel is still growing to its size the columns share what room there is; they never spill past it.
        .frame(maxWidth: .infinity)
        .clipped()
        .overlay(alignment: .bottom) { toastView }
        .background(WindowReader { window in model.window = window })
        .background(KeyWindowEnsurer { if embedded { searchFocused = true } })
        .onAppear {
            searchFocused = true
            model.counts.refresh(context)
            keys.install { event in handleKey(event) }
        }
        .onDisappear {
            keys.remove()
            model.closeEverything()
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in model.counts.refresh(context) }
        .onChange(of: navigation.hideCount) { model.preview.close() }
        .onChange(of: navigation.focusRequest) { searchFocused = true }
        .onChange(of: !navigation.hasOverlay) { _, closed in if closed { searchFocused = true } }
        .onChange(of: model.layout) { _, layout in
            if !embedded { UserDefaults.standard.set(layout.rawValue, forKey: ClipLayout.storageKey); ClipboardWindow.apply(layout) }
            model.selectFirst()
        }
        .onChange(of: model.filter) { model.selectFirst() }
        .task(id: model.query) {
            // Typing waits a moment before the database is asked.
            let trimmed = model.query.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { model.needle = ""; return }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            model.needle = trimmed
        }
        .background {
            Group {
                Button("Paste") { if let e = model.selectedEntry { model.paste(e) } }.keyboardShortcut(.return, modifiers: .command)
                Button("Pin") { if let e = model.selectedEntry { model.togglePin(e) } }.keyboardShortcut("p", modifiers: .command)
                Button("Delete") { if let e = model.selectedEntry { model.delete(e) } }.keyboardShortcut(.delete, modifiers: .command)
                ForEach(Array(ClipFilter.tabs.enumerated()), id: \.element) { index, tab in
                    Button(tab.title) { model.filter = tab }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                }
            }
            .disabled(navigation.hasOverlay)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            if !embedded && model.layout == .compact {
                HStack(spacing: 8) {
                    Text("Clipboard").font(.title3.weight(.semibold))
                    Spacer(minLength: 6)
                    layoutPicker(labels: false)
                    pauseButton(size: 34)
                }
                SearchField(prompt: "Search your clipboard", text: $model.query).focused($searchFocused)
            } else {
                HStack(spacing: 10) {
                    if embedded { BackButton() } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Clipboard").font(.title3.weight(.semibold))
                            Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("clip-count")
                        }
                        .frame(minWidth: 96, alignment: .leading)
                    }
                    SearchField(prompt: embedded ? "Search text, apps, or a type like “link”" : "Search your clipboard", text: $model.query).focused($searchFocused)
                    if embedded {
                        OpenInWindowButton(title: "Open Window", identifier: "clip-open-window") { ClipboardWindow.show() }
                    } else {
                        layoutPicker(labels: true)
                    }
                    pauseButton(size: embedded ? 48 : 40)
                }
            }
        }
    }

    private var subtitle: String {
        let total = model.counts.count(.all)
        return total == 0 ? "Nothing copied yet" : "\(total.formatted()) item\(total == 1 ? "" : "s"), sorted as you copy"
    }

    private func pauseButton(size: CGFloat) -> some View {
        Button { monitor.isPaused.toggle() } label: {
            Image(systemName: monitor.isPaused ? "play.fill" : "pause.fill").font(.system(size: size > 40 ? 17 : 14)).frame(width: size, height: size).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .themedControl(.circle)
        .help(monitor.isPaused ? "Resume recording" : "Pause recording")
        .accessibilityLabel(monitor.isPaused ? "Resume recording" : "Pause recording")
        .accessibilityIdentifier("clipboard-pause")
    }

    private func layoutPicker(labels: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(ClipLayout.allCases) { layout in
                let on = model.layout == layout
                Button { model.layout = layout } label: {
                    HStack(spacing: 5) {
                        Image(systemName: layout.symbol).font(.system(size: 12, weight: .semibold))
                        if labels { Text(layout.title).font(.system(size: 12, weight: .semibold)) }
                    }
                    .padding(.horizontal, labels ? 11 : 9).frame(height: 28)
                    .foregroundStyle(on ? Color.white : WDStyle.secondary)
                    .background { if on { Capsule().fill(WDStyle.accent) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(layout.title + " layout")
                .accessibilityLabel(layout.title + " layout")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("clip-layout-" + layout.rawValue)
            }
        }
        .padding(3)
        .themedControl(.capsule, interactive: false)
    }

    // MARK: Layouts

    private var columns: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(ClipCategory.allCases) { ClipColumn(category: $0, model: model) }
        }
    }

    private var tabs: some View {
        VStack(spacing: 8) {
            chipRow
            HStack(alignment: .top, spacing: 12) {
                ClipList(filter: model.filter, style: style, model: model)
                    .id(model.filter)
                    .frame(width: embedded ? 310 : 380)
                ClipDetail(entry: model.selectedEntryForDetail, model: model)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var compactList: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(ClipFilter.tabs) { tab in
                        Button { model.filter = tab } label: { Label("\(tab.title)  \(model.counts.count(tab))", systemImage: tab.symbol) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.filter.symbol).font(.system(size: 12, weight: .semibold))
                        Text(model.filter.title).font(.system(size: 12.5, weight: .semibold))
                        Text("\(model.counts.count(model.filter))").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(WDStyle.tertiary)
                    }
                    .padding(.horizontal, 11).frame(height: 30)
                    .background(Capsule().fill(WDStyle.cardFill)).overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Show \(model.filter.title)")
                .accessibilityIdentifier("clip-compact-filter")
                Spacer()
            }
            ClipList(filter: model.filter, style: .list, compact: true, model: model)
                .id(model.filter)
        }
    }

    private var chipRow: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(ClipFilter.tabs.enumerated()), id: \.element) { index, tab in
                        let on = model.filter == tab
                        Button { model.filter = tab } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.symbol).font(.system(size: 10.5, weight: .semibold))
                                Text(tab.title).font(.caption.weight(.medium))
                                if tab != .all { Text("\(model.counts.count(tab))").font(.system(size: 10.5)).foregroundStyle(on ? Color.white.opacity(0.85) : WDStyle.tertiary) }
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(on ? Color.white : Ink2.primary)
                            .background { Capsule().fill(on ? WDStyle.accent : Color.primary.opacity(0.07)) }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.title)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("clip-filter-" + tab.id)
                        .help("⌘\(index + 1)")
                    }
                }
            }
            .scrollIndicators(.never)
            if case .category(let category) = model.filter {
                Button {
                    let next = style == .list ? ClipStyle.grid : ClipStyle.list
                    UserDefaults.standard.set(next.rawValue, forKey: "clipboardStyle.\(category.rawValue)")
                    model.styleToken += 1
                } label: {
                    Image(systemName: style == .list ? "square.grid.2x2" : "list.bullet").font(.system(size: 12, weight: .medium)).frame(width: 28, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(WDStyle.secondary)
                .help(style == .list ? "Show as a grid" : "Show as a list")
                .accessibilityLabel(style == .list ? "Show as a grid" : "Show as a list")
                .accessibilityIdentifier("clip-style-toggle")
            }
        }
        .padding(.horizontal, 2)
    }

    // MARK: Footer and toast

    @ViewBuilder private var footer: some View {
        if model.layout == .compact && !embedded && !monitor.isPaused && monitor.isRunning { EmptyView() } else { hintRow }
    }

    private var hintRow: some View {
        HStack(spacing: 16) {
            if monitor.isPaused { Label("Paused", systemImage: "pause.circle") }
            else if !monitor.isRunning { Label(monitor.lastError ?? "Starting watcher…", systemImage: "exclamationmark.triangle") }
            Spacer()
            Label("Copy", systemImage: "return")
            Label("Paste", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "↩"))
            Label("Preview", systemImage: "space").labelStyle(ShortcutLabelStyle(key: "␣"))
            Label("Pin", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "P"))
            if embedded { Label("Actions", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "K")) }
            else { Label("Drag out", systemImage: "hand.draw") }
        }
        .hintBar()
    }

    @ViewBuilder private var toastView: some View {
        if let text = model.toast {
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                .padding(.bottom, 44)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("clip-toast")
        }
    }

    // MARK: Keys

    /// Keys the clipboard handles itself, whichever view has focus: ↑ ↓ move through the list, ← → move between columns
    /// or tabs, Return copies, Space previews. A local monitor, so they work whether or not the search field holds focus.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let window = model.window, event.window === window,
              navigation.actionsTarget == nil, navigation.confirmation == nil else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let plain = flags.intersection([.command, .control, .option, .function]).isEmpty
        switch event.keyCode {
        case 125, 126:   // ↓ ↑
            guard plain || flags == .function else { return false }
            model.move(rows: event.keyCode == 125 ? 1 : -1)
            if model.preview.isOpen { model.showPreview() }
            return true
        case 123, 124:   // ← →
            guard plain, model.query.isEmpty else { return false }
            let delta = event.keyCode == 124 ? 1 : -1
            if model.layout == .column { model.move(columns: delta) }
            else if let index = ClipFilter.tabs.firstIndex(of: model.filter) {
                model.filter = ClipFilter.tabs[(index + delta + ClipFilter.tabs.count) % ClipFilter.tabs.count]
            }
            return true
        case 36, 76:   // Return
            guard plain, let entry = model.selectedEntry else { return false }
            model.copy(entry)
            return true
        case 53:   // Esc closes the preview before anything else
            if model.preview.isOpen { model.preview.close(); return true }
            if !embedded && model.query.isEmpty { window.close(); return true }
            return false
        case 49:   // Space
            guard plain, !event.isARepeat, model.preview.isOpen || model.query.isEmpty else { return false }
            model.togglePreview()
            return true
        case 40 where flags == .command && embedded:   // ⌘K
            guard let id = model.selection else { return false }
            navigation.actionsTarget = .clipboard(id)
            return true
        default:
            return false
        }
    }
}

private enum Ink2 { static var primary: Color { Theme.active.id == .current ? .primary : Theme.active.ink } }

extension ClipboardBrowserModel {
    /// The selected item for the detail pane.
    var selectedEntryForDetail: ClipboardEntry? { selectedEntry }
}

/// Tells its owner which window it is in.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Reader(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Reader: NSView {
        let onWindow: (NSWindow?) -> Void
        init(onWindow: @escaping (NSWindow?) -> Void) { self.onWindow = onWindow; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); onWindow(window) }
    }
}
