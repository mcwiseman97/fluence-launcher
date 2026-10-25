import AppKit
import SwiftUI

/// The newer parts of Settings → Fluence Dock: motion, Spaces, keyboard control and layout backups.
struct DockExtrasSettings: View {
    let profileID: UUID
    @State private var store = DockProfileStore.shared
    @AppStorage(DockSpaces.privateKey) private var privateSpaces = false
    @AppStorage(DockBackups.enabledKey) private var autoBackup = true
    @State private var backups: [DockBackups.Entry] = []
    @State private var backupNote: String?

    private func binding<Value>(_ keyPath: WritableKeyPath<DockProfile, Value>) -> Binding<Value> {
        Binding(get: { store.profile(profileID)?[keyPath: keyPath] ?? DockProfile(name: "")[keyPath: keyPath] },
                set: { value in store.update(profileID) { $0[keyPath: keyPath] = value } })
    }

    var body: some View {
        Group {
            motionSection
            spacesSection
            keyboardSection
            backupSection
        }
    }

    // MARK: Motion

    private var motionSection: some View {
        Section {
            Toggle("Bounce an app's tile while it opens", isOn: binding(\.features.launchBounce))
                .accessibilityIdentifier("fdock-feature-launchbounce")
            Toggle("Hop a tile when its app gets a new badge", isOn: binding(\.features.attentionBounce))
                .accessibilityIdentifier("fdock-feature-attentionbounce")
        } header: {
            Text("Motion")
        } footer: {
            Text("Magnify (above) swells the tile under the pointer and its neighbours with a spring. With Reduce Motion on in System Settings › Accessibility, nothing travels: the swell is smaller and plain, and bounces become a soft pulse.")
        }
    }

    // MARK: Spaces

    private var spacesSection: some View {
        Section {
            Toggle("Know which desktop each window is on (private macOS interface)", isOn: $privateSpaces)
                .accessibilityIdentifier("fdock-spaces-private")
                .onChange(of: privateSpaces) {
                    DockAppIntel.shared.refreshWindows(force: true)
                    FluenceDockController.shared.layout()
                }
            if !DockSpaces.isAvailable {
                Label("This version of macOS doesn't offer the calls this needs, so it stays off.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
            Toggle("Mark apps that have windows on other desktops", isOn: binding(\.features.spaceIndicators))
                .disabled(!privateSpaces || !DockSpaces.isAvailable)
                .accessibilityIdentifier("fdock-feature-spaces")
        } header: {
            Text("Spaces")
        } footer: {
            Text("macOS has no public way to ask which desktop a window is on, so this uses the system's private Spaces calls. They are looked up by name when needed, nothing is changed except switching desktop when you click a numbered mark, and with the switch off none of it runs. Right-clicking an app lists its windows either way, and clicking an app always brings its windows forward.")
        }
    }

    // MARK: Keyboard

    private var keyboardSection: some View {
        Section {
            Toggle("Control the dock from the keyboard", isOn: binding(\.features.keyboardControl))
                .accessibilityIdentifier("fdock-feature-keyboard")
            LabeledContent("Shortcut") { ShortcutRecorder(id: FluenceDockController.focusShortcutID) }
        } header: {
            Text("Keyboard")
        } footer: {
            Text("The shortcut puts the keyboard on the dock without making Fluence the front app. Arrow keys (or Tab) move between tiles, Return opens one, Space shows an app's windows (then arrows choose and Return raises one), 1–9 and 0 jump to a slot, letters jump to a name, and Escape gives the keyboard back. Every move is announced by VoiceOver.")
        }
    }

    // MARK: Backups

    private var backupSection: some View {
        Section {
            Toggle("Keep automatic backups of my docks", isOn: $autoBackup)
                .accessibilityIdentifier("fdock-backup-auto")
            HStack {
                Button("Export Layout…") { DockLayoutTransfer.export() }
                    .accessibilityIdentifier("fdock-export")
                Button("Import Layout…") { DockLayoutTransfer.importLayout(); reload() }
                    .accessibilityIdentifier("fdock-import")
                Spacer()
                Button("Back Up Now") {
                    backupNote = DockLayoutTransfer.backUpNow() ? "Backed up." : "Nothing has changed since the last backup."
                    reload()
                }
                .accessibilityIdentifier("fdock-backup-now")
            }
            if let backupNote { Text(backupNote).font(.callout).foregroundStyle(.secondary) }
            if backups.isEmpty {
                Text("No backups yet.").foregroundStyle(.secondary)
            } else {
                ForEach(backups.prefix(8)) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            Text("\(entry.profiles) profile\(entry.profiles == 1 ? "" : "s"), \(entry.tiles) tile\(entry.tiles == 1 ? "" : "s")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Restore…") { DockLayoutTransfer.restore(entry); reload() }
                            .accessibilityIdentifier("fdock-restore-" + entry.url.lastPathComponent)
                    }
                }
                Button("Show Backups in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backups[0].url]) }
                    .buttonStyle(.link)
            }
        } header: {
            Text("Layout Backups")
        } footer: {
            Text("Your docks are copied when Fluence starts and, after changes, at most every fifteen minutes; the newest \(DockBackups.keep) are kept. Export writes one file you can keep or move to another Mac; Import checks a file before using it and can add its docks beside yours instead of replacing them.")
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        backups = DockBackups.entries(in: store.backupDirectory)
    }
}
