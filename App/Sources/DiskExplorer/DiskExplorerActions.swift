import Darwin
import Foundation

// What Disk Explorer is allowed to do to files, and how.
//
// Safety rules, all enforced here rather than in the screen:
//  * Nothing is ever deleted outright. "Delete" moves to the Trash and can be undone; "Move to…" never replaces
//    anything (a taken name gets a number), and across volumes the original goes to the Trash only after the copy
//    has finished.
//  * Folders the system or the user depends on (the system, home, Desktop, Documents, Library folders, keychains,
//    SSH keys, photo libraries, this app) are refused outright, whatever was clicked.
//  * Each item is checked again just before it moves: still there, still the same file the scan saw.
//  * Symbolic links are never followed; moving one moves only the link.
//  * Every finished action is written to a journal first, so it can be undone, even after quitting.

/// A file the scan saw: what is needed to find it again and be sure it is the same one.
struct DiskItemRef: Equatable, Sendable {
    var path: String
    var name: String
    var size: Int64
    var isDirectory: Bool
    var identity: FileIdentity?
}

struct DiskRecord: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case trash, move, copyThenTrash }
    var kind: Kind
    var from: String
    var to: String
    /// For `copyThenTrash`: where the original ended up in the Trash.
    var trashed: String?
    var bytes: Int64
}

struct DiskBatch: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var date = Date()
    var records: [DiskRecord]
    var title: String {
        let n = records.count
        let verb = records.first?.kind == .trash ? "Trashed" : "Moved"
        return n == 1 ? "\(verb) " + URL(fileURLWithPath: records[0].from).lastPathComponent : "\(verb) \(n) items"
    }
    var bytes: Int64 { records.reduce(0) { $0 + $1.bytes } }
}

enum DiskGuard {
    static var home: String { NSHomeDirectory() }

    /// A reason the item must not be touched, or nil if it may be. Looks at the real file, not just the scan.
    static func blockReason(for item: DiskItemRef, homeOverride: String? = nil) -> String? {
        let home = homeOverride ?? Self.home
        let url = URL(fileURLWithPath: item.path)
        // Resolve the folders above (not the item itself: a link is moved as a link).
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let path = (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
        let lower = path.lowercased()
        let name = url.lastPathComponent

        if name.isEmpty || name == "." || name == ".." || item.path == "/" { return "This is the top of the scan" }
        let guarded: Set<String> = Set(["/System", "/usr", "/bin", "/sbin", "/etc", "/private", "/var", "/dev", "/cores", "/Volumes", "/Library", "/Applications",
                                    "/Users", "/Users/Shared", "/opt", "/tmp", "/private/var", "/private/tmp", "/private/etc", "/System/Volumes/Data", home]
            + ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications", ".Trash", ".ssh", ".gnupg", ".config"].map { home + "/" + $0 }
            + ["Application Support", "Preferences", "Keychains", "Containers", "Group Containers", "Mobile Documents", "CloudStorage", "Mail", "Messages",
                    "Photos", "Safari", "Caches", "LaunchAgents", "Fonts", "Application Scripts", "Accounts", "Calendars", "Cookies"].map { home + "/Library/" + $0 })
        if guarded.contains(path) { return "A system or personal folder like this is never removed" }
        for prefix in ["/System/", "/usr/bin/", "/usr/lib/", "/usr/libexec/", "/usr/sbin/", "/usr/share/", "/bin/", "/sbin/", "/etc/", "/private/etc/",
                       "/private/var/db/", "/private/var/protected/", "/private/var/root/", "/dev/", "/cores/", "/Library/Apple/", "/Library/Preferences/",
                       "/Library/Extensions/", "/Library/LaunchDaemons/", "/Library/Keychains/", "/Applications/Utilities/"] where path.hasPrefix(prefix) {
            return "System files can't be removed"
        }
        for prefix in [home + "/Library/Keychains/", home + "/.ssh/", home + "/.gnupg/", home + "/Library/Mobile Documents/com~apple~CloudDocs/Desktop/"]
        where path.hasPrefix(prefix) {
            return prefix.contains("Keychains") ? "Keychains hold your passwords" : (prefix.contains(".ssh") || prefix.contains(".gnupg") ? "These are your security keys" : "Part of iCloud Drive's Desktop")
        }
        if lower.contains(".photoslibrary") || lower.contains(".photolibrary") { return "Photos libraries are managed in Photos" }
        if lower.contains("/backups.backupdb") || lower.contains(".sparsebundle/") && lower.contains("time machine") { return "Time Machine backups are managed in Time Machine" }
        if path.contains("/.Trash/") || path.contains("/.Trashes/") || path.hasSuffix("/.Trash") { return "It's already in the Trash. Empty the Trash from Finder" }
        if path.contains(".app/") || path.contains(".framework/") || path.contains(".bundle/") || path.contains(".xpc/") || path.contains(".appex/") || path.contains(".plugin/") {
            return "Pieces inside an app can't be removed alone. Remove the whole app"
        }
        let ownApp = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        if path == ownApp || ownApp.hasPrefix(path + "/") { return "This is Fluence Launcher itself" }
        if path.hasPrefix(NSHomeDirectory() + "/Library/Application Support/Fluence Launcher") { return "This is Fluence Launcher's own data" }

        var info = stat()
        guard lstat(item.path, &info) == 0 else { return "It isn't there anymore" }
        if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | SF_RESTRICTED) != 0 { return "It's locked or protected by macOS" }
        if let identity = item.identity, identity.inode != UInt64(info.st_ino) || identity.device != UInt64(info.st_dev) { return "It changed since the scan. Scan again" }
        var folderInfo = stat()
        if stat(url.deletingLastPathComponent().path, &folderInfo) == 0, folderInfo.st_mode & S_IFMT == S_IFDIR {
            if !FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) { return "Its folder is read-only" }
        }
        return nil
    }

    /// Things worth knowing before it goes, that don't stop it.
    static func warnings(for item: DiskItemRef) -> [String] {
        let path = item.path
        var notes: [String] = []
        if path.contains("/Library/CloudStorage/") || path.contains("/Library/Mobile Documents/") {
            notes.append("Synced with the cloud: it will also be removed from your other devices")
        }
        if path.hasSuffix(".app") { notes.append("An app: it will stop working") }
        if path.hasPrefix("/Volumes/") { notes.append("On another volume, so it goes to that volume's Trash") }
        if URL(fileURLWithPath: path).lastPathComponent.hasPrefix(".") { notes.append("A hidden item that an app may depend on") }
        return notes
    }
}

