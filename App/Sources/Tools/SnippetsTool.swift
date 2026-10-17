import AppKit
import FluenceData
import FluenceTools
import SwiftData
import SwiftUI

/// Snippets: saved text with keywords.
///
/// Clicking a snippet opens it for editing. Return in the search field copies the
/// highlighted snippet (the fast path), ⌘Return or the Copy button copies the one being
/// edited, and nothing is saved until you press Save or ⌘S.
struct SnippetsView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Snippet.useCount, order: .reverse), SortDescriptor(\Snippet.name)]) private var snippets: [Snippet]
    enum Field { case search, name, keywords, body }
    @FocusState private var focus: Field?

    private enum Target: Equatable { case existing(UUID), new }
    @State private var query = ""
    @State private var target: Target?
    @State private var name = ""
    @State private var keywords = ""
    @State private var text = ""
    /// What the draft started from, to know when there are unsaved changes.
    @State private var original = (name: "", keywords: "", text: "")
    @State private var savedFlash = false

    private var visible: [Snippet] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return snippets }
        return snippets.filter { [$0.name, $0.keyword, $0.text].contains { $0.localizedCaseInsensitiveContains(needle) } }
    }

    private var isDirty: Bool { name != original.name || keywords != original.keywords || text != original.text }
    private var selectedSnippet: Snippet? {
        if case .existing(let id)? = target { return snippets.first { $0.id == id } }
        return nil
    }

    var body: some View {
        let items = visible

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search snippets by name, keyword or text", text: $query)
                    .focused($focus, equals: .search)
                    .onSubmit { copyHighlighted() }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                Button { startNew(text: "") } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("New snippet")
                .accessibilityIdentifier("snippets-new")
            }

            HStack(alignment: .top, spacing: 12) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(items) { snippet in
                                Button { open(.existing(snippet.id)) } label: {
                                    LauncherRow(
                                        icon: .symbol("text.badge.plus"),
                                        title: snippet.name.isEmpty ? "Untitled snippet" : snippet.name,
                                        subtitle: snippet.keyword.isEmpty ? String(snippet.text.prefix(40)) : "Keywords: " + snippet.keyword,
                                        isSelected: target == .existing(snippet.id)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(snippet.name)
                                .accessibilityAddTraits(target == .existing(snippet.id) ? .isSelected : [])
                                .accessibilityIdentifier("snippet:" + snippet.id.uuidString)
                                .id(snippet.id)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: target) { _, t in if case .existing(let id)? = t { proxy.scrollTo(id) } }
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if items.isEmpty {
                            VStack(spacing: 8) {
                                Text(query.isEmpty ? "No snippets yet" : "No matches").foregroundStyle(.secondary)
                                if query.isEmpty { Button("Create a Snippet") { startNew(text: "") }.accessibilityIdentifier("snippets-create-first") }
                            }
                        }
                    }
                }
                .frame(width: 250)

                editor
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .frame(maxHeight: .infinity)
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if isDirty { Text("Unsaved changes").foregroundStyle(.orange).accessibilityIdentifier("snippet-dirty") }
                Spacer()
                Label("Copy highlighted", systemImage: "return")
                Label("Save", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "S"))
                Label("New", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "N"))
                Label("Find", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "F"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear {
            focus = .search
            if target == nil, let first = visible.first { open(.existing(first.id), force: true) }
        }
        .onDisappear { try? context.save() }
        .onChange(of: navigation.focusRequest) { focus = .search }
        .background {
            Group {
                Button("New Snippet") { startNew(text: "") }.keyboardShortcut("n", modifiers: .command)
                Button("Find") { focus = .search }.keyboardShortcut("f", modifiers: .command)
                Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
                Button("Copy Snippet") { copyEditing() }.keyboardShortcut(.return, modifiers: .command)
            }
            .disabled(navigation.hasOverlay)
            .opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        if target == nil {
            Text("Select a snippet to edit it, or press ⌘N").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .name)
                    .accessibilityIdentifier("snippet-name")
                TextField("Keywords, separated by commas", text: $keywords).textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .keywords)
                    .accessibilityIdentifier("snippet-keyword")
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .body)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityLabel("Snippet text")
                    .accessibilityIdentifier("snippet-text")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Placeholders: " + SnippetTemplate.placeholders.map(\.token).joined(separator: "  "))
                    if SnippetTemplate.usesPlaceholders(text) {
                        Text("Copies as: " + String(SnippetTemplate.expand(text, formats: SnippetFormatSettings.formats).prefix(80)).replacingOccurrences(of: "\n", with: " ⏎ ")).lineLimit(1)
                            .accessibilityIdentifier("snippet-expanded")
                    }
                    Text(TextStats(text).summary + (selectedSnippet.map { $0.useCount > 0 ? " · used \($0.useCount)×" : "" } ?? ""))
                        .accessibilityIdentifier("snippet-stats")
                }
                .font(.caption2).foregroundStyle(.secondary)
                HStack {
                    if selectedSnippet != nil {
                        Button("Delete", role: .destructive) { askToDelete() }.accessibilityIdentifier("snippet-delete")
                    }
                    Spacer()
                    if savedFlash { Label("Saved", systemImage: "checkmark").foregroundStyle(.green).accessibilityIdentifier("snippet-saved") }
                    Button("Copy") { copyEditing() }.accessibilityIdentifier("snippet-copy")
                    Button("Save") { save() }
                        .buttonStyle(.glassProminent)
                        .disabled(!isDirty || name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("snippet-save")
                }
            }
            .padding(12)
        }
    }

    // MARK: Actions

    /// Opens a snippet in the editor, asking first if there are unsaved changes.
    private func open(_ next: Target, force: Bool = false) {
        guard force || !isDirty || next == target else {
            navigation.confirmation = PendingConfirmation(
                title: "Discard unsaved changes?", message: "Save first with ⌘S to keep them.",
                confirmTitle: "Discard", action: { open(next, force: true) }
            )
            return
        }
        target = next
        if case .existing(let id) = next, let snippet = snippets.first(where: { $0.id == id }) {
            name = snippet.name; keywords = snippet.keyword; text = snippet.text
            original = (name, keywords, text)
        }
    }

    private func startNew(text initial: String) {
        let begin: @MainActor () -> Void = {
            target = .new
            name = ""; keywords = ""; text = initial
            original = ("", "", "")
            focus = nil
            Task { try? await Task.sleep(for: .milliseconds(100)); focus = .name }
        }
        if isDirty {
            navigation.confirmation = PendingConfirmation(title: "Discard unsaved changes?", message: "Save first with ⌘S to keep them.",
                                                           confirmTitle: "Discard", action: begin)
        } else { begin() }
    }

    private func save() {
        guard isDirty, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let snippet: Snippet
        if let existing = selectedSnippet {
            snippet = existing
        } else {
            snippet = Snippet()
            context.insert(snippet)
        }
        snippet.name = name.trimmingCharacters(in: .whitespaces)
        snippet.keyword = keywords.trimmingCharacters(in: .whitespaces)
        snippet.text = text
        try? context.save()
        target = .existing(snippet.id)
        original = (name, keywords, text)
        savedFlash = true
        Task { try? await Task.sleep(for: .seconds(2)); savedFlash = false }
    }

    private func askToDelete() {
        guard let snippet = selectedSnippet else { return }
        navigation.confirmation = PendingConfirmation(
            title: "Delete “\(snippet.name)”?", message: "This can't be undone.", confirmTitle: "Delete Snippet",
            action: {
                target = nil
                name = ""; keywords = ""; text = ""
                original = ("", "", "")
                context.delete(snippet)
                try? context.save()
            }
        )
    }

    private func copyEditing() {
        guard target != nil else { return }
        copy(text: text, snippet: selectedSnippet)
    }

    /// Return in the search field: copy the highlighted (or first) match.
    private func copyHighlighted() {
        let items = visible
        let chosen: Snippet?
        if case .existing(let id)? = target { chosen = items.first { $0.id == id } ?? items.first } else { chosen = items.first }
        if let chosen { copy(text: chosen.text, snippet: chosen) }
    }

    private func copy(text: String, snippet: Snippet?) {
        // Placeholders such as {date} and {clipboard} are filled in as it is copied.
        let expanded = SnippetTemplate.expand(text, clipboard: NSPasteboard.general.string(forType: .string) ?? "", formats: SnippetFormatSettings.formats)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(expanded, forType: .string)
        if let snippet { snippet.useCount += 1; try? context.save() }
        dismiss()
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        let ids = visible.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        var index = ids.firstIndex { target == .existing($0) } ?? (offset > 0 ? -1 : ids.count)
        index = min(max(index + offset, 0), ids.count - 1)
        open(.existing(ids[index]))
        return .handled
    }
}

