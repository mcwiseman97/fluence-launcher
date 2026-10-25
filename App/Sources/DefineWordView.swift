import AppKit
import FluenceApps
import SwiftUI

/// "Define Word": its own search field, with the definition shown live below.
struct DefineWordView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var entry: DictionaryEntry?
    @State private var notFound = false

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Define a word", text: $query)
                    .focused($focused)
                    .onSubmit(copy)
                    .onKeyPress(characters: ["k"], phases: .down) { press in
                        guard press.modifiers == .command, let entry else { return .ignored }
                        navigation.actionsTarget = .define(wordForActions(entry), fromDictionary: true)
                        return .handled
                    }
            }

            ZStack(alignment: .top) {
                if let entry {
                    ScrollViewReader { proxy in
                        ScrollView {
                            EntryContent(entry: entry, word: trimmed)
                                .padding(.horizontal, 6)
                                .padding(.bottom, 8)
                                .id("top")
                        }
                        .scrollIndicators(.never)
                        .onChange(of: entry.headword) { proxy.scrollTo("top", anchor: .top) }
                    }
                    // While a half-typed word has no entry, keep the last one
                    // up (dimmed) instead of blanking the screen.
                    .opacity(notFound ? 0.35 : 1)
                }

                if entry == nil {
                    ContentUnavailableView(
                        trimmed.isEmpty ? "Define a Word" : "No Definition",
                        systemImage: "character.book.closed",
                        description: Text(trimmed.isEmpty ? "Type a word to see its definition." : "The Dictionary has no entry for “\(trimmed)”.")
                    )
                    .frame(maxHeight: .infinity)
                } else if notFound {
                    Text("No entry for “\(trimmed)”")
                        .font(.callout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .themedControl(.capsule, interactive: false)
                        .padding(.top, 4)
                }
            }
            .frame(maxHeight: .infinity)
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                Text("Source: macOS Dictionary")
                Spacer()
                Label("Copy", systemImage: "return")
                Label("Actions", systemImage: "command")
                    .labelStyle(ShortcutLabelStyle(key: "K"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: navigation.actionsTarget == nil) { _, closed in if closed { focused = true } }
        .onChange(of: query) { _, text in lookUp(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Looked up synchronously: the Dictionary answers in a few milliseconds
    /// and results are cached, so each keystroke lands in a single render.
    private func lookUp(_ word: String) {
        guard !word.isEmpty else {
            entry = nil
            notFound = false
            return
        }
        if let found = DictionaryLookup.entry(for: word) {
            entry = found
            notFound = false
        } else {
            notFound = true
            if entry == nil { notFound = false }
        }
    }

    private func wordForActions(_ entry: DictionaryEntry) -> String {
        entry.headword.split(separator: " ").first.map(String.init) ?? trimmed
    }

    private func copy() {
        guard let entry, !notFound else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.plainText, forType: .string)
        dismiss()
    }
}

/// The circular back button used by the mode screens.
struct BackButton: View {
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        Button {
            navigation.path.removeLast()
        } label: {
            Image(systemName: "chevron.left")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .themedControl(.circle)
        .accessibilityLabel("Back")
    }
}

extension LauncherTool {
    @MainActor static let defineWord = LauncherTool(
        id: "define-word", title: "Define Word", summary: "Look up any word in the Dictionary",
        symbol: "character.book.closed", tint: .brown, keywords: ["define", "dictionary", "look up word", "meaning"],
        screen: { dismiss in AnyView(DefineWordView(dismiss: dismiss)) }
    )
}
