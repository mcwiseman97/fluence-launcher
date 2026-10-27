import AppKit
import FluenceData
import FluenceTools
import Observation
import SwiftData
import SwiftUI

/// How the clipboard window is laid out. The panel sizes itself to match.
enum ClipLayout: String, CaseIterable, Identifiable {
    case column, tab, compact

    var id: String { rawValue }
    var title: String { switch self { case .column: "Columns"; case .tab: "Tabs"; case .compact: "Compact" } }
    var symbol: String { switch self { case .column: "rectangle.split.3x1"; case .tab: "rectangle.grid.1x2"; case .compact: "list.bullet" } }

    /// The window's size for the layout, and the smallest it can be resized to.
    var size: NSSize { switch self { case .column: NSSize(width: 1380, height: 780); case .tab: NSSize(width: 920, height: 660); case .compact: NSSize(width: 400, height: 640) } }
    var minSize: NSSize { switch self { case .column: NSSize(width: 1120, height: 520); case .tab: NSSize(width: 720, height: 460); case .compact: NSSize(width: 340, height: 380) } }

    static let storageKey = "clipboardLayout"
    static var saved: ClipLayout { ClipLayout(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .column }
}

/// What a list shows: everything, one column's items, or the pinned ones.
enum ClipFilter: Hashable, Identifiable {
    case all, pinned, category(ClipCategory)

    var id: String {
        switch self { case .all: "all"; case .pinned: "pinned"; case .category(let c): c.rawValue }
    }
    var title: String {
        switch self { case .all: "All"; case .pinned: "Pinned"; case .category(let c): c.title }
    }
    var symbol: String {
        switch self { case .all: "square.stack"; case .pinned: "pin"; case .category(let c): c.symbol }
    }
    var category: ClipCategory? { if case .category(let c) = self { c } else { nil } }

    static var tabs: [ClipFilter] { [.all] + ClipCategory.allCases.map { .category($0) } + [.pinned] }
}

enum ClipStyle: String { case list, grid }

enum ClipHost {
    /// Inside the launcher panel: dismissing hides the panel, which hands the keyboard back.
    case launcher(dismiss: () -> Void)
    /// In the clipboard's own window.
    case window
}

/// Counts for the tab chips and column headers, refreshed when the store saves.
@MainActor
@Observable
final class ClipCounts {
    private(set) var values: [String: Int] = [:]

    func refresh(_ context: ModelContext) {
        var next: [String: Int] = [:]
        for category in ClipCategory.allCases {
            let raw = category.rawValue
            next[raw] = (try? context.fetchCount(FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.category == raw }))) ?? 0
        }
        next["pinned"] = (try? context.fetchCount(FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.isPinned }))) ?? 0
        next["all"] = (try? context.fetchCount(FetchDescriptor<ClipboardEntry>())) ?? 0
        if next != values { values = next }
    }

    func count(_ filter: ClipFilter) -> Int { values[filter.id] ?? 0 }
}

@MainActor
@Observable
final class ClipboardBrowserModel {
    let host: ClipHost
    var layout: ClipLayout
    var query = ""
    /// The query once typing has paused, which is what the database is asked.
    var needle = ""
    var selection: UUID?
    var filter = ClipFilter.all
    var toast: String?
    let counts = ClipCounts()
    /// Bumped when a list/grid choice changes, so views that read the saved choice redraw.
    var styleToken = 0

    /// The ids each visible list shows, in order, so the arrow keys can walk them.
    @ObservationIgnored var order: [String: [UUID]] = [:]
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored let preview = ClipboardPreviewWindow()
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(host: ClipHost, layout: ClipLayout) {
        self.host = host
        self.layout = layout
    }

    var isWindow: Bool { if case .window = host { true } else { false } }

    // MARK: Selection

    /// The lists in on-screen order, left to right.
    private var listIDs: [String] {
        switch layout {
        case .column: ClipCategory.allCases.map(\.rawValue)
        default: [filter.id]
        }
    }

