import AppKit
import Foundation

/// One thing the Cleaner could remove.
struct CleanItem: Identifiable, Hashable, Sendable {
    /// What the item is, which decides how careful the Cleaner is with it.
    enum Kind: String, Sendable { case leftover, cache, log, screenshot, trash }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    let paths: [URL]
    let bytes: Int64
    let modified: Date
    /// Anything that might hold documents or settings someone would miss: never ticked on its own.
    let mayHoldUserData: Bool
}

struct CleanScan: Sendable {
    var items: [CleanItem] = []
    var trashNeedsAccess = false
    func items(of kind: CleanItem.Kind) -> [CleanItem] { items.filter { $0.kind == kind }.sorted { $0.bytes > $1.bytes } }
}

/// Finds what is safe to clear and refuses everything else.
///
/// The rules are deliberately narrow. Only fixed folders under the user's own Library, the Desktop and the Trash
/// are ever looked at; anything Apple's, this app's, belonging to a running app or to an app that is installed is
/// skipped; recent items are left alone; and a path is checked again, after resolving symlinks, immediately before
/// it is removed. Removal always moves to the Trash.
enum CleanerEngine {
    // MARK: Safety

    /// The home folder that is cleaned. `--cleaner-home <folder>` points a test run at a throwaway one.
    static let home: URL = {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--cleaner-home"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }()
    static var library: URL { home.appendingPathComponent("Library") }

    /// The only places anything may be removed from.
    static var allowedRoots: [URL] {
        ["Caches", "Logs", "Application Support", "Preferences", "Containers", "Group Containers",
         "Saved Application State", "HTTPStorages", "WebKit", "Cookies"].map { library.appendingPathComponent($0) }
            + [home.appendingPathComponent("Desktop"), home.appendingPathComponent(".Trash")]
    }

    /// Identifiers that must never be treated as leftovers, whatever the folder looks like.
    static func isProtectedName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.contains("com.apple.") || lower.hasPrefix("apple") || lower.contains(".apple.") { return true }
        if lower.contains("fluence") { return true }
        if lower.hasPrefix(".") { return true }
        // Things other tools and the system rely on.
        let keep = ["keychain", "cloudkit", "icloud", "mobile documents", "cloudstorage", "addressbook", "calendars",
                    "mail", "messages", "photos", "safari", "ssh", "gnupg", "1password", "bitwarden", "passwords"]
        return keep.contains { lower.contains($0) }
    }

    /// Final gate before anything is moved to the Trash.
    static func isRemovable(_ url: URL) -> Bool {
        let resolved = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        let path = resolved.standardizedFileURL.path
        guard !isProtectedName(url.lastPathComponent) || path.hasPrefix(home.appendingPathComponent(".Trash").path) else { return false }
        for root in allowedRoots {
            let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
            if path.hasPrefix(rootPath + "/") { return path != rootPath }
        }
        return false
    }

