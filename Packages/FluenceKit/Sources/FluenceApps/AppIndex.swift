import Foundation
import Observation

public struct AppEntry: Identifiable, Hashable, Sendable {
    public let name: String
    public let url: URL
    public var id: String { url.path }

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

public enum AppScanner {
    /// Directories searched, in priority order: a user's own copy of an app
    /// wins over the system one with the same name.
    public static var defaultDirectories: [URL] {
        [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(filePath: "/Applications"),
            URL(filePath: "/System/Applications"),
        ]
    }

    /// Finds `.app` bundles up to `maxDepth` levels below each directory (2
    /// includes `/Applications/Utilities`) without descending into the
    /// bundles themselves. Symlinked and flag-hidden apps are included; Safari is both,
    /// and `FileManager.enumerator` skips it.
    public static func scan(directories: [URL] = defaultDirectories, maxDepth: Int = 2, scope: SearchScope? = nil) -> [AppEntry] {
        var seenNames = Set<String>()
        var entries: [AppEntry] = []

        func visit(_ directory: URL, depth: Int) {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )) ?? []
            var folders: [URL] = []
            for url in contents.sorted(by: { $0.path < $1.path }) {
                if scope?.isExcluded(url) == true { continue }
                // Dotfiles only: Safari is a symlink carrying the filesystem's
                // "hidden" flag, which `.skipsHiddenFiles` would drop.
                if url.lastPathComponent.hasPrefix(".") { continue }
                if url.pathExtension == "app" {
                    let name = url.deletingPathExtension().lastPathComponent
                    if seenNames.insert(name.lowercased()).inserted {
                        entries.append(AppEntry(name: name, url: url))
                    }
                } else if depth < maxDepth,
                          (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                          url.pathExtension.isEmpty {
                    folders.append(url)
                }
            }
            for folder in folders { visit(folder, depth: depth + 1) }
        }

        for directory in directories { visit(directory, depth: 1) }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// An in-memory list of installed apps. Scanning happens off the main thread;
/// searching is a synchronous pass over a few hundred names, so results are
/// ready in the same frame as the keystroke.
@MainActor
@Observable
public final class AppIndex {
    public private(set) var apps: [AppEntry] = []

    @ObservationIgnored private let directories: [URL]
    /// Where to look and what to skip; consulted on every reload, so changes take effect on the next one.
    @ObservationIgnored public var scopeProvider: (@MainActor () -> SearchScope)?

    public init(directories: [URL] = AppScanner.defaultDirectories) {
        self.directories = directories
    }

    /// Rescans the disk. The list is only replaced when something changed, so
    /// views observing it are not invalidated by a no-op refresh.
    public func reload() async {
        let scope = scopeProvider?()
        let directories = scope.map { $0.appDirectories(defaults: self.directories.map(\.path)).map { URL(filePath: $0) } } ?? directories
        let found = await Task.detached(priority: .utility) { AppScanner.scan(directories: directories, scope: scope) }.value
        if found != apps { apps = found }
    }
}
