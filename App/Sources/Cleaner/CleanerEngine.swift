// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
//
// The scanning and removal rules are adapted from Vorssaint (github.com/vorssaint/vorssaint-utils) for this
// personal, undistributed app.

import AppKit
import Foundation

/// One thing the Cleaner could remove.
struct CleanItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case leftover, loginItem, cache, developer, log, backup, screenshot, trash }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    /// Nil only for the Trash.
    let url: URL?
    let bytes: Int64
    /// Whether it starts ticked.
    let recommended: Bool
    /// The identifier a leftover or startup item was credited to, checked again before removal.
    var owner = ""
    /// Which file this was when scanned, so something swapped in under the same name is left alone.
    var identity: UInt64 = 0
    var mayHoldUserData = false
}

struct CleanScan: Sendable {
    var items: [CleanItem] = []
    var trashNeedsAccess = false
    var needsFullDiskAccess = false
    func items(of kind: CleanItem.Kind) -> [CleanItem] { items.filter { $0.kind == kind }.sorted { $0.bytes > $1.bytes } }
}

/// Finds what can be cleared and refuses everything else. Only direct entries of known folders are ever offered,
/// each is checked again immediately before removal, and removal moves to the Trash.
enum CleanerEngine {
    // MARK: Places

    /// `--cleaner-home <folder>` points a test run at a throwaway home, with its own stand-in for /Library.
    private static let testHome: URL? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--cleaner-home"), arguments.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true).resolvingSymlinksInPath()
    }()
    static var home: URL { testHome ?? FileManager.default.homeDirectoryForCurrentUser }
    static var library: URL { home.appendingPathComponent("Library") }
    private static var systemLibrary: URL { testHome?.appendingPathComponent("SystemLibrary") ?? URL(fileURLWithPath: "/Library") }

    /// Where uninstalled apps leave data behind, under both Libraries. Only direct children are eligible.
    private static let leftoverFolders = [
        "Application Support", "Caches", "Preferences", "Preferences/ByHost", "Saved Application State", "HTTPStorages",
        "WebKit", "Logs", "Containers", "Cookies", "PreferencePanes", "Internet Plug-Ins", "Services", "QuickLook",
        "Spotlight", "Input Methods", "Screen Savers", "ColorPickers", "Widgets", "Address Book Plug-Ins",
        "Contextual Menu Items", "Safari/Extensions", "Automator", "CoreImage", "Dictionaries", "Components", "Audio/Plug-Ins",
    ]
    private static var leftoverRoots: [URL] {
        [library, systemLibrary].flatMap { base in leftoverFolders.map { base.appendingPathComponent($0) } }
    }
    private static var launchRoots: [URL] {
        [library.appendingPathComponent("LaunchAgents"), systemLibrary.appendingPathComponent("LaunchAgents"),
         systemLibrary.appendingPathComponent("LaunchDaemons")]
    }
    private static var backupRoot: URL { library.appendingPathComponent("Application Support/MobileSync/Backup") }

    /// Where macOS and Fluence save screenshots.
    private static var screenshotFolders: [URL] {
        var paths = [home.path + "/Desktop"]
        if testHome == nil {
            let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String
            paths = [CleanerSupport.screenshotFolder(location: location, home: home.path)]
            if let own = UserDefaults.standard.string(forKey: "screenshotFolder"), !own.isEmpty {
                paths.append((own as NSString).expandingTildeInPath)
            }
        }
        var seen = Set<String>()
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL }
            .filter { seen.insert($0.path).inserted }
    }

    // MARK: Who is still installed

    /// Apps in the application folders (three levels deep), their login item helpers, and everything running.
    private static func installedBundleIDs() -> Set<String> {
        var ids = Set<String>()
        let fm = FileManager.default
        func remember(_ url: URL) { if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id.lowercased()) } }
        func collect(_ url: URL, depth: Int) {
            guard depth > 0 else { return }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            guard let entries = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return }
            for entry in entries {
                let values = try? entry.resourceValues(forKeys: keys)
                guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
                if entry.pathExtension.lowercased() == "app" {
                    remember(entry)
                    collect(entry.appendingPathComponent("Contents/Library/LoginItems"), depth: 1)
                } else {
                    collect(entry, depth: depth - 1)
                }
            }
        }
        for root in [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")] {
            collect(root, depth: 3)
        }
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier { ids.insert(id.lowercased()) }
            if let url = app.bundleURL { remember(url) }
        }
        return ids
    }

    /// Audio plug-ins are not apps, yet keep preferences and licences under their own identifiers.
    private static func installedAudioPluginBundleIDs() -> Set<String> {
        let kinds: Set<String> = ["component", "vst", "vst3", "clap", "aaxplugin"]
        var ids = Set<String>()
        for root in [library, systemLibrary].flatMap({ [$0.appendingPathComponent("Audio/Plug-Ins"), $0.appendingPathComponent("Application Support/Avid/Audio/Plug-Ins")] }) {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker where kinds.contains(url.pathExtension.lowercased()) {
                if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id.lowercased()) }
            }
        }
        return ids
    }

    /// The exact app family, anything else from the same vendor, or an app macOS knows about anywhere on disk.
    private static func hasLivingOwner(_ candidate: String, installed: Set<String>) -> Bool {
        CleanerSupport.isOwned(candidate: candidate, byInstalled: installed)
            || CleanerSupport.sharesVendorNamespace(candidate: candidate, withInstalled: installed)
            || NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) != nil
    }

    private static func hasLivingLeftoverOwner(_ owner: String, at url: URL, installed: Set<String>) -> Bool {
        if hasLivingOwner(owner, installed: installed) { return true }
        // A support folder named for a vendor's domain, like Battle.net.
        guard url.deletingLastPathComponent().lastPathComponent == "Application Support",
              CleanerSupport.isOwnedSupportDomain(url.lastPathComponent, byInstalled: installed) else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != false
    }

    /// Audio plug-ins don't vouch for caches or the user's logs; those only belong to apps.
    private static func owners(for folder: URL, apps: Set<String>, plugins: Set<String>) -> Set<String> {
        let appsOnly = folder.lastPathComponent == "Caches"
            || folder.standardizedFileURL.path == library.appendingPathComponent("Logs").standardizedFileURL.path
        return appsOnly ? apps : apps.union(plugins)
    }

    private static func leftoverOwner(of url: URL) -> String? {
        let entry = url.lastPathComponent
        guard !entry.lowercased().hasSuffix(".localized") else { return nil }
        if url.deletingLastPathComponent().lastPathComponent == "Containers",
           let metadata = NSDictionary(contentsOf: url.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")),
           let owner = metadata["MCMMetadataIdentifier"] as? String, !CleanerSupport.hasSharedContainerWrapper(owner) {
            return CleanerSupport.bundleIDCandidate(fromEntryName: owner)
        }
        // Shared containers can't be attributed safely.
        guard !CleanerSupport.hasSharedContainerWrapper(entry) else { return nil }
        return CleanerSupport.bundleIDCandidate(fromEntryName: entry)
    }

    /// A startup item whose programs are all gone and whose label no app owns. Returns the label.
    private static func orphanedLaunchLabel(at url: URL, installed: Set<String>) -> String? {
        guard let plist = NSDictionary(contentsOf: url) as? [String: Any] else { return nil }
        let label = plist["Label"] as? String
        guard CleanerSupport.launchPlistIsRemovableOrphan(label: label, executables: CleanerSupport.executablePaths(inLaunchPlist: plist),
                                                          executableIsConfirmedAbsent: isConfirmedAbsent) else { return nil }
        if let label, hasLivingOwner(label, installed: installed) { return nil }
        return label ?? url.lastPathComponent
    }

    // MARK: File facts

    private static func fileStatus(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }
    private static func isSymbolicLink(_ url: URL) -> Bool { fileStatus(url.path).map { ($0.st_mode & S_IFMT) == S_IFLNK } ?? false }
    private static func identity(of url: URL) -> UInt64 { fileStatus(url.path).map { UInt64($0.st_ino) } ?? 0 }
    private static func isConfirmedAbsent(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    /// Size on disk, never following links.
    static func size(of url: URL) -> Int64 {
        if isSymbolicLink(url) { return 0 }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func one(_ file: URL) -> Int64 {
            let values = try? file.resourceValues(forKeys: keys)
            return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else { return one(url) }
        var total: Int64 = 0
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: []) {
            for case let file as URL in walker where !isSymbolicLink(file) { total += one(file) }
        }
        return total
    }

    private static func children(of directory: URL) -> [URL] {
        // Built from names, so paths stay under the folder as written.
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).map { directory.appendingPathComponent($0) }
    }

    private static func attribute(_ name: String, of url: URL) -> Data? {
        let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard length > 0, length <= 4096 else { return nil }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
        return read == length ? data : nil
    }

    private static func isScreenCapture(_ url: URL) -> Bool {
        attribute(CleanerSupport.screenCaptureAttribute, of: url).map(CleanerSupport.isScreenCaptureFlag) ?? false
    }

    // MARK: Scanning

    struct Options: Sendable {
        var screenshotDays: Int?   // nil: not looked at
        var includeTrash = true
    }

    static func scan(options: Options) -> CleanScan {
        var result = CleanScan()
        let apps = installedBundleIDs()
        let plugins = installedAudioPluginBundleIDs()
        // A path listed as a leftover doesn't reappear under caches or logs.
        var claimed = Set<String>()

        func add(_ kind: CleanItem.Kind, _ url: URL, title: String, detail: String, recommended: Bool, owner: String = "",
                 userData: Bool = false, allowEmpty: Bool = false) {
            guard !isSymbolicLink(url) else { return }
            let bytes = size(of: url)
            guard bytes > 0 || allowEmpty else { return }
            result.items.append(CleanItem(id: kind.rawValue + ":" + url.path, kind: kind, title: title, detail: detail, url: url,
                                          bytes: bytes, recommended: recommended, owner: owner, identity: identity(of: url),
                                          mayHoldUserData: userData))
        }
        func short(_ url: URL) -> String { url.path.replacingOccurrences(of: home.path + "/", with: "~/") }

        // Data of apps that are gone.
        for root in leftoverRoots {
            let living = owners(for: root, apps: apps, plugins: plugins)
            for url in children(of: root) {
                let name = url.lastPathComponent
                if name.hasPrefix(".") { continue }
                if root.lastPathComponent == "Caches", CleanerPolicy.isExcludedCacheEntry(name, audioPluginIDs: plugins) { continue }
                guard !isSymbolicLink(url), let owner = leftoverOwner(of: url), !CleanerSupport.isProtectedBundleID(owner),
                      !hasLivingLeftoverOwner(owner, at: url, installed: living) else { continue }
                claimed.insert(url.path)
                add(.leftover, url, title: displayName(owner), detail: "In " + short(root), recommended: CleanerPolicy.precheckLeftovers,
                    owner: owner, userData: ["Application Support", "Containers"].contains(root.lastPathComponent))
            }
        }

        // Startup items pointing at programs that no longer exist.
        for root in launchRoots {
            for url in children(of: root) where url.pathExtension == "plist" {
                guard let label = orphanedLaunchLabel(at: url, installed: apps.union(plugins)) else { continue }
                add(.loginItem, url, title: label, detail: "Its program is gone. " + short(root),
                    recommended: CleanerPolicy.precheckLoginItems, owner: label)
            }
        }

        for url in children(of: library.appendingPathComponent("Caches")) {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), !claimed.contains(url.path), !CleanerPolicy.isExcludedCacheEntry(name, audioPluginIDs: plugins) else { continue }
            add(.cache, url, title: displayName(name), detail: "Rebuilt when needed",
                recommended: CleanerPolicy.precheckCacheEntry(name, audioPluginIDs: plugins))
        }

        let logs = library.appendingPathComponent("Logs")
        for url in children(of: logs) {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), !claimed.contains(url.path), !CleanerPolicy.isExcludedCacheEntry(name) else { continue }
            add(.log, url, title: name == "DiagnosticReports" ? "Crash and diagnostic reports" : name, detail: "Log files",
                recommended: CleanerPolicy.precheckLogs)
        }

        for path in CleanerPolicy.developerJunkPaths {
            let url = home.appendingPathComponent(String(path.dropFirst()))
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            add(.developer, url, title: url.deletingLastPathComponent().lastPathComponent == "CoreSimulator" ? "Simulator caches" : url.lastPathComponent,
                detail: "Xcode rebuilds it when needed", recommended: CleanerPolicy.precheckDeveloper)
        }

        // The Trash, read through Finder (the folder itself is protected). Needs permission to control Finder.
        let skipTrash = CommandLine.arguments.contains("--cleaner-skip-trash") || testHome != nil
        if options.includeTrash, !skipTrash {
            if let trash = readTrash() {
                if trash.count > 0 {
                    result.items.append(CleanItem(id: "trash", kind: .trash, title: "Trash",
                                                  detail: "\(trash.count) item\(trash.count == 1 ? "" : "s"). Emptying it can't be undone",
                                                  url: nil, bytes: trash.bytes, recommended: false, mayHoldUserData: true))
                }
            } else {
                result.trashNeedsAccess = true
            }
        }

        // iPhone and iPad backups.
        for url in children(of: backupRoot) where !url.lastPathComponent.hasPrefix(".") {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist"))
            let date = (info?["Last Backup Date"] as? Date).map { $0.formatted(date: .abbreviated, time: .omitted) }
            add(.backup, url, title: info?["Device Name"] as? String ?? url.lastPathComponent,
                detail: date.map { "Backed up \($0)" } ?? "Device backup", recommended: CleanerPolicy.precheckDeviceBackups, userData: true)
        }

        // Screenshots macOS saved that nobody has touched since.
        if let days = options.screenshotDays {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]
            let now = Date()
            for folder in screenshotFolders {
                for url in children(of: folder) where !url.lastPathComponent.hasPrefix(".") {
                    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                          let created = values.creationDate, isScreenCapture(url),
                          CleanerSupport.screenshotKeepsDefaultName(url.lastPathComponent, created: created) else { continue }
                    let lastUsed = attribute(CleanerSupport.lastUsedDateAttribute, of: url).flatMap(CleanerSupport.lastUsedDate(fromAttribute:))
                    guard CleanerSupport.isForgottenScreenshot(created: created, modified: values.contentModificationDate,
                                                              lastUsed: lastUsed, now: now, days: days) else { continue }
                    add(.screenshot, url, title: url.lastPathComponent, detail: "Taken " + created.formatted(date: .abbreviated, time: .omitted),
                        recommended: CleanerPolicy.precheckScreenshots)
                }
            }
        }

        // Without Full Disk Access some folders read as empty rather than failing loudly, so say so.
        if testHome == nil, (try? FileManager.default.contentsOfDirectory(atPath: library.appendingPathComponent("Safari").path)) == nil {
            result.needsFullDiskAccess = true
        }
        return result
    }

    /// The number of items in the Trash and their size, asked of Finder. Nil if Finder wouldn't say.
    static func readTrash() -> (count: Int, bytes: Int64)? {
        let script = """
        tell application "Finder"
            set total to 0
            set n to count of items in trash
            repeat with i in (items in trash)
                try
                    set total to total + (physical size of i)
                end try
            end repeat
            return (n as string) & "," & (total as string)
        end tell
        """
        guard let output = runAppleScript([script]) else { return nil }
        let parts = output.split(separator: ",")
        guard parts.count == 2, let count = Int(parts[0]), let bytes = Double(parts[1]) else { return nil }
        return (count, Int64(bytes))
    }

    static func emptyTrash() -> Bool {
        runAppleScript(["tell application \"Finder\" to empty trash"], timeout: 300) != nil
    }

    private static func runAppleScript(_ lines: [String], arguments: [String] = [], timeout: TimeInterval = 20) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = lines.flatMap { ["-e", $0] } + arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finder can move things that need an administrator's password; it asks for it itself. Paths are passed as
    /// arguments, never written into the script.
    private static func trashViaFinder(_ urls: [URL]) {
        let script = [
            "on run argv", "set targets to {}", "repeat with p in argv", "set end of targets to (POSIX file (p as text)) as alias",
            "end repeat", "tell application \"Finder\" to delete targets", "end run",
        ]
        _ = runAppleScript(script, arguments: urls.map(\.path), timeout: 300)
    }

    private static func displayName(_ id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        // "com.vendor.AppName" -> "AppName (com.vendor.AppName)"
        let parts = id.split(separator: ".").map(String.init)
        guard parts.count >= 3, !id.contains(" ") else { return id }
        let generic: Set<String> = ["app", "mac", "macos", "osx", "desktop", "helper", "agent", "client", "plist", "savedstate"]
        var index = parts.count - 1
        while index > 1, generic.contains(parts[index].lowercased()) { index -= 1 }
        return "\(parts[index]) (\(id))"
    }

    // MARK: Removing

    /// The final gate, run on fresh facts just before an item is moved.
    static func mayRemove(_ item: CleanItem, apps: Set<String>, plugins: Set<String>) -> Bool {
        guard let url = item.url else { return false }
        let path = url.standardizedFileURL.path
        let parent = url.standardizedFileURL.deletingLastPathComponent()
        func isChild(of roots: [URL]) -> Bool { roots.contains { $0.standardizedFileURL.path == parent.path } }
        // Still the same file, not a link, and nothing on the way to it is a link.
        guard item.identity != 0, identity(of: url) == item.identity, !isSymbolicLink(url),
              url.resolvingSymlinksInPath().standardizedFileURL.path == path,
              !url.lastPathComponent.hasPrefix("."), !url.lastPathComponent.lowercased().hasSuffix(".localized") else { return false }
        if item.kind == .cache || (item.kind == .leftover && parent.lastPathComponent == "Caches"),
           CleanerPolicy.isExcludedCacheEntry(url.lastPathComponent, audioPluginIDs: plugins) { return false }
        switch item.kind {
        case .leftover:
            return isChild(of: leftoverRoots) && CleanerSupport.isAttributableBundleID(item.owner)
                && !CleanerSupport.isProtectedBundleID(item.owner)
                && !hasLivingLeftoverOwner(item.owner, at: url, installed: owners(for: parent, apps: apps, plugins: plugins))
        case .loginItem: return isChild(of: launchRoots) && orphanedLaunchLabel(at: url, installed: apps.union(plugins)) == item.owner
        case .cache: return isChild(of: [library.appendingPathComponent("Caches")])
        case .log: return isChild(of: [library.appendingPathComponent("Logs")])
        case .developer: return CleanerPolicy.developerJunkPaths.contains { home.appendingPathComponent(String($0.dropFirst())).standardizedFileURL.path == path }
        case .backup: return isChild(of: [backupRoot])
        case .screenshot: return isChild(of: screenshotFolders) && isScreenCapture(url)
        case .trash: return false
        }
    }

    struct Outcome: Sendable {
        var movedBytes: Int64 = 0
        var movedItems = 0
        var skipped: [String] = []
        var failures: [String] = []
    }

    /// Moves the items to the Trash (or, for the Trash itself, empties it). Anything failing the safety check is
    /// skipped and reported, never removed. `escalate` lets Finder ask for a password for what needs one.
    static func remove(_ items: [CleanItem], escalate: Bool) -> Outcome {
        var outcome = Outcome()
        func done(_ item: CleanItem) { outcome.movedItems += 1; outcome.movedBytes += item.bytes }
        // The Trash is emptied first. Done afterwards, it would permanently delete what this same run just moved
        // there, which the review screen promised could be put back.
        for item in items where item.kind == .trash {
            if emptyTrash() { done(item) } else { outcome.failures.append("The Trash couldn't be emptied") }
        }
        let apps = installedBundleIDs()
        let plugins = installedAudioPluginBundleIDs()
        var stubborn: [(CleanItem, URL, String)] = []
        for item in items where item.kind != .trash {
            guard let url = item.url else { continue }
            guard mayRemove(item, apps: apps, plugins: plugins) else {
                outcome.skipped.append(url.lastPathComponent)
                continue
            }
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                done(item)
            } catch {
                stubborn.append((item, url, error.localizedDescription))
            }
        }
        // Startup items are never escalated: their owner could return while the password prompt is up.
        let retry = escalate ? stubborn.filter { $0.0.kind != .loginItem && mayRemove($0.0, apps: apps, plugins: plugins) } : []
        if !retry.isEmpty { trashViaFinder(retry.map(\.1)) }
        for (item, url, message) in stubborn {
            if isConfirmedAbsent(url.path) { done(item) } else { outcome.failures.append("\(url.lastPathComponent): \(message)") }
        }
        return outcome
    }
}
