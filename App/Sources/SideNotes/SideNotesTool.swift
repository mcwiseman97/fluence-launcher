import FluenceTools
import SwiftUI

extension LauncherTool {
    @MainActor static let sideNotes = LauncherTool(
        id: "side-notes", title: "Side Notes", summary: "Notes that slide out from the edge of the screen",
        symbol: "sidebar.right", tint: .yellow, keywords: ["sidenotes", "sticky notes", "side panel", "scratchpad"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { SideNotesController.shared.toggle() },
        options: { AnyView(SideNotesSettings()) }
    )

    @MainActor static let sideNoteNew = LauncherTool(
        id: "side-note-new", title: "New Side Note", summary: "Open the side panel on a new note",
        symbol: "note.text.badge.plus", tint: .yellow, keywords: ["add side note", "quick side note"],
        hasSettingsPage: false,
        requires: "side-notes",
        screen: { _ in AnyView(EmptyView()) },
        directAction: { SideNotesController.shared.showThen { SideNotesActions.newNote() } }
    )

    @MainActor static let sideNoteClipboard = LauncherTool(
        id: "side-note-clipboard", title: "Side Note from Clipboard", summary: "Keep what you copied as a side note",
        symbol: "doc.on.clipboard", tint: .yellow, keywords: ["paste side note", "clipboard note"],
        hasSettingsPage: false,
        requires: "side-notes",
        screen: { _ in AnyView(EmptyView()) },
        directAction: { SideNotesController.shared.showThen { SideNotesActions.newFromClipboard() } }
    )

    @MainActor static let sideNoteSearch = LauncherTool(
        id: "side-note-search", title: "Search Side Notes", summary: "Find a side note and open or copy it",
        symbol: "text.magnifyingglass", tint: .yellow, keywords: ["find side note", "side notes search"],
        hasSettingsPage: false,
        requires: "side-notes",
        screen: { dismiss in AnyView(SideNotesSearchScreen(dismiss: dismiss)) }
    )
}

/// The launcher's way into the notes: type, then Return to open the note at the side, or ⌘Return to copy it (a note
/// used as a snippet).
struct SideNotesSearchScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: UUID?

    var body: some View {
        let store = SideNotesStore.shared
        let notes = store.library.search(query)
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search side notes", text: $query)
                    .focused($focused)
                    .onSubmit { open() }
                    .onKeyPress(.downArrow) { move(1, in: notes) }
                    .onKeyPress(.upArrow) { move(-1, in: notes) }
                    .onKeyPress(keys: [.return]) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        copy()
                        return .handled
                    }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(notes) { note in
                            Button { selection = note.id; open() } label: {
                                LauncherRow(icon: .symbol("note.text"), title: note.title,
                                            subtitle: store.library.folder(note.folderID)?.name ?? "",
                                            isSelected: note.id == selection, isFavorite: note.pinned)
                            }
                            .buttonStyle(.plain)
                            .id(note.id)
                        }
                    }
                }
                .scrollIndicators(.never)
                .overlay { if notes.isEmpty { Text(query.isEmpty ? "No side notes yet" : "No matches").foregroundStyle(.secondary) } }
                .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
            HStack(spacing: 16) {
                Spacer()
                Label("Open", systemImage: "return").labelStyle(ShortcutLabelStyle(key: "↩"))
                Label("Copy", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "⌘↩"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: notes.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }

    private func move(_ step: Int, in notes: [SideNote]) -> KeyPress.Result {
        guard !notes.isEmpty else { return .ignored }
        let current = notes.firstIndex { $0.id == selection } ?? 0
        selection = notes[min(max(current + step, 0), notes.count - 1)].id
        return .handled
    }

    private func open() {
        guard let selection else { return }
        dismiss()
        SideNotesController.shared.showThen { SideNotesActions.show(selection) }
    }

    private func copy() {
        guard let selection, let note = SideNotesStore.shared.library.note(selection) else { return }
        SideNotesExport.copy(note.text)
        dismiss()
    }
}
