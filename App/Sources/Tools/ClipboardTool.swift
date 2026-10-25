import AppKit
import ImageIO
import QuickLookUI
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

/// Pictures in the clipboard history, read without leaving them in memory.
///
/// An entry's picture is kept in a file of its own. Reading it through the list's own entry would keep the whole
/// file in memory for as long as the app runs, once for every picture ever scrolled past. So it is read through a
/// short-lived context instead, made into a small image, and let go.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        return cache
    }()
    /// Full-size previews are large; only the last few looked at are kept.
    private static let previews: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 2
        return cache
    }()

    /// The picture's file contents, held only by the caller.
    static func data(for id: UUID) -> Data? {
        guard let container = ClipboardMonitor.shared.context?.container else { return nil }
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.imageData
    }

    /// The picture no larger than `pixels` on its longer side, decoded straight to that size.
    private static func scaled(_ data: Data, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
    }

    static func image(for entry: ClipboardEntry, side: CGFloat = 32) -> NSImage? {
        guard entry.kind == "image" else { return nil }
        let key = "\(entry.id.uuidString)-\(Int(side))" as NSString
        IdleOffloader.shared.touch("clipboardThumbs")
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = data(for: entry.id),
              let thumb = scaled(data, pixels: Int(side * (NSScreen.main?.backingScaleFactor ?? 2))) else { return nil }
        cache.setObject(thumb, forKey: key)
        return thumb
    }

    /// Lets the large previews go when the history is closed.
    static func releasePreviews() { previews.removeAllObjects() }
    static func releaseAll() { cache.removeAllObjects(); previews.removeAllObjects() }

    /// The picture at a size that fills the preview pane, not the size it was copied at.
    static func preview(for entry: ClipboardEntry) -> NSImage? {
        guard entry.kind == "image" else { return nil }
        IdleOffloader.shared.touch("clipboardThumbs")
        if let hit = previews.object(forKey: entry.id as NSUUID) { return hit }
        guard let data = data(for: entry.id), let image = scaled(data, pixels: 1100) else { return nil }
        previews.setObject(image, forKey: entry.id as NSUUID)
        return image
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
        if entry.kind == "image", let data = Thumbnails.data(for: entry.id) {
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
        return sendPasteKeystroke()
    }

    /// Sends ⌘V to the app in front, once Accessibility access is granted.
    @discardableResult
    static func sendPasteKeystroke() -> Bool {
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

/// The clipboard history. It reads one page of recent entries at a time (pinned ones always), and searches in the
/// database rather than in memory, so a long history of large pastes costs the same to open as a short one.
struct ClipboardView: View {
    let dismiss: () -> Void

    @Environment(\.modelContext) private var context
    @State private var query = ""
    @State private var needle = ""
    @State private var limit = 150
    @State private var cutoff = Date.distantPast
    @State private var total = 0

    private static let page = 150

    var body: some View {
        ClipboardList(dismiss: dismiss, query: $query, needle: needle, limit: limit, cutoff: cutoff, total: total) { limit += Self.page }
            .onChange(of: limit, initial: true) { _, value in
                // The newest `limit` entries start at this date; older pinned items still show.
                var edge = FetchDescriptor<ClipboardEntry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
                edge.fetchOffset = max(value - 1, 0)
                edge.fetchLimit = 1
                edge.propertiesToFetch = [\.createdAt]
                cutoff = (try? context.fetch(edge))?.first?.createdAt ?? .distantPast
                total = (try? context.fetchCount(FetchDescriptor<ClipboardEntry>())) ?? 0
            }
            .task(id: query) {
                // Typing waits a moment before the database is asked.
                let trimmed = query.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { needle = ""; return }
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                needle = trimmed
            }
    }
}

struct ClipboardList: View {
    let dismiss: () -> Void
    @Binding var query: String
    let loadMore: () -> Void
    let limit: Int
    let searching: Bool
    let total: Int

    @Environment(LauncherNavigation.self) private var navigation
    @Query private var entries: [ClipboardEntry]
    @FocusState private var focused: Bool
    @State private var selection: UUID?
    @State private var filter = ClipFilter.all
    @State private var monitor = ClipboardMonitor.shared
    @State private var keys = ClipboardKeys()
    @State private var previewWindow = ClipboardPreviewWindow()

    init(dismiss: @escaping () -> Void, query: Binding<String>, needle: String, limit: Int, cutoff: Date, total: Int, loadMore: @escaping () -> Void) {
        self.dismiss = dismiss
        _query = query
        self.loadMore = loadMore
        self.limit = limit
        self.total = total
        searching = !needle.isEmpty
        // Rows load without their full text or image bytes; those are read (faulted in) only for rows that are drawn.
        var descriptor: FetchDescriptor<ClipboardEntry>
        if needle.isEmpty {
            descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.isPinned || $0.createdAt >= cutoff },
                                                         sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        } else {
            descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate {
                $0.preview.localizedStandardContains(needle) || ($0.text?.localizedStandardContains(needle) ?? false)
                    || ($0.sourceApp?.localizedStandardContains(needle) ?? false)
            }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            descriptor.fetchLimit = 400
        }
        descriptor.propertiesToFetch = [\.id, \.kind, \.preview, \.sourceApp, \.isPinned, \.createdAt, \.byteCount, \.contentHash,
                                        \.copyCount, \.firstCopiedAt, \.imageWidth, \.imageHeight]
        _entries = Query(descriptor)
    }

    private var visible: [ClipboardEntry] {
        // The database already narrowed the entries to the search words; the type chips narrow them further.
        let matches = entries.filter { filter.matches($0) }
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
                .themedControl(.circle)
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
                if !searching, entries.count < total {
                    Button("Load older") { loadMore() }.buttonStyle(.borderless).font(.caption)
                        .accessibilityIdentifier("clip-load-older")
                }
                Text(searching ? "\(items.count) found" : "\(items.count) of \(entries.count)").font(.caption).foregroundStyle(.secondary)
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
                Label("Preview", systemImage: "space").labelStyle(ShortcutLabelStyle(key: "␣"))
                Label("Pin", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "P"))
                Label("Actions", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "K"))
            }
            .hintBar()
        }
        .toolbar(.hidden)
        // However the history was opened (shortcut, menu, a drawn gesture), make its window the one that takes keys,
        // so the arrows and Space reach it and not whatever app is behind.
        .background(KeyWindowEnsurer { focused = true })
        .onAppear {
            focused = true
            keys.install { [navigation] event in handleKey(event, navigation: navigation) }
        }
        .onDisappear {
            keys.remove()
            previewWindow.close()
            ClipboardPreviewFiles.clear()
            Thumbnails.releasePreviews()
        }
        .onChange(of: navigation.hideCount) { previewWindow.close() }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: !navigation.hasOverlay) { _, closed in if closed { focused = true } }
        .onChange(of: items.map(\.id), initial: true) { _, ids in
            keys.items = items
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
        guard !ids.isEmpty else { return .ignored }
        let index = ids.firstIndex(where: { $0 == selection }) ?? 0
        selection = ids[min(max(index + offset, 0), ids.count - 1)]
        return .handled
    }

    /// Opens or closes the preview of the selected item over the history.
    private func togglePreview(navigation: LauncherNavigation) {
        if previewWindow.isOpen { previewWindow.close(); return }
        showPreview(navigation: navigation)
    }

    private func showPreview(navigation: LauncherNavigation) {
        let items = keys.items
        guard let entry = items.first(where: { $0.id == selection }) ?? items.first else { return }
        guard let url = ClipboardPreviewFiles.url(for: entry) else { NSSound.beep(); return }
        previewWindow.show(url)
    }

    /// Keys the history handles itself, whichever view has focus: ↑ ↓ move through every item (the preview
    /// follows if it is open), Space shows or hides the preview while the search field is empty.
    private func handleKey(_ event: NSEvent, navigation: LauncherNavigation) -> Bool {
        guard event.window is LauncherPanel, event.type == .keyDown,
              navigation.actionsTarget == nil, navigation.confirmation == nil else { return false }
        let blocked: NSEvent.ModifierFlags = [.command, .control, .option, .function]
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 125, 126:   // ↓ ↑
            guard flags.intersection([.command, .control, .option]).isEmpty else { return false }
            guard move(event.keyCode == 125 ? 1 : -1) == .handled else { return true }
            if previewWindow.isOpen { showPreview(navigation: navigation) }
            return true
        case 53 where previewWindow.isOpen:   // Esc closes the preview before it closes the history
            previewWindow.close()
            return true
        case 49:   // Space
            guard flags.intersection(blocked).isEmpty, !event.isARepeat else { return false }
            // With text in the search field Space types a space; an open preview always closes.
            guard previewWindow.isOpen || query.isEmpty else { return false }
            togglePreview(navigation: navigation)
            return true
        default:
            return false
        }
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
                // Lazy: only the rows on screen are built, so only their pictures are read. The history can hold
                // thousands of items.
                LazyVStack(spacing: 4) {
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

                    if entry.kind == "image", let image = Thumbnails.preview(for: entry) {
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .themedCard(radius: 18)
    }
}

