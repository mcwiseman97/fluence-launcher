import FluenceExtensions
import Observation
import SwiftUI

/// The registry the store reads, its entries, and installing from it. Downloads are checked against the
/// index's SHA-256 and against the permissions the listing showed before anything is installed.
@MainActor
@Observable
final class StoreModel {
    static let shared = StoreModel()
    static let urlKey = "extensionRegistryURL"

    var index: RegistryIndex?
    var indexURL: URL?
    /// Who signed the registry that is showing, if anyone.
    var signer: TrustedKey?
    /// The trusted publisher keys as of the last refresh.
    var keys: [TrustedKey] = TrustedPublishers.policy.keys
    var isLoading = false
    var error: String?
    var busy: Set<String> = []
    var results: [String: (text: String, isError: Bool)] = [:]

    /// The address in Settings, or the sample registry inside the app when it is empty.
    static var configuredAddress: String { UserDefaults.standard.string(forKey: urlKey) ?? "" }

    static func resolvedURL() -> URL? {
        let text = configuredAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return Bundle.main.url(forResource: "index", withExtension: "json", subdirectory: "Registry") }
        return URL(string: text)
    }

    func refresh() async {
        guard let url = Self.resolvedURL() else {
            error = "That isn't a valid address."
            index = nil
            return
        }
        isLoading = true
        keys = TrustedPublishers.policy.keys
        defer { isLoading = false }
        do {
            let verified = try await RegistryClient().fetchVerifiedIndex(from: url, policy: TrustedPublishers.policy)
            index = verified.index
            signer = verified.signer
            indexURL = url
            error = nil
        } catch {
            index = nil
            signer = nil
            self.error = error.localizedDescription
        }
    }

    func installedVersion(of id: String, in extensions: ExtensionManager) -> String? {
        extensions.extensions.first { $0.id == id }?.displayVersion
    }

    func install(_ entry: RegistryEntry, extensions: ExtensionManager) async {
        guard let indexURL else { return }
        busy.insert(entry.id)
        results[entry.id] = nil
        defer { busy.remove(entry.id) }
        do {
            let package = try await RegistryClient().download(entry, indexURL: indexURL)
            defer { try? FileManager.default.removeItem(at: package) }
            let manifest = try RegistryClient.install(package: package, for: entry, into: ExtensionPaths.user,
                                                      appVersion: ExtensionPaths.appVersion, reserved: ExtensionPaths.bundledIDs)
            await extensions.reload(from: ExtensionManager.searchDirectories)
            results[entry.id] = ("Installed \(manifest.displayVersion).", false)
        } catch {
            results[entry.id] = (error.localizedDescription, true)
        }
    }

    func remove(_ id: String, extensions: ExtensionManager) async {
        extensions.clearData(of: id)
        do {
            try ExtensionInstaller.uninstall(id: id, from: ExtensionPaths.user)
            ExtensionPermissionStore.forget(id)
            await extensions.reload(from: ExtensionManager.searchDirectories)
            results[id] = ("Removed.", false)
        } catch {
            results[id] = (error.localizedDescription, true)
        }
    }
}

struct ExtensionStoreSettings: View {
    @Environment(ExtensionManager.self) private var extensions
    @State private var store = StoreModel.shared
    @AppStorage(StoreModel.urlKey) private var address = ""
    @AppStorage(TrustedPublishers.allowUnsignedKey) private var allowUnsigned = false
    @State private var pending: RegistryEntry?
    @State private var removing: RegistryEntry?

