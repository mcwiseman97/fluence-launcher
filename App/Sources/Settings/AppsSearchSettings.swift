import FluenceApps
import SwiftUI

struct AppsSearchSettings: View {
    @Environment(AppIndex.self) private var appIndex
    @Environment(UsageStore.self) private var usage
    @State private var confirmation: Confirmation?
    @State private var scopeStore = ScopeStore.shared

    private enum Confirmation: String, Identifiable {
        case clearFavorites, resetHistory
        var id: String { rawValue }
    }

    private func folderRow(_ path: String, removeID: String, remove: @escaping () -> Void) -> some View {
        let exists = FileManager.default.fileExists(atPath: path)
        let symbol = path == SearchScope.homePath ? "house" : (path == SearchScope.iCloudDrivePath ? "icloud" : (path.hasPrefix("/Volumes/") ? "externaldrive" : "folder"))
        return LabeledContent {
            Button(role: .destructive, action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \((path as NSString).abbreviatingWithTildeInPath)")
                .accessibilityIdentifier(removeID)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label((path as NSString).abbreviatingWithTildeInPath, systemImage: symbol)
                if !exists { Text("Not found").font(.caption).foregroundStyle(.orange) }
            }
        }
        .accessibilityIdentifier("scope-row:" + path)
    }

    private var disabledApps: [String] {
        usage.snapshot.disabled.filter { $0.hasPrefix("app:") }.sorted()
    }

    var body: some View {
        Form {
            Section {
                ForEach(scopeStore.scope.included, id: \.self) { path in
                    folderRow(path, removeID: "scope-remove-in:" + path) { scopeStore.removeIncluded(path) }
                }
                if scopeStore.scope.included.isEmpty {
                    Text("Nothing is searched for files. Add a location below.").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Menu {
                        ForEach(SearchScope.suggestedLocations.filter { FileManager.default.fileExists(atPath: $0.path) }, id: \.path) { place in
                            Button(place.name) { scopeStore.include([place.path]) }
                        }
                        let volumes = SearchScope.externalVolumes()
                        if !volumes.isEmpty {
                            Divider()
                            ForEach(volumes, id: \.path) { volume in Button(volume.name + " (volume)") { scopeStore.include([volume.path]) } }
                        }
                        Divider()
                        Button("Choose Folder…") {
                            ScopeStore.chooseFolders(message: "Choose folders the launcher may search") { scopeStore.include($0) }
                        }
                    } label: {
                        Text("Add Location")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .accessibilityIdentifier("scope-add-included")
                }
            } header: {
                Text("Included locations")
            } footer: {
                Text("Search Files looks in these folders. Apps inside folders you add (other than your home folder) are added to the launcher too.")
            }

            Section {
                ForEach(scopeStore.scope.excluded, id: \.self) { path in
                    folderRow(path, removeID: "scope-remove-ex:" + path) { scopeStore.removeExcluded(path) }
                }
                if scopeStore.scope.excluded.isEmpty {
                    Text("No folders are excluded.").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Exclude Folder…") {
                        ScopeStore.chooseFolders(message: "Choose folders the launcher must never search") { scopeStore.exclude($0) }
                    }
                    .accessibilityIdentifier("scope-add-excluded")
                }
            } header: {
                Text("Excluded folders")
            } footer: {
                Text("Nothing inside an excluded folder is found, for files or apps, even if a folder above it is included.")
            }

            Section {
                ForEach(AppScanner.defaultDirectories, id: \.path) { directory in
                    let count = appIndex.apps.filter { $0.url.path.hasPrefix(directory.path + "/") }.count
                    LabeledContent {
                        Text("\(count) apps").foregroundStyle(.secondary)
                    } label: {
                        Label((directory.path as NSString).abbreviatingWithTildeInPath, systemImage: "app.badge.checkmark")
                    }
                }
                HStack {
                    Spacer()
                    Button("Reset Locations to Defaults") { scopeStore.reset() }
                        .accessibilityIdentifier("scope-reset")
                    Button("Rebuild App Index") {
                        Task { await appIndex.reload() }
                    }
                }
            } header: {
                Text("Applications")
            } footer: {
                Text("Apps are always indexed from these standard folders. Files and folders are searched with Spotlight; folders such as Documents, Desktop, Downloads, iCloud Drive and external drives may ask macOS for permission the first time something is opened from them.")
            }

            Section {
                if disabledApps.isEmpty {
                    Text("No hidden apps. Hide one from its ⌘K menu to remove it from results.")
                        .foregroundStyle(.secondary)
                }
                ForEach(disabledApps, id: \.self) { id in
                    LabeledContent {
                        Button("Restore") { usage.setDisabled(id, false) }
                            .accessibilityIdentifier("restore-" + id)
                    } label: {
                        Label(URL(filePath: String(id.dropFirst(4))).deletingPathExtension().lastPathComponent, systemImage: "eye.slash")
                    }
                }
            } header: {
                HStack {
                    Text("Hidden apps")
                    Spacer()
                    if disabledApps.count > 1 {
                        Button("Restore All") { disabledApps.forEach { usage.setDisabled($0, false) } }
                            .accessibilityIdentifier("restore-all-hidden")
                    }
                }
            } footer: {
                Text("Hidden apps don't show up in launcher search. Hiding never changes the app itself.")
            }

            Section {
                LabeledContent("Favorites") {
                    Button("Clear \(usage.snapshot.favorites.count)…") { confirmation = .clearFavorites }
                        .disabled(usage.snapshot.favorites.isEmpty)
                        .accessibilityIdentifier("clear-favorites")
                }
                LabeledContent("Launch history and learned picks") {
                    Button("Reset…") { confirmation = .resetHistory }
                        .disabled(usage.snapshot.launchCounts.isEmpty && usage.snapshot.prefixPicks.isEmpty)
                        .accessibilityIdentifier("reset-history")
                }
            } header: {
                Text("History")
            } footer: {
                Text("History decides the order of results and what the launcher learns you pick for what you type.")
            }
        }
        .formStyle(.settingsPage)
        .confirmationDialog(
            confirmation == .clearFavorites ? "Clear all favorites?" : "Reset launch history?",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            presenting: confirmation
        ) { item in
            Button(item == .clearFavorites ? "Clear Favorites" : "Reset History", role: .destructive) {
                if item == .clearFavorites { usage.clearFavorites() } else { usage.resetHistory() }
            }
                .keyboardShortcut(.defaultAction)
        } message: { item in
            Text(item == .clearFavorites ? "Your starred apps and commands will be unstarred." : "Result order and learned picks start over. Favorites are kept.")
        }
    }
}

extension SettingsPane {
    @MainActor static let appsAndSearch = SettingsPane(
        id: "apps", title: "Apps & Search", symbol: "magnifyingglass", tint: .orange,
        group: "Launcher", subtitle: "Which apps and results the launcher lists, and how it ranks them.",
        content: { AnyView(AppsSearchSettings()) }
    )
}
