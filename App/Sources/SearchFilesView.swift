import AppKit
import FluenceApps
import SwiftUI

/// File icons are looked up once per path.
@MainActor
enum FileIconCache {
    private static let cache = NSCache<NSString, NSImage>()
    static func clear() { cache.removeAllObjects() }

    static func icon(for url: URL) -> NSImage {
        IdleOffloader.shared.touch("searchIcons")
        if let cached = cache.object(forKey: url.path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        cache.setObject(icon, forKey: url.path as NSString)
        return icon
    }
}

/// "Search Files": its own search field and results, backed by Spotlight.
struct SearchFilesView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var searcher = FileSearcher(resultLimit: SearchFilesOptions.limit)
    @State private var selection: FileHit.ID?

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let results = searcher.results

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search files and folders", text: $query)
                    .focused($focused)
                    // Read the live results rather than the copy captured when
                    // the body ran: the submit action is not refreshed as results arrive.
                    .onSubmit { if let hit = selected(in: searcher.results) { open(hit) } }
                    .onKeyPress(.downArrow) { move(1, in: searcher.results) }
                    .onKeyPress(.upArrow) { move(-1, in: searcher.results) }
                    .onKeyPress(characters: ["y"], phases: .down) { press in
                        guard press.modifiers == .command else { return .ignored }
                        if navigation.quickLookURL != nil { navigation.quickLookURL = nil; return .handled }
                        guard let hit = selected(in: searcher.results) else { return .ignored }
                        navigation.quickLookURL = hit.url
                        return .handled
                    }
                    .onKeyPress(characters: ["k"], phases: .down) { press in
                        guard press.modifiers == .command, let hit = selected(in: searcher.results) else { return .ignored }
                        navigation.actionsTarget = .file(hit)
                        return .handled
                    }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(results) { hit in
                            Button { open(hit) } label: {
                                LauncherRow(
                                    icon: .image(FileIconCache.icon(for: hit.url)),
                                    title: hit.name,
                                    subtitle: location(of: hit),
                                    isSelected: hit.id == selection
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hit.name)
                            .accessibilityValue(location(of: hit))
                            .accessibilityAddTraits(hit.id == selection ? .isSelected : [])
                            .accessibilityIdentifier("file:" + hit.id)
                            .id(hit.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: results.map(\.id)) { _, ids in
                    if let first = ids.first { proxy.scrollTo(first, anchor: .top) }
                }
            }
            .frame(maxWidth: .infinity)
            .overlay {
                if results.isEmpty { placeholder.multilineTextAlignment(.center).padding(.horizontal, 24) }
            }
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if searcher.isSearching { Text("Searching…") }
                else {
                    let scope = ScopeStore.shared.scope
                    Text("\(scope.searchedFolders.count) location\(scope.searchedFolders.count == 1 ? "" : "s")\(scope.excluded.isEmpty ? "" : ", \(scope.excluded.count) excluded")")
                        .accessibilityIdentifier("scope-summary")
                }
                Spacer()
                Label("Open", systemImage: "return")
                Label("Show in Finder", systemImage: "command")
                    .labelStyle(ShortcutLabelStyle(key: "↩"))
                Label("Preview", systemImage: "command")
                    .labelStyle(ShortcutLabelStyle(key: "Y"))
                Label("Actions", systemImage: "command")
                    .labelStyle(ShortcutLabelStyle(key: "K"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear {
            focused = true
            searcher.scopeProvider = { ScopeStore.shared.scope }
        }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: navigation.actionsTarget == nil) { _, closed in if closed { focused = true } }
        .onChange(of: query) { _, text in searcher.search(text) }
        // New results belong to a new query, so the highlight starts at the top.
        .onChange(of: results.map(\.id), initial: true) { _, ids in
            selection = ids.first
        }
        .onDisappear { searcher.cancel() }
        // ⌘↩ reveals the selection in Finder. A button, so it beats menu
        // shortcuts; disabled while the actions menu owns the keyboard.
        .background {
            Button("Show in Finder") {
                if let hit = selected(in: searcher.results) {
                    NSWorkspace.shared.activateFileViewerSelecting([hit.url])
                    dismiss()
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(navigation.hasOverlay)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if trimmed.count < FileSearcher.minimumQueryLength {
            Text("Type at least two characters to search files and folders")
                .foregroundStyle(.secondary)
        } else if !searcher.isSearching {
            Text("No files match “\(trimmed)”")
                .foregroundStyle(.secondary)
        }
    }

    private func location(of hit: FileHit) -> String {
        (hit.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    private func selected(in results: [FileHit]) -> FileHit? {
        results.first { $0.id == selection } ?? results.first
    }

    private func open(_ hit: FileHit) {
        NSWorkspace.shared.open(hit.url)
        dismiss()
    }

    private func move(_ offset: Int, in results: [FileHit]) -> KeyPress.Result {
        guard let index = results.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = results[min(max(index + offset, 0), results.count - 1)].id
        return .handled
    }
}

enum SearchFilesOptions {
    static let limitKey = "searchFilesLimit"
    static var limit: Int {
        let saved = UserDefaults.standard.integer(forKey: limitKey)
        return saved > 0 ? saved : 40
    }
}

struct SearchFilesSettings: View {
    @AppStorage(SearchFilesOptions.limitKey) private var limit = 40

    var body: some View {
        Section {
            Picker("Show up to", selection: $limit) {
                ForEach([20, 40, 80, 150], id: \.self) { Text("\($0) results").tag($0) }
            }
            .accessibilityIdentifier("search-files-limit")
        } header: { Text("Results") } footer: {
            Text("Which folders are searched is set under Apps & Search.")
        }
    }
}

extension LauncherTool {
    @MainActor static let searchFiles = LauncherTool(
        id: "search-files", title: "Search Files", summary: "Find files and folders with Spotlight",
        symbol: "doc.text.magnifyingglass", tint: .cyan, keywords: ["search file", "find files", "files", "folders", "spotlight"],
        screen: { dismiss in AnyView(SearchFilesView(dismiss: dismiss)) },
        options: { AnyView(SearchFilesSettings()) }
    )
}
