import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Markdown tool in the launcher: header with file and export menus, a formatting row, the editor beside the live
/// preview, and a status line.
struct MarkdownScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.colorScheme) private var colorScheme
    @State private var controller: MarkdownController

    @AppStorage(MDPrefs.fontSizeKey) private var fontSize = 13
    @AppStorage(MDPrefs.wrapKey) private var wraps = true
    @AppStorage(MDPrefs.syncKey) private var syncScroll = true
    @AppStorage(MDPrefs.widthKey) private var widthName = MarkdownPage.Width.comfortable.rawValue
    @AppStorage(MDPrefs.serifKey) private var serif = false
    @AppStorage(MDPrefs.previewSizeKey) private var previewSize = 16
    @AppStorage(MDPrefs.continueListsKey) private var continueLists = true
    @AppStorage(MDPrefs.spellKey) private var spellcheck = false
    @AppStorage("markdownMonospaced") private var monospaced = true
    @AppStorage("markdownShowOutline") private var showOutline = false
    @AppStorage("markdownSplitRatio") private var splitRatio = 0.5
    @State private var dropTargeted = false
    @State private var blockText = ""
    @State private var blockHandle = MDEditorHandle()
    @State private var blockEdit: MarkdownController.BlockEdit?
    @State private var previewHandle = MDPreviewHandle()
    /// In the launcher the screen is just the preview; in its own window it has all three views and the editing tools.
    let embedded: Bool

    init(dismiss: @escaping () -> Void, controller: MarkdownController = .shared, embedded: Bool = true) {
        self.dismiss = dismiss
        self.embedded = embedded
        _controller = State(initialValue: controller)
    }

    private var mode: MDViewMode { embedded ? .preview : controller.mode }

    private var width: MarkdownPage.Width { MarkdownPage.Width(rawValue: widthName) ?? .comfortable }

    var body: some View {
        let theme = Theme.active
        VStack(spacing: 8) {
            header
            if mode != .preview || blockEdit != nil || !embedded { formatRow }
            banners
            HStack(spacing: 8) {
                if showOutline && !embedded { outline.frame(width: 188).transition(.move(edge: .leading).combined(with: .opacity)) }
                workArea
            }
            statusLine
        }
        .toolbar(.hidden)
        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
        .background(shortcuts)
        .onAppear {
            if embedded {
                controller.navigation = navigation
                navigation.escapeHandler = {
                    if blockEdit != nil { blockEdit = nil; return true }
                    return false
                }
            }
            controller.checkDisk()
            if !embedded {
                controller.editor.onScroll = { line in
                    guard syncScroll, mode == .split else { return }
                    previewHandle.scroll(toLine: line)
                }
            }
            if mode != .preview { controller.editor.focus() }
        }
        .onDisappear {
            controller.flush()
            if !embedded { controller.editor.onScroll = nil }
            blockEdit = nil
            if embedded { navigation.escapeHandler = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in controller.checkDisk() }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in await controller.open(url) }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.accentColor.opacity(0.06))
                    .overlay(Label("Drop a Markdown file to open it", systemImage: "arrow.down.doc").font(.headline))
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if !embedded, let notice = navigation.notice {
                Text(notice).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 6).transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.18), value: showOutline)
        .animation(.smooth(duration: 0.18), value: mode)
    }

    /// Keyboard shortcuts that work wherever the focus is.
    private var shortcuts: some View {
        Group {
            Button("Save") { Task { await controller.save() } }.keyboardShortcut("s", modifiers: .command)
            Button("Save As") { Task { await controller.saveAs() } }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Open") { Task { await controller.openPanel() } }.keyboardShortcut("o", modifiers: .command)
            Button("New") { Task { await controller.newDocument() } }.keyboardShortcut("n", modifiers: .command)
            Button("Export PDF") { Task { await MarkdownExport.exportPDF(controller) } }.keyboardShortcut("p", modifiers: .command)
            Button("Cancel Edit") { blockEdit = nil }.keyboardShortcut(.escape, modifiers: []).disabled(blockEdit == nil || embedded)
            Button("Toggle Preview") { cycleMode() }.keyboardShortcut("\\", modifiers: .command).disabled(embedded)
            Button("Apply Edit") { if let edit = blockEdit { controller.commitBlockEdit(edit, blockText) }; blockEdit = nil }.keyboardShortcut(.return, modifiers: .command).disabled(blockEdit == nil)
        }
        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    private func cycleMode() {
        let all = MDViewMode.allCases
        controller.mode = all[((all.firstIndex(of: controller.mode) ?? 0) + 1) % all.count]
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(controller.displayName).font(.title3.weight(.semibold)).lineLimit(1)
                        .accessibilityIdentifier("md-title")
                    if controller.dirty {
                        Circle().fill(Color.orange).frame(width: 7, height: 7).help("Unsaved changes")
                            .accessibilityLabel("Unsaved changes").accessibilityIdentifier("md-dirty")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("md-subtitle")
            }
            Spacer(minLength: 6)
            if embedded { windowButton } else { modePicker; outlineButton }
            fileMenu
            exportMenu
        }
    }

    private var subtitle: String {
        if let url = controller.fileURL {
            let folder = url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            return controller.saveFailed ? folder + " · not saved" : folder
        }
        return controller.saveFailed ? "Not saved to a file yet · couldn’t keep your draft" : "Not saved to a file yet · kept as a draft"
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(MDViewMode.allCases) { mode in
                let active = controller.mode == mode
                Button { controller.mode = mode } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.symbol).font(.system(size: 11.5, weight: .semibold))
                        Text(mode.title).font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 9).frame(height: 26)
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .background(Capsule(style: .continuous).fill(active ? Color.accentColor : .clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
                .accessibilityValue(active ? "selected" : "")
                .accessibilityIdentifier("md-mode-" + mode.rawValue)
            }
        }
        .padding(2)
        .themedControl(.capsule)
    }

    private var windowButton: some View {
        Button { MarkdownWindow.show() } label: {
            HStack(spacing: 5) {
                Image(systemName: "macwindow").font(.system(size: 12, weight: .semibold))
                Text("Edit in Window").font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 11).frame(height: 30).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .themedControl(.capsule)
        .help("Open the editor, preview and tools in their own window")
        .accessibilityLabel("Edit in Window")
        .accessibilityIdentifier("md-open-window")
    }

    private var outlineButton: some View {
        Button { showOutline.toggle() } label: {
            Image(systemName: "list.bullet.indent").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                .foregroundStyle(showOutline ? Color.accentColor : Color.primary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .themedControl(.circle)
        .help("Outline")
        .accessibilityLabel("Outline")
        .accessibilityValue(showOutline ? "shown" : "hidden")
        .accessibilityIdentifier("md-outline")
    }

    private var fileMenu: some View {
        Menu {
            Button("New", systemImage: "doc.badge.plus") { Task { await controller.newDocument() } }
            Button("Open…", systemImage: "folder") { Task { await controller.openPanel() } }
            Menu("Open Recent", systemImage: "clock") {
                if controller.recents.isEmpty { Text("No recent files") }
                ForEach(controller.recents, id: \.self) { url in
                    Button(url.lastPathComponent) { Task { await controller.open(url) } }
                }
                if !controller.recents.isEmpty {
                    Divider()
                    Button("Clear Menu") { controller.clearRecents() }
                }
            }
            Divider()
            Button("Save", systemImage: "square.and.arrow.down") { Task { await controller.save() } }
                .disabled(!controller.dirty && controller.hasFile)
            Button("Save As…", systemImage: "doc.on.doc") { Task { await controller.saveAs() } }
            Button("Revert to Saved", systemImage: "arrow.uturn.backward") { Task { await controller.revertToSaved() } }
                .disabled(!controller.hasFile || !controller.dirty)
            Button("Show in Finder", systemImage: "magnifyingglass") { controller.revealInFinder() }
                .disabled(!controller.hasFile)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.system(size: 12, weight: .semibold))
                Text("File").font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 11).frame(height: 30)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.capsule)
        .fixedSize()
        .accessibilityLabel("File")
        .accessibilityIdentifier("md-file-menu")
    }

    private var exportMenu: some View {
        Menu {
            Button("Export as HTML…", systemImage: "chevron.left.forwardslash.chevron.right") { Task { await MarkdownExport.exportHTML(controller) } }
            Button("Export as PDF…", systemImage: "doc.richtext") { Task { await MarkdownExport.exportPDF(controller) } }
            Divider()
            Button("Copy HTML", systemImage: "doc.on.doc") { MarkdownExport.copyHTML(controller) }
            Button("Copy Markdown", systemImage: "text.quote") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(controller.text, forType: .string)
                navigation.show("Copied the Markdown")
            }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.circle)
        .fixedSize()
        .disabled(controller.text.isEmpty)
        .accessibilityLabel("Export")
        .accessibilityIdentifier("md-export-menu")
    }

    // MARK: Format row

    /// While editing straight in the preview there is no Markdown on screen, so the buttons format what you selected there.
    private var previewFormatRow: some View {
        let page = previewHandle
        return HStack(spacing: 6) {
            group {
                formatButton("bold", "Bold (⌘B)", "md-bold") { page.exec("bold") }
                formatButton("italic", "Italic (⌘I)", "md-italic") { page.exec("italic") }
                formatButton("strikethrough", "Strikethrough (⇧⌘X)", "md-strike") { page.exec("strikeThrough") }
                formatButton("chevron.left.forwardslash.chevron.right", "Code", "md-code") { page.inlineCode() }
            }
            group {
                Menu {
                    ForEach(1...6, id: \.self) { level in
                        Button("Heading \(level)") { page.exec("formatBlock", "H\(level)") }
                    }
                    Divider()
                    Button("Body Text") { page.exec("formatBlock", "P") }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "textformat.size").font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .frame(width: 38, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Heading")
                .accessibilityLabel("Heading")
                .accessibilityIdentifier("md-heading")
            }
            group {
                formatButton("list.bullet", "Bulleted list", "md-bullets") { page.exec("insertUnorderedList") }
                formatButton("list.number", "Numbered list", "md-numbers") { page.exec("insertOrderedList") }
                formatButton("text.quote", "Quote", "md-quote") { page.exec("formatBlock", "BLOCKQUOTE") }
            }
            Text("Type right in the preview").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
    }

    @ViewBuilder private var formatRow: some View {
        if !embedded && mode == .preview && blockEdit == nil { previewFormatRow } else { sourceFormatRow }
    }

    private var sourceFormatRow: some View {
        let editor = blockEdit != nil ? blockHandle : controller.editor
        return HStack(spacing: 6) {
            group {
                formatButton("bold", "Bold (⌘B)", "md-bold") { editor.wrap("**", placeholder: "bold") }
                formatButton("italic", "Italic (⌘I)", "md-italic") { editor.wrap("*", placeholder: "italic") }
                formatButton("strikethrough", "Strikethrough (⇧⌘X)", "md-strike") { editor.wrap("~~", placeholder: "text") }
                formatButton("chevron.left.forwardslash.chevron.right", "Code (⌘E)", "md-code") { editor.wrap("`", placeholder: "code") }
                formatButton("link", "Link (⌘K)", "md-link") { editor.link() }
            }
            group {
                Menu {
                    ForEach(1...6, id: \.self) { level in
                        Button("Heading \(level)") { editor.heading(level) }
                    }
                    Divider()
                    Button("Body Text") { editor.heading(0) }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "textformat.size").font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .frame(width: 38, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Heading")
                .accessibilityLabel("Heading")
                .accessibilityIdentifier("md-heading")
            }
            group {
                formatButton("list.bullet", "Bulleted list", "md-bullets") { editor.togglePrefix("- ") }
                formatButton("list.number", "Numbered list", "md-numbers") { editor.numberedList() }
                formatButton("checklist", "Task list", "md-tasks") { editor.togglePrefix("- [ ] ") }
                formatButton("text.quote", "Quote", "md-quote") { editor.togglePrefix("> ") }
            }
            group {
                Menu {
                    Button("Table", systemImage: "tablecells") { editor.insertBlock("| Column | Column |\n| --- | --- |\n| Cell | Cell |", selectingFrom: 2, length: 6) }
                    Button("Code Block", systemImage: "curlybraces") { editor.insertBlock("```\ncode\n```", selectingFrom: 4, length: 4) }
                    Button("Image", systemImage: "photo") { editor.insertBlock("![alt text](path/to/image.png)", selectingFrom: 2, length: 8) }
                    Button("Horizontal Rule", systemImage: "minus") { editor.insertBlock("---") }
                    Button("Alert", systemImage: "exclamationmark.bubble") { editor.insertBlock("> [!NOTE]\n> Text", selectingFrom: 12, length: 4) }
                    Divider()
                    Button("Front Matter", systemImage: "text.badge.plus") { controller.insertFrontMatter() }
                        .disabled(controller.output.hasFrontMatter)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .frame(width: 38, height: 26).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Insert")
                .accessibilityLabel("Insert")
                .accessibilityIdentifier("md-insert")
                formatButton("magnifyingglass", "Find (⌘F)", "md-find") { editor.showFind() }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 32)
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) { content() }
            .padding(.horizontal, 3).frame(height: 30)
            .themedControl(.capsule)
    }

    private func formatButton(_ symbol: String, _ help: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        VStack(spacing: 6) {
            if controller.diskChanged {
                banner("This file changed on disk.", symbol: "exclamationmark.arrow.triangle.2.circlepath", tint: .orange, id: "md-disk-banner") {
                    Button("Reload") { controller.reloadFromDisk() }.accessibilityIdentifier("md-reload")
                    Button("Keep Mine") { controller.keepMine() }.accessibilityIdentifier("md-keep")
                }
            }
            if controller.output.blockedRemoteImages > 0, !controller.remoteImagesAllowed, mode != .edit {
                let n = controller.output.blockedRemoteImages
                banner("\(n) picture\(n == 1 ? "" : "s") from the internet \(n == 1 ? "isn’t" : "aren’t") shown.", symbol: "photo.badge.exclamationmark", tint: .blue, id: "md-remote-banner") {
                    Button("Load Pictures") { controller.remoteImagesAllowed = true }.accessibilityIdentifier("md-load-images")
                }
            }
            if controller.previewUndoText != nil {
                banner("Edited in the preview.", symbol: "pencil", tint: .secondary, id: "md-undo-banner") {
                    Button("Undo") { controller.undoPreviewEdit() }.accessibilityIdentifier("md-undo-preview")
                    Button("Dismiss") { controller.dismissPreviewUndo() }
                }
            }
            if let notice = controller.notice {
                banner(notice, symbol: "info.circle", tint: .secondary, id: "md-notice") {
                    Button("Dismiss") { controller.notice = nil }
                }
            }
        }
    }

    private func banner<Actions: View>(_ text: String, symbol: String, tint: Color, id: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.system(size: 12)).lineLimit(2)
            Spacer(minLength: 6)
            actions().buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(tint.opacity(0.22), lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    // MARK: Work area

    private var workArea: some View {
        GeometryReader { proxy in
            let total = proxy.size.width
            let split = mode == .split
            let handle: CGFloat = 8
            let editorWidth = split ? max(220, min(total - 220 - handle, (total - handle) * splitRatio)) : total
            HStack(spacing: 0) {
                if mode != .preview {
                    editorPane.frame(width: editorWidth)
                }
                if split {
                    divider(total: total - handle)
                        .frame(width: handle)
                }
                if mode != .edit {
                    previewPane
                }
            }
            .coordinateSpace(name: "md-work")
        }
    }

    private func divider(total: CGFloat) -> some View {
        Rectangle().fill(Color.clear).contentShape(Rectangle())
            .overlay(Capsule().fill(Color.primary.opacity(0.18)).frame(width: 3, height: 34))
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("md-work")).onChanged { value in
                splitRatio = max(0.25, min(0.75, value.location.x / max(1, total)))
            })
            .accessibilityHidden(true)
    }

    private var editorPane: some View {
        MarkdownEditorView(
            text: $controller.text,
            config: MDEditorConfig(fontSize: CGFloat(fontSize), wraps: wraps, monospaced: monospaced, spellcheck: spellcheck, continueLists: continueLists),
            handle: controller.editor,
            resetToken: controller.externalEdit,
            onCaret: { line, column, words in
                controller.caretLine = line
                controller.caretColumn = column
                controller.selectionWords = words
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
    }

    private var previewPane: some View {
        ZStack {
            MarkdownPreviewView(
                html: controller.output.html, properties: controller.output.properties, remoteImages: controller.remoteImagesAllowed,
                dark: colorScheme == .dark, width: width, serif: serif, fontSize: previewSize, handle: previewHandle,
                onLocalLink: openLocalLink,
                onEditBlock: embedded ? { line, next in
                    blockEdit = controller.beginBlockEdit(line: line, nextLine: next)
                    blockText = blockEdit?.text ?? ""
                } : nil,
                editable: !embedded && mode != .edit,
                onInlineEdit: { start, next, markdown in controller.applyInlineEdit(start: start, next: next, markdown: markdown) }
            )
            if blockEdit != nil { blockEditor }
            if controller.text.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.richtext").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
                    Text("Nothing to preview yet").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
    }

    private var blockEditor: some View {
        VStack(spacing: 0) {
            Color.black.opacity(0.25).onTapGesture { }
            VStack(spacing: 8) {
                HStack {
                    Label("Edit this part", systemImage: "pencil.line").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button("Cancel") { blockEdit = nil }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityIdentifier("md-block-cancel")
                    Button("Done") { if let edit = blockEdit { controller.commitBlockEdit(edit, blockText) }; blockEdit = nil }.buttonStyle(.borderedProminent).controlSize(.small)
                        .accessibilityIdentifier("md-block-done")
                }
                MarkdownEditorView(
                    text: $blockText,
                    config: MDEditorConfig(fontSize: CGFloat(fontSize), wraps: true, monospaced: monospaced, spellcheck: spellcheck, continueLists: continueLists),
                    handle: blockHandle, resetToken: 0, onCaret: { _, _, _ in }
                )
                .frame(minHeight: 90, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                Text("⌘Return to apply, Escape to cancel").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxHeight: 280)
            .background(.regularMaterial)
        }
        .onAppear { DispatchQueue.main.async { blockHandle.focus() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("md-block-editor")
    }

    private func openLocalLink(_ path: String) {
        guard let base = controller.fileURL?.deletingLastPathComponent() else {
            navigation.show("Save the document first to follow links to other files.")
            return
        }
        let target = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else { navigation.show("“\(path)” isn’t there."); return }
        if MarkdownController.textExtensions.contains(target.pathExtension.lowercased()) {
            Task { await controller.open(target) }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }

    // MARK: Outline

    private var outline: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Outline").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            if controller.output.headings.isEmpty {
                Text("Headings you write appear here.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 12)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        let minLevel = controller.output.headings.map(\.level).min() ?? 1
                        ForEach(controller.output.headings) { heading in
                            Button { jump(to: heading) } label: {
                                Text(heading.text.isEmpty ? "Untitled" : heading.text)
                                    .font(.system(size: 12, weight: heading.level <= minLevel ? .semibold : .regular))
                                    .lineLimit(1)
                                    .padding(.leading, CGFloat(heading.level - minLevel) * 12 + 8).padding(.trailing, 8)
                                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("md-outline-item")
                        }
                    }
                    .padding(.horizontal, 4).padding(.bottom, 8)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("md-outline-list")
    }

    private func jump(to heading: MDHeading) {
        if mode != .preview { controller.editor.reveal(line: heading.line) }
        if mode != .edit { previewHandle.scroll(toAnchor: heading.id) }
    }

    // MARK: Status

    private var statusLine: some View {
        let stats = controller.output.stats
        return HStack(spacing: 10) {
            // Keeps clear of the launcher's gear button in the bottom-left corner.
            if embedded { Spacer().frame(width: 44) }
            if mode == .preview {
                Text(embedded ? "Double-click any part to edit it" : "Click in the preview to type").accessibilityIdentifier("md-edit-hint")
            } else {
                Text("Ln \(controller.caretLine), Col \(controller.caretColumn)" + (controller.selectionWords > 0 ? " · \(controller.selectionWords) word\(controller.selectionWords == 1 ? "" : "s") selected" : ""))
                    .accessibilityIdentifier("md-caret")
            }
            Spacer(minLength: 0)
            Text("\(stats.words.formatted()) word\(stats.words == 1 ? "" : "s") · \(stats.characters.formatted()) characters" + (stats.readingMinutes > 0 ? " · \(stats.readingMinutes) min read" : ""))
                .accessibilityIdentifier("md-stats")
            Text(saveState).foregroundStyle(controller.dirty ? Color.orange : Color.secondary).accessibilityIdentifier("md-save-state")
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 22)
    }

    private var saveState: String {
        if controller.saveFailed { return "Not saved" }
        if controller.dirty { return controller.hasFile ? "Edited" : "Unsaved" }
        return controller.hasFile ? "Saved" : "Draft"
    }
}
