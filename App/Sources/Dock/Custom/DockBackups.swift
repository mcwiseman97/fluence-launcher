import AppKit
import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

// Snapshots of the Fluence Dock's layout: the file that Export writes and Import reads, and the rolling backups the
// dock keeps by itself. One format serves both. A file from outside is never trusted: it is size-limited, decoded
// leniently, every profile is repaired, and app paths that don't look like an app are dropped before anything is kept.

struct DockLayoutSnapshot: Codable {
    static let format = "fluence-dock-layout"
    static let currentVersion = 1

    var format = Self.format
    var version = Self.currentVersion
    var createdAt = Date()
    var profiles: [DockProfile]
    var defaultProfile: UUID?
    var assignments: [String: String] = [:]
    var displays: [DockDisplay] = []
    /// Folder tiles the profiles use, with how each is set up.
    var folders: [String] = []
    var folderOptions: [String: FolderOptions] = [:]

    init(profiles: [DockProfile]) { self.profiles = profiles }

    private enum CodingKeys: String, CodingKey {
        case format, version, createdAt, profiles, defaultProfile, assignments, displays, folders, folderOptions
    }

    /// Lenient: a profile or monitor that can't be read is skipped, not fatal.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        format = (try? box.decode(String.self, forKey: .format)) ?? ""
        version = (try? box.decode(Int.self, forKey: .version)) ?? 0
        createdAt = (try? box.decode(Date.self, forKey: .createdAt)) ?? Date()
        profiles = ((try? box.decode([Lossy<DockProfile>].self, forKey: .profiles)) ?? []).compactMap(\.value)
        skipped = ((try? box.decode([Lossy<DockProfile>].self, forKey: .profiles)) ?? []).filter { $0.value == nil }.count
        defaultProfile = try? box.decode(UUID.self, forKey: .defaultProfile)
        assignments = (try? box.decode([String: String].self, forKey: .assignments)) ?? [:]
        displays = ((try? box.decode([Lossy<DockDisplay>].self, forKey: .displays)) ?? []).compactMap(\.value)
        folders = (try? box.decode([String].self, forKey: .folders)) ?? []
        folderOptions = (try? box.decode([String: FolderOptions].self, forKey: .folderOptions)) ?? [:]
    }

    /// Profiles in the file that couldn't be read.
    private(set) var skipped = 0

    /// What a reader should know before accepting a file.
    struct Report {
        var profileNames: [String] = []
        var tileCount = 0
        var folderCount = 0
        var skippedProfiles = 0
        var unknownWidgets: [String] = []
        var clearedPaths = 0
        var created: Date

        var summary: String {
            var lines = ["\(profileNames.count) profile\(profileNames.count == 1 ? "" : "s"): " + profileNames.prefix(6).joined(separator: ", ") + (profileNames.count > 6 ? "…" : ""),
                         "\(tileCount) tile\(tileCount == 1 ? "" : "s") in all" + (folderCount > 0 ? ", \(folderCount) folder\(folderCount == 1 ? "" : "s") on disk" : "")]
            if skippedProfiles > 0 { lines.append("\(skippedProfiles) profile\(skippedProfiles == 1 ? "" : "s") in the file couldn't be read and will be left out.") }
            if !unknownWidgets.isEmpty { lines.append("Widgets this Mac doesn't have won't show: " + unknownWidgets.prefix(4).joined(separator: ", ") + (unknownWidgets.count > 4 ? "…" : "") + ".") }
            if clearedPaths > 0 { lines.append("\(clearedPaths) app location\(clearedPaths == 1 ? "" : "s") that didn't look like an app were dropped.") }
            return lines.joined(separator: "\n")
        }
    }

    enum Problem: LocalizedError {
        case tooLarge, unreadable, wrongFormat, newerVersion(Int), empty
        var errorDescription: String? {
            switch self {
            case .tooLarge: "That file is too large to be a Fluence Dock layout."
            case .unreadable: "That file isn't a readable Fluence Dock layout."
            case .wrongFormat: "That file isn't a Fluence Dock layout."
            case .newerVersion(let version): "That layout was made by a newer Fluence Launcher (format \(version)). Update this app to read it."
            case .empty: "That layout has no docks in it."
            }
        }
    }

    static let sizeLimit = 2_000_000

    /// Reads and checks a layout. Nothing is applied here; the caller shows the report and decides.
    @MainActor
    static func validated(_ data: Data) throws -> (snapshot: DockLayoutSnapshot, report: Report) {
        guard data.count <= sizeLimit else { throw Problem.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var snapshot = try? decoder.decode(DockLayoutSnapshot.self, from: data) else { throw Problem.unreadable }
        guard snapshot.format == format else { throw Problem.wrongFormat }
        guard snapshot.version >= 1 else { throw Problem.unreadable }
        guard snapshot.version <= currentVersion else { throw Problem.newerVersion(snapshot.version) }
        var seen = Set<UUID>()
        snapshot.profiles = snapshot.profiles.filter { seen.insert($0.id).inserted }.prefix(40).map { var profile = $0; profile.repair(); return profile }
        guard !snapshot.profiles.isEmpty else { throw Problem.empty }

        var report = Report(created: snapshot.createdAt)
        report.skippedProfiles = snapshot.skipped
        let known = Set(DockBarController.shared.allWidgets().map(\.id))
        var unknown = Set<String>()
        for index in snapshot.profiles.indices {
            report.profileNames.append(snapshot.profiles[index].name)
            for page in snapshot.profiles[index].pages.indices {
                report.tileCount += snapshot.profiles[index].pages[page].count
                snapshot.profiles[index].pages[page] = snapshot.profiles[index].pages[page].map { item in
                    var item = item
                    if item.kind == .widget, !known.contains(item.ref), !item.ref.hasPrefix("folder:") { unknown.insert(item.ref) }
                    if !item.path.isEmpty, !Self.looksLikeAppPath(item.path) { item.path = ""; report.clearedPaths += 1 }
                    if item.kind == .folder {
                        item.children = item.children?.map { child in
                            var child = child
                            if !child.path.isEmpty, !Self.looksLikeAppPath(child.path) { child.path = ""; report.clearedPaths += 1 }
                            return child
                        }
                    }
                    return item
                }
            }
        }
        // Folders: absolute paths only, no traversal tricks; whether they exist is checked when they are applied.
        snapshot.folders = Array(snapshot.folders.filter { $0.hasPrefix("/") && !$0.contains("/../") && !$0.hasSuffix("/..") && $0.count < 1024 }.prefix(60))
        snapshot.folderOptions = snapshot.folderOptions.filter { snapshot.folders.contains($0.key) }
        snapshot.assignments = snapshot.assignments.filter { $0.key.count < 200 }
        snapshot.displays = Array(snapshot.displays.filter { !$0.id.isEmpty && $0.id.count < 200 }.prefix(40))
        report.unknownWidgets = unknown.sorted()
        report.folderCount = snapshot.folders.count
        return (snapshot, report)
    }

    private static func looksLikeAppPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.hasSuffix(".app") && !path.contains("/../") && path.count < 1024
    }
}

