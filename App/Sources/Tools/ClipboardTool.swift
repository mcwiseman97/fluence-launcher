import AppKit
import FluenceApps
import FluenceData
import FluenceTools
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Helpers

/// Friendly names for the apps a copy came from.
@MainActor
enum SourceNames {
    private static var cache: [String: String] = [:]

    static func name(for bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
        cache[bundleID] = name
        return name
    }
}

@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSUUID, NSImage>()

    static func image(for entry: ClipboardEntry, side: CGFloat = 32) -> NSImage? {
        if let hit = cache.object(forKey: entry.id as NSUUID) { return hit }
        guard let data = entry.imageData, let full = NSImage(data: data) else { return nil }
        let thumb = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let scale = min(rect.width / full.size.width, rect.height / full.size.height)
            let size = NSSize(width: full.size.width * scale, height: full.size.height * scale)
            full.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        cache.setObject(thumb, forKey: entry.id as NSUUID)
        return thumb
    }
}

// MARK: - Actions (shared by the screen's keys and its ⌘K menu)

@MainActor
enum ClipboardActions {
    static func entry(_ id: UUID) -> ClipboardEntry? {
        guard let context = ClipboardMonitor.shared.context else { return nil }
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    static func copyBack(_ entry: ClipboardEntry, transform: TextTransform? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if entry.kind == "image", let data = entry.imageData {
            pasteboard.setData(data, forType: .png)
        } else if let text = entry.text {
            pasteboard.setString(transform?.apply(text) ?? text, forType: .string)
        }
    }

    /// Copies the item back and sends ⌘V to the app in front. Sending a keystroke
    /// needs Accessibility access; without it the item is only copied.
    @discardableResult
    static func paste(_ entry: ClipboardEntry) -> Bool {
        copyBack(entry)
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)   // V
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
        return true
    }

    static func togglePin(_ entry: ClipboardEntry) {
        guard let context = ClipboardMonitor.shared.context else { return }
        try? ClipboardStore(context: context).togglePin(entry)
    }

    static func delete(_ entry: ClipboardEntry) {
        guard let context = ClipboardMonitor.shared.context else { return }
        try? ClipboardStore(context: context).delete(entry)
    }

    /// The ⌘K menu for a clipboard item.
    static func menu(for entry: ClipboardEntry) -> [MenuAction] {
        var actions = [
            MenuAction(id: "copy", title: "Copy", symbol: "doc.on.doc", chip: "↩"),
            MenuAction(id: "paste", title: "Paste to Front App", symbol: "arrow.down.doc", chip: "⌘↩",
                       shortcut: KeyboardShortcut(.return, modifiers: .command)),
            MenuAction(id: "pin", title: entry.isPinned ? "Unpin" : "Pin", symbol: entry.isPinned ? "pin.slash" : "pin", chip: "⌘P",
                       shortcut: KeyboardShortcut("p", modifiers: .command)),
            MenuAction(id: "delete", title: "Delete", symbol: "trash", chip: "⌘⌫", isDestructive: true,
                       shortcut: KeyboardShortcut(.delete, modifiers: .command)),
        ]
        if entry.kind == "text" {
            actions += [TextTransform.uppercase, .lowercase, .titleCase, .trimmed, .singleLine, .camelCase, .snakeCase].map {
                MenuAction(id: "transform:" + $0.rawValue, title: "Copy as " + $0.rawValue, symbol: "textformat", chip: "")
            }
        }
        return actions
    }

    static func run(_ actionID: String, on id: UUID, dismiss: () -> Void) {
        guard let entry = entry(id) else { return }
        switch actionID {
        case "copy": copyBack(entry); dismiss()
        case "paste": _ = paste(entry); dismiss()
        case "pin": togglePin(entry)
        case "delete": delete(entry)
        default:
            if actionID.hasPrefix("transform:"), let transform = TextTransform(rawValue: String(actionID.dropFirst(10))) {
                copyBack(entry, transform: transform)
                dismiss()
            }
        }
    }
}

// MARK: - Screen

@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        cache[bundleID] = icon
        return icon
    }
}

private enum ClipFilter: String, CaseIterable, Identifiable {
    case all = "All", text = "Text", links = "Links", images = "Images", pinned = "Pinned"
    var id: String { rawValue }

    func matches(_ entry: ClipboardEntry) -> Bool {
        switch self {
        case .all: true
        case .text: entry.kind == "text" && ![.link].contains(entry.contentKind)
        case .links: entry.contentKind == .link
        case .images: entry.kind == "image"
        case .pinned: entry.isPinned
        }
    }
}

