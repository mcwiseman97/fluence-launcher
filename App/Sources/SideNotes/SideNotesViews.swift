import AppKit
import FluenceTools
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What the panel is doing right now (nothing here is saved).
@MainActor
@Observable
final class SideNotesUI {
    static let shared = SideNotesUI()

    struct Ask: Identifiable {
        let id = UUID()
        var title: String
        var message = ""
        var field: String?
        var confirm: String
        var destructive = false
        var action: (String) -> Void
    }

    var searching = false
    var query = ""
    var focused: UUID?
    /// The note that should take the keyboard, and a counter so asking again works.
    var focusRequest: (id: UUID, token: Int)?
    var scrollTarget: UUID?
    var searchFocusToken = 0
    var toast: String?
    var ask: Ask?
    var showingTrash = false
    var dragging: UUID?
    var draggingFolder: UUID?

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var editors: [UUID: Weak] = [:]
    @ObservationIgnored private var token = 0
    private struct Weak { weak var view: SideNoteTextView? }

    func register(_ view: SideNoteTextView, for id: UUID) { editors[id] = Weak(view: view) }
    func editor(_ id: UUID) -> SideNoteTextView? { editors[id]?.view }

    func focus(_ id: UUID) {
        token += 1
        focusRequest = (id, token)
        scrollTarget = id
    }

    func flash(_ text: String) {
        toast = text
        toastTask?.cancel()
        // Long enough to reach Undo after a delete.
        let seconds = text == "Moved to Recently Deleted" ? 7.0 : 2.5
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func reset() {
        searching = false
        query = ""
        ask = nil
        showingTrash = false
        dragging = nil
        draggingFolder = nil
        toast = nil
        editors = [:]
        focusRequest = nil
    }
}

/// Everything you can do to the panel as a whole.
@MainActor
enum SideNotesActions {
    static var store: SideNotesStore { .shared }
    static var settings: SideNotesSettingsStore { .shared }
    static var ui: SideNotesUI { .shared }

    /// The folder on screen; nil shows every note.
    static var folder: UUID? {
        get { settings.config.lastFolder.flatMap { store.library.folder($0)?.id } }
        set { settings.config.lastFolder = newValue }
    }

    @discardableResult
    static func newNote(_ text: String = "") -> UUID {
        ui.searching = false
        ui.query = ""
        ui.showingTrash = false
        let id = store.newNote(text, in: folder)
        ui.focus(id)
        return id
    }

    static func newFromClipboard() {
        let ids = store.addNotes(from: .general, in: folder)
        guard let first = ids.last else { ui.flash("The clipboard is empty"); return }
        ui.showingTrash = false
        ui.scrollTarget = first
        ui.flash("Added from the clipboard")
    }

    static func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.text, .plainText] + SideNotesStore.textExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Each text file becomes a note."
        panel.prompt = "Import"
        SideNotesController.shared.runModal {
            guard panel.runModal() == .OK else { return }
            let board = NSPasteboard(name: NSPasteboard.Name("fluence.sidenotes.import"))
            board.clearContents()
            board.writeObjects(panel.urls as [NSURL])
            let count = store.addNotes(from: board, in: folder).count
            board.releaseGlobally()
            ui.flash("Imported \(count) note\(count == 1 ? "" : "s")")
        }
    }

    static func show(_ id: UUID) {
        guard let note = store.library.note(id) else { return }
        if folder != nil, folder != note.folderID { folder = note.folderID }
        ui.searching = false
        ui.query = ""
        ui.showingTrash = false
        if note.folded { store.setFolded(id, false) }
        ui.focus(id)
    }

    static func newFolder(moving note: UUID? = nil) {
        ui.ask = .init(title: "New folder", field: "", confirm: "Create") { name in
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let id = store.newFolder(name)
            if let note { store.move(note, toFolder: id) }
            folder = id
        }
    }

    static func delete(_ id: UUID) {
        store.delete(id)
        if store.lastDeleted == id { ui.flash("Moved to Recently Deleted") }
    }

    static func startSearch() {
        ui.showingTrash = false
        ui.searching = true
        ui.searchFocusToken += 1
    }

    static func endSearch() {
        ui.searching = false
        ui.query = ""
    }

    static func switchFolder(_ number: Int) {
        let folders = store.library.sortedFolders
        if number == 0 { folder = nil } else if folders.indices.contains(number - 1) { folder = folders[number - 1].id }
    }

    /// ⇧⌘M: the folders to move the note being typed in to.
    static func showMoveMenu() {
        guard let id = ui.focused, let note = store.library.note(id), let view = ui.editor(id) else {
            ui.flash("Click in a note first")
            return
        }
        let menu = NSMenu()
        for folder in store.library.sortedFolders where folder.id != note.folderID {
            menu.addItem(SideMenuItem(title: folder.name, image: folder.color.dotImage) {
                store.move(id, toFolder: folder.id)
                ui.flash("Moved to \(folder.name)")
            })
        }
        if menu.items.isEmpty { ui.flash("There is only one folder"); return }
        menu.popUp(positioning: nil, at: NSPoint(x: 12, y: view.visibleRect.minY + 12), in: view)
    }
}

