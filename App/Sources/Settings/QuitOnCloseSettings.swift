import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct QuitOnCloseSettings: View {
    @AppStorage(QuitOnLastWindow.enabledKey) private var enabled = false
    @State private var model = QuitOnLastWindow.shared

    var body: some View {
        Form {
            Section {
                Toggle("Quit an app when its last window closes", isOn: $enabled)
                    .accessibilityIdentifier("quitonclose-enable")
                    .onChange(of: enabled) { _, _ in QuitOnLastWindow.shared.sync() }
                Label(enabled ? "Active now" : "Off", systemImage: enabled ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(enabled ? Color.green : Color.secondary)
                    .accessibilityIdentifier("quitonclose-status")
            } footer: {
                Text("Closing an app's last window also quits it.")
            }

            Section {
                Label("Close an app's last window (⌘W or the red button).", systemImage: "macwindow")
                Label("The app quits on its own. “Save changes?” dialogs still appear.", systemImage: "bolt.fill")
            } header: {
                Text("How it works")
            } footer: {
                Text("Apps that normally run without a window (menu bar apps and helpers) are never quit. Some apps close their last window while they keep working, such as a screen recorder once capture starts. Those are quit too, unless they are on the Exceptions list.")
            }

            Section {
                ForEach(QuitOnLastWindow.listedProtected.filter {
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
                }, id: \.self) { id in
                    row(id, locked: true)
                }
                ForEach(model.exceptions, id: \.self) { id in row(id, locked: false) }
                Button {
                    addApp()
                } label: {
                    Label("Add app…", systemImage: "plus")
                }
                .accessibilityIdentifier("quitonclose-add")
            } header: {
                Text("Exceptions")
            } footer: {
                Text("Apps on this list stay open even with no windows. Fluence Launcher, the Finder and iPhone Mirroring are always kept.")
            }

            if !model.quitLog.isEmpty {
                Section {
                    ForEach(model.quitLog.prefix(10)) { entry in
                        HStack(spacing: 10) {
                            Image(nsImage: model.icon(for: entry.bundleID)).resizable().frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name)
                                Text(entry.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !model.exceptions.contains(entry.bundleID) {
                                Button("Never quit") { model.addException(entry.bundleID) }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("quitonclose-never-" + entry.bundleID)
                            } else {
                                Text("Kept open").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("Clear list", role: .destructive) { model.clearLog() }
                        .buttonStyle(.borderless)
                } header: {
                    Text("Recently quit")
                } footer: {
                    Text("Apps this feature quit after their last window closed, newest first.")
                }
            }
        }
        .formStyle(.settingsPage)
        .onAppear { QuitOnLastWindow.shared.sync() }
    }

    private func row(_ id: String, locked: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: model.icon(for: id)).resizable().frame(width: 24, height: 24)
            Text(model.name(for: id))
            Spacer()
            if locked {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Always kept open")
            } else {
                Button { model.removeException(id) } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remove \(model.name(for: id)) from the list")
                    .accessibilityIdentifier("quitonclose-remove-" + id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quitonclose-row-" + id)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { model.addException(id) }
        }
    }
}

extension SettingsPane {
    @MainActor static let quitOnClose = SettingsPane(
        id: "quit-on-close", title: "Quit on Last Window", symbol: "xmark.rectangle", tint: .red,
        group: "Mac & Windows", subtitle: "Quit an app automatically when you close its last window.",
        content: { AnyView(QuitOnCloseSettings()) }
    )
}
