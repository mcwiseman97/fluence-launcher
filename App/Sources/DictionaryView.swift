import AppKit
import FluenceApps
import SwiftUI

/// A definition, shown inside the launcher's own navigation stack.
struct DictionaryView: View {
    let word: String
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var entry: DictionaryEntry?
    @State private var loaded = false


    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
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

                Label("Dictionary", systemImage: "character.book.closed")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 48)
                    .themedControl(.capsule, interactive: false)
            }

            if let entry {
                ScrollView {
                    EntryContent(entry: entry, word: word)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            } else if loaded {
                ContentUnavailableView("No Definition", systemImage: "book.closed",
                                       description: Text("The Dictionary has no entry for “\(word)”."))
                    .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }

            HStack(spacing: 16) {
                Text("Source: macOS Dictionary")
                Spacer()
                Label("Copy", systemImage: "return")
                Label("Actions", systemImage: "command")
                    .labelStyle(DictionaryShortcutStyle(key: "K"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .task {
            entry = DictionaryLookup.entry(for: word)
            loaded = true
        }
        // Return copies the definition and ⌘K opens the actions menu. They are
        // buttons (not key handlers) so they win over the menu bar's shortcuts,
        // and are disabled while the actions menu owns the keyboard.
        .background {
            Group {
                Button("Copy Definition", action: copy)
                    .keyboardShortcut(.return, modifiers: [])
                Button("Actions") { navigation.actionsTarget = .define(word, fromDictionary: true) }
                    .keyboardShortcut("k", modifiers: .command)
            }
            .disabled(navigation.hasOverlay)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func copy() {
        guard let entry else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.plainText, forType: .string)
        dismiss()
    }
}

struct EntryContent: View {
    let entry: DictionaryEntry
    let word: String

    /// "serendipity ser·en·dip·i·ty" -> ("serendipity", "ser·en·dip·i·ty")
    private var headwordParts: (title: String, syllables: String?) {
        guard let space = entry.headword.firstIndex(of: " ") else { return (entry.headword, nil) }
        return (String(entry.headword[..<space]), String(entry.headword[entry.headword.index(after: space)...]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(headwordParts.title)
                    .font(.system(size: 34, weight: .semibold))
                    .accessibilityIdentifier("dictionary-headword")
                if headwordParts.syllables != nil || entry.pronunciation != nil {
                    HStack(spacing: 8) {
                        if let syllables = headwordParts.syllables { Text(syllables) }
                        if let pronunciation = entry.pronunciation { Text("/\(pronunciation)/") }
                    }
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("dictionary-pronunciation")
                }
            }

            if entry.sections.isEmpty {
                Text(entry.raw)
                    .font(.body)
                    .textSelection(.enabled)
            }

            ForEach(Array(entry.sections.prefix(3).enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 10) {
                    PartOfSpeechChip(name: section.partOfSpeech)
                    ForEach(Array(section.senses.prefix(6).enumerated()), id: \.offset) { index, sense in
                        SenseRow(number: index + 1, sense: sense)
                    }
                }
            }

            if let origin = entry.origin {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Origin")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(origin)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("dictionary-origin")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PartOfSpeechChip: View {
    let name: String

    private var tint: Color {
        switch name {
        case "noun": .blue
        case "verb": .green
        case "adjective": .orange
        case "adverb": .purple
        case "": .gray
        default: .pink
        }
    }

    var body: some View {
        if !name.isEmpty {
            Text(name)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .glassEffect(.regular.tint(tint.opacity(0.45)), in: .capsule)
                .accessibilityIdentifier("dictionary-pos")
        }
    }
}

private struct SenseRow: View {
    let number: Int
    let sense: DictionarySense

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.quaternary, in: .circle)
            VStack(alignment: .leading, spacing: 4) {
                Text(sense.text)
                    .font(.body)
                    .accessibilityIdentifier("dictionary-sense")
                ForEach(Array(sense.examples.prefix(2).enumerated()), id: \.offset) { _, example in
                    Text(example)
                        .font(.callout.italic())
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(sense.subsenses.prefix(2).enumerated()), id: \.offset) { _, sub in
                    Text("\u{2022} " + sub.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DictionaryShortcutStyle: LabelStyle {
    let key: String

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            Text(key)
            configuration.title
        }
    }
}
