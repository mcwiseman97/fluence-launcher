import AppKit
import SwiftUI

struct BackupSettings: View {
    @State private var backup = SettingsBackup.shared
    @State private var latest = SettingsBackup.shared.iCloudCopy
    @State private var confirmRestore = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Save a backup file") {
                    Button("Export…") { backup.export() }
                        .accessibilityIdentifier("backup-export")
                }
                LabeledContent("Restore from a backup file") {
                    Button("Import…") { backup.importFile() }
                        .accessibilityIdentifier("backup-import")
                }
            } header: { Text("File") } footer: {
                Text("One file with your preferences, aliases, shortcuts, snippets and widget data (Scenes, notes and so on). API keys stay in the Keychain and are not included, so they are entered again on a new Mac.")
            }

            Section {
                Toggle("Keep a copy in iCloud Drive", isOn: Binding(get: { backup.icloudEnabled }, set: { backup.setICloud($0) }))
                    .disabled(!SettingsBackup.iCloudAvailable)
                    .accessibilityIdentifier("backup-icloud")
                if let info = latest {
                    LabeledContent("Latest copy") {
                        Text("\(info.machine), \(info.date.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Restore from iCloud…") { confirmRestore = true }
                        Button("Back Up Now") { backup.backUpToICloud(force: true); latest = backup.iCloudCopy }
                    }
                } else if backup.icloudEnabled {
                    HStack {
                        Spacer()
                        Button("Back Up Now") { backup.backUpToICloud(force: true); latest = backup.iCloudCopy }
                    }
                }
                if !SettingsBackup.iCloudAvailable {
                    Text("iCloud Drive isn't turned on for this Mac.").font(.callout).foregroundStyle(.secondary)
                }
            } header: { Text("iCloud Drive") } footer: {
                Text("When on, a copy is written to iCloud Drive whenever something changed, at most every ten minutes. On another Mac, choose Restore from iCloud to bring everything over. Nothing is restored automatically, so one Mac never overwrites another by surprise.")
            }

            if let message = backup.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.settingsPage)
        .onAppear { latest = backup.iCloudCopy }
        .confirmationDialog("Replace this Mac's settings with the iCloud copy?", isPresented: $confirmRestore) {
            Button("Restore and restart", role: .destructive) { backup.restoreFromICloud() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Preferences and widget data are replaced. Snippets that aren't here yet are added. Fluence restarts afterwards.")
        }
    }
}

extension SettingsPane {
    @MainActor static let backup = SettingsPane(
        id: "backup", title: "Backup & Sync", symbol: "icloud.and.arrow.up", tint: .gray,
        group: "About", subtitle: "Export your setup, or keep a copy in iCloud Drive for another Mac.",
        content: { AnyView(BackupSettings()) }
    )
}
