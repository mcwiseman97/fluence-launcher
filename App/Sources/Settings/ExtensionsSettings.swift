import AppKit
import FluenceApps
import FluenceExtensions
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Extensions: what is installed, what each extension may do, and the tools for writing your own.
struct ExtensionsSettings: View {
    @Environment(ExtensionManager.self) private var extensions
    @Environment(UsageStore.self) private var usage
    @AppStorage("extensionHotReload") private var hotReload = true
    @State private var pendingInstall: PendingInstall?
    @State private var removing: ExtensionManifest?
    @State private var showNewExtension = false
    @State private var newName = ""
    @State private var message: String?
    @State private var messageIsError = false
    @State private var records: [String: InstalledExtension] = [:]

    struct PendingInstall: Identifiable {
        let id = UUID()
        let source: URL
        let manifest: ExtensionManifest
    }

    var body: some View {
        Form {
            Section {
                if extensions.extensions.isEmpty {
                    ContentUnavailableView("No Extensions", systemImage: "puzzlepiece.extension",
                                           description: Text("Install one from a folder or zip, browse the Extension Store, or create your own."))
                }
                ForEach(extensions.extensions) { manifest in
                    ExtensionRow(manifest: manifest, origin: origin(of: manifest), enabled: enabledBinding(for: manifest),
                                 remove: ExtensionPaths.isBundled(extensions.folders[manifest.id]) ? nil : { removing = manifest })
                }
                ForEach(extensions.loadErrors.sorted(by: { $0.key < $1.key }), id: \.key) { folder, message in
                    Label("\(folder): \(message)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("extension-error-" + folder)
                }
            } header: {
                Text("Installed")
            } footer: {
                Text("Turn an extension off to hide it from the launcher without removing it. Each permission can be switched off on its own.")
            }

            if let message {
                Section {
                    Label(message, systemImage: messageIsError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(messageIsError ? .red : .green)
                        .accessibilityIdentifier("extension-message")
                }
            }

            Section {
                LabeledContent("Install an extension") {
                    Button("Choose Folder or Zip…", action: chooseSource)
                        .accessibilityIdentifier("extension-install-local")
                }
                LabeledContent("Start your own") {
                    Button("New Extension…") { newName = ""; showNewExtension = true }
                        .accessibilityIdentifier("extension-new")
                }
            } header: {
                Text("Add")
            } footer: {
                Text("New Extension makes a working starter in the Extensions folder and opens it in Finder.")
            }

            Section {
                Toggle("Reload automatically when files change", isOn: $hotReload)
                    .accessibilityIdentifier("extension-hot-reload")
                LabeledContent("Extensions folder") {
                    HStack {
                        Button("Reload") { reload() }
                            .accessibilityIdentifier("extension-reload")
                        Button("Open in Finder") {
                            ExtensionPaths.ensureUserFolder()
                            NSWorkspace.shared.open(ExtensionPaths.user)
                        }
                        .accessibilityIdentifier("extension-open-folder")
                    }
                }
                LabeledContent("Extension guide") {
                    Button("Open Guide") { openGuide() }
                        .accessibilityIdentifier("extension-open-guide")
                }
            } header: {
                Text("For Developers")
            } footer: {
                Text("Edit an extension's files and save: the launcher picks up the change in a moment.")
            }
        }
        .formStyle(.settingsPage)
        .onAppear { records = ExtensionInstaller.loadRecords(in: ExtensionPaths.user) }
        .alert("Install “\(pendingInstall?.manifest.name ?? "")”?", isPresented: Binding(get: { pendingInstall != nil }, set: { if !$0 { pendingInstall = nil } }),
               presenting: pendingInstall) { pending in
            Button("Install") { install(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(permissionSummary(of: pending.manifest))
        }
        .alert("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { manifest in
            Button("Remove", role: .destructive) { remove(manifest) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its files and any data it saved are deleted.")
        }
        .alert("New Extension", isPresented: $showNewExtension) {
            TextField("Name", text: $newName)
            Button("Create") { createExtension() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Give it a name. A starter extension is created in the Extensions folder.")
        }
    }

    // MARK: Rows

    private func origin(of manifest: ExtensionManifest) -> String {
        if ExtensionPaths.isBundled(extensions.folders[manifest.id]) { return "Built in" }
        switch records[manifest.id]?.source {
        case "registry": return "From the Extension Store"
        case "zip": return "Installed from a zip"
        case "folder": return "Installed from a folder"
        default: return "In your Extensions folder"
        }
    }

    private func enabledBinding(for manifest: ExtensionManifest) -> Binding<Bool> {
        let id = "command:" + manifest.id
        return Binding(get: { !usage.isDisabled(id) }, set: { usage.setDisabled(id, !$0) })
    }

    private func permissionSummary(of manifest: ExtensionManifest) -> String {
        let permissions = manifest.requestedPermissions.sorted { $0.rawValue < $1.rawValue }
        guard !permissions.isEmpty else { return "\(manifest.name) \(manifest.displayVersion) asks for no special access." }
        let lines = permissions.map { "• \($0.title). \($0.warning)" }.joined(separator: "\n")
        return "\(manifest.name) \(manifest.displayVersion) asks to:\n\(lines)\n\nOnly install extensions you trust."
    }

    // MARK: Actions

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.title = "Choose an extension folder or zip"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.zip, .folder]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            let manifest = isDirectory.boolValue ? try ExtensionInstaller.validate(folder: url) : try ExtensionInstaller.preview(zip: url)
            pendingInstall = PendingInstall(source: url, manifest: manifest)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func install(_ pending: PendingInstall) {
        do {
            let manifest = try ExtensionInstaller.install(from: pending.source, into: ExtensionPaths.user, reserved: ExtensionPaths.bundledIDs)
            reload()
            show("Installed “\(manifest.name)” \(manifest.displayVersion).", isError: false)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func remove(_ manifest: ExtensionManifest) {
        extensions.clearData(of: manifest.id)
        do {
            try ExtensionInstaller.uninstall(id: manifest.id, from: ExtensionPaths.user)
            ExtensionPermissionStore.forget(manifest.id)
            reload()
            show("Removed “\(manifest.name)”.", isError: false)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func createExtension() {
        do {
            let folder = try ExtensionScaffold.create(named: newName, in: ExtensionPaths.user)
            reload()
            NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent("main.js")])
            show("Created \(folder.lastPathComponent). Edit main.js and save to see changes.", isError: false)
        } catch {
            show(error.localizedDescription, isError: true)
        }
    }

    private func reload() {
        Task {
            await extensions.reload(from: ExtensionManager.searchDirectories)
            records = ExtensionInstaller.loadRecords(in: ExtensionPaths.user)
        }
    }

    private func openGuide() {
        if let guide = Bundle.main.url(forResource: "extensions", withExtension: "md", subdirectory: "docs") {
            NSWorkspace.shared.open(guide)
        } else {
            show("The guide isn't included in this build. See docs/extensions.md in the project.", isError: true)
        }
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
    }
}

private struct ExtensionRow: View {
    let manifest: ExtensionManifest
    let origin: String
    let enabled: Binding<Bool>
    let remove: (() -> Void)?
    @Environment(ExtensionManager.self) private var extensions
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: manifest.icon ?? "puzzlepiece.extension")
                    .font(.title3)
                    .frame(width: 30, height: 30)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(manifest.name).font(.headline)
                        Text(manifest.displayVersion).font(.caption).foregroundStyle(.secondary)
                    }
                    if let summary = manifest.summary { Text(summary).font(.callout).foregroundStyle(.secondary) }
                    Text([manifest.author, origin].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.tertiary)
                        .accessibilityIdentifier("extension-origin-" + manifest.id)
                }
                Spacer()
                if let remove {
                    Button("Remove", role: .destructive, action: remove)
                        .accessibilityIdentifier("extension-remove-" + manifest.id)
                }
                Toggle("Enabled", isOn: enabled)
                    .labelsHidden()
                    .accessibilityLabel("Enable \(manifest.name)")
                    .accessibilityIdentifier("extension-toggle-" + manifest.id)
            }
            let permissions = manifest.requestedPermissions.sorted { $0.rawValue < $1.rawValue }
            if !permissions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(permissions, id: \.self) { permission in
                        Toggle(isOn: binding(for: permission)) {
                            Label(permission.title, systemImage: permission.symbol).font(.callout)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help(permission.warning)
                        .accessibilityIdentifier("extension-permission-\(manifest.id)-\(permission.rawValue)")
                    }
                }
                .padding(.leading, 42)
            }
        }
        .padding(.vertical, 4)
    }

    private func binding(for permission: ExtensionPermission) -> Binding<Bool> {
        let id = manifest.id
        return Binding(
            get: { _ = revision; return !ExtensionPermissionStore.revoked(for: id).contains(permission) },
            set: { allowed in
                ExtensionPermissionStore.setRevoked(permission, !allowed, for: id)
                revision += 1
                // The extension restarts so the change takes effect straight away.
                Task { await extensions.reload(from: ExtensionManager.searchDirectories) }
            }
        )
    }
}

extension SettingsPane {
    @MainActor static let extensions = SettingsPane(
        id: "extensions", title: "Extensions", symbol: "puzzlepiece.extension", tint: .blue,
        group: "Extensions", subtitle: "The extensions you have installed and where they live.",
        content: { AnyView(ExtensionsSettings()) }
    )

    @MainActor static let extensionStore = SettingsPane(
        id: "store", title: "Extension Store", symbol: "bag", tint: .teal,
        group: "Extensions", subtitle: "Browse signed extensions and install them.",
        content: { AnyView(ExtensionStoreSettings()) }
    )
}
