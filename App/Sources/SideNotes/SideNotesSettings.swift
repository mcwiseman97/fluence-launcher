import AppKit
import FluenceTools
import SwiftUI

/// The options on the Side Notes settings page (under the tool's own enable switch and shortcut).
struct SideNotesSettings: View {
    @State private var settings = SideNotesSettingsStore.shared
    @State private var iCloud = SideNotesStore.usesICloud
    @State private var backups: [URL] = []
    @State private var message: String?
    private static let families = NSFontManager.shared.availableFontFamilies

    private func bind<Value>(_ path: WritableKeyPath<SideNotesConfig, Value>) -> Binding<Value> {
        Binding(get: { settings.config[keyPath: path] }, set: { settings.config[keyPath: path] = $0 })
    }

    private func hexBinding(_ path: WritableKeyPath<SideNotesConfig, String>) -> Binding<Color> {
        Binding(get: { Color(nsColor: NSColor(sideHex: settings.config[keyPath: path]) ?? .gray) },
                set: { if let hex = NoteLettering.hex($0) { settings.config[keyPath: path] = hex } })
    }

    var body: some View {
        Section {
            Picker("Screen side", selection: bind(\.edge)) {
                ForEach(SideEdge.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("sidenotes-edge")
            LabeledContent("Width") {
                Slider(value: bind(\.width), in: 280...680)
                    .frame(width: 200)
            }
            Toggle("Show the Open Bar at the screen edge", isOn: bind(\.showOpenBar))
                .accessibilityIdentifier("sidenotes-openbar")
            if settings.config.showOpenBar {
                Toggle("On every display with a free edge", isOn: bind(\.openBarOnAllScreens))
            }
            Toggle("Open when the pointer rests against the edge", isOn: bind(\.hotSide))
            if settings.config.hotSide {
                Picker("Delay", selection: bind(\.hotSideDelay)) {
                    Text("None").tag(0.0)
                    Text("Short").tag(0.25)
                    Text("Longer").tag(0.6)
                }
            }
            Toggle("Close when you click somewhere else", isOn: bind(\.hideOnOutsideClick))
            Toggle("Show an icon in the menu bar", isOn: bind(\.menuBarIcon))
        } header: {
            Text("Panel")
        } footer: {
            Text("Drag the Open Bar to move it, or the panel's inner edge to resize it. The pin button keeps the panel open.")
        }

        Section {
            Toggle("Tap ⌃⌥⌘ to open or close", isOn: bind(\.modifierTap))
            LabeledContent("New note") { ShortcutRecorder(id: ShortcutStore.toolKey(LauncherTool.sideNoteNew.id)) }
            LabeledContent("New note from clipboard") { ShortcutRecorder(id: ShortcutStore.toolKey(LauncherTool.sideNoteClipboard.id)) }
            LabeledContent("Search from the launcher") { ShortcutRecorder(id: ShortcutStore.toolKey(LauncherTool.sideNoteSearch.id)) }
        } header: {
            Text("Global shortcuts")
        } footer: {
            Text("The shortcut above opens and closes the panel. In the panel: ⌘N new, ⌘F search, ⌥⌘V from clipboard, ⇧⌘N new folder, ⇧⌘M move note, ⌘0 to ⌘9 switch folder, Esc close.")
        }

        Section("Look") {
            Picker("Theme", selection: bind(\.theme)) {
                ForEach(SideThemeID.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("sidenotes-theme")
            if settings.config.theme == .glass {
                Picker("Light or dark", selection: bind(\.appearance)) {
                    ForEach(SideAppearance.allCases) { Text($0.title).tag($0) }
                }
            }
            if settings.config.theme == .custom {
                ColorPicker("Background", selection: hexBinding(\.customBackground), supportsOpacity: false)
                ColorPicker("Notes", selection: hexBinding(\.customCard), supportsOpacity: false)
                ColorPicker("Text", selection: hexBinding(\.customText), supportsOpacity: false)
                ColorPicker("Accent", selection: hexBinding(\.customAccent), supportsOpacity: false)
            }
            Picker("Show note colors as", selection: bind(\.colorStyle)) {
                ForEach(SideColorStyle.allCases) { Text($0.title).tag($0) }
            }
            Picker("Font", selection: bind(\.font)) {
                Text("System").tag("system")
                Text("Rounded").tag("rounded")
                Text("Serif").tag("serif")
                Text("Monospaced").tag("mono")
                Divider()
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
            }
            Stepper("Text size: \(settings.config.fontSize.formatted()) pt", value: bind(\.fontSize), in: 11...24, step: 0.5)
            Stepper("Line spacing: \(Int(settings.config.lineSpacing)) pt", value: bind(\.lineSpacing), in: 0...12, step: 1)
        }

        Section {
            Toggle("Keep notes in iCloud Drive", isOn: Binding(get: { iCloud }, set: { on in
                SideNotesStore.shared.setICloud(on)
                iCloud = SideNotesStore.usesICloud
                message = SideNotesStore.shared.problem
                SideNotesStore.shared.problem = nil
            }))
            .disabled(!SideNotesStore.iCloudAvailable)
            .accessibilityIdentifier("sidenotes-icloud")
            LabeledContent("Notes folder") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([SideNotesStore.shared.disk.root]) }
            }
            LabeledContent("Backups") {
                HStack {
                    Button("Back Up Now") {
                        message = SideNotesStore.shared.backUpNow() ? "Backed up." : "There is nothing to back up yet."
                        loadBackups()
                    }
                    Menu("Restore") {
                        ForEach(backups, id: \.self) { url in
                            Button(url.lastPathComponent) {
                                SideNotesStore.shared.restoreBackup(url)
                                message = SideNotesStore.shared.problem
                                SideNotesStore.shared.problem = nil
                            }
                        }
                    }
                    .disabled(backups.isEmpty)
                    .fixedSize()
                    Button("Show") { NSWorkspace.shared.open(SideNotesStore.backupsFolder) }
                        .disabled(backups.isEmpty)
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        } header: {
            Text("Storage")
        } footer: {
            Text("Each note is a Markdown file. A backup is made every day you use Side Notes and the last 14 are kept. Restoring only adds back what is missing. With iCloud Drive on, your other Macs see the same notes, and the Files app on iPhone can read them. Turning it on or off copies notes; none are removed.")
        }
        .onAppear(perform: loadBackups)

        Section {
            Text("""
            Shortcuts: Create Side Note, Add to Side Note, Find Side Notes, Get Side Note, New Side Folder, Show Side Notes.
            AppleScript: create side note, create side folder, list side folders, search side notes, get side note, change side note, show side notes.
            Links: fluence://sidenote/…, fluence://sidefolder/…, fluence://sidenotes/new?text=…
            """)
            .font(.callout)
            .textSelection(.enabled)
        } header: {
            Text("Automation")
        }
    }

    private func loadBackups() { backups = SideNotesDisk.backups(in: SideNotesStore.backupsFolder) }
}
