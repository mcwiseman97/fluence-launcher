import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Settings for the Markdown tool, stored in UserDefaults.
enum MDPrefs {
    static let modeKey = "markdownMode"
    static let fontSizeKey = "markdownFontSize"
    static let wrapKey = "markdownWrap"
    static let syncKey = "markdownSyncScroll"
    static let widthKey = "markdownPreviewWidth"
    static let serifKey = "markdownPreviewSerif"
    static let previewSizeKey = "markdownPreviewSize"
    static let reopenKey = "markdownReopen"
    static let localImagesKey = "markdownLocalImages"
    static let remoteImagesKey = "markdownAlwaysRemoteImages"
    static let exportPropertiesKey = "markdownExportProperties"
    static let continueListsKey = "markdownContinueLists"
    static let autosaveKey = "markdownAutosave"
    static let spellKey = "markdownSpellcheck"
    static let paperKey = "markdownPaper"

    static func bool(_ key: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }
}

enum MDViewMode: String, CaseIterable, Identifiable {
    case edit, split, preview
    var id: String { rawValue }
    var title: String { switch self { case .edit: "Edit"; case .split: "Split"; case .preview: "Preview" } }
    var symbol: String { switch self { case .edit: "pencil.line"; case .split: "rectangle.split.2x1"; case .preview: "doc.richtext" } }
}

/// Where the tool keeps its draft and recent files, readable only by the person.
struct MDStore {
    var root: URL