enum DiskOperations {
    struct Outcome: Sendable {
        var done: [DiskRecord] = []
        var skipped: [(name: String, reason: String)] = []
        var movedBytes: Int64 { done.reduce(0) { $0 + $1.bytes } }
    }

    static func identity(of path: String) -> FileIdentity? { RenameFileOps.identity(of: path) }

    static func describe(_ error: Error) -> String { (error as NSError).localizedDescription }

    /// A name for `name` inside `folder` that isn't taken: "name", then "name 2", "name 3"…
    static func freeName(_ name: String, in folder: URL) -> String {
        let fm = FileManager.default
        if !RenameFileOps.exists(folder.appendingPathComponent(name).path) { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for n in 2...9999 {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !fm.fileExists(atPath: folder.appendingPathComponent(candidate).path), !RenameFileOps.exists(folder.appendingPathComponent(candidate).path) { return candidate }
        }
        return "\(stem) \(UUID().uuidString.prefix(6))" + (ext.isEmpty ? "" : "." + ext)
    }

    static func sameVolume(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev
    }

    static func moveToTrash(_ items: [DiskItemRef], journal: (_ done: [DiskRecord]) -> Void, trashFolder: URL? = nil) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default
        for item in items {
            if let reason = DiskGuard.blockReason(for: item) { outcome.skipped.append((item.name, reason)); continue }
            do {
                var result: NSURL?
                try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: &result)
                let record = DiskRecord(kind: .trash, from: item.path, to: (result as URL?)?.path ?? "", trashed: nil, bytes: item.size)
                outcome.done.append(record)
                journal(outcome.done)
            } catch {
                outcome.skipped.append((item.name, describe(error)))
            }
        }
        return outcome
    }

    /// Why `folder` can't receive `items`, or nil.
    static func destinationProblem(_ folder: URL, for items: [DiskItemRef]) -> String? {
        var info = stat()
        guard stat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return "The destination isn't a folder" }
        guard FileManager.default.isWritableFile(atPath: folder.path) else { return "The destination folder is read-only" }
        let target = folder.resolvingSymlinksInPath().path
        for item in items {
            let source = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
            if item.isDirectory, target == source || target.hasPrefix(source + "/") { return "\(item.name) can't be moved into itself" }
        }
        return nil
    }

    static func moveItems(_ items: [DiskItemRef], to folder: URL, journal: (_ done: [DiskRecord]) -> Void) -> Outcome {
        var outcome = Outcome()
        let fm = FileManager.default
        if let problem = destinationProblem(folder, for: items) {
            for item in items { outcome.skipped.append((item.name, problem)) }
            return outcome
        }
        for item in items {
            if let reason = DiskGuard.blockReason(for: item) { outcome.skipped.append((item.name, reason)); continue }
            let source = URL(fileURLWithPath: item.path)
            if source.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path {
                outcome.skipped.append((item.name, "It's already in that folder")); continue
            }
            let name = freeName(item.name, in: folder)
            let destination = folder.appendingPathComponent(name)
            var copying = false
            do {
                if sameVolume(item.path, folder.path) {
                    guard renamex_np(item.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
                    }
                    outcome.done.append(DiskRecord(kind: .move, from: item.path, to: destination.path, trashed: nil, bytes: item.size))
                    journal(outcome.done)
                } else {
                    copying = true
                    try fm.copyItem(at: source, to: destination)
                    copying = false
                    var result: NSURL?
                    do { try fm.trashItem(at: source, resultingItemURL: &result) } catch {
                        // The copy exists but the original stays: say so, and keep the copy.
                        outcome.skipped.append((item.name, "Copied to \(destination.path), but the original couldn't be moved to the Trash"))
                        continue
                    }
                    outcome.done.append(DiskRecord(kind: .copyThenTrash, from: item.path, to: destination.path, trashed: (result as URL?)?.path, bytes: item.size))
                    journal(outcome.done)
                }
            } catch {
                // A half-made copy is ours; clear it away so no stray partial remains.
                if copying { try? fm.removeItem(at: destination) }
                outcome.skipped.append((item.name, describe(error)))
            }
        }
        return outcome
    }

    struct UndoOutcome: Sendable { var restored = 0; var problems: [String] = [] }

    static func undo(_ records: [DiskRecord]) -> UndoOutcome {
        var outcome = UndoOutcome()
        let fm = FileManager.default
        func back(_ from: String, _ to: String) -> Bool {
            guard RenameFileOps.exists(from) else { outcome.problems.append("\(URL(fileURLWithPath: to).lastPathComponent) isn't where it was left"); return false }
            guard !RenameFileOps.exists(to) else { outcome.problems.append("\(URL(fileURLWithPath: to).lastPathComponent): something is already at the original place"); return false }
            try? fm.createDirectory(at: URL(fileURLWithPath: to).deletingLastPathComponent(), withIntermediateDirectories: true)
            if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return true }
            do { try fm.moveItem(atPath: from, toPath: to); return true } catch {
                outcome.problems.append("\(URL(fileURLWithPath: to).lastPathComponent): \(describe(error))"); return false
            }
        }
        for record in records.reversed() {
            switch record.kind {
            case .trash, .move:
                if back(record.to, record.from) { outcome.restored += 1 }
            case .copyThenTrash:
                guard let trashed = record.trashed else { outcome.problems.append("\(URL(fileURLWithPath: record.from).lastPathComponent): the original is no longer in the Trash"); continue }
                if back(trashed, record.from) {
                    outcome.restored += 1
                    // The copy made at the destination now goes to the Trash.
                    try? fm.trashItem(at: URL(fileURLWithPath: record.to), resultingItemURL: nil)
                }
            }
        }
        return outcome
    }
}

@MainActor
final class DiskJournal {
    static let shared = DiskJournal(url: DiskJournal.defaultURL)
    static let limit = 20

    private let url: URL
    private(set) var batches: [DiskBatch] = []

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/DiskExplorer/journal.json")
    }

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            batches = (try? decoder.decode([DiskBatch].self, from: data)) ?? []
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(batches) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func record(_ batch: DiskBatch) {
        batches.removeAll { $0.id == batch.id }
        guard !batch.records.isEmpty else { save(); return }
        batches.insert(batch, at: 0)
        if batches.count > Self.limit { batches.removeLast(batches.count - Self.limit) }
        save()
    }

    func forget(_ id: UUID) { batches.removeAll { $0.id == id }; save() }
}
