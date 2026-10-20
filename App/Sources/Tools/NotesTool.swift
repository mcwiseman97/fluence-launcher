import FluenceData
import FluenceTools
import SwiftData
import SwiftUI

/// Quick Notes: a list on the left, an editor on the right, autosaved as you type.
struct NotesView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.modelContext) private var context
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    enum Field { case search }
    @FocusState private var focus: Field?
    /// Bumped to ask the editor to take the keyboard. A token rather than FocusState,
    /// which forgets a value when no SwiftUI view carries it.
    @State private var editorFocusToken = 0
    @State private var query = ""
    @State private var selection: UUID?

    private var visible: [Note] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let matches = needle.isEmpty ? notes : notes.filter { $0.body.localizedCaseInsensitiveContains(needle) }
        return matches.filter(\.isPinned) + matches.filter { !$0.isPinned }
    }

    var body: some View {
        let items = visible
        let selected = items.first { $0.id == selection }

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search notes", text: $query)
                    .focused($focus, equals: .search)
                    .onSubmit { if selected != nil { editorFocusToken += 1 } else { newNote() } }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                Button(action: newNote) {
                    Image(systemName: "square.and.pencil").font(.title3).frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .themedControl(.circle)
                .accessibilityLabel("New note")
                .accessibilityIdentifier("notes-new")
            }

            HStack(alignment: .top, spacing: 12) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(items) { note in
                                Button { selection = note.id } label: {
                                    LauncherRow(
                                        icon: .symbol("note.text"), title: note.title,
                                        subtitle: note.updatedAt.formatted(.relative(presentation: .named)),
                                        isSelected: note.id == selection, isFavorite: note.isPinned
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(note.title)
                                .accessibilityAddTraits(note.id == selection ? .isSelected : [])
                                .accessibilityIdentifier("note:" + note.id.uuidString)
                                .id(note.id)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                    .overlay { if items.isEmpty { Text(query.isEmpty ? "No notes yet" : "No matches").foregroundStyle(.secondary) } }
                }
                .frame(width: 250)

                Group {
                    if let selected {
                        NoteEditor(note: selected, focusToken: editorFocusToken)
                    } else {
                        Text("Create a note with ⌘N").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .themedCard(radius: 18)
            }
            .frame(maxHeight: .infinity)
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if let note = selected {
                    let stats = TextStats(note.body)
                    Text(stats.summary + (stats.words > 0 ? " · \(stats.readingMinutes) min read" : ""))
                        .accessibilityIdentifier("note-stats")
                    Text("Edited " + note.updatedAt.formatted(.relative(presentation: .named)))
                        .accessibilityIdentifier("note-edited")
                } else {
                    Text("Saved automatically")
                }
                Spacer()
                Label("New", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "N"))
                Label("Pin", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "P"))
                Label("Delete", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "⌫"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focus = .search }
        .onDisappear { try? context.save() }
        .onChange(of: navigation.focusRequest) { focus = .search }
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .background {
            Group {
                Button("New Note", action: newNote).keyboardShortcut("n", modifiers: .command)
                Button("Find") { focus = .search }.keyboardShortcut("f", modifiers: .command)
                Button("Pin") { if let n = current { n.isPinned.toggle() } }.keyboardShortcut("p", modifiers: .command)
                Button("Delete") { askToDelete() }.keyboardShortcut(.delete, modifiers: .command)
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    private var current: Note? { visible.first { $0.id == selection } }

    private func newNote() {
        let note = Note(body: "")
        context.insert(note)
        query = ""
        selection = note.id
        // The editor is a new view for the new item, so focus has to be asked for again.
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            editorFocusToken += 1
        }
    }

    private func askToDelete() {
        guard let note = current else { return }
        navigation.confirmation = PendingConfirmation(
            title: "Delete \u{201C}\(note.title)\u{201D}?",
            message: "This can't be undone.",
            confirmTitle: "Delete Note",
            action: { deleteSelected() }
        )
    }

    private func deleteSelected() {
        guard let note = current else { return }
        selection = nil
        context.delete(note)
        try? context.save()
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        let ids = visible.map(\.id)
        guard let index = ids.firstIndex(where: { $0 == selection }) else { return .ignored }
        selection = ids[min(max(index + offset, 0), ids.count - 1)]
        return .handled
    }
}

struct NoteEditor: View {
    @Bindable var note: Note
    var focusToken: Int

    var body: some View {
        // The answers are drawn inside the editor; this is their accessible twin.
        let answers = SmartNote.analyze(note.body).enumerated()
            .compactMap { index, line in line.result.map { "line \(index + 1) \($0)" } }.joined(separator: "; ")
        SmartNoteEditor(text: Binding(get: { note.body }, set: { note.update(body: $0) }), focusToken: focusToken)
            .padding(6)
            .overlay(alignment: .topLeading) {
                Text(answers).opacity(0).frame(width: 1, height: 1)
                    .accessibilityLabel("Computed results")
                    .accessibilityValue(answers)
                    .accessibilityIdentifier("note-results")
            }
    }
}

extension LauncherTool {
    @MainActor static let notes = LauncherTool(
        id: "notes", title: "Quick Notes", summary: "Jot things down in a notes space of their own",
        symbol: "note.text", tint: .yellow, keywords: ["note", "notes", "quick note", "scratchpad", "memo", "jot", "write"],
        screen: { dismiss in AnyView(NotesView(dismiss: dismiss)) },
        options: { AnyView(NotesOptions()) }
    )
}

struct NotesOptions: View {
    @AppStorage(SmartTextView.fontSizeKey) private var fontSize = 14.0
    @AppStorage(SmartTextView.letteringKey) private var letteringHex = ""

    private var letteringColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: NoteLettering.parse(letteringHex) ?? .noteAccent) },
            set: { if let hex = NoteLettering.hex($0) { letteringHex = hex } }
        )
    }

    var body: some View {
        Section {
            Picker("Text size", selection: $fontSize) {
                Text("Small").tag(12.0)
                Text("Default").tag(14.0)
                Text("Large").tag(16.0)
                Text("Extra large").tag(18.0)
            }
            .accessibilityIdentifier("note-font-size")
            LabeledContent("Lettering color") {
                HStack(spacing: 8) {
                    ColorPicker("Lettering color", selection: letteringColor, supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityIdentifier("note-lettering-color")
                    Button("Reset") { letteringHex = "" }
                        .disabled(NoteLettering.parse(letteringHex) == nil)
                        .accessibilityIdentifier("note-lettering-reset")
                }
            }
        } header: { Text("Editor") } footer: {
            Text("Text size applies the next time a note is opened. Lettering color is used for math results and note titles, and updates right away.")
        }

        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("**math** — each line below is worked out (20% of 150, 5 km to mi, x = 4 then x * 3)")
                Text("**sum**, **average**, **min**, **max**, **count**, **median** — the numbers below are totalled on that line")
                Text("**list** — every new line starts with a bullet; Return on an empty bullet or Backspace removes it")
                Text("**to do** — every new line is a checkbox; click it or press ⌘Return to check it off")
                Text("A blank line ends the block.")
            }
            .font(.callout)
        } header: { Text("Smart lines") }

        Section {
            Text("Notes are saved on this Mac as you type. They use the same SwiftData store as clipboard history and snippets, set up so iCloud sync can be switched on later.")
                .foregroundStyle(.secondary)
        } header: { Text("Storage") }
    }
}