// MARK: - Registration and options

/// Receives the history's key presses through a local monitor, so they work whether or not the search field holds
/// focus (a view opened by a gesture can come up before SwiftUI has placed focus).
@MainActor
final class ClipboardKeys {
    var items: [ClipboardEntry] = []
    private var token: Any?

    func install(_ handler: @escaping @MainActor (NSEvent) -> Bool) {
        remove()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handler(event) } ? nil : event
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}

/// The history's preview: a large Quick Look window of its own, centred on the screen and not bound by the
/// launcher's size. It never takes the keys, so the launcher stays up behind it and keeps handling Space, Esc
/// and the arrows.
@MainActor
final class ClipboardPreviewWindow {
    private var panel: NSPanel?
    private var current: URL?
    var isOpen: Bool { panel?.isVisible == true }

    func show(_ url: URL) {
        guard current != url || !isOpen else { return }
        close()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        let size = CGSize(width: min(1100, area.width * 0.78), height: min(860, area.height * 0.82))
        let panel = PreviewPanel(contentRect: NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                                     width: size.width, height: size.height),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: QuickLookCard(url: url, close: { [weak self] in self?.close() }).padding(8))
        panel.orderFrontRegardless()
        self.panel = panel
        current = url
    }

    func close() {
        if let root = panel?.contentView { QLPreviewView.closeAll(in: root) }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        current = nil
    }

    private final class PreviewPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