    static var standard: MDStore {
        if let override = ProcessInfo.processInfo.environment["FLUENCE_MARKDOWN_DIR"], !override.isEmpty { return MDStore(root: URL(fileURLWithPath: override)) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return MDStore(root: support.appendingPathComponent("Fluence Launcher/Markdown", isDirectory: true))
    }

    struct State: Codable {
        var path: String?
        var dirty = false
        var recents: [String] = []
    }

    private var stateURL: URL { root.appendingPathComponent("state.json") }
    private var draftURL: URL { root.appendingPathComponent("draft.md") }

    private func ensureFolder() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func loadState() -> State {
        guard let data = try? Data(contentsOf: stateURL), let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    func saveState(_ state: State) {
        ensureFolder()
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    func loadDraft() -> String? { try? String(contentsOf: draftURL, encoding: .utf8) }

    func saveDraft(_ text: String) {
        ensureFolder()
        try? Data(text.utf8).write(to: draftURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: draftURL.path)
    }
}

/// Runs a dialog with the launcher panel out of the way, the way the other tools do, then brings the panel back.
@MainActor
enum MDDialogs {
    static func run<T>(_ body: @MainActor () -> T) async -> T {
        AppDelegate.shared?.suspendLauncher()
        try? await Task.sleep(for: .milliseconds(120))
        NSApp.activate(ignoringOtherApps: true)
        let result = body()
        AppDelegate.shared?.resumeLauncher()
        return result
    }

    enum Choice { case save, discard, cancel }

    static func unsaved(name: String, verb: String) async -> Choice {
        await run {
            let alert = NSAlert()
            alert.messageText = "Do you want to save the changes to “\(name)”?"
            alert.informativeText = "Your changes will be lost if you \(verb) without saving."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Don’t Save")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: return .save
            case .alertSecondButtonReturn: return .discard
            default: return .cancel
            }
        }
    }

    static func confirm(_ title: String, _ detail: String, ok: String) async -> Bool {
        await run {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            alert.addButton(withTitle: ok)
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}

extension UTType {
    static let markdownText = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText
}

/// The open document: its text, the file behind it, the rendered preview, and everything that happens to them.
@MainActor
@Observable
final class MarkdownController {
    static let shared = MarkdownController()
    /// Whether the tool has been used this run, so quitting doesn't create a draft for people who never opened it.
    private(set) static var isLoaded = false

    static let maxFileSize = 8_000_000
    static let textExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mdx", "txt", "text", "rmd", "qmd"]

    // MARK: State

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            dirty = text != savedText
            scheduleRender()
            scheduleDraft()
        }
    }
    private(set) var fileURL: URL?
    private(set) var savedText = ""
    private(set) var dirty = false
    private(set) var output = MDOutput()
    private(set) var recents: [URL] = []
    var mode: MDViewMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: MDPrefs.modeKey) }
    }
    /// The person allowed `https` images for this document.
    var remoteImagesAllowed = false {
        didSet { if remoteImagesAllowed != oldValue { renderNow() } }
    }
    var outlineOpen = false
    var diskChanged = false
    var saveFailed = false
    var notice: String?
    var caretLine = 1
    var caretColumn = 1
    var selectionWords = 0
    /// Bumped when the text was replaced from outside the editor, so the editor takes the new text and keeps undo.
    private(set) var externalEdit = 0

    let editor = MDEditorHandle()
    let preview = MDPreviewHandle()
    weak var navigation: LauncherNavigation?

    private var lineEnding = "\n"
    private var fileEncoding = String.Encoding.utf8
    private var diskDate: Date?
    private var store: MDStore
    private var renderTask: Task<Void, Never>?
    private var draftTask: Task<Void, Never>?
    private var autosaveTask: Task<Void, Never>?
    private var renderVersion = 0

    var displayName: String { fileURL?.lastPathComponent ?? (output.title.map { $0 } ?? "Untitled") }
    var fileName: String { fileURL?.lastPathComponent ?? "Untitled.md" }
    var hasFile: Bool { fileURL != nil }

    // MARK: Start-up

    init(store: MDStore = .standard) {
        Self.isLoaded = true
        self.store = store
        mode = MDViewMode(rawValue: UserDefaults.standard.string(forKey: MDPrefs.modeKey) ?? "") ?? .split
        let state = store.loadState()
        recents = state.recents.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        restore(state)
        renderNow()
    }

    private func restore(_ state: MDStore.State) {
        let reopen = MDPrefs.bool(MDPrefs.reopenKey, true)
        if reopen, let path = state.path, FileManager.default.fileExists(atPath: path), let loaded = try? read(URL(fileURLWithPath: path)) {
            fileURL = URL(fileURLWithPath: path)
            let draft = store.loadDraft()
            apply(loaded, url: fileURL, persist: false)
            if state.dirty, let draft, draft != loaded.text {
                text = draft
                notice = "Restored your unsaved changes to “\(fileURL?.lastPathComponent ?? "")”."
            }
            return
        }
        if reopen, let draft = store.loadDraft(), !draft.isEmpty {
            text = draft
            savedText = state.path == nil && state.dirty == false ? draft : ""
            dirty = text != savedText
            if let path = state.path { notice = "“\((path as NSString).lastPathComponent)” is no longer there. Your last text is kept here." }
            return
        }
        text = Self.welcome
        savedText = Self.welcome
        dirty = false
    }

    // MARK: Reading and writing files

    struct Loaded { var text: String; var lineEnding: String; var encoding: String.Encoding; var date: Date? }

    enum FileProblem: LocalizedError {
        case tooBig(Int), notText, unreadable

        var errorDescription: String? {
            switch self {
            case .tooBig(let size): "That file is \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)). The Markdown editor opens files up to 8 MB."
            case .notText: "That doesn’t look like a text file."
            case .unreadable: "That file couldn’t be read."
            }
        }
    }

    private func read(_ url: URL) throws -> Loaded {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        if values?.isDirectory == true { throw FileProblem.unreadable }
        if let size = values?.fileSize, size > Self.maxFileSize { throw FileProblem.tooBig(size) }
        guard let data = try? Data(contentsOf: url) else { throw FileProblem.unreadable }
        if data.count > Self.maxFileSize { throw FileProblem.tooBig(data.count) }
        if data.prefix(8192).contains(0) { throw FileProblem.notText }
        var encoding = String.Encoding.utf8
        var string = String(data: data, encoding: .utf8)
        if string == nil {
            var used: UInt = 0
            var lossy = ObjCBool(false)
            let guess = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: nil, usedLossyConversion: &lossy)
            used = guess
            if used != 0, let decoded = String(data: data, encoding: String.Encoding(rawValue: used)) { string = decoded; encoding = String.Encoding(rawValue: used) }
            else if let decoded = String(data: data, encoding: .isoLatin1) { string = decoded; encoding = .isoLatin1 }
        }
        guard var decoded = string else { throw FileProblem.notText }
        let crlf = decoded.utf8.contains(13) && decoded.contains("\r\n")
        if decoded.hasPrefix("\u{FEFF}") { decoded.removeFirst() }
        if decoded.utf8.contains(13) { decoded = decoded.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return Loaded(text: decoded, lineEnding: crlf ? "\r\n" : "\n", encoding: encoding, date: values?.contentModificationDate)
    }

    private func apply(_ loaded: Loaded, url: URL?, persist: Bool = true) {
        fileURL = url
        lineEnding = loaded.lineEnding
        fileEncoding = loaded.encoding
        diskDate = loaded.date
        savedText = loaded.text
        diskChanged = false
        saveFailed = false
        remoteImagesAllowed = MDPrefs.bool(MDPrefs.remoteImagesKey, false)
        text = loaded.text
        dirty = false
        externalEdit += 1
        renderNow()
        if persist {
            persistState()
            store.saveDraft(text)
        }
    }

    // MARK: Commands

    @discardableResult
    func newDocument() async -> Bool {
        guard await resolveUnsaved(verb: "start a new document") else { return false }
        fileURL = nil
        lineEnding = "\n"
        fileEncoding = .utf8
        diskDate = nil
        savedText = ""
        diskChanged = false
        saveFailed = false
        remoteImagesAllowed = MDPrefs.bool(MDPrefs.remoteImagesKey, false)
        text = ""
        dirty = false
        externalEdit += 1
        renderNow()
        persistState()
        store.saveDraft("")
        editor.focus()
        return true
    }

    func openPanel() async {
        guard await resolveUnsaved(verb: "open another file") else { return }
        let url: URL? = await MDDialogs.run {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.markdownText, .plainText, .text]
            panel.allowsOtherFileTypes = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.message = "Choose a Markdown file to open."
            return panel.runModal() == .OK ? panel.url : nil
        }
        if let url { openWithoutAsking(url) }
    }

    /// Opens a file, asking first what to do with unsaved changes.
    @discardableResult
    func open(_ url: URL) async -> Bool {
        if url.standardizedFileURL == fileURL?.standardizedFileURL { return true }
        guard await resolveUnsaved(verb: "open another file") else { return false }
        return openWithoutAsking(url)
    }

    @discardableResult
    func openWithoutAsking(_ url: URL) -> Bool {
        do {
            let loaded = try read(url)
            apply(loaded, url: url)
            addRecent(url)
            notice = nil
            return true
        } catch {
            navigation?.show((error as? FileProblem)?.errorDescription ?? "That file couldn’t be opened.")
            notice = (error as? FileProblem)?.errorDescription ?? "That file couldn’t be opened."
            return false
        }
    }

    func reloadFromDisk() {
        guard let url = fileURL else { return }
        do { apply(try read(url), url: url); navigation?.show("Reloaded from disk") } catch { navigation?.show("Couldn’t reload the file") }
    }

    func revertToSaved() async {
        guard fileURL != nil, dirty else { return }
        if await MDDialogs.confirm("Revert to the saved version?", "Your changes since the last save will be lost.", ok: "Revert") { reloadFromDisk() }
    }

    /// Saves to the file, or asks for a place first when there is none. Returns whether the text is now safe on disk.
    @discardableResult
    func save() async -> Bool {
        guard let url = fileURL else { return await saveAs() }
        if let known = diskDate, let current = Self.modificationDate(url), abs(current.timeIntervalSince(known)) > 0.5 {
            let overwrite = await MDDialogs.confirm("“\(url.lastPathComponent)” changed on disk.", "Saving will replace what is there with your version.", ok: "Overwrite")
            if !overwrite { return false }
        }
        return write(to: url)
    }

    @discardableResult
    func saveAs() async -> Bool {
        let suggestion = fileURL?.lastPathComponent ?? Self.suggestedName(output.title)
        let folder = fileURL?.deletingLastPathComponent()
        let url: URL? = await MDDialogs.run {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.markdownText]
            panel.allowsOtherFileTypes = true
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = suggestion
            if let folder { panel.directoryURL = folder }
            panel.message = "Save the document as a Markdown file."
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url else { return false }
        return write(to: url)
    }

    private func write(to url: URL) -> Bool {
        let permissions = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber
        var body = text
        if lineEnding == "\r\n" { body = body.replacingOccurrences(of: "\n", with: "\r\n") }
        guard let data = body.data(using: fileEncoding) ?? body.data(using: .utf8) else { saveFailed = true; return false }
        do {
            try data.write(to: url, options: .atomic)
            if let permissions { try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path) }
        } catch {
            saveFailed = true
            navigation?.show("Couldn’t save: \(error.localizedDescription)")
            return false
        }
        saveFailed = false
        fileURL = url
        savedText = text
        dirty = false
        diskChanged = false
        diskDate = Self.modificationDate(url)
        addRecent(url)
        renderNow()
        persistState()
        store.saveDraft(text)
        navigation?.show("Saved “\(url.lastPathComponent)”")
        return true
    }

    /// Asks what to do with unsaved changes. True when it is fine to carry on.
    func resolveUnsaved(verb: String) async -> Bool {
        guard dirty, !text.isEmpty else { return true }
        switch await MDDialogs.unsaved(name: fileURL?.lastPathComponent ?? output.title ?? "Untitled", verb: verb) {
        case .save: return await save()
        case .discard: return true
        case .cancel: return false
        }
    }

    /// The person chose their version over the one that changed on disk; the next save replaces it without asking again.
    func keepMine() {
        if let url = fileURL { diskDate = Self.modificationDate(url) }
        diskChanged = false
    }

    func insertFrontMatter() {
        let block = "---\ntitle: Untitled\ntags: []\n---\n\n"
        if !editor.insertAtStart(block, select: NSRange(location: 11, length: 8)) { text = block + text; externalEdit += 1 }
    }

    func revealInFinder() {
        if let url = fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        // Not `resourceValues`: a URL remembers what it read first, so a change made by another app would go unseen.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func suggestedName(_ title: String?) -> String {
        let base = (title ?? "Untitled").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "Untitled" : String(base.prefix(80))) + ".md"
    }

    // MARK: Disk changes

    /// Called when the screen appears or the app comes forward: notices a file that changed under the editor.
    func checkDisk() {
        guard let url = fileURL, let known = diskDate else { return }
        guard let current = Self.modificationDate(url) else { return }
        guard abs(current.timeIntervalSince(known)) > 0.5 else { return }
        if dirty { diskChanged = true } else { reloadFromDisk() }
    }

    // MARK: Recents

    private func addRecent(_ url: URL) {
        recents.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        recents.insert(url, at: 0)
        if recents.count > 10 { recents = Array(recents.prefix(10)) }
    }

    func clearRecents() { recents = []; persistState() }

    private func persistState() {
        store.saveState(MDStore.State(path: fileURL?.path, dirty: dirty, recents: recents.map(\.path)))
    }

    // MARK: Rendering

    private var renderOptions: MDOptions {
        MDOptions(baseDirectory: fileURL?.deletingLastPathComponent(), allowRemoteImages: remoteImagesAllowed,
                  embedLocalImages: MDPrefs.bool(MDPrefs.localImagesKey, true))
    }

    private func scheduleRender() {
        renderTask?.cancel()
        let delay = text.utf8.count > 200_000 ? 350 : 90
        renderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            self?.renderNow()
        }
    }

    func renderNow() {
        renderTask?.cancel()
        renderVersion += 1
        let version = renderVersion
        let source = text
        let options = renderOptions
        if source.utf8.count < 60_000 {
            output = MarkdownEngine.render(source, options: options)
            return
        }
        renderTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { MarkdownEngine.render(source, options: options) }.value
            guard let self, !Task.isCancelled, version == self.renderVersion else { return }
            self.output = result
        }
    }

    // MARK: Draft and autosave

    private func scheduleDraft() {
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            self.store.saveDraft(self.text)
            self.persistState()
        }
        if fileURL != nil, MDPrefs.bool(MDPrefs.autosaveKey, true) {
            autosaveTask?.cancel()
            autosaveTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.autosaveDelay))
                guard !Task.isCancelled, let self, self.dirty, !self.diskChanged, let url = self.fileURL else { return }
                if let known = self.diskDate, let current = Self.modificationDate(url), abs(current.timeIntervalSince(known)) > 0.5 { self.diskChanged = true; return }
                _ = self.write(to: url)
            }
        }
    }

    /// Seconds without an edit before a file is saved by itself.
    static let autosaveDelay = 10.0

    /// Saves the open file now if it has unsaved changes and nothing on disk would be overwritten unseen. Used when the
    /// window closes and when the app quits; a document with no file yet stays a draft.
    func saveIfNeeded() {
        autosaveTask?.cancel()
        guard MDPrefs.bool(MDPrefs.autosaveKey, true), dirty, !diskChanged, let url = fileURL else { return }
        if let known = diskDate, let current = Self.modificationDate(url), abs(current.timeIntervalSince(known)) > 0.5 { diskChanged = true; return }
        _ = write(to: url)
    }

    /// Writes the draft now; called when the screen goes away so nothing typed is lost.
    func flush() {
        draftTask?.cancel()
        store.saveDraft(text)
        persistState()
    }

    // MARK: Editing from the preview

    struct BlockEdit { var start: Int; var end: Int; var text: String }
    /// The text before the last edit made in the preview, for Undo.
    private(set) var previewUndoText: String?

    /// Starts editing the part of the document that begins at the 1-based `line` and ends before `nextLine`.
    func beginBlockEdit(line: Int, nextLine: Int) -> BlockEdit? {
        let lines = text.components(separatedBy: "\n")
        guard line >= 1, line <= lines.count else { return nil }
        var end = nextLine > 0 ? min(lines.count, nextLine - 1) : lines.count
        while end > line, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        return BlockEdit(start: line, end: end, text: lines[(line - 1)..<end].joined(separator: "\n"))
    }

    func commitBlockEdit(_ edit: BlockEdit, _ newText: String) {
        guard newText != edit.text else { return }
        var lines = text.components(separatedBy: "\n")
        guard edit.end <= lines.count else { return }
        previewUndoText = text
        let replacement = newText.trimmingCharacters(in: .newlines).isEmpty ? [] : newText.components(separatedBy: "\n")
        lines.replaceSubrange((edit.start - 1)..<edit.end, with: replacement)
        text = lines.joined(separator: "\n")
        externalEdit += 1
    }

    /// Writes a block edited directly in the preview into the file: the lines from `start` up to the block that follows
    /// (`next`, 0 for the end) become `markdown`. Returns what the preview now shows and where each block starts, so the
    /// page can keep what you are typing instead of being rebuilt.
    func applyInlineEdit(start: Int, next: Int, markdown: String) -> (content: String, lines: [Int]) {
        var lines = text.components(separatedBy: "\n")
        let first = start > 0 ? start : (output.blockLines.first ?? lines.count + 1)
        let startIndex = max(0, min(lines.count, first - 1))
        var endIndex = next > 0 ? max(startIndex, min(lines.count, next - 1)) : lines.count
        let definition = try! NSRegularExpression(pattern: #"^ {0,3}\[[^\]\n]+\]:\s*\S+"#)
        func spare(_ line: String) -> Bool {
            line.trimmingCharacters(in: .whitespaces).isEmpty || definition.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
        }
        while endIndex > startIndex, spare(lines[endIndex - 1]) { endIndex -= 1 }
        let replacement = markdown.isEmpty ? [] : markdown.components(separatedBy: "\n")
        lines.replaceSubrange(startIndex..<endIndex, with: replacement)
        if markdown.isEmpty, startIndex < lines.count, lines[startIndex].trimmingCharacters(in: .whitespaces).isEmpty,
           startIndex == 0 || lines[startIndex - 1].trimmingCharacters(in: .whitespaces).isEmpty { lines.remove(at: startIndex) }
        text = lines.joined(separator: "\n")
        renderTask?.cancel()
        renderVersion += 1
        output = MarkdownEngine.render(text, options: renderOptions)
        return (MarkdownPage.propertiesHTML(output.properties) + output.html, output.blockLines)
    }

    func undoPreviewEdit() {
        guard let old = previewUndoText else { return }
        previewUndoText = nil
        text = old
        externalEdit += 1
    }

    func dismissPreviewUndo() { previewUndoText = nil }

    // MARK: Outside edits (Jarvis, drops)

    /// Puts text into the document the way typing would: undoable in the editor.
    func append(_ addition: String) {
        var piece = addition
        if !text.isEmpty, !text.hasSuffix("\n") { piece = "\n" + piece }
        if !text.isEmpty { piece = (text.hasSuffix("\n\n") ? "" : (text.hasSuffix("\n") ? "\n" : "")) + piece }
        if !editor.append(piece) { text += piece }
    }

    func replaceAll(with newText: String) {
        if !editor.replaceAll(newText) { text = newText; externalEdit += 1 }
    }

    // MARK: Welcome

    static let welcome = """
    ---
    title: Welcome to Markdown
    tags: [notes, markdown]
    ---

    # Welcome to Markdown

    Write on the left, read on the right. Everything stays on your Mac, and the preview never runs scripts or loads anything from the internet unless you allow it.

    ## What it understands

    - **Bold**, *italic*, ~~strikethrough~~, `code` and [links](https://www.markdownguide.org)
    - [x] Task lists
    - [ ] Tables, code and alerts

    > [!TIP]
    > Press ⌘S to save, and use the menu at the top to open a file or export HTML or PDF.

    | Shortcut | Does |
    | --- | --- |
    | ⌘B | Bold |
    | ⌘I | Italic |
    | ⌘K | Link |

    ```swift
    func greet(_ name: String) -> String {
        "Hello, \\(name)!" // colours come from the language
    }
    ```
    """
}
