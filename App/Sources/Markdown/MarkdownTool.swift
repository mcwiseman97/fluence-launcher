import SwiftUI

extension LauncherTool {
    @MainActor static let markdown = LauncherTool(
        id: "markdown", title: "Markdown",
        summary: "Write Markdown with a live preview, open and save .md files, and export HTML or PDF",
        symbol: "text.badge.checkmark", tint: .teal,
        keywords: ["markdown", "md", "readme", "markdown preview", "front matter", "export pdf", "typora", "obsidian"],
        screen: { dismiss in AnyView(MarkdownScreen(dismiss: dismiss)) },
        options: { AnyView(MarkdownOptions()) },
        jarvis: [.markdown]
    )
}

/// The tool's page in Settings.
struct MarkdownOptions: View {
    @AppStorage(MDPrefs.fontSizeKey) private var fontSize = 13
    @AppStorage(MDPrefs.wrapKey) private var wraps = true
    @AppStorage("markdownMonospaced") private var monospaced = true
    @AppStorage(MDPrefs.continueListsKey) private var continueLists = true
    @AppStorage(MDPrefs.spellKey) private var spellcheck = false
    @AppStorage(MDPrefs.syncKey) private var sync = true
    @AppStorage(MDPrefs.widthKey) private var width = MarkdownPage.Width.comfortable.rawValue
    @AppStorage(MDPrefs.serifKey) private var serif = false
    @AppStorage(MDPrefs.previewSizeKey) private var previewSize = 16
    @AppStorage(MDPrefs.localImagesKey) private var localImages = true
    @AppStorage(MDPrefs.remoteImagesKey) private var remoteImages = false
    @AppStorage(MDPrefs.reopenKey) private var reopen = true
    @AppStorage(MDPrefs.autosaveKey) private var autosave = true
    @AppStorage(MDPrefs.exportPropertiesKey) private var exportProperties = false
    @AppStorage(MDPrefs.paperKey) private var paper = "auto"
    @AppStorage(MDPrefs.modeKey) private var mode = MDViewMode.split.rawValue

    var body: some View {
        Section("Editor") {
            Picker("Open in", selection: $mode) {
                ForEach(MDViewMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Stepper("Text size: \(fontSize) pt", value: $fontSize, in: 10...24)
            Toggle("Use a monospaced font", isOn: $monospaced)
            Toggle("Wrap long lines", isOn: $wraps)
            Toggle("Continue lists and quotes when pressing Return", isOn: $continueLists)
            Toggle("Check spelling while typing", isOn: $spellcheck)
        }
        Section("Preview") {
            Picker("Reading width", selection: $width) {
                ForEach(MarkdownPage.Width.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            Stepper("Text size: \(previewSize) pt", value: $previewSize, in: 12...24)
            Toggle("Use a serif font", isOn: $serif)
            Toggle("Keep the preview lined up with the editor as you scroll", isOn: $sync)
        }
        Section {
            Toggle("Show pictures that sit next to the file", isOn: $localImages)
            Toggle("Always load pictures from the internet", isOn: $remoteImages)
        } header: {
            Text("Pictures")
        } footer: {
            Text("Pictures from the internet are held back until you press Load Pictures, because loading one tells its server you opened this file. Pictures from your own folders are read by the app and never leave your Mac.")
        }
        Section("Files") {
            Toggle("Reopen the document you were on", isOn: $reopen)
            Toggle("Save the file after \(Int(MarkdownController.autosaveDelay)) seconds without edits, and when the window closes", isOn: $autosave)
            Toggle("Include front matter in exported pages", isOn: $exportProperties)
            Picker("PDF paper", selection: $paper) {
                Text("Match my region").tag("auto")
                Text("US Letter").tag("letter")
                Text("A4").tag("a4")
            }
        }
        Section("How it works") {
            Label("Type “markdown” in the launcher. Write on the left; the preview on the right updates as you type. Drag the divider, or pick Edit or Preview for one pane.", systemImage: "rectangle.split.2x1")
            Label("⌘B bold, ⌘I italic, ⌘K link, ⌘E code, ⇧⌘X strikethrough. Tab indents a list item, Return continues it, ⌘F finds.", systemImage: "keyboard")
            Label("⌘S saves, ⇧⌘S saves as, ⌘O opens, ⌘N starts a new document, ⌘\\ switches between Edit, Split and Preview, ⌘P exports a PDF.", systemImage: "square.and.arrow.down")
            Label("A block of “key: value” lines between two --- lines at the top is front matter. The preview shows it as a card; exports leave it out unless you ask.", systemImage: "list.bullet.rectangle")
            Label("Tables, task lists, strikethrough, GitHub-style alerts (> [!NOTE]) and colored code blocks are supported.", systemImage: "checklist")
        }
        Section("Safety") {
            Label("The preview never runs scripts. Raw HTML in a document is cleaned down to simple formatting tags; scripts, frames, forms and styles are shown as text or dropped.", systemImage: "lock.shield")
            Label("Links only open web, email and phone addresses, in your browser. A link to another Markdown file opens it here.", systemImage: "link")
            Label("Your draft is kept in Application Support/Fluence Launcher/Markdown, readable only by you, so nothing typed is lost. Saving never replaces a file that changed on disk without asking.", systemImage: "externaldrive")
        }
    }
}