/// Marks a drag as one of our own notes or folders, so it is never confused with text or files from outside.
enum SideDragType {
    static let note = UTType(exportedAs: "com.mcwiseman.fluence.sidenote")
    static let folder = UTType(exportedAs: "com.mcwiseman.fluence.sidefolder")

    static func provider(_ type: UTType, text: String) -> NSItemProvider {
        let provider = NSItemProvider(object: text as NSString)
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }
}

// MARK: - Panel

struct SideNotesPanelView: View {
    @State private var store = SideNotesStore.shared
    @State private var settings = SideNotesSettingsStore.shared
    @State private var ui = SideNotesUI.shared
    @FocusState private var searchFocused: Bool
    @State private var dropTargeted = false
    @State private var widthAtDragStart: Double?
    @Environment(\.colorScheme) private var scheme

    private var theme: SideTheme { .resolve(settings.config) }
    private var folderID: UUID? { SideNotesActions.folder }

    private var visible: [SideNote] {
        ui.searching && !ui.query.isEmpty ? store.library.search(ui.query) : store.library.notes(in: folderID)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 10) {
            header
            if ui.searching { searchField }
            else if !ui.showingTrash { folderStrip }
            if ui.showingTrash { trashList } else { noteList }
            footer
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Color(nsColor: theme.text))
        .tint(Color(nsColor: theme.accent))
        .background {
            if theme.glass {
                // A light wash keeps words readable over busy windows without losing the glass.
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(scheme == .dark ? 0.35 : 0.7))
            } else {
                shape.fill(Color(nsColor: theme.background))
            }
        }
        .modifier(SideGlass(active: theme.glass, shape: shape))
        .overlay { shape.strokeBorder(Color(nsColor: theme.text).opacity(dropTargeted ? 0 : 0.1), lineWidth: 1) }
        .overlay { if dropTargeted { shape.strokeBorder(Color(nsColor: theme.accent), style: StrokeStyle(lineWidth: 2, dash: [7, 5])) } }
        .clipShape(shape)
        .overlay(alignment: settings.config.edge == .right ? .leading : .trailing) { resizeHandle }
        .overlay { if let ask = ui.ask { SideAskView(ask: ask, theme: theme).id(ask.id) } }
        .onDrop(of: [.fileURL, .url, .plainText, .png, .tiff], delegate: SidePanelDrop(targeted: $dropTargeted))
        .onChange(of: ui.searchFocusToken) { searchFocused = true }
        .onChange(of: store.problem) { _, problem in
            if let problem { ui.flash(problem); store.problem = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidenotes-panel")
    }

    // MARK: Header

    private var title: String {
        if ui.showingTrash { return "Recently Deleted" }
        if ui.searching { return "Search" }
        return folderID.flatMap { store.library.folder($0)?.name } ?? "All Notes"
    }

    private var header: some View {
        HStack(spacing: 4) {
            if ui.showingTrash {
                SideIconButton(symbol: "chevron.left", help: "Back to notes") { ui.showingTrash = false }
            }
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .lineLimit(1)
                .accessibilityIdentifier("sidenotes-title")
            Spacer(minLength: 4)
            SideIconButton(symbol: "magnifyingglass", help: "Search (⌘F)", active: ui.searching) {
                ui.searching ? SideNotesActions.endSearch() : SideNotesActions.startSearch()
            }
            SideIconButton(symbol: "plus", help: "New note (⌘N)") { SideNotesActions.newNote() }
                .accessibilityIdentifier("sidenotes-new")
            SideIconButton(symbol: settings.config.keepOpen ? "pin.fill" : "pin", help: settings.config.keepOpen ? "Stays open. Click to let it close" : "Keep open", active: settings.config.keepOpen) {
                settings.config.keepOpen.toggle()
            }
            .accessibilityIdentifier("sidenotes-keepopen")
            SideMenuButton(symbol: "ellipsis", help: "More", menu: panelMenu)
                .accessibilityIdentifier("sidenotes-more")
        }
        .frame(height: 28)
    }

    private func panelMenu() -> NSMenu {
        let menu = NSMenu()
        let folder = folderID
        menu.addItem(SideMenuItem(title: "New Note from Clipboard  ⌥⌘V") { SideNotesActions.newFromClipboard() })
        menu.addItem(SideMenuItem(title: "New Folder…") { SideNotesActions.newFolder() })
        menu.addItem(SideMenuItem(title: "Import Text Files…") { SideNotesActions.importFiles() })
        menu.addItem(.separator())
        menu.addItem(SideMenuItem(title: "Fold All Notes") { store.foldAll(true, in: folder) })
        menu.addItem(SideMenuItem(title: "Unfold All Notes") { store.foldAll(false, in: folder) })
        menu.addItem(SideMenuItem(title: "Export These Notes…") { SideNotesExport.exportFolder(store.library.notes(in: folder), name: title) })
        menu.addItem(SideMenuItem(title: "Recently Deleted") { ui.searching = false; ui.showingTrash = true })
        menu.addItem(.separator())
        for edge in SideEdge.allCases {
            let item = SideMenuItem(title: "Show on the \(edge.title)") { settings.config.edge = edge }
            item.state = settings.config.edge == edge ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(SideMenuItem(title: "Side Notes Settings…") { SideNotesController.shared.openSettings() })
        return menu
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(nsColor: theme.secondary))
            TextField("Search all notes", text: Binding(get: { ui.query }, set: { ui.query = $0 }))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { if let first = visible.first { SideNotesActions.show(first.id) } }
                .onExitCommand { SideNotesActions.endSearch() }
                .accessibilityIdentifier("sidenotes-search")
            if !ui.query.isEmpty {
                Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(nsColor: theme.secondary))
                    .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color(nsColor: theme.text).opacity(0.08), in: Capsule())
        .onAppear { searchFocused = true }
    }

    // MARK: Folders

    private var folderStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                chip(nil, name: "All", color: .none, pinned: false)
                ForEach(store.library.sortedFolders) { folder in
                    chip(folder.id, name: folder.name, color: folder.color, pinned: folder.pinned)
                        .onDrag {
                            ui.draggingFolder = folder.id
                            return SideDragType.provider(SideDragType.folder, text: folder.name)
                        }
                }
                Button { SideNotesActions.newFolder() } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 11)).frame(width: 28, height: 24).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(nsColor: theme.secondary))
                .help("New folder")
                .accessibilityLabel("New folder")
                .accessibilityIdentifier("sidenotes-newfolder")
            }
        }
        .scrollIndicators(.never)
        .frame(height: 24)
    }

    private func chip(_ id: UUID?, name: String, color: SideColor, pinned: Bool) -> some View {
        let selected = folderID == id
        return Button { SideNotesActions.folder = id } label: {
            HStack(spacing: 5) {
                if let tint = color.color { Circle().fill(tint).frame(width: 7, height: 7) }
                if pinned { Image(systemName: "pin.fill").font(.system(size: 8)) }
                Text(name).font(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color(nsColor: selected ? theme.accent : theme.text).opacity(selected ? 0.22 : 0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sidefolder:" + name)
        .contextMenu { if let id { folderMenu(id) } }
        .onDrop(of: [SideDragType.note, SideDragType.folder, .plainText, .fileURL], delegate: SideFolderDrop(folder: id))
    }

    @ViewBuilder
    private func folderMenu(_ id: UUID) -> some View {
        if let folder = store.library.folder(id) {
            Button("Rename…") {
                ui.ask = .init(title: "Rename folder", field: folder.name, confirm: "Rename") { name in
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { store.updateFolder(id) { $0.name = String(trimmed.prefix(60)) } }
                }
            }
            Menu("Color") {
                ForEach(SideColor.allCases, id: \.self) { color in
                    Button { store.updateFolder(id) { $0.color = color } } label: {
                        Label { Text(color.title) } icon: { Image(nsImage: color.dotImage) }
                    }
                }
            }
            Button(folder.pinned ? "Unpin Folder" : "Pin Folder") { store.updateFolder(id) { $0.pinned.toggle() } }
            Button("Copy Folder Link") { SideNotesExport.copy("fluence://sidefolder/\(id.uuidString)"); ui.flash("Folder link copied") }
            Button("Export Folder…") { SideNotesExport.exportFolder(store.library.notes(in: id), name: folder.name) }
            Divider()
            Button("Delete Folder…", role: .destructive) {
                let count = store.library.notes(in: id).count
                ui.ask = .init(title: "Delete “\(folder.name)”?",
                               message: count == 0 ? "The folder is empty." : "Its \(count) note\(count == 1 ? "" : "s") will move to Recently Deleted.",
                               confirm: "Delete", destructive: true) { _ in
                    store.deleteFolder(id)
                    SideNotesActions.folder = nil
                }
            }
            .disabled(store.library.folders.count < 2)
        }
    }

    // MARK: Notes

    private var noteList: some View {
        let notes = visible
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(notes) { note in
                        SideNoteCard(note: note, theme: theme, config: settings.config, query: ui.searching ? ui.query : "",
                                     assets: store.disk, showsFolder: ui.searching || folderID == nil)
                            .id(note.id)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
            .onChange(of: ui.scrollTarget, initial: true) { _, target in
                guard let target else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target) }
                    ui.scrollTarget = nil
                }
            }
            .overlay {
                if notes.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: ui.searching ? "magnifyingglass" : "note.text.badge.plus").font(.system(size: 28, weight: .light))
                        Text(ui.searching ? "No notes match" : "No notes here yet").font(.system(size: 13, weight: .medium))
                        if !ui.searching {
                            Text("Press ⌘N, or drop text, links, pictures or files.")
                                .font(.system(size: 11)).multilineTextAlignment(.center)
                            Button("New Note") { SideNotesActions.newNote() }.buttonStyle(.glass)
                        }
                    }
                    .foregroundStyle(Color(nsColor: theme.secondary))
                    .padding(20)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var trashList: some View {
        SideTrashList(theme: theme)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if let toast = ui.toast {
                Text(toast).lineLimit(1)
                if toast == "Moved to Recently Deleted", let id = store.lastDeleted {
                    Button("Undo") { store.restore(id); ui.toast = nil; ui.scrollTarget = id }
                        .buttonStyle(.plain)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(nsColor: theme.accent))
                        .accessibilityIdentifier("sidenotes-undo")
                }
            } else if !ui.showingTrash {
                let count = visible.count
                Text("\(count) note\(count == 1 ? "" : "s")")
            }
            Spacer()
            if SideNotesStore.usesICloud { Image(systemName: "icloud").help("Kept in iCloud Drive") }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color(nsColor: theme.secondary))
        .frame(height: 16)
        .padding(.horizontal, 4)
    }

    private var resizeHandle: some View {
        Color.clear
            .frame(width: 7)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: settings.config.edge == .right ? .leading : .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in
                        let start = widthAtDragStart ?? settings.config.width
                        if widthAtDragStart == nil { widthAtDragStart = start; SideNotesController.shared.beginResize() }
                        SideNotesController.shared.resize(from: start)
                    }
                    .onEnded { _ in widthAtDragStart = nil }
            )
            .accessibilityHidden(true)
    }
}

