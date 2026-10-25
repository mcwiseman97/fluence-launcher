import AppKit
import SwiftUI
import Vision

/// Every screenshot saved by Fluence, newest first, with the text in each read on this Mac so they can be found
/// by what they show. The text index stays in Fluence's own Application Support folder, readable only by you.
@MainActor
@Observable
final class CaptureHistory {
    static let shared = CaptureHistory()

    /// File path → the words read from the picture ("" when there were none).
    private var text: [String: String] = [:]
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var indexing: Set<String> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static var indexURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Fluence Launcher/CaptureHistory.json")
    }

    var files: [URL] { ScreenshotService.shared.recent }

    func text(for url: URL) -> String? { load(); return text[url.path] }

    func didSave(_ url: URL) {
        load()
        index(url)
    }

    /// How many pictures are still waiting to be read.
    private(set) var remaining = 0
    @ObservationIgnored private var queue: [URL] = []
    @ObservationIgnored private var running = false

    /// Reads the text of any capture that hasn't been read yet, one at a time in the background.
    func indexMissing() {
        load()
        for url in files where text[url.path] == nil { index(url) }
        // Forget files that are gone.
        let alive = Set(files.map(\.path))
        if text.keys.contains(where: { !alive.contains($0) }) {
            text = text.filter { alive.contains($0.key) }
            scheduleSave()
        }
    }

    private func index(_ url: URL) {
        guard !queue.contains(url) else { return }
        queue.append(url)
        remaining = queue.count
        pump()
    }

    private func pump() {
        guard !running, let url = queue.first else { return }
        running = true
        Task { @MainActor in
            let words = await Task.detached(priority: .utility) { () -> String? in
                guard let cg = Thumbnailer.make(fileURL: url, maxPixel: 2400) else { return nil }
                return Self.readText(cg)
            }.value
            // An unreadable file is remembered as having no text, so it isn't tried again and again.
            text[url.path] = words ?? ""
            scheduleSave()
            queue.removeFirst()
            remaining = queue.count
            running = false
            pump()
        }
    }

    nonisolated private static func readText(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    func matches(_ url: URL, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let haystack = url.deletingPathExtension().lastPathComponent + " " + (text[url.path] ?? "")
        return query.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: Self.indexURL), let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        text = saved
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let data = try? JSONEncoder().encode(text) else { return }
            let url = Self.indexURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

/// Thumbnails for the history grid, made once with ImageIO and kept while the screen is open.
@MainActor
enum HistoryThumbnails {
    private static let cache = NSCache<NSURL, NSImage>()

    static func cached(_ url: URL) -> NSImage? { IdleOffloader.shared.touch("captureThumbs"); return cache.object(forKey: url as NSURL) }

    static func load(_ url: URL) async -> NSImage? {
        if let hit = cached(url) { return hit }
        guard let cg = await Task.detached(priority: .userInitiated, operation: { Thumbnailer.make(fileURL: url, maxPixel: 360) }).value else { return nil }
        let image = NSImage(cgImage: cg, size: CGSize(width: cg.width / 2, height: cg.height / 2))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    static func clear() { cache.removeAllObjects() }
}

extension LauncherTool {
    @MainActor static let screenshotHistory = LauncherTool(
        id: "screenshot-history", title: "Screenshot History", summary: "Browse and search your screenshots by the text in them",
        symbol: "photo.on.rectangle.angled", tint: .gray,
        keywords: ["screenshot history", "screenshots", "recent screenshots", "find screenshot", "captures"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(CaptureHistoryScreen(dismiss: dismiss)) }
    )
}

/// The history in the launcher: a search field and a grid of thumbnails. Return opens the editor,
/// ⌘C copies, ⌘↩ shows the file in Finder, ⌘⌫ moves it to the Trash.
struct CaptureHistoryScreen: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: URL?
    @State private var history = CaptureHistory.shared
    @State private var revision = 0
    private let columns = 3

    var body: some View {
        let _ = revision
        let items = history.files.filter { history.matches($0, query: query) }
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search screenshots by their text", text: $query)
                    .focused($focused)
                    .onSubmit { if let url = selected(in: items) { open(url) } }
                    .onKeyPress(.leftArrow) { move(-1, in: items) }
                    .onKeyPress(.rightArrow) { move(1, in: items) }
                    .onKeyPress(.downArrow) { move(columns, in: items) }
                    .onKeyPress(.upArrow) { move(-columns, in: items) }
                    .onKeyPress(keys: ["c"]) { press in
                        guard press.modifiers.contains(.command), let url = selected(in: items) else { return .ignored }
                        copy(url); return .handled
                    }
                    .onKeyPress(keys: [.return]) { press in
                        guard let url = selected(in: items) else { return .ignored }
                        if press.modifiers.contains(.command) { reveal(url) } else { open(url) }
                        return .handled
                    }
                    .onKeyPress(keys: [.delete]) { press in
                        guard press.modifiers.contains(.command), let url = selected(in: items) else { return .ignored }
                        trash(url); return .handled
                    }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                        ForEach(items, id: \.self) { url in
                            HistoryTile(url: url, isSelected: url == selected(in: items))
                                .id(url)
                                .onTapGesture(count: 2) { open(url) }
                                .onTapGesture { selection = url }
                                .contextMenu {
                                    Button("Edit") { open(url) }
                                    Button("Copy") { copy(url) }
                                    Button("Float on Screen") { if let image = NSImage(contentsOf: url) { FloatingPin.show(image); dismiss() } }
                                    Button("Show in Finder") { reveal(url) }
                                    Divider()
                                    Button("Move to Trash", role: .destructive) { trash(url) }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(url.deletingPathExtension().lastPathComponent)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("history:" + url.lastPathComponent)
                                .accessibilityAction { open(url) }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: selection) { _, url in if let url { proxy.scrollTo(url) } }
                .overlay {
                    if items.isEmpty {
                        Text(query.isEmpty ? "Screenshots you save show up here." : "No screenshot mentions “\(query)”.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .transaction { $0.animation = nil }

            HStack {
                if let url = selected(in: items) { Text(url.deletingPathExtension().lastPathComponent).lineLimit(1) }
                Spacer()
                if history.remaining > 0 { Text("Reading text… \(history.remaining) left").foregroundStyle(.secondary) }
                Text("↩ edit · ⌘C copy · ⌘↩ Finder · ⌘⌫ trash")
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true; history.indexMissing() }
        .onDisappear { HistoryThumbnails.clear() }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: navigation.hideCount) { HistoryThumbnails.clear() }
    }

    private func selected(in items: [URL]) -> URL? { items.first { $0 == selection } ?? items.first }

    private func move(_ offset: Int, in items: [URL]) -> KeyPress.Result {
        guard let current = selected(in: items), let index = items.firstIndex(of: current) else { return .ignored }
        let target = index + offset
        if items.indices.contains(target) { selection = items[target] }
        return .handled
    }

    private func open(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { NSSound.beep(); return }
        dismiss()
        AnnotationEditor.open(ShotItem(image: image, fileURL: url))
    }

    private func copy(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        ScreenshotService.copy(image)
        dismiss()
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        dismiss()
    }

    private func trash(_ url: URL) {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        ScreenshotService.shared.forget(url)
        revision += 1
    }
}

private struct HistoryTile: View {
    let url: URL
    let isSelected: Bool
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(height: 96)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 2) }
        }
        .contentShape(Rectangle())
        .task(id: url) {
            if let cached = HistoryThumbnails.cached(url) { image = cached } else { image = await HistoryThumbnails.load(url) }
        }
    }
}