    var body: some View {
        Form {
            Section {
                TextField("Registry address", text: $address, prompt: Text("Built-in sample registry"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await store.refresh() } }
                    .accessibilityIdentifier("store-url")
                HStack {
                    Button(store.isLoading ? "Loading…" : "Refresh") { Task { await store.refresh() } }
                        .disabled(store.isLoading)
                        .accessibilityIdentifier("store-refresh")
                    if !address.isEmpty {
                        Button("Use Built-in Registry") { address = ""; Task { await store.refresh() } }
                            .accessibilityIdentifier("store-use-builtin")
                    }
                    Spacer()
                    if let name = store.index?.name {
                        Text("\(name) · \(store.index?.extensions.count ?? 0) extensions")
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("store-status")
                    }
                }
                if let signer = store.signer {
                    Label("Signed by \(signer.name)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        .accessibilityIdentifier("store-signer")
                } else if store.index != nil {
                    Label("Unsigned registry (allowed because unsigned registries are switched on below)", systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("store-unsigned")
                }
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityIdentifier("store-error")
                }
            } header: {
                Text("Registry")
            } footer: {
                Text("A registry is a JSON list of extensions and where to download them. Addresses must be https; http works only for localhost. Every download is checked against its SHA-256 before it is installed. Leave this empty to use the sample registry that comes with the app.")
            }

            Section {
                ForEach(store.keys) { key in
                    LabeledContent {
                        Text(key.revoked ? "Revoked" : "Trusted").foregroundStyle(key.revoked ? .red : .secondary)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.name)
                            Text("Key \(key.id)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("store-key-" + key.id)
                }
                if store.keys.isEmpty {
                    Text("No publisher keys are trusted by this build, so no signed registry can be used.").foregroundStyle(.secondary)
                }
                Toggle("Allow unsigned registries (for registry developers)", isOn: $allowUnsigned)
                    .accessibilityIdentifier("store-allow-unsigned")
                    .onChange(of: allowUnsigned) { Task { await store.refresh() } }
            } header: {
                Text("Trusted Publishers")
            } footer: {
                Text("A registry must be signed by one of these keys. Add your own keys, or revoke one, in trusted-keys.json in the app's support folder (see the extension guide). Leave unsigned registries off unless you are building one.")
            }

            Section {
                if let entries = store.index?.extensions {
                    if entries.isEmpty { Text("This registry lists no extensions.").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in row(entry) }
                } else if !store.isLoading && store.error == nil {
                    Text("Choose Refresh to load the list.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Available")
            }
        }
        .formStyle(.settingsPage)
        .task { if store.index == nil { await store.refresh() } }
        .alert("Install “\(pending?.name ?? "")”?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
            Button(extensions.extensions.contains { $0.id == entry.id } ? "Update" : "Install") { Task { await store.install(entry, extensions: extensions) } }
                .accessibilityIdentifier("store-confirm-install")
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(prompt(for: entry))
        }
        .alert("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { entry in
            Button("Remove", role: .destructive) { Task { await store.remove(entry.id, extensions: extensions) } }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its files and any data it saved are deleted.")
        }
    }

    @ViewBuilder
    private func row(_ entry: RegistryEntry) -> some View {
        let installed = store.installedVersion(of: entry.id, in: extensions)
        let status = RegistryClient.status(of: entry, installedVersion: installed, appVersion: ExtensionPaths.appVersion)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: entry.icon ?? "puzzlepiece.extension")
                    .font(.title3)
                    .frame(width: 30, height: 30)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.name).font(.headline)
                        Text(entry.version).font(.caption).foregroundStyle(.secondary)
                    }
                    if let summary = entry.summary { Text(summary).font(.callout).foregroundStyle(.secondary) }
                    if let author = entry.author { Text("by " + author).font(.caption).foregroundStyle(.tertiary) }
                    permissionBadges(entry)
                }
                Spacer()
                action(for: entry, status: status)
            }
            if let result = store.results[entry.id] {
                Text(result.text).font(.callout).foregroundStyle(result.isError ? .red : .green)
                    .accessibilityIdentifier("store-result-" + entry.id)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("store-entry-" + entry.id)
    }

    private func permissionBadges(_ entry: RegistryEntry) -> some View {
        let permissions = entry.declaredPermissions.sorted { $0.rawValue < $1.rawValue }
        return HStack(spacing: 8) {
            if permissions.isEmpty {
                Label("No special access", systemImage: "checkmark.shield").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(permissions, id: \.self) { permission in
                    Label(permission.title, systemImage: permission.symbol).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder
    private func action(for entry: RegistryEntry, status: UpdateStatus) -> some View {
        if store.busy.contains(entry.id) {
            ProgressView().controlSize(.small)
        } else {
            switch status {
            case .notInstalled:
                Button("Install") { pending = entry }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("store-install-" + entry.id)
            case .updateAvailable(let installed):
                HStack {
                    Button("Update from \(installed)") { pending = entry }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("store-install-" + entry.id)
                    Button("Remove", role: .destructive) { removing = entry }
                        .accessibilityIdentifier("store-remove-" + entry.id)
                }
            case .upToDate:
                HStack {
                    Text("Installed").foregroundStyle(.secondary)
                        .accessibilityIdentifier("store-installed-" + entry.id)
                    if !ExtensionPaths.bundledIDs.contains(entry.id) {
                        Button("Remove", role: .destructive) { removing = entry }
                            .accessibilityIdentifier("store-remove-" + entry.id)
                    }
                }
            case .needsNewerApp(let version):
                Text("Needs \(version)").foregroundStyle(.secondary)
            }
        }
    }

    private func prompt(for entry: RegistryEntry) -> String {
        let installed = extensions.extensions.first { $0.id == entry.id }
        let permissions = entry.declaredPermissions.sorted { $0.rawValue < $1.rawValue }
        var text = ""
        if permissions.isEmpty {
            text = "\(entry.name) \(entry.version) asks for no special access."
        } else {
            let added = RegistryClient.newPermissions(in: entry, comparedTo: installed)
            text = "\(entry.name) \(entry.version) asks to:\n" + permissions.map { permission in
                "• \(permission.title). \(permission.warning)" + (installed != nil && added.contains(permission) ? " (New in this update)" : "")
            }.joined(separator: "\n")
        }
        return text + "\n\nOnly install extensions you trust."
    }
}