private struct SideGlass: ViewModifier {
    let active: Bool
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if active { content.glassEffect(.regular, in: shape) } else { content }
    }
}

struct SideIconButton: View {
    let symbol: String
    let help: String
    var active = false
    var size: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .medium))
                .frame(width: size, height: size)
                .background(Color.primary.opacity(hovering ? 0.1 : 0), in: Circle())
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.75)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A round button that opens an AppKit menu: it works in a panel that never activates the app.
struct SideMenuButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 28
    let menu: () -> NSMenu
    @State private var anchor = Anchor()

    final class Anchor { weak var view: NSView? }
    private struct Probe: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView { let view = NSView(); anchor.view = view; return view }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }

    var body: some View {
        SideIconButton(symbol: symbol, help: help, size: size) {
            guard let view = anchor.view else { return }
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
        }
        .background(Probe(anchor: anchor))
    }
}

/// Naming and confirming happen inside the panel, so nothing else has to come forward.
private struct SideAskView: View {
    let ask: SideNotesUI.Ask
    let theme: SideTheme
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .onTapGesture { SideNotesUI.shared.ask = nil }
            VStack(alignment: .leading, spacing: 12) {
                Text(ask.title).font(.system(size: 14, weight: .semibold))
                if !ask.message.isEmpty { Text(ask.message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if ask.field != nil {
                    TextField("Name", text: $text)
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit(done)
                        .accessibilityIdentifier("sidenotes-ask-field")
                }
                HStack {
                    Spacer()
                    Button("Cancel") { SideNotesUI.shared.ask = nil }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                    Button(ask.confirm, action: done)
                        .buttonStyle(.glassProminent)
                        .tint(ask.destructive ? .red : Color(nsColor: theme.accent))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(maxWidth: 280)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .foregroundStyle(.primary)
            .padding(20)
        }
        .onAppear {
            text = ask.field ?? ""
            focused = true
        }
    }

    private func done() {
        SideNotesUI.shared.ask = nil
        ask.action(text)
    }
}

private struct SideTrashList: View {
    let theme: SideTheme
    @State private var items: [(note: SideNote, deleted: Date)] = []

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(items, id: \.note.id) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.note.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text("Deleted " + item.deleted.formatted(.relative(presentation: .named)))
                                .font(.system(size: 10.5)).foregroundStyle(Color(nsColor: theme.secondary))
                        }
                        Spacer(minLength: 4)
                        Button("Restore") {
                            SideNotesStore.shared.restore(item.note.id)
                            SideNotesUI.shared.toast = nil
                            load()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color(nsColor: theme.card), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Text(items.isEmpty ? "Nothing deleted." : "Deleted notes are kept for 30 days.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: theme.secondary))
                    .padding(.top, 8)
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .onAppear(perform: load)
    }

    private func load() { items = SideNotesStore.shared.disk.trashed() }
}

// MARK: - A note

struct SideNoteCard: View {
    let note: SideNote
    let theme: SideTheme
    let config: SideNotesConfig
    let query: String
    let assets: SideNotesDisk
    let showsFolder: Bool

    @State private var ui = SideNotesUI.shared
    @State private var hovering = false
    @State private var dropping = false

    private var store: SideNotesStore { .shared }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let focused = ui.focused == note.id
        VStack(alignment: .leading, spacing: 2) {
            header
            if !note.folded {
                SideNoteEditor(noteID: note.id, text: note.text,
                               style: SideEditorStyle(config: config, theme: theme, highlight: query),
                               assets: assets,
                               focusToken: ui.focusRequest?.id == note.id ? ui.focusRequest!.token : 0)
            }
        }
        .padding(.leading, config.colorStyle == .stripe && note.color != .none ? 14 : 11)
        .padding(.trailing, 9)
        .padding(.top, 3)
        .padding(.bottom, note.folded ? 3 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .leading) {
                shape.fill(Color(nsColor: theme.card))
                if config.colorStyle == .card, let tint = note.color.color { shape.fill(tint.opacity(0.24)) }
                if config.colorStyle == .stripe, let tint = note.color.color { Rectangle().fill(tint).frame(width: 4) }
            }
            .clipShape(shape)
        }
        .overlay { shape.strokeBorder(Color(nsColor: focused ? theme.accent : theme.text).opacity(focused ? 0.55 : 0.08), lineWidth: 1) }
        .overlay(alignment: .top) { if dropping { Capsule().fill(Color(nsColor: theme.accent)).frame(height: 3).offset(y: -5) } }
        .onHover { hovering = $0 }
        .contextMenu { Button("Copy Note") { SideNotesExport.copy(note.text) }; Button("Delete", role: .destructive) { SideNotesActions.delete(note.id) } }
        .onDrop(of: [SideDragType.note], delegate: SideCardDrop(note: note.id, targeted: $dropping))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidenote:" + note.id.uuidString)
    }