/// Makes the window this view is in the key window when it appears, then runs `ready`.
struct KeyWindowEnsurer: NSViewRepresentable {
    let ready: () -> Void

    func makeNSView(context: Context) -> NSView { Anchor(ready: ready) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        let ready: () -> Void
        init(ready: @escaping () -> Void) { self.ready = ready; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, window.isVisible else { return }
                if !window.isKeyWindow { window.makeKey() }
                self?.ready()
            }
        }
    }
}

/// Files a history item can be previewed from: its picture, its text, the file a copied path points to, or a
/// bookmark for a link. They live in a private temporary folder that is emptied when the history closes.
@MainActor
enum ClipboardPreviewFiles {
    private static var folder: URL?

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    static func url(for entry: ClipboardEntry) -> URL? {
        if entry.kind == "image" {
            guard let data = Thumbnails.data(for: entry.id) else { return nil }
            var ext = "png"
            if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source),
               let preferred = UTType(type as String)?.preferredFilenameExtension { ext = preferred }
            return write(data, name: "Clipboard Image.\(ext)", id: entry.id)
        }
        guard let text = entry.text, !text.isEmpty else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch entry.contentKind {
        case .path:
            let path = (trimmed as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        case .link:
            if let link = URL(string: trimmed), ["http", "https"].contains(link.scheme?.lowercased()) {
                let plist: [String: Any] = ["URL": link.absoluteString]
                if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                    return write(data, name: "Link.webloc", id: entry.id)
                }
            }
        default:
            break
        }
        return write(Data(text.utf8), name: "Clipboard Text.txt", id: entry.id)
    }

    private static func write(_ data: Data, name: String, id: UUID) -> URL? {
        if folder == nil {
            let new = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceClipboardPreview-\(UUID().uuidString)")
            do { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
            folder = new
        }
        guard let folder else { return nil }
        // One folder per item so a name never collides and the preview follows the selection.
        let directory = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(name)
        do { try data.write(to: file, options: .atomic) } catch { return nil }
        return file
    }
}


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
            HStack {
                Spacer()
                Button("Clear History…") { confirmClear = true }
                    .accessibilityIdentifier("clipboard-opt-clear")
            }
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
            HStack {
                Spacer()
                Button("Ignore an App…") { chooseAppToIgnore() }
                    .accessibilityIdentifier("clipboard-opt-ignore")
            }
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
                .keyboardShortcut(.defaultAction)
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