    private func location(of id: UUID) -> (list: Int, row: Int)? {
        for (index, key) in listIDs.enumerated() {
            if let row = order[key]?.firstIndex(of: id) { return (index, row) }
        }
        return nil
    }

    /// Moves the selection `delta` rows within its list; with nothing selected it takes the first item shown.
    func move(rows delta: Int) {
        guard let current = selection, let place = location(of: current), let ids = order[listIDs[place.list]] else { selectFirst(); return }
        selection = ids[min(max(place.row + delta, 0), ids.count - 1)]
    }

    /// Moves to the neighbouring column in the column layout, keeping the row where it can.
    func move(columns delta: Int) {
        guard layout == .column else { return }
        guard let current = selection, let place = location(of: current) else { selectFirst(); return }
        var next = place.list + delta
        while listIDs.indices.contains(next), order[listIDs[next]]?.isEmpty ?? true { next += delta }
        guard listIDs.indices.contains(next), let ids = order[listIDs[next]], !ids.isEmpty else { return }
        selection = ids[min(place.row, ids.count - 1)]
    }

    func selectFirst() {
        for key in listIDs { if let first = order[key]?.first { selection = first; return } }
        selection = nil
    }

    /// A list reports what it shows; the selection moves off an item that has gone.
    func report(_ key: String, ids: [UUID]) {
        order[key] = ids
        if let selection, !listIDs.contains(where: { order[$0]?.contains(selection) ?? false }) {
            // Only reset when the item truly left every visible list, not while another list is still loading.
            if listIDs.allSatisfy({ order[$0] != nil }) { selectFirst() }
        } else if selection == nil {
            selectFirst()
        }
    }

    var selectedEntry: ClipboardEntry? { selection.flatMap(ClipboardActions.entry) }

    // MARK: Actions

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func copy(_ entry: ClipboardEntry, colorFormat: ColorFormat? = nil, transform: TextTransform? = nil) {
        guard ClipboardActions.copyBack(entry, transform: transform, colorFormat: colorFormat) else {
            NSSound.beep(); show("That file is no longer there"); return
        }
        let label: String
        if entry.clipCategory == .color { label = "Copied as " + (colorFormat ?? ClipboardMonitor.shared.defaultColorFormat).title } else { label = "Copied" }
        switch host {
        case .launcher(let dismiss): dismiss()
        case .window: show(label)
        }
    }

    func paste(_ entry: ClipboardEntry, colorFormat: ColorFormat? = nil) {
        switch host {
        case .launcher(let dismiss):
            if !ClipboardActions.paste(entry, colorFormat: colorFormat) { NSSound.beep() }
            dismiss()
        case .window:
            if !ClipboardActions.pasteFromWindow(entry, colorFormat: colorFormat, window: window) { NSSound.beep(); show("Nothing to paste") }
        }
    }

    func togglePin(_ entry: ClipboardEntry) {
        let pinning = !entry.isPinned
        ClipboardActions.togglePin(entry)
        show(pinning ? "Pinned" : "Unpinned")
    }

    func delete(_ entry: ClipboardEntry) {
        if selection == entry.id, let place = location(of: entry.id), let ids = order[listIDs[place.list]] {
            let neighbour = ids.indices.contains(place.row + 1) ? ids[place.row + 1] : (place.row > 0 ? ids[place.row - 1] : nil)
            selection = neighbour
        }
        ClipboardActions.delete(entry)
    }

    // MARK: Preview (Space)

    func togglePreview() {
        if preview.isOpen { preview.close(); return }
        showPreview()
    }

    func showPreview() {
        guard let entry = selectedEntry else { return }
        guard let url = ClipboardPreviewFiles.url(for: entry) else { NSSound.beep(); return }
        preview.show(url)
    }

    func closeEverything() {
        preview.close()
        ClipboardPreviewFiles.clear()
        ClipboardDragFiles.clear()
        Thumbnails.releasePreviews()
    }
}