/// Decodes a value if it can and carries nil if it can't, so one bad entry doesn't fail a whole list.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

// MARK: - Rolling backups

enum DockBackups {
    static let enabledKey = "dockAutoBackup"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static let keep = 30
    static let ext = "fluencedock"
    private static let gap: TimeInterval = 15 * 60
    nonisolated(unsafe) private static var lastWrite = Date.distantPast
    nonisolated(unsafe) private static var lastHash = ""

    struct Entry: Identifiable, Equatable {
        let url: URL
        let date: Date
        let profiles: Int
        let tiles: Int
        var id: URL { url }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// A fingerprint that ignores when the snapshot was taken, so an unchanged layout isn't saved twice.
    private static func fingerprint(_ snapshot: DockLayoutSnapshot) -> String? {
        var copy = snapshot
        copy.createdAt = Date(timeIntervalSince1970: 0)
        guard let data = try? encoder().encode(copy) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Keeps a copy of the layout in `directory` when it has changed. A normal save waits at least fifteen minutes
    /// after the last; `force` (the app starting, "Back Up Now") doesn't wait. Backups switched off in Settings are
    /// only made when asked for (`manual`).
    @discardableResult
    static func record(_ snapshot: DockLayoutSnapshot, in directory: URL, force: Bool, manual: Bool = false) -> Bool {
        guard enabled || manual, let hash = fingerprint(snapshot) else { return false }
        if !force, Date().timeIntervalSince(lastWrite) < gap { return false }
        guard hash != lastHash, hash != newestHash(in: directory) else { lastHash = hash; return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            var url = directory.appendingPathComponent("Layout \(formatter.string(from: Date())).\(ext)")
            var count = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = directory.appendingPathComponent("Layout \(formatter.string(from: Date())) \(count).\(ext)")
                count += 1
            }
            try encoder().encode(snapshot).write(to: url, options: .atomic)
            lastWrite = Date()
            lastHash = hash
            prune(directory)
            return true
        } catch {
            NSLog("Fluence Dock: couldn't write a layout backup: %@", error.localizedDescription)
            return false
        }
    }