    private static func looksLikeBundleIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }

    // MARK: Scanning

    /// Every bundle identifier that belongs to an app on this Mac, wherever it is installed.
    static func installedIdentifiers() -> Set<String> {
        var ids: Set<String> = []
        func add(_ url: URL) { if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) } }
        let roots = [URL(filePath: "/Applications"), home.appendingPathComponent("Applications"), URL(filePath: "/System/Applications"),
                     URL(filePath: "/System/Library/CoreServices"), URL(filePath: "/Library/Application Support")]
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker where url.pathExtension == "app" { add(url) }
        }
        // Anywhere else Spotlight knows about (other volumes, Homebrew, Setapp…).
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/mdfind")
        process.arguments = ["kMDItemContentTypeTree == 'com.apple.application-bundle'"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasSuffix(".app") {
                add(URL(fileURLWithPath: String(line)))
            }
        }
        for app in NSWorkspace.shared.runningApplications { if let id = app.bundleIdentifier { ids.insert(id) } }
        return ids
    }

    private static func isInstalled(_ id: String, among installed: Set<String>) -> Bool {
        let lower = id.lowercased()
        for known in installed {
            let k = known.lowercased()
            // Helpers and extensions share their app's identifier as a prefix, in either direction.
            if lower == k || lower.hasPrefix(k + ".") || k.hasPrefix(lower + ".") { return true }
        }
        return false
    }

    static func size(of url: URL) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        if let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else { return 0 }
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }

    private static func children(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    struct Options: Sendable {
        var screenshotDays: Int?   // nil: not looked at
        var includeTrash = true
        var leftoversOlderThanDays = 30
        var cachesOlderThanDays = 7
        var logsOlderThanDays = 14
    }

    static func scan(options: Options) -> CleanScan {
        var result = CleanScan()
        let now = Date()
        func older(_ date: Date, than days: Int) -> Bool { now.timeIntervalSince(date) > Double(days) * 86_400 }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let runningNames = Set(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName?.lowercased() })

        // Leftovers from apps that are no longer installed, grouped by app identifier.
        let installed = installedIdentifiers()
        var groups: [String: (paths: [URL], bytes: Int64, newest: Date, data: Bool)] = [:]
        let sources: [(String, Bool, (String) -> String?)] = [
            ("Application Support", true, { $0 }), ("Containers", true, { $0 }), ("Group Containers", true, { name in
                let stripped = name.hasPrefix("group.") ? String(name.dropFirst(6)) : name
                // "<TEAMID>.com.vendor.app" -> the identifier after the team prefix
                if let dot = stripped.firstIndex(of: "."), stripped[..<dot].count == 10, stripped[..<dot].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                    return String(stripped[stripped.index(after: dot)...])
                }
                return stripped
            }),
            ("Preferences", false, { $0.hasSuffix(".plist") ? String($0.dropLast(6)) : nil }),
            ("Saved Application State", false, { $0.hasSuffix(".savedState") ? String($0.dropLast(11)) : nil }),
            ("HTTPStorages", false, { $0.replacingOccurrences(of: ".binarycookies", with: "") }),
            ("WebKit", false, { $0 }),
            ("Logs", false, { $0 }),
            ("Caches", false, { $0 }),
        ]
        for (folder, holdsData, identify) in sources {
            for url in children(of: library.appendingPathComponent(folder)) {
                let name = url.lastPathComponent
                guard let id = identify(name), looksLikeBundleIdentifier(id), !isProtectedName(id), !isProtectedName(name),
                      !running.contains(id), !isInstalled(id, among: installed) else { continue }
                let date = modified(url)
                guard older(date, than: options.leftoversOlderThanDays) else { continue }
                var entry = groups[id] ?? ([], 0, .distantPast, false)
                entry.paths.append(url)
                entry.bytes += size(of: url)
                entry.newest = max(entry.newest, date)
                entry.data = entry.data || holdsData
                groups[id] = entry
            }
        }
        for (id, entry) in groups where entry.bytes > 0 {
            result.items.append(CleanItem(id: "leftover:" + id, kind: .leftover, title: displayName(forIdentifier: id),
                                          detail: "\(entry.paths.count) item\(entry.paths.count == 1 ? "" : "s") from an app that is no longer installed",
                                          paths: entry.paths, bytes: entry.bytes, modified: entry.newest, mayHoldUserData: entry.data))
        }

        // Caches of apps that aren't running and haven't touched them lately.
        let leftoverPaths = Set(groups.values.flatMap { $0.paths.map(\.path) })
        for url in children(of: library.appendingPathComponent("Caches")) {
            let name = url.lastPathComponent
            guard !isProtectedName(name), !leftoverPaths.contains(url.path), !running.contains(name),
                  !runningNames.contains(name.lowercased()) else { continue }
            let date = modified(url)
            guard older(date, than: options.cachesOlderThanDays) else { continue }
            let bytes = size(of: url)
            guard bytes >= 1 << 20 else { continue }
            result.items.append(CleanItem(id: "cache:" + name, kind: .cache, title: displayName(forIdentifier: name),
                                          detail: "Rebuilt by the app when needed", paths: [url], bytes: bytes, modified: date, mayHoldUserData: false))
        }

        // Old log files.
        for url in children(of: library.appendingPathComponent("Logs")) {
            let name = url.lastPathComponent
            guard !isProtectedName(name), !leftoverPaths.contains(url.path) else { continue }
            let date = modified(url)
            guard older(date, than: options.logsOlderThanDays) else { continue }
            let bytes = size(of: url)
            guard bytes >= 256 << 10 else { continue }
            result.items.append(CleanItem(id: "log:" + name, kind: .log, title: name, detail: "Log files, safe to clear",
                                          paths: [url], bytes: bytes, modified: date, mayHoldUserData: false))
        }

        // Screenshots and recordings left on the Desktop.
        if let days = options.screenshotDays {
            let pattern = try? NSRegularExpression(pattern: #"^(Screenshot|Screen Shot|Screen Recording|CleanShot).*\.(png|jpg|jpeg|heic|gif|mov|mp4)$"#,
                                                   options: [.caseInsensitive])
            for url in children(of: home.appendingPathComponent("Desktop")) {
                let name = url.lastPathComponent
                guard let pattern, pattern.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { continue }
                let date = modified(url)
                guard older(date, than: days) else { continue }
                result.items.append(CleanItem(id: "shot:" + name, kind: .screenshot, title: name,
                                              detail: "Left on the Desktop \(Int(now.timeIntervalSince(date) / 86_400)) days", paths: [url],
                                              bytes: size(of: url), modified: date, mayHoldUserData: false))
            }
        }

        // The Trash.
        if options.includeTrash {
            let trash = home.appendingPathComponent(".Trash")
            do {
                let contents = try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil, options: [])
                let bytes = contents.reduce(Int64(0)) { $0 + size(of: $1) }
                if !contents.isEmpty {
                    result.items.append(CleanItem(id: "trash", kind: .trash, title: "Trash",
                                                  detail: "\(contents.count) item\(contents.count == 1 ? "" : "s"). Emptying it can't be undone",
                                                  paths: contents, bytes: bytes, modified: .distantPast, mayHoldUserData: true))
                }
            } catch {
                result.trashNeedsAccess = true
            }
        }
        return result
    }

    private static func displayName(forIdentifier id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        // "com.vendor.AppName" -> "AppName (com.vendor)"
        let parts = id.split(separator: ".").map(String.init)
        if parts.count >= 3, id.looksLikeBundleIdentifierShape {
            // The last part is usually the app; skip generic endings like "app" or "mac".
            let generic: Set<String> = ["app", "mac", "macos", "osx", "desktop", "helper", "agent", "client"]
            var index = parts.count - 1
            while index > 1, generic.contains(parts[index].lowercased()) { index -= 1 }
            return "\(parts[index]) (\(id))"
        }
        return id
    }

    // MARK: Removing

    struct Outcome: Sendable {
        var movedBytes: Int64 = 0
        var movedItems = 0
        var skipped: [String] = []
        var failures: [String] = []
    }

    /// Moves the items to the Trash (or, for the Trash itself, empties it). Anything failing the safety check is
    /// skipped and reported, never removed.
    static func remove(_ items: [CleanItem]) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default
        for item in items {
            var itemFailed = false
            for url in item.paths {
                guard isRemovable(url) else {
                    outcome.skipped.append(url.lastPathComponent)
                    itemFailed = true
                    continue
                }
                do {
                    if item.kind == .trash {
                        try fm.removeItem(at: url)
                    } else {
                        try fm.trashItem(at: url, resultingItemURL: nil)
                    }
                } catch {
                    outcome.failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    itemFailed = true
                }
            }
            if !itemFailed { outcome.movedItems += 1; outcome.movedBytes += item.bytes }
        }
        return outcome
    }
}

private extension String {
    var looksLikeBundleIdentifierShape: Bool {
        split(separator: ".").count >= 3 && !contains(" ") && !contains("/")
    }
}