extension LauncherTool {
    @MainActor static let snippets = LauncherTool(
        id: "snippets", title: "Snippets", summary: "Saved text you can edit and copy in one keystroke",
        symbol: "text.badge.plus", tint: .green, keywords: ["snippet", "snippets", "text expander", "template", "boilerplate", "canned", "signature"],
        screen: { dismiss in AnyView(SnippetsView(dismiss: dismiss)) },
        options: { AnyView(SnippetsOptions()) }
    )
}


enum SnippetFormatSettings {
    static let dateKey = "snippetDateFormat"
    static let timeKey = "snippetTimeFormat"
    static var formats: SnippetTemplate.Formats {
        let defaults = UserDefaults.standard
        return SnippetTemplate.Formats(date: defaults.string(forKey: dateKey) ?? "yyyy-MM-dd", time: defaults.string(forKey: timeKey) ?? "HH:mm")
    }
}

struct SnippetsOptions: View {
    @AppStorage(TypingAssist.snippetsKey) private var expandAsYouType = true
    @AppStorage(SnippetFormatSettings.dateKey) private var date = "yyyy-MM-dd"
    @AppStorage(SnippetFormatSettings.timeKey) private var time = "HH:mm"
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    @State private var excluded = TypingAssist.excluded

    private static func name(for id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func icon(for id: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return NSWorkspace.shared.icon(forFile: url.path) }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    var body: some View {
        Section {
            Toggle("Expand snippets as you type", isOn: $expandAsYouType)
                .onChange(of: expandAsYouType) { _, _ in TypingAssist.shared.sync() }
                .accessibilityIdentifier("snippet-expand")
            // Checked every couple of seconds, so the warning goes away once access is granted. A row only exists
            // while it shows: a TimelineView here left an empty row behind when access was already there.
            if expandAsYouType, !accessibilityTrusted {
                HStack {
                    Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Spacer()
                    Button("Allow…") { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                    Button("Retry") { TypingAssist.shared.sync() }
                }
            }
        } header: { Text("Typing") } footer: {
            Text("Type a snippet's keyword in any text field and it turns into the snippet. Keywords that start with a symbol, like ;date, expand the moment you finish typing them. Keywords that start with a letter expand when you press space or Return. Password fields are never touched.")
        }
        .task {
            while !Task.isCancelled {
                accessibilityTrusted = AXIsProcessTrusted()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        Section {
            ForEach(excluded, id: \.self) { id in
                HStack(spacing: 10) {
                    Image(nsImage: Self.icon(for: id)).resizable().frame(width: 22, height: 22)
                    Text(Self.name(for: id))
                    Spacer()
                    Button { TypingAssist.removeExcluded(id); excluded = TypingAssist.excluded } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Use typing help in \(Self.name(for: id)) again")
                }
            }
            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(filePath: "/Applications")
                panel.allowsMultipleSelection = true
                panel.prompt = "Add"
                guard panel.runModal() == .OK else { return }
                for url in panel.urls { if let id = Bundle(url: url)?.bundleIdentifier { TypingAssist.addExcluded(id) } }
                excluded = TypingAssist.excluded
            } label: { Label("Add an app…", systemImage: "plus") }
                .accessibilityIdentifier("typing-exclude-add")
        } header: { Text("Apps to leave alone") } footer: {
            Text("Snippets, emoji, GIF suggestions and typo fixes never run while one of these apps is in front.")
        }
        Section {
            Picker("Date", selection: $date) {
                ForEach(SnippetTemplate.Formats.dateChoices, id: \.pattern) { Text($0.label).tag($0.pattern) }
            }
            .accessibilityIdentifier("snippet-date-format")
            Picker("Time", selection: $time) {
                ForEach(SnippetTemplate.Formats.timeChoices, id: \.pattern) { Text($0.label).tag($0.pattern) }
            }
            .accessibilityIdentifier("snippet-time-format")
            LabeledContent("Example") {
                Text(SnippetTemplate.expand("{weekday}, {date} {time}", formats: .init(date: date, time: time)))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("snippet-format-example")
            }
        } header: { Text("Placeholders") } footer: {
            Text("How {date}, {time} and {datetime} are written when a snippet is copied.")
        }
    }
}