    private var header: some View {
        HStack(spacing: 5) {
            Button { store.setFolded(note.id, !note.folded) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(note.folded ? 0 : 90))
                    .frame(width: 14, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(nsColor: theme.secondary))
            .help(note.folded ? "Unfold" : "Fold")
            .accessibilityLabel(note.folded ? "Unfold note" : "Fold note")

            if config.colorStyle == .dot, let tint = note.color.color { Circle().fill(tint).frame(width: 8, height: 8) }
            if note.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Color(nsColor: theme.accent)) }

            Group {
                if note.folded {
                    Text(note.title).font(.system(size: 13, weight: .medium))
                } else if showsFolder, let folder = store.library.folder(note.folderID) {
                    Text(folder.name).font(.system(size: 10.5)).foregroundStyle(Color(nsColor: theme.secondary))
                } else {
                    Text(note.modified.formatted(.relative(presentation: .named)))
                        .font(.system(size: 10.5)).foregroundStyle(Color(nsColor: theme.secondary))
                        .opacity(hovering ? 1 : 0)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 2)

            let tasks = SideMarkdown.taskCounts(note.text)
            if tasks.total > 0 {
                Text("\(tasks.done)/\(tasks.total)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(nsColor: tasks.done == tasks.total ? theme.accent : theme.secondary))
                    .help("To-dos done")
            }
            HStack(spacing: 0) {
                SideMenuButton(symbol: "textformat", help: "Format", size: 20, menu: formatMenu)
                SideMenuButton(symbol: "gearshape", help: "Note options", size: 20, menu: noteMenu)
                    .accessibilityIdentifier("sidenote-options")
            }
            .opacity(hovering || ui.focused == note.id ? 1 : 0.001)
        }
        .frame(height: 20)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.setFolded(note.id, !note.folded) }
        // The header is the handle: drag it to reorder, onto a folder, or out to another app.
        .onDrag {
            ui.dragging = note.id
            return SideDragType.provider(SideDragType.note, text: note.text)
        }
    }

    private func formatMenu() -> NSMenu {
        let menu = NSMenu()
        let id = note.id
        func add(_ title: String, _ keys: String, _ command: SideNoteTextView.Command) {
            menu.addItem(SideMenuItem(title: keys.isEmpty ? title : "\(title)   \(keys)") {
                if note.folded { store.setFolded(id, false) }
                DispatchQueue.main.async {
                    guard let view = ui.editor(id) else { return }
                    view.window?.makeFirstResponder(view)
                    view.run(command)
                }
            })
        }
        add("Bold", "⌘B", .bold); add("Italic", "⌘I", .italic); add("Underline", "⌘U", .underline)
        add("Strikethrough", "⇧⌘X", .strike); add("Highlight", "⇧⌘H", .highlight); add("Code", "⌘E", .code); add("Link", "⌘K", .link)
        menu.addItem(.separator())
        add("Heading 1", "⌥⌘1", .heading(1)); add("Heading 2", "⌥⌘2", .heading(2)); add("Heading 3", "⌥⌘3", .heading(3))
        add("Bulleted List", "", .bullet); add("Numbered List", "", .numbered); add("To-Do List", "⇧⌘L", .task); add("Quote", "", .quote)
        add("Separator", "⇧⌘-", .separator)
        menu.addItem(.separator())
        add("Indent", "⌘]", .indent); add("Outdent", "⌘[", .outdent); add("Move Line Up", "⌃⌘↑", .moveUp); add("Move Line Down", "⌃⌘↓", .moveDown)
        menu.addItem(.separator())
        add("Clear Completed Tasks", "⇧⌥⌘T", .clearCompleted); add("Clear Formatting", "⌃⌥⌫", .clearFormatting)
        return menu
    }

    private func noteMenu() -> NSMenu {
        let menu = NSMenu()
        let note = note
        let store = store
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let child = NSMenu()
            items.forEach(child.addItem)
            parent.submenu = child
            menu.addItem(parent)
        }
        sub("Color", SideColor.allCases.map { color in
            let item = SideMenuItem(title: color.title, image: color.dotImage) { store.setColor(note.id, color) }
            item.state = note.color == color ? .on : .off
            return item
        })
        sub("Show Colors As", SideColorStyle.allCases.map { style in
            let item = SideMenuItem(title: style.title) { SideNotesSettingsStore.shared.config.colorStyle = style }
            item.state = config.colorStyle == style ? .on : .off
            return item
        })
        var folders: [NSMenuItem] = store.library.sortedFolders.map { folder in
            let item = SideMenuItem(title: folder.name, image: folder.color.dotImage) { store.move(note.id, toFolder: folder.id) }
            item.state = note.folderID == folder.id ? .on : .off
            return item
        }
        folders.append(.separator())
        folders.append(SideMenuItem(title: "New Folder…") { SideNotesActions.newFolder(moving: note.id) })
        sub("Move to Folder  ⇧⌘M", folders)
        menu.addItem(.separator())
        menu.addItem(SideMenuItem(title: note.pinned ? "Unpin" : "Pin to Top") { store.togglePin(note.id) })
        menu.addItem(SideMenuItem(title: note.folded ? "Unfold" : "Fold") { store.setFolded(note.id, !note.folded) })
        menu.addItem(SideMenuItem(title: "Duplicate") { if let copy = store.duplicate(note.id) { ui.scrollTarget = copy } })
        menu.addItem(.separator())
        menu.addItem(SideMenuItem(title: "Copy Text") { SideNotesExport.copy(note.text); ui.flash("Note copied") })
        menu.addItem(SideMenuItem(title: "Copy Link") { SideNotesExport.copy("fluence://sidenote/\(note.id.uuidString)"); ui.flash("Note link copied") })
        let share = SideMenuItem(title: "Share…") { SideNotesExport.share(note.id) }
        menu.addItem(share)
        sub("Export", [
            SideMenuItem(title: "As Picture…") { SideNotesExport.saveImage(note.id) },
            SideMenuItem(title: "Copy as Picture") { SideNotesExport.copyImage(note.id) },
            SideMenuItem(title: "As Markdown File…") { SideNotesExport.saveMarkdown(note.id) },
            SideMenuItem(title: "As PDF…") { SideNotesExport.savePDF(note.id) },
            SideMenuItem(title: "As Web Page…") { SideNotesExport.saveHTML(note.id) },
            SideMenuItem(title: "Copy as HTML") { SideNotesExport.copyHTML(note.id) },
        ])
        menu.addItem(.separator())
        menu.addItem(SideMenuItem(title: "Delete") { SideNotesActions.delete(note.id) })
        return menu
    }
}

