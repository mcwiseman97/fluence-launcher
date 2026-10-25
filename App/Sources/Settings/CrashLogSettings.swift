import AppKit
import SwiftUI

/// Settings → Crash Logs: where unclean exits are recorded.
struct CrashLogSettings: View {
    @AppStorage(CrashLogger.enabledKey) private var enabled = true
    @State private var folder = CrashLogSettings.currentFolder
    @State private var lastQuit = CrashLogger.lastQuitLine(in: CrashLogSettings.currentFolder)

    private static var currentFolder: URL { CrashLogger.logFolder }

    var body: some View {
        Form {
            Section {
                Toggle("Keep a log when Fluence closes unexpectedly", isOn: $enabled)
                    .accessibilityIdentifier("crashlog-enable")
            } footer: {
                Text("When Fluence is opened again after a crash, a force-quit or a kill, it saves a note and any macOS crash report to the folder below and tells you. Everything stays on this Mac.")
            }
            Section("Folder") {
                LabeledContent("Saved to") {
                    Text(folder.path(percentEncoded: false)).textSelection(.enabled).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.open(folder) }
                        .accessibilityIdentifier("crashlog-reveal")
                    Button("Choose…") { choose() }
                        .accessibilityIdentifier("crashlog-choose")
                    Button("Use Default") {
                        CrashLogger.chooseFolder(nil)
                        folder = CrashLogger.logFolder
                    }
                    .accessibilityIdentifier("crashlog-default")
                }
            }
            if let lastQuit {
                Section {
                    Text(lastQuit).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                } header: {
                    Text("Last normal quit")
                } footer: {
                    Text("Shows where the last quit came from (⌘Q, the menu, Restart or another app), so a quit is never mistaken for a crash. The newest \(CrashLogger.keepCount) logs are kept.")
                }
            }
        }
        .formStyle(.settingsPage)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Use Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        CrashLogger.chooseFolder(url)
        folder = CrashLogger.logFolder
        lastQuit = CrashLogger.lastQuitLine(in: folder)
    }
}

extension SettingsPane {
    @MainActor static let crashLogs = SettingsPane(
        id: "crash-logs", title: "Crash Logs", symbol: "ladybug", tint: .red,
        subtitle: "Notice an unexpected close and keep a log of it.",
        content: { AnyView(CrashLogSettings()) }
    )
}
