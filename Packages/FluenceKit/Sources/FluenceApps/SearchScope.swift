import Foundation

/// Which folders the launcher may search, and which it must leave alone.
/// Excluded folders always win over included ones.
public struct SearchScope: Codable, Equatable, Sendable {
    /// Folders searched for files. Apps found in the ones added by the user are indexed too.
    public var included: [String]
    /// Folders never searched, for files or apps, even when something inside them is included.
    public var excluded: [String]

    public init(included: [String]? = nil, excluded: [String] = []) {
        self.included = included ?? [Self.homePath]
        self.excluded = excluded
    }

    public static var homePath: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// Places people commonly want to add.
    public static var iCloudDrivePath: String { Self.homePath + "/Library/Mobile Documents/com~apple~CloudDocs" }
    public static var suggestedLocations: [(name: String, path: String)] {
        let home = homePath
        return [
            ("iCloud Drive", iCloudDrivePath), ("Documents", home + "/Documents"), ("Desktop", home + "/Desktop"),
            ("Downloads", home + "/Downloads"),
        ]
    }

    /// Mounted external and network volumes, excluding the startup disk.
    public static func externalVolumes() -> [(name: String, path: String)] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey],
                                                          options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsRootFileSystemKey])
            guard values?.volumeIsRootFileSystem != true, url.path.hasPrefix("/Volumes/") else { return nil }
            return (values?.volumeName ?? url.lastPathComponent, url.path)
        }
    }

    // MARK: Rules

    /// True when `path` is an excluded folder or inside one.
    public func isExcluded(_ path: String) -> Bool {
        let path = Self.normalize(path)
        return excluded.contains { Self.contains(folder: Self.normalize($0), path: path) }
    }

    public func isExcluded(_ url: URL) -> Bool { isExcluded(url.path) }

    /// Included folders that are searched: an included folder that is itself
    /// excluded (or inside an excluded one) is skipped.
    public var searchedFolders: [String] {
        included.map(Self.normalize).filter { !isExcluded($0) }
    }

    /// Where apps are looked for: the standard application folders, plus any
    /// folder the user added (the home folder itself is skipped, as it is
    /// searched for files rather than treated as an app folder). Excluded folders are dropped.
    public func appDirectories(defaults: [String]) -> [String] {
        let home = Self.normalize(Self.homePath)
        let extra = searchedFolders.filter { $0 != home }
        var seen = Set<String>()
        return (defaults + extra).map(Self.normalize).filter { !isExcluded($0) && seen.insert($0).inserted }
    }

    // MARK: Editing

    /// Adds `path` unless it is already covered. Returns whether the list changed.
    @discardableResult
    public mutating func include(_ path: String) -> Bool {
        let path = Self.normalize(path)
        guard !included.map(Self.normalize).contains(path) else { return false }
        included.append(path)
        return true
    }

    @discardableResult
    public mutating func exclude(_ path: String) -> Bool {
        let path = Self.normalize(path)
        guard !excluded.map(Self.normalize).contains(path) else { return false }
        excluded.append(path)
        return true
    }

    public mutating func removeIncluded(_ path: String) { included.removeAll { Self.normalize($0) == Self.normalize(path) } }
    public mutating func removeExcluded(_ path: String) { excluded.removeAll { Self.normalize($0) == Self.normalize(path) } }

    // MARK: Paths

    /// Resolves symlinks and trailing slashes, so "/tmp" and "/private/tmp" compare equal.
    static func normalize(_ path: String) -> String {
        var url = URL(filePath: path).standardizedFileURL
        if FileManager.default.fileExists(atPath: url.path) { url = url.resolvingSymlinksInPath() }
        var result = url.path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// Whole-component prefix test, so "/a/Docs" does not contain "/a/Documents".
    static func contains(folder: String, path: String) -> Bool {
        path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }
}