    private static func newestHash(in directory: URL) -> String? {
        guard let newest = files(in: directory).first, let data = try? Data(contentsOf: newest),
              let snapshot = try? decode(data) else { return nil }
        return fingerprint(snapshot)
    }

    private static func decode(_ data: Data) throws -> DockLayoutSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DockLayoutSnapshot.self, from: data)
    }

    /// Backup files, newest first.
    private static func files(in directory: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension == ext }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return a > b
        }
    }

    private static func prune(_ directory: URL) {
        for url in files(in: directory).dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }

    static func entries(in directory: URL) -> [Entry] {
        files(in: directory).compactMap { url in
            guard let data = try? Data(contentsOf: url), data.count <= DockLayoutSnapshot.sizeLimit, let snapshot = try? decode(data) else { return nil }
            return Entry(url: url, date: snapshot.createdAt, profiles: snapshot.profiles.count, tiles: snapshot.profiles.flatMap(\.allItems).count)
        }
    }
}

// MARK: - Export, import, restore

@MainActor
enum DockLayoutTransfer {
    private static var fileType: UTType { UTType(filenameExtension: DockBackups.ext, conformingTo: .json) ?? .json }

    private static func encode(_ snapshot: DockLayoutSnapshot) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(snapshot)
    }

    private static func tell(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    static func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [fileType]
        panel.nameFieldStringValue = "Fluence Dock Layout.\(DockBackups.ext)"
        panel.message = "Saves every dock profile, which monitor shows which, and the folders they use."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = encode(DockProfileStore.shared.snapshot()) else { tell("Couldn't export", "The layout couldn't be encoded."); return }
        do { try data.write(to: url, options: .atomic) } catch { tell("Couldn't export", error.localizedDescription) }
    }

    static func importLayout() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [fileType, .json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Fluence Dock layout to import."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= DockLayoutSnapshot.sizeLimit else { tell("Couldn't import", DockLayoutSnapshot.Problem.tooLarge.localizedDescription); return }
        guard let data = try? Data(contentsOf: url) else { tell("Couldn't import", "That file couldn't be read."); return }
        do {
            let (snapshot, report) = try DockLayoutSnapshot.validated(data)
            let alert = NSAlert()
            alert.messageText = "Import this layout?"
            alert.informativeText = report.summary + "\n\nAdd them beside your docks, or replace everything you have now? Replacing backs up your current layout first."
            alert.addButton(withTitle: "Add as New Profiles")
            alert.addButton(withTitle: "Replace Everything")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                DockProfileStore.shared.apply(snapshot, replacing: false)
            case .alertSecondButtonReturn:
                DockBackups.record(DockProfileStore.shared.snapshot(), in: DockProfileStore.shared.backupDirectory, force: true, manual: true)
                DockProfileStore.shared.apply(snapshot, replacing: true)
            default:
                break
            }
        } catch {
            tell("Couldn't import", error.localizedDescription)
        }
    }

    static func restore(_ entry: DockBackups.Entry) {
        guard let data = try? Data(contentsOf: entry.url) else { tell("Couldn't restore", "That backup couldn't be read."); return }
        do {
            let (snapshot, report) = try DockLayoutSnapshot.validated(data)
            let alert = NSAlert()
            alert.messageText = "Restore the layout from \(entry.date.formatted(date: .abbreviated, time: .shortened))?"
            alert.informativeText = report.summary + "\n\nThis replaces your docks. Your current layout is backed up first, so you can come back to it."
            alert.addButton(withTitle: "Restore")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            DockBackups.record(DockProfileStore.shared.snapshot(), in: DockProfileStore.shared.backupDirectory, force: true, manual: true)
            DockProfileStore.shared.apply(snapshot, replacing: true)
        } catch {
            tell("Couldn't restore", error.localizedDescription)
        }
    }

    static func backUpNow() -> Bool {
        DockBackups.record(DockProfileStore.shared.snapshot(), in: DockProfileStore.shared.backupDirectory, force: true, manual: true)
    }
}
