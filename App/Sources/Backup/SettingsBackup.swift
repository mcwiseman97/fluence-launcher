import AppKit
import FluenceData
import Observation
import SwiftData

/// Everything that makes this Fluence yours, as one file: preferences, snippets and the Dock widgets' data.
/// Secrets (API keys) and downloaded music stay out; keys live in the Keychain and are entered again on a new Mac.
struct SettingsBackupFile: Codable {
    struct SnippetItem: Codable { var name: String; var keyword: String; var text: String }

    var version = 1
    var createdAt = Date()
    var machine = Host.current().localizedName ?? "This Mac"
    /// A property list of the app's preferences, base64 encoded (preferences hold dates and data).
    var preferences: String
    var snippets: [SnippetItem]
    /// Dock widget data files, by path under the widget data folder, base64 encoded.
    var widgetFiles: [String: String]
}

@MainActor
@Observable
final class SettingsBackup {
    static let shared = SettingsBackup()

    static let icloudKey = "settingsBackupICloud"
    static let fileExtension = "fluencebackup"

    private(set) var lastBackup: Date?
    private(set) var message: String?
    private(set) var isWorking = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastDigest = 0

    var icloudEnabled: Bool { UserDefaults.standard.bool(forKey: Self.icloudKey) }

    // MARK: Where things are

    private static var iCloudFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Fluence Launcher", isDirectory: true)
    }

    static var iCloudFile: URL { iCloudFolder.appendingPathComponent("Settings.\(fileExtension)") }
    static var iCloudAvailable: Bool {
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path)
    }

    private static var widgetFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/DockWidgetData", isDirectory: true)
    }

    /// Preferences that belong to this Mac or this moment rather than to you.
    private static func isMachineSpecific(_ key: String) -> Bool {
        let prefixes = ["NS", "Apple", "com.apple", "NSWindow", "SU", "WebKit", "AK", "Mobile"]
        if prefixes.contains(where: { key.hasPrefix($0) }) { return true }
        let volatile = ["liveRatesCache", "screenshotRecent", "lofiRemaining", "lofiIndex", "autocorrectIgnored", "shortcutFailures", "caffeineSession"]
        if volatile.contains(key) { return true }
        return key.lowercased().contains("cache") || key.hasSuffix("Revision")
    }

    // MARK: Writing a backup

    func makeBackup() throws -> Data {
        let id = Bundle.main.bundleIdentifier ?? "com.mcwiseman.FluenceLauncher"
        var domain = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
        for key in domain.keys where Self.isMachineSpecific(key) { domain[key] = nil }
        let plist = try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)

        var snippets: [SettingsBackupFile.SnippetItem] = []
        if let container = AppDelegate.shared?.dataContainer {
            let context = ModelContext(container)
            snippets = ((try? context.fetch(FetchDescriptor<Snippet>())) ?? [])
                .map { .init(name: $0.name, keyword: $0.keyword, text: $0.text) }
        }

        var files: [String: String] = [:]
        let root = Self.widgetFolder
        if let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true, (values?.fileSize ?? 0) < 2_000_000, let data = try? Data(contentsOf: url) else { continue }
                files[String(url.path.dropFirst(root.path.count + 1))] = data.base64EncodedString()
            }
        }
        let file = SettingsBackupFile(preferences: plist.base64EncodedString(), snippets: snippets, widgetFiles: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(file)
    }

    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Fluence Settings.\(Self.fileExtension)"
        panel.title = "Export Fluence settings"
        panel.message = "Preferences, snippets and widget data. API keys are not included."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try makeBackup().write(to: url, options: .atomic)
            lastBackup = Date()
            message = "Saved to \(url.lastPathComponent)."
        } catch {
            message = "Couldn't save: \(error.localizedDescription)"
        }
    }

    // MARK: Restoring

    func importFile() {
        let panel = NSOpenPanel()
        panel.title = "Import Fluence settings"
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restore(from: url)
    }

    func restoreFromICloud() {
        restore(from: Self.iCloudFile)
    }

    func restore(from url: URL) {
        guard let data = try? Data(contentsOf: url) else { message = "Couldn't read that file."; return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(SettingsBackupFile.self, from: data), file.version == 1,
              let plistData = Data(base64Encoded: file.preferences),
              let object = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let preferences = object as? [String: Any] else {
            message = "That doesn't look like a Fluence settings file."
            return
        }
        // Never let a backup overwrite the keys that tie this install to this Mac.
        for (key, value) in preferences where !Self.isMachineSpecific(key) { UserDefaults.standard.set(value, forKey: key) }

        // Snippets: add the ones whose keyword isn't here yet.
        if let container = AppDelegate.shared?.dataContainer {
            let context = ModelContext(container)
            let existing = Set(((try? context.fetch(FetchDescriptor<Snippet>())) ?? []).map { $0.keyword.lowercased() })
            for item in file.snippets where !existing.contains(item.keyword.lowercased()) {
                context.insert(Snippet(name: item.name, keyword: item.keyword, text: item.text))
            }
            try? context.save()
        }

        // Widget data: written under the widget folder, never outside it.
        let root = Self.widgetFolder.standardizedFileURL
        for (path, encoded) in file.widgetFiles {
            guard let bytes = Data(base64Encoded: encoded) else { continue }
            let target = root.appendingPathComponent(path).standardizedFileURL
            guard target.path.hasPrefix(root.path + "/") else { continue }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? bytes.write(to: target, options: .atomic)
        }
        message = "Restored settings from \(file.machine). Restarting Fluence to apply them…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { AppDelegate.shared?.restart() }
    }

    // MARK: iCloud Drive copy

    func startICloud() {
        timer?.invalidate()
        guard icloudEnabled, Self.iCloudAvailable else { return }
        backUpToICloud(force: false)
        timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { SettingsBackup.shared.backUpToICloud(force: false) }
        }
        timer?.tolerance = 60
    }

    func stopICloud() {
        timer?.invalidate()
        timer = nil
    }

    func setICloud(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.icloudKey)
        if on { startICloud() } else { stopICloud() }
    }

    /// Writes the iCloud Drive copy when something changed (or when asked to).
    func backUpToICloud(force: Bool) {
        guard Self.iCloudAvailable, !isWorking else {
            if !Self.iCloudAvailable { message = "iCloud Drive isn't available on this Mac." }
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            var data = try makeBackup()
            // The creation time changes every run; compare without it so an unchanged setup isn't rewritten.
            let digest = Self.digest(of: data)
            if !force, digest == lastDigest { return }
            lastDigest = digest
            try FileManager.default.createDirectory(at: Self.iCloudFolder, withIntermediateDirectories: true)
            data = try makeBackup()
            try data.write(to: Self.iCloudFile, options: .atomic)
            lastBackup = Date()
            message = nil
        } catch {
            message = "Couldn't back up to iCloud Drive: \(error.localizedDescription)"
        }
    }

    private static func digest(of data: Data) -> Int {
        guard var text = String(data: data, encoding: .utf8) else { return data.hashValue }
        // Drop the volatile fields before hashing.
        text = text.replacingOccurrences(of: #""createdAt" : "[^"]*""#, with: "", options: .regularExpression)
        return text.hashValue
    }

    /// When the iCloud copy was last written (maybe by another Mac), and by which one.
    struct CopyInfo { var date: Date; var machine: String }

    var iCloudCopy: CopyInfo? {
        guard let data = try? Data(contentsOf: Self.iCloudFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(SettingsBackupFile.self, from: data) else { return nil }
        return CopyInfo(date: file.createdAt, machine: file.machine)
    }
}
