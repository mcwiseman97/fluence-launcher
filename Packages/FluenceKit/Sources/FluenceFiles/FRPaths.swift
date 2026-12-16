import Foundation

/// Which folders may be watched or written to, which names are never touched, and where a path sits inside a
/// watched folder.
public enum FRPaths {
    /// The home folder. Test copies point it at a scratch folder.
    nonisolated(unsafe) public static var home: String = NSHomeDirectory()

    public static var mobileDocuments: String { home + "/Library/Mobile Documents" }
    public static var iCloudDrive: String { mobileDocuments + "/com~apple~CloudDocs" }

    public static func standard(_ path: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        p = URL(fileURLWithPath: p).standardizedFileURL.path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    public static func isInICloud(_ path: String) -> Bool { isUnder(standard(path), standard(mobileDocuments)) }
    public static func isICloudDriveRoot(_ path: String) -> Bool { standard(path) == standard(iCloudDrive) }

    /// True when `path` is `root` or inside it.
    public static func isUnder(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Folder names from `root` down to the item's own folder, or nil when `path` is not inside `root`.
    public static func subfolders(of path: String, under root: String) -> [String]? {
        let p = standard(path), r = standard(root)
        guard p != r, isUnder(p, r) else { return nil }
        let rel = p.dropFirst(r == "/" ? 1 : r.count + 1)
        var parts = rel.split(separator: "/").map(String.init)
        parts.removeLast()
        return parts
    }

    static let systemRoots = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private", "/etc", "/var",
                              "/dev", "/cores", "/opt", "/tmp"]

    /// Why a folder can't be watched, or nil if it can.
    public static func watchBlockReason(_ raw: String) -> String? {
        let p = standard(raw)
        if p == "/" || p == "/Volumes" || p == "/Users" { return "That's a top-level system folder." }
        if p == standard(home) { return "Pick a folder inside your home folder, not the whole home folder." }
        return commonBlockReason(p)
    }

    /// Why a folder can't receive moved or copied files, or nil if it can. External disks are fine.
    public static func destinationBlockReason(_ raw: String) -> String? {
        let p = standard(raw)
        if p == "/" || p == "/Volumes" || p == "/Users" { return "That's a top-level system folder." }
        return commonBlockReason(p)
    }

    static func commonBlockReason(_ p: String) -> String? {
        for root in systemRoots where isUnder(p, root) {
            // /tmp and /var live under /private; scratch folders there are allowed only in test runs.
            if ProcessInfo.processInfo.environment["FLUENCE_RULES_ALLOW_TMP"] == "1", p.hasPrefix("/private/var/folders") || p.hasPrefix("/private/tmp") || p.hasPrefix("/tmp") { break }
            return "System folders are never touched."
        }
        let library = standard(home) + "/Library", mobile = standard(mobileDocuments)
        if isUnder(p, library), !isUnder(p, mobile) || p == mobile {
            return isUnder(p, mobile) ? "Pick iCloud Drive or a folder inside it." : "The Library folder is never touched (iCloud Drive inside it is fine)."
        }
        let lower = p.lowercased()
        for bundle in [".app", ".bundle", ".framework", ".xpc", ".appex", ".kext", ".plugin"] where lower.contains(bundle + "/") || lower.hasSuffix(bundle) {
            return "Folders inside apps and bundles are never touched."
        }
        if lower.contains(".photoslibrary") { return "The Photos library is managed by Photos and is never touched." }
        if lower.contains("backups.backupdb") || lower.contains(".timemachine") || lower.contains("/.mobilebackups") { return "Time Machine backups are never touched." }
        if (p as NSString).lastPathComponent.hasPrefix(".") { return "Hidden folders are never touched." }
        return nil
    }

    // MARK: Names that are never touched

    static let inProgressSuffixes = [".crdownload", ".download", ".part", ".partial", ".tmp", ".opdownload", ".icloud",
                                     ".filepart", ".!ut", ".aria2", ".unconfirmed", ".swp", ".swx"]
    static let alwaysIgnored: Set<String> = [".DS_Store", ".localized", "Icon\r", ".Spotlight-V100", ".Trashes", ".fseventsd",
                                             ".TemporaryItems", ".DocumentRevisions-V100", "desktop.ini", "Thumbs.db"]

    /// Hidden files, Finder's bookkeeping files and files still being written.
    public static func isIgnoredName(_ name: String) -> Bool {
        if name.isEmpty || name.hasPrefix(".") || alwaysIgnored.contains(name) { return true }
        if name.hasPrefix("~$") || name.hasPrefix(".~lock") { return true }
        let lower = name.lowercased()
        return inProgressSuffixes.contains { lower.hasSuffix($0) }
    }

    /// Files whose presence marks a folder as a code project, which rules never reorganise.
    public static let codeProjectMarkers: Set<String> = [".git", ".hg", ".svn", "node_modules", "Package.swift", "package.json",
                                                         "Cargo.toml", "go.mod", "pyproject.toml", "Gemfile", "pom.xml",
                                                         "build.gradle", "Podfile", "Makefile", "CMakeLists.txt"]

    // MARK: Loops between folders

    /// Descriptions of rule chains that would send files around in a circle, like "Downloads → Desktop → Downloads".
    public static func loops(in config: FRConfig) -> [String] {
        let folders = config.folders.filter(\.enabled)
        func watcher(of destination: String) -> FRFolder? {
            let d = standard(destination)
            return folders.first { f in
                guard let subs = subfolders(of: d + "/x", under: f.path) else { return false }
                return f.depth.allows(depth: subs.count)
            }
        }
        var edges: [UUID: Set<UUID>] = [:]
        for folder in folders {
            for rule in folder.rules where rule.enabled {
                for action in rule.actions {
                    let targets: [String]
                    switch action {
                    case .move(let folderPath, _, _), .copy(let folderPath, _): targets = [folderPath]
                    case .sort(let spec): targets = spec.choices.map(\.folder) + (spec.subfoldersOf.isEmpty ? [] : [spec.subfoldersOf])
                    default: continue
                    }
                    for target in targets {
                        if let other = watcher(of: target), other.id != folder.id { edges[folder.id, default: []].insert(other.id) }
                    }
                }
            }
        }
        var found: [String] = []
        var reported = Set<Set<UUID>>()
        func name(_ id: UUID) -> String { folders.first { $0.id == id }?.name ?? "?" }
        func walk(_ start: UUID, _ node: UUID, _ path: [UUID]) {
            for next in edges[node] ?? [] {
                if next == start {
                    let members = Set(path)
                    if reported.insert(members).inserted { found.append((path + [start]).map(name).joined(separator: " → ")) }
                } else if !path.contains(next), path.count < 8 {
                    walk(start, next, path + [next])
                }
            }
        }
        for folder in folders { walk(folder.id, folder.id, [folder.id]) }
        return found
    }
}
