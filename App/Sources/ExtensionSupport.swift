import AppKit
import CoreServices
import FluenceExtensions
import Foundation

/// Where extensions live on disk.
enum ExtensionPaths {
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Fluence Launcher")
    }
    /// Extensions the user installed or is developing. Watched for changes.
    static var user: URL { support.appendingPathComponent("Extensions") }
    /// Each extension's saved data (the `storage` permission).
    static var data: URL { support.appendingPathComponent("ExtensionData") }
    /// Extensions shipped inside the app.
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("Extensions") }

    static func isBundled(_ folder: URL?) -> Bool {
        guard let folder, let bundled else { return false }
        return folder.standardizedFileURL.path.hasPrefix(bundled.standardizedFileURL.path + "/")
    }

    static var appVersion: SemanticVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(SemanticVersion.init)
    }

    static var bundledIDs: Set<String> {
        guard let bundled, let folders = try? FileManager.default.contentsOfDirectory(at: bundled, includingPropertiesForKeys: nil) else { return [] }
        return Set(folders.compactMap { try? ExtensionInstaller.validate(folder: $0).id })
    }

    static func ensureUserFolder() {
        try? FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
    }
}

/// The permissions a user has switched off for an extension. Everything an extension asks for is on
/// until the user turns it off in Settings → Extensions.
enum ExtensionPermissionStore {
    private static let key = "extensionRevokedPermissions"

    static func revoked(for id: String) -> Set<ExtensionPermission> {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        return Set((all[id] ?? []).compactMap(ExtensionPermission.init(rawValue:)))
    }

    static func setRevoked(_ permission: ExtensionPermission, _ revoked: Bool, for id: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        var current = Set(all[id] ?? [])
        if revoked { current.insert(permission.rawValue) } else { current.remove(permission.rawValue) }
        all[id] = current.isEmpty ? nil : current.sorted()
        UserDefaults.standard.set(all, forKey: key)
    }

    static func forget(_ id: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[id] = nil
        UserDefaults.standard.set(all, forKey: key)
    }

    /// What the runtime may use: everything except what was switched off.
    static func grants(for id: String) -> Set<ExtensionPermission> {
        Set(ExtensionPermission.allCases).subtracting(revoked(for: id))
    }
}

/// Reloads extensions when files in the Extensions folder change, so edits show up without a restart.
final class ExtensionWatcher {
    private var stream: FSEventStreamRef?
    private let box: Box

    private final class Box {
        let onChange: () -> Void
        init(_ onChange: @escaping () -> Void) { self.onChange = onChange }
    }

    init(path: URL, onChange: @escaping () -> Void) {
        box = Box(onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        // A short latency batches the burst of events one save produces into a single reload.
        stream = FSEventStreamCreate(nil, callback, &context, [path.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                     0.4, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

/// The publisher keys the store trusts: the list shipped in the app (plus a development key in Debug builds),
/// and an optional list of your own at `trusted-keys.json` in the app's support folder. A key revoked in either list is revoked.
enum TrustedPublishers {
    static let allowUnsignedKey = "extensionAllowUnsignedRegistries"
    static var userFile: URL { ExtensionPaths.support.appendingPathComponent("trusted-keys.json") }

    private struct KeyFile: Decodable { var keys: [TrustedKey] }

    private static func load(_ url: URL?) -> [TrustedKey] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode(KeyFile.self, from: data))?.keys ?? []
    }

    static var bundledKeys: [TrustedKey] {
        var keys = load(Bundle.main.url(forResource: "TrustedKeys", withExtension: "json"))
        #if DEBUG
        keys += load(Bundle.main.url(forResource: "TrustedKeys.dev", withExtension: "json"))
        #endif
        return keys
    }

    static var policy: TrustPolicy {
        TrustPolicy.merge(bundled: bundledKeys, user: load(userFile),
                          allowUnsigned: UserDefaults.standard.bool(forKey: allowUnsignedKey))
    }
}
