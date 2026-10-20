import AppKit
import SwiftUI

struct DMGInstallSettings: View {
    @AppStorage(DMGAutoInstall.enabledKey) private var enabled = true
    @AppStorage(DMGAutoInstall.existingKey) private var existing = DMGAutoInstall.ExistingPolicy.ask.rawValue
    @AppStorage(DMGAutoInstall.untrustedKey) private var untrusted = DMGAutoInstall.UntrustedPolicy.ask.rawValue
    @AppStorage(DMGAutoInstall.ejectKey) private var eject = true
    @AppStorage(DMGAutoInstall.trashKey) private var trashImage = true
    @State private var model = DMGAutoInstall.shared

    var body: some View {
        Form {
            Section {
                Toggle("Install apps from disk images automatically", isOn: $enabled)
                    .accessibilityIdentifier("dmginstall-enable")
                    .onChange(of: enabled) { _, _ in DMGAutoInstall.shared.sync() }
                Label(enabled ? "Active now" : "Off", systemImage: enabled ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(enabled ? Color.green : Color.secondary)
                    .accessibilityIdentifier("dmginstall-status")
            } footer: {
                Text("Open a .dmg and its app is copied to Applications for you, then the disk image is ejected.")
            }

            Section {
                Label("The app must be signed and accepted by Gatekeeper, or you decide.", systemImage: "checkmark.shield")
                Label("A disk image with several apps, an installer package, or no app is left open.", systemImage: "square.stack.3d.up")
            } header: {
                Text("How it works")
            } footer: {
                Text("Only an app sitting at the top of the disk image is installed, alone or beside an Applications shortcut. Fluence never runs installers or scripts.")
            }

            Section {
                Picker("If the app is already installed", selection: $existing) {
                    ForEach(DMGAutoInstall.ExistingPolicy.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("dmginstall-existing")
                Picker("Unsigned or unverified apps", selection: $untrusted) {
                    ForEach(DMGAutoInstall.UntrustedPolicy.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("dmginstall-untrusted")
            } header: {
                Text("Safety")
            } footer: {
                Text("Replacing always moves the old app to the Trash. It still asks before installing an older version, or an app that looks different from the one installed.")
            }

            Section {
                Toggle("Eject the disk image after installing", isOn: $eject)
                    .accessibilityIdentifier("dmginstall-eject")
                Toggle("Move the .dmg file to the Trash after ejecting", isOn: $trashImage)
                    .disabled(!eject)
                    .accessibilityIdentifier("dmginstall-trash")
            } header: {
                Text("Afterwards")
            }

            if !model.log.isEmpty {
                Section {
                    ForEach(model.log.prefix(10)) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol(entry.outcome)).foregroundStyle(tint(entry.outcome)).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.version.map { "\(entry.name) \($0)" } ?? entry.name)
                                Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                                Text(entry.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary)
                            }
                            Spacer()
                            if let path = entry.path, FileManager.default.fileExists(atPath: path) {
                                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Button("Clear list", role: .destructive) { model.clearLog() }
                        .buttonStyle(.borderless)
                } header: {
                    Text("Recent installs")
                }
            }
        }
        .formStyle(.settingsPage)
        .onAppear { DMGAutoInstall.shared.sync() }
    }

    private func symbol(_ outcome: DMGAutoInstall.Record.Outcome) -> String {
        switch outcome {
        case .installed, .replaced: "checkmark.circle.fill"
        case .skipped: "minus.circle.fill"
        case .refused: "exclamationmark.shield.fill"
        case .failed: "xmark.octagon.fill"
        case .left: "questionmark.circle.fill"
        }
    }

    private func tint(_ outcome: DMGAutoInstall.Record.Outcome) -> Color {
        switch outcome {
        case .installed, .replaced: .green
        case .skipped: .secondary
        case .refused, .left: .orange
        case .failed: .red
        }
    }
}

extension SettingsPane {
    @MainActor static let dmgInstall = SettingsPane(
        id: "dmg-install", title: "DMG Auto-Install", symbol: "externaldrive.badge.checkmark", tint: .teal,
        group: "Mac & Windows", subtitle: "Open a disk image and its app installs itself.",
        content: { AnyView(DMGInstallSettings()) }
    )
}