// MARK: - Drag and drop

/// A note dropped on a note takes its place.
private struct SideCardDrop: DropDelegate {
    let note: UUID
    @Binding var targeted: Bool

    @MainActor private var moving: UUID? { SideNotesUI.shared.dragging }

    func validateDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated { moving != nil && moving != note }
    }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        return MainActor.assumeIsolated {
            guard let moving else { return false }
            SideNotesStore.shared.move(moving, onto: note)
            SideNotesUI.shared.dragging = nil
            return true
        }
    }
}

/// Folder chips take notes, other folders (to reorder) and files.
private struct SideFolderDrop: DropDelegate {
    let folder: UUID?

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            let ui = SideNotesUI.shared, store = SideNotesStore.shared
            defer { ui.dragging = nil; ui.draggingFolder = nil }
            if info.hasItemsConforming(to: [SideDragType.note]), let note = ui.dragging {
                guard let folder else { return false }
                store.move(note, toFolder: folder)
                ui.flash("Moved to \(store.library.folder(folder)?.name ?? "folder")")
                return true
            }
            if info.hasItemsConforming(to: [SideDragType.folder]), let moving = ui.draggingFolder {
                guard let folder else { return false }
                store.move(folder: moving, onto: folder)
                return true
            }
            let drag = NSPasteboard(name: .drag)
            return !store.addNotes(from: drag, in: folder ?? SideNotesActions.folder).isEmpty
        }
    }
}

/// Anything dropped on the panel itself becomes a note (text files bring their words).
private struct SidePanelDrop: DropDelegate {
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        !info.hasItemsConforming(to: [SideDragType.note, SideDragType.folder])
    }
    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        return MainActor.assumeIsolated {
            let ids = SideNotesStore.shared.addNotes(from: NSPasteboard(name: .drag), in: SideNotesActions.folder)
            if let first = ids.last { SideNotesUI.shared.scrollTarget = first }
            return !ids.isEmpty
        }
    }
}
