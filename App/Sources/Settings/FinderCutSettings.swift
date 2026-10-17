import SwiftUI

struct FinderCutSettings: View {
    @AppStorage(FinderCutPaste.enabledKey) private var enabled = true
    @AppStorage(FinderCutPaste.panelKey) private var showPanel = true
    @State private var model = FinderCutPaste.shared

    var body: some View {
        Form {
            Section {
                Toggle("Cut & paste files in Finder", isOn: $enabled)
                    .accessibilityIdentifier("cutpaste-enable")
                Toggle("Show floating panel", isOn: $showPanel)
                    .disabled(!enabled)
                    .accessibilityIdentifier("cutpaste-panel-toggle")
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let status = model.status
                    switch status {
                    case .ready:
                        Label("Ready to cut in Finder", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityIdentifier("cutpaste-status")
                    case .needsAccessibility:
                        HStack {
                            Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Spacer()
                            Button("Allow…") {
                                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                            }
                            Button("Retry") { FinderCutPaste.shared.sync() }
                        }
                        .accessibilityIdentifier("cutpaste-status")
                    case .off:
                        Label("Off", systemImage: "circle").foregroundStyle(.secondary)
                            .accessibilityIdentifier("cutpaste-status")
                    }
                }
            } footer: {
                Text("Use ⌘X to cut and ⌘V to move files and folders in Finder. A floating indicator lists the cut files while Finder is active.")
            }

            Section {
                step(keys: ["⌘", "X"], text: "Select items in Finder and press ⌘X to cut them.")
                step(keys: ["⌘", "V"], text: "Open the destination folder and press ⌘V to move them there.")
            } header: {
                Text("How to use")
            } footer: {
                Text("In text fields (like when renaming), ⌘X and ⌘V keep working as usual. A move can be undone from the panel for a few seconds. Without anything cut, ⌘V is Finder's normal paste.")
            }
        }
        .formStyle(.settingsPage)
        .onChange(of: enabled) { _, _ in FinderCutPaste.shared.sync() }
        .onChange(of: showPanel) { _, _ in FinderCutPaste.shared.refreshPanel() }
    }

    private func step(keys: [String], text: String) -> some View {
        HStack(spacing: 8) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .frame(minWidth: 30, minHeight: 28)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            Text(text)
        }
    }
}

extension SettingsPane {
    @MainActor static let finderCut = SettingsPane(
        id: "finder-cut-paste", title: "Finder Cut & Paste", symbol: "scissors", tint: .teal,
        group: "Mac & Windows", subtitle: "Move files and folders in Finder with ⌘X and ⌘V.",
        content: { AnyView(FinderCutSettings()) }
    )
}