struct ClipboardView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Query(sort: \ClipboardEntry.createdAt, order: .reverse) private var entries: [ClipboardEntry]
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: UUID?
    @State private var filter = ClipFilter.all
    @State private var monitor = ClipboardMonitor.shared

    private var visible: [ClipboardEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let matches = entries.filter { filter.matches($0) && (needle.isEmpty
            || ($0.text ?? $0.preview).localizedCaseInsensitiveContains(needle)
            || (SourceNames.name(for: $0.sourceApp) ?? "").localizedCaseInsensitiveContains(needle)
            || $0.contentKind.title.localizedCaseInsensitiveContains(needle)) }
        // Pinned items first; the rest stay newest first.
        return matches.filter(\.isPinned) + matches.filter { !$0.isPinned }
    }

    var body: some View {
        let items = visible
        let selected = items.first { $0.id == selection } ?? items.first

        VStack(spacing: 10) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: "Search text, apps, or a type like “link”", text: $query)
                    .focused($focused)
                    .onSubmit { act("copy") }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(characters: ["k"], phases: .down) { press in
                        guard press.modifiers == .command, let id = currentID else { return .ignored }
                        navigation.actionsTarget = .clipboard(id)
                        return .handled
                    }
                Button {
                    monitor.isPaused.toggle()
                } label: {
                    Image(systemName: monitor.isPaused ? "play.fill" : "pause.fill")
                        .font(.title3)
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(monitor.isPaused ? "Resume recording" : "Pause recording")
                .accessibilityIdentifier("clipboard-pause")
            }

            HStack(spacing: 6) {
                ForEach(Array(ClipFilter.allCases.enumerated()), id: \.element.id) { index, option in
                    Button { filter = option } label: {
                        let count = entries.filter { option.matches($0) }.count
                        Text(option == .all ? option.rawValue : "\(option.rawValue) \(count)")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background { if filter == option { Capsule().fill(Color.accentColor.opacity(0.35)) } else { Capsule().fill(.quaternary.opacity(0.5)) } }
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .accessibilityLabel(option.rawValue)
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
                    .accessibilityIdentifier("clip-filter-" + option.rawValue.lowercased())
                }
                Spacer()
                Text("\(items.count) of \(entries.count)").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("clip-count")
            }
            .padding(.horizontal, 4)

            HStack(alignment: .top, spacing: 12) {
                list(items)
                    .frame(width: 300)
                preview(selected)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if monitor.isPaused { Label("Paused", systemImage: "pause.circle") }
                else if !monitor.isRunning { Label(monitor.lastError ?? "Starting watcher…", systemImage: "exclamationmark.triangle") }
                Spacer()
                Label("Copy", systemImage: "return")
                Label("Paste", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "↩"))
                Label("Pin", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "P"))
                Label("Actions", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "K"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: !navigation.hasOverlay) { _, closed in if closed { focused = true } }
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .background {
            Group {
                Button("Paste") { act("paste") }.keyboardShortcut(.return, modifiers: .command)
                Button("Pin") { act("pin") }.keyboardShortcut("p", modifiers: .command)
                Button("Delete") { act("delete") }.keyboardShortcut(.delete, modifiers: .command)
            }
            .disabled(navigation.hasOverlay)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private var currentID: UUID? { selection ?? visible.first?.id }

    private func act(_ id: String) {
        guard let current = currentID else { return }
        ClipboardActions.run(id, on: current, dismiss: dismiss)
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        let ids = visible.map(\.id)
        guard let index = ids.firstIndex(where: { $0 == selection }) else { return .ignored }
        selection = ids[min(max(index + offset, 0), ids.count - 1)]
        return .handled
    }

    /// "Link · Safari · 1,204 chars · 2 min ago"
    private func subtitle(_ entry: ClipboardEntry) -> String {
        var parts = [entry.contentKind.title]
        if let app = SourceNames.name(for: entry.sourceApp) { parts.append(app) }
        if entry.kind == "image" {
            if entry.imageWidth > 0 { parts.append("\(entry.imageWidth)×\(entry.imageHeight)") }
        } else if let stats = entry.stats {
            parts.append("\(stats.characters.formatted()) chars")
        }
        if entry.copyCount > 1 { parts.append("×\(entry.copyCount)") }
        parts.append(entry.createdAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }

    private func list(_ items: [ClipboardEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(items) { entry in
                        Button { selection = entry.id; act("copy") } label: {
                            LauncherRow(
                                icon: entry.kind == "image"
                                    ? (Thumbnails.image(for: entry).map(RowIcon.image) ?? .symbol("photo"))
                                    : (AppIcons.icon(for: entry.sourceApp).map(RowIcon.image) ?? .symbol(entry.contentKind.symbol)),
                                title: entry.preview.isEmpty ? "(empty)" : entry.preview,
                                subtitle: subtitle(entry),
                                isSelected: entry.id == selection,
                                isFavorite: entry.isPinned
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(entry.preview)
                        .accessibilityValue(subtitle(entry) + (entry.isPinned ? " · Pinned" : ""))
                        .accessibilityAddTraits(entry.id == selection ? .isSelected : [])
                        .accessibilityIdentifier("clip:" + entry.id.uuidString)
                        .id(entry.id)
                    }
                }
            }
            .scrollIndicators(.never)
            .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
            .frame(maxWidth: .infinity)
            .overlay {
                if items.isEmpty {
                    Text(query.isEmpty && filter == .all ? "Nothing copied yet" : "No matches")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    @ViewBuilder
    private func preview(_ entry: ClipboardEntry?) -> some View {
        Group {
            if let entry {
                VStack(alignment: .leading, spacing: 8) {
                    // Where it came from, and when.
                    HStack(spacing: 8) {
                        if let icon = AppIcons.icon(for: entry.sourceApp) { Image(nsImage: icon).resizable().frame(width: 22, height: 22) }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(SourceNames.name(for: entry.sourceApp).map { "Copied from \($0)" } ?? "Source app unknown")
                                .font(.callout.weight(.semibold))
                                .accessibilityIdentifier("clip-source")
                            Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened)
                                 + (entry.copyCount > 1 ? " · copied \(entry.copyCount) times since \(entry.firstCopiedAt.formatted(date: .abbreviated, time: .omitted))" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label(entry.contentKind.title, systemImage: entry.contentKind.symbol)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }

                    if entry.kind == "image", let data = entry.imageData, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            Text(entry.text ?? "").font(.system(.callout, design: entry.contentKind == .code ? .monospaced : .default))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("clip-preview")
                    }

                    Group {
                        if entry.kind == "image" {
                            Text("\(entry.imageWidth) × \(entry.imageHeight) pixels · \(entry.byteCount.formatted(.byteCount(style: .file)))")
                        } else if let stats = entry.stats {
                            Text(stats.summary + " · " + entry.byteCount.formatted(.byteCount(style: .file)))
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("clip-stats")
                }
            } else {
                Text("Select an item").foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Registration and options

struct ClipboardOptions: View {
    @State private var monitor = ClipboardMonitor.shared
    @State private var confirmClear = false

    var body: some View {
        // Read here, in the body itself, so Settings refreshes when the watcher starts or stops.
        let status = monitor.isRunning ? "Running (process \(monitor.servicePID.map(String.init) ?? "…"))" : "Not running"
        Section {
            Toggle("Pause recording", isOn: $monitor.isPaused)
                .accessibilityIdentifier("clipboard-opt-pause")
            Picker("Keep up to", selection: Binding(get: { monitor.maxItems }, set: { monitor.maxItems = $0 })) {
                ForEach([100, 250, 500, 1000, 5000], id: \.self) { Text("\($0.formatted()) items").tag($0) }
            }
            .accessibilityIdentifier("clipboard-opt-max")
            Picker("Keep for", selection: Binding(get: { monitor.maxAgeDays }, set: { monitor.maxAgeDays = $0 })) {
                Text("Forever").tag(0)
                Text("1 week").tag(7)
                Text("1 month").tag(30)
                Text("3 months").tag(90)
            }
            .accessibilityIdentifier("clipboard-opt-age")
            Button("Clear History…") { confirmClear = true }
                .accessibilityIdentifier("clipboard-opt-clear")
        } header: {
            Text("History")
        } footer: {
            Text("Pinned items are always kept. Text and images are recorded; each item remembers the app it came from, when, how often it was copied, and its size and counts.")
        }

        Section {
            Toggle("Skip things that look like secrets", isOn: Binding(get: { monitor.skipSecrets }, set: { monitor.skipSecrets = $0 }))
                .accessibilityIdentifier("clipboard-opt-secrets")
            ForEach(monitor.ignoredApps, id: \.self) { id in
                LabeledContent {
                    Button(role: .destructive) { monitor.ignoredApps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Stop ignoring \(SourceNames.name(for: id) ?? id)")
                } label: {
                    Label(SourceNames.name(for: id) ?? id, systemImage: "nosign")
                }
                .accessibilityIdentifier("clip-ignored:" + id)
            }
            Button("Ignore an App…") { chooseAppToIgnore() }
                .accessibilityIdentifier("clipboard-opt-ignore")
        } header: {
            Text("Privacy")
        } footer: {
            Text("Copies from password managers (1Password, Bitwarden, KeePassXC, Keychain…), and anything an app marks secret or temporary, are never recorded. Secret-looking text means API keys, tokens, private keys and card numbers.")
        }

        Section {
            LabeledContent("Watcher") {
                Text(status)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("clipboard-opt-status")
            }
        } header: {
            Text("Background service")
        } footer: {
            Text("The watcher is a separate process that exists only while this tool is on. Turning the tool off ends it.")
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { monitor.clearHistory() }
        } message: {
            Text("Everything except pinned items is deleted.")
        }
    }

    private func chooseAppToIgnore() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Ignore"
        panel.message = "Choose an app whose copies should never be recorded"
        panel.begin { response in
            guard response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
            Task { @MainActor in if !monitor.ignoredApps.contains(id) { monitor.ignoredApps.append(id) } }
        }
    }
}

extension LauncherTool {
    @MainActor static let clipboard = LauncherTool(
        id: "clipboard", title: "Clipboard History", summary: "Everything you copy, searchable, with pinning",
        symbol: "doc.on.clipboard", tint: .teal,
        keywords: ["clipboard", "clip", "pasteboard", "paste", "copy history", "history"],
        screen: { dismiss in AnyView(ClipboardView(dismiss: dismiss)) },
        options: { AnyView(ClipboardOptions()) }
    )
}
