import Darwin
import Foundation

/// Whether an app may be offered for uninstall.
public enum Removability: Equatable, Sendable {
    case removable
    case notRemovable(reason: String)

    public var isRemovable: Bool { self == .removable }
}

public enum AppRemoval {
    /// Apps that live under /System, carry the SIP "restricted" flag, can't be
    /// deleted by this user, or are on the protected list are never removable.
    /// Symlinks are resolved first: Safari sits in /Applications but is a link
    /// into the sealed system volume.
    public static func removability(
        of app: URL,
        protectedBundleIdentifiers: Set<String> = [],
        isDeletable: (URL) -> Bool = { FileManager.default.isDeletableFile(atPath: $0.path) }
    ) -> Removability {
        let resolved = app.resolvingSymlinksInPath()
        if resolved.path.hasPrefix("/System/") || resolved.path.hasPrefix("/System") && resolved.path.count == 7 {
            return .notRemovable(reason: "System app")
        }
        if let id = bundleIdentifier(of: resolved), protectedBundleIdentifiers.contains(id) {
            return .notRemovable(reason: "Required by Fluence Launcher")
        }
        var info = stat()
        if stat(resolved.path, &info) == 0, info.st_flags & UInt32(SF_RESTRICTED) != 0 {
            return .notRemovable(reason: "Protected by macOS")
        }
        if !isDeletable(app) {
            return .notRemovable(reason: "You don't have permission to delete this app")
        }
        return .removable
    }

    public static func bundleIdentifier(of app: URL) -> String? {
        Bundle(url: app)?.bundleIdentifier
    }
}

/// Finds the files an app leaves in the user's Library. Everything is matched
/// on the bundle identifier exactly (never on a loose name), and nothing
/// outside the Library folder is ever returned.
public enum LeftoverFinder {
    public static var userLibrary: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    }

    public static func find(bundleIdentifier id: String, library: URL = userLibrary) -> [URL] {
        // Refuse anything that could match unrelated files: real identifiers
        // are reverse-DNS names with at least two dots and no path characters.
        guard id.count >= 5, id.split(separator: ".").count >= 3,
              !id.contains("/"), !id.contains("*"), id.first != "." else { return [] }

        let fm = FileManager.default
        var found: [URL] = []

        func add(_ relativePath: String) {
            let url = library.appendingPathComponent(relativePath)
            // lstat semantics: a dangling symlink is still a leftover.
            if (try? url.checkResourceIsReachable()) == true || fm.fileExists(atPath: url.path)
                || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
                found.append(url)
            }
        }

        for path in [
            "Application Support/\(id)",
            "Caches/\(id)",
            "Preferences/\(id).plist",
            "Containers/\(id)",
            "Saved Application State/\(id).savedState",
            "Logs/\(id)",
            "HTTPStorages/\(id)",
            "HTTPStorages/\(id).binarycookies",
            "WebKit/\(id)",
            "Cookies/\(id).binarycookies",
            "Application Scripts/\(id)",
            "LaunchAgents/\(id).plist",
        ] { add(path) }

        // Group containers are named "group.<id>" or "<TeamID>.<id>".
        let groups = library.appendingPathComponent("Group Containers")
        for name in (try? fm.contentsOfDirectory(atPath: groups.path)) ?? [] where
            name == "group.\(id)" || name.hasSuffix(".\(id)") {
            add("Group Containers/\(name)")
        }

        // Per-host preferences: "<id>.<hardware UUID>.plist".
        let byHost = library.appendingPathComponent("Preferences/ByHost")
        for name in (try? fm.contentsOfDirectory(atPath: byHost.path)) ?? [] where
            name.hasPrefix("\(id).") && name.hasSuffix(".plist") {
            let middle = name.dropFirst(id.count + 1).dropLast(".plist".count)
            if UUID(uuidString: String(middle)) != nil { add("Preferences/ByHost/\(name)") }
        }

        return found
    }
}

public struct UninstallPlan: Equatable, Sendable, Identifiable {
    public let app: URL
    public let bundleIdentifier: String?
    public let leftovers: [URL]

    public var id: String { app.path }
    public var name: String { app.deletingPathExtension().lastPathComponent }
    /// The app first, then its leftovers: everything that will go to the Trash.
    public var items: [URL] { [app] + leftovers }

    public init(app: URL, bundleIdentifier: String?, leftovers: [URL]) {
        self.app = app
        self.bundleIdentifier = bundleIdentifier
        self.leftovers = leftovers
    }
}

public struct UninstallResult: Sendable {
    public var trashed: [URL] = []
    public var failures: [(url: URL, message: String)] = []
    public var appRemoved: Bool

    public var isComplete: Bool { appRemoved && failures.isEmpty }
}

public enum Uninstaller {
    public static func plan(for app: URL, library: URL = LeftoverFinder.userLibrary) -> UninstallPlan {
        let id = AppRemoval.bundleIdentifier(of: app)
        return UninstallPlan(app: app, bundleIdentifier: id, leftovers: id.map { LeftoverFinder.find(bundleIdentifier: $0, library: library) } ?? [])
    }

    /// Sends the app, then its leftovers, to the Trash. Nothing is deleted
    /// permanently. If the app itself can't be moved, its files are left alone
    /// so a half-uninstalled app never remains.
    public static func perform(
        _ plan: UninstallPlan,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> UninstallResult {
        var result = UninstallResult(appRemoved: false)
        do {
            try trash(plan.app)
            result.appRemoved = true
            result.trashed.append(plan.app)
        } catch {
            result.failures.append((plan.app, error.localizedDescription))
            return result
        }
        for url in plan.leftovers {
            do {
                try trash(url)
                result.trashed.append(url)
            } catch {
                result.failures.append((url, error.localizedDescription))
            }
        }
        return result
    }
}
