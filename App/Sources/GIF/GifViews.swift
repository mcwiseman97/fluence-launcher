import AppKit
import SwiftUI

/// An animated GIF, drawn by AppKit's own image view.
struct AnimatedGif: NSViewRepresentable {
    let url: URL

    final class Coordinator { var loaded: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.isEditable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        view.image = nil
        let target = url
        Task { @MainActor in
            guard let data = await GifImageCache.data(for: target), context.coordinator.loaded == target else { return }
            view.image = NSImage(data: data)
            view.animates = true
        }
    }

    /// The decoded frames go as soon as the view does.
    static func dismantleNSView(_ view: NSImageView, coordinator: Coordinator) {
        view.animates = false
        view.image = nil
        coordinator.loaded = nil
    }
}

/// The GIF tool's screen in the launcher: search, a grid of animated results, Return inserts.
struct GifScreen: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var items: [GifItem] = []
    @State private var selection: String?
    @State private var message: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var exhausted = false
    @State private var searchTask: Task<Void, Never>?
    private let columns = 3
    private let client = GiphyClient.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search GIFs", text: $query)
                    .focused($focused)
                    .onSubmit { if let item = selectedItem { choose(item) } }
                    .onKeyPress(.leftArrow) { move(-1) }
                    .onKeyPress(.rightArrow) { move(1) }
                    .onKeyPress(.downArrow) { move(columns) }
                    .onKeyPress(.upArrow) { move(-columns) }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                        ForEach(items) { item in
                            Button { choose(item) } label: {
                                AnimatedGif(url: item.previewURL)
                                    .frame(height: 96)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay {
                                        if item.id == selection {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.85), lineWidth: 2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title.isEmpty ? "GIF" : item.title)
                            .accessibilityIdentifier("gif:" + item.id)
                            .id(item.id)
                            .onAppear { if item.id == items.last?.id { loadMore() } }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                .overlay {
                    if let message {
                        VStack(spacing: 10) {
                            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            if !client.hasKey {
                                Button("Open GIF Settings") { SettingsNavigator.shared.request = "tool-gifs"; AppDelegate.shared?.openSettings() }
                                    .accessibilityIdentifier("gif-open-settings")
                            }
                        }
                    } else if loading && items.isEmpty {
                        ProgressView()
                    }
                }
            }
            .transaction { $0.animation = nil }

            HStack {
                if let item = selectedItem, !item.title.isEmpty { Text(item.title).lineLimit(1) }
                Spacer()
                Text(hint)
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true; refresh() }
        .onDisappear { searchTask?.cancel(); items = []; GifImageCache.clear() }
        .onChange(of: navigation.focusRequest) { focused = true }
        // The launcher panel stays alive while hidden; drop the decoded GIFs so they don't sit in memory.
        .onChange(of: navigation.hideCount) {
            searchTask?.cancel()
            items = []
            GifImageCache.clear()
        }
        .onChange(of: query) { _, _ in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                refresh()
            }
        }
    }

    private var selectedItem: GifItem? { items.first { $0.id == selection } ?? items.first }

    private var hint: String {
        if !TextInsertion.pastingEnabled { return "↩ copies" }
        if !TextInsertion.isTrusted { return "↩ copies · allow Accessibility in Settings to paste" }
        return TextInsertion.currentPlan == .paste ? "↩ pastes into the text field" : "↩ copies (no text field has the cursor)"
    }

    private func refresh() {
        guard client.hasKey else {
            message = "Add a free GIPHY API key to search GIFs."
            items = []
            return
        }
        loading = true
        exhausted = false
        let text = query
        Task {
            do {
                let found = try await client.search(text)
                guard text == query else { return }
                items = found
                exhausted = found.count < 10
                selection = found.first?.id
                message = found.isEmpty ? "No GIFs found." : nil
            } catch {
                message = error.localizedDescription
            }
            loading = false
        }
    }

    /// Fetches the next page when the end of the grid scrolls into view.
    private func loadMore() {
        guard !loadingMore, !exhausted, !items.isEmpty, client.hasKey else { return }
        loadingMore = true
        let text = query, have = items.count
        Task {
            defer { loadingMore = false }
            guard let more = try? await client.search(text, offset: have), text == query else { return }
            let known = Set(items.map(\.id))
            let fresh = more.filter { !known.contains($0.id) }
            if fresh.isEmpty { exhausted = true } else { items += fresh }
        }
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard let index = items.firstIndex(where: { $0.id == selection }) else { return .ignored }
        let target = index + offset
        if items.indices.contains(target) { selection = items[target].id }
        return .handled
    }

    private func choose(_ item: GifItem) {
        dismiss()
        // The launcher leaves first, so the paste lands in the app that was in front.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            MainActor.assumeIsolated { GifInsertion.insert(item) }
        }
    }
}

extension LauncherTool {
    @MainActor static let gifs = LauncherTool(
        id: "gifs", title: "GIFs", summary: "Search GIPHY and drop a GIF into the app you're typing in",
        symbol: "photo.stack", tint: .pink, keywords: ["gif", "gifs", "giphy", "meme", "reaction"],
        screen: { dismiss in AnyView(GifScreen(dismiss: dismiss)) },
        options: { AnyView(GifOptions()) }
    )
}

struct GifOptions: View {
    @AppStorage(GiphyClient.autocompleteKey) private var autocomplete = false
    @AppStorage(GiphyClient.ratingKey) private var rating = "pg"
    @State private var client = GiphyClient.shared
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        Section {
            if client.hasKey {
                LabeledContent("API key") {
                    HStack {
                        Label("Saved in the Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                        Button("Remove") { try? client.setKey(nil); autocomplete = false; TypingAssist.shared.sync() }
                            .accessibilityIdentifier("gif-key-remove")
                    }
                }
            } else {
                HStack {
                    SecureField("GIPHY API key", text: $key)
                        .accessibilityIdentifier("gif-key-field")
                    Button("Save") {
                        do { try client.setKey(key); key = ""; problem = nil } catch { problem = "Couldn't save to the Keychain." }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("gif-key-save")
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            Link("Create a free GIPHY API key", destination: URL(string: "https://developers.giphy.com/")!)
            Picker("Content rating", selection: $rating) {
                ForEach(GiphyClient.ratings, id: \.value) { Text($0.title).tag($0.value) }
            }
        } header: { Text("GIPHY") } footer: {
            Text("The key is stored in the macOS Keychain and used only to search GIPHY from this Mac. Searches send what you type to GIPHY.")
        }

        Section {
            Toggle("Autocomplete GIFs anywhere", isOn: $autocomplete)
                .disabled(!client.hasKey)
                .onChange(of: autocomplete) { _, _ in TypingAssist.shared.sync() }
                .accessibilityIdentifier("gif-autocomplete")
        } header: { Text("In any text field") } footer: {
            Text("Type ; followed by a search, such as ;funny or ;cat. Matching GIFs appear next to the cursor: ← → to choose, Return or Tab to insert, Esc to dismiss. It starts only at the beginning of a word, after two letters, and never in password fields. Snippet keywords that start with ; win over it.")
        }
    }
}
