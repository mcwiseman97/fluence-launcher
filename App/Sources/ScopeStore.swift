import AppKit
import FluenceApps
import Observation

/// The folders the launcher may and may not search, remembered between launches.
///
/// The app is not sandboxed, so plain paths are enough: there are no
/// security-scoped bookmarks to keep alive. (A sandboxed build would store a
/// bookmark per folder instead.) Folders chosen in the open panel need no extra grant.
@MainActor
@Observable
final class ScopeStore {
    static let shared = ScopeStore()
    private static let key = "searchScope"

    private(set) var scope: SearchScope
    /// Called after a change, so the app index can rebuild.
    @ObservationIgnored var onChange: (() -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let saved = try? JSONDecoder().decode(SearchScope.self, from: data) {
            scope = saved
        } else {
            scope = SearchScope()
        }
    }

    func include(_ paths: [String]) { update { s in paths.forEach { s.include($0) } } }
    func exclude(_ paths: [String]) { update { s in paths.forEach { s.exclude($0) } } }
    func removeIncluded(_ path: String) { update { $0.removeIncluded(path) } }
    func removeExcluded(_ path: String) { update { $0.removeExcluded(path) } }
    func reset() { update { $0 = SearchScope() } }

    private func update(_ change: (inout SearchScope) -> Void) {
        var next = scope
        change(&next)
        guard next != scope else { return }
        scope = next
        if let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: Self.key) }
        onChange?()
    }

    /// Shows the standard folder chooser.
    static func chooseFolders(message: String, completion: @escaping @MainActor ([String]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        panel.message = message
        panel.begin { response in
            guard response == .OK else { return }
            let paths = panel.urls.map(\.path)
            Task { @MainActor in completion(paths) }
        }
    }
}
