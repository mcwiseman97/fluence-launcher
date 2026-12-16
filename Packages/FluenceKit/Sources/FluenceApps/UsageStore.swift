import Foundation
import Observation

/// Everything the launcher remembers about how it is used. Plain Codable data
/// so the same shape can move into the shared SwiftData package later.
public struct UsageSnapshot: Codable, Equatable, Sendable {
    /// Item identifiers the user starred.
    public var favorites: Set<String> = []
    /// Item identifier -> how often and recently it was opened.
    public var frecency: [String: Frecency] = [:]
    /// What was chosen after typing each prefix.
    public var picks = LearnedPicks()
    /// Item identifiers hidden from launcher results.
    public var disabled: Set<String> = []
    /// Which rules the learned weights were written under; always the current one once loaded.
    private var version = Self.currentVersion
    /// 2: the latest choice wins, so older weights are capped on load.
    private static let currentVersion = 2

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case favorites, frecency, picks, disabled, version
    }

    /// The keys of the first format: plain launch counts and per-query counts.
    private enum LegacyKeys: String, CodingKey {
        case launchCounts, lastUsed, prefixPicks
    }

    // Written by hand so files saved before a field existed still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        favorites = try container.decodeIfPresent(Set<String>.self, forKey: .favorites) ?? []
        disabled = try container.decodeIfPresent(Set<String>.self, forKey: .disabled) ?? []
        if let saved = try container.decodeIfPresent([String: Frecency].self, forKey: .frecency) {
            frecency = saved
            picks = try container.decodeIfPresent(LearnedPicks.self, forKey: .picks) ?? LearnedPicks()
        } else {
            try migrate(from: decoder.container(keyedBy: LegacyKeys.self))
        }
        if try container.decodeIfPresent(Int.self, forKey: .version) ?? 0 < Self.currentVersion {
            picks.limitCarriedOverWeights()
        }
    }

    /// Converts the first format. Saving afterwards writes `frecency`, so this happens once.
    private mutating func migrate(from legacy: KeyedDecodingContainer<LegacyKeys>) throws {
        let counts = try legacy.decodeIfPresent([String: Int].self, forKey: .launchCounts) ?? [:]
        let lastUsed = try legacy.decodeIfPresent([String: Date].self, forKey: .lastUsed) ?? [:]
        let queries = try legacy.decodeIfPresent([String: [String: Int]].self, forKey: .prefixPicks) ?? [:]
        // An item with no recorded date is treated as one half-life old.
        let unknown = Date(timeIntervalSinceNow: -Frecency.halfLife)
        for (id, count) in counts where count > 0 {
            frecency[id] = Frecency(value: Double(min(count, 20)), updated: lastUsed[id] ?? unknown)
        }
        for (query, ids) in queries.sorted(by: { $0.key < $1.key }) {
            picks.importLegacy(query: query, picks: ids, lastUsed: lastUsed)
        }
        picks.evict()
    }

    /// Whether `data` is a file saved in the first format.
    static func isLegacy(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["frecency"] == nil
    }

    public var hasHistory: Bool { !frecency.isEmpty || !picks.isEmpty }
}

public protocol UsageStorage: Sendable {
    func load() -> UsageSnapshot
    func save(_ snapshot: UsageSnapshot)
}

/// Keeps the snapshot as a small JSON file in Application Support.
public struct FileUsageStorage: UsageStorage {
    public let url: URL

    public init(url: URL) { self.url = url }

    public static var `default`: FileUsageStorage {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileUsageStorage(url: support.appendingPathComponent("Fluence Launcher/usage.json"))
    }

    public func load() -> UsageSnapshot {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(UsageSnapshot.self, from: data)
        else { return UsageSnapshot() }
        if UsageSnapshot.isLegacy(data) {
            // Keep the original beside the new file, then rewrite in the new format.
            let backup = url.deletingPathExtension().appendingPathExtension("legacy.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try? data.write(to: backup, options: .atomic) }
            save(snapshot)
        }
        return snapshot
    }

    public func save(_ snapshot: UsageSnapshot) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            NSLog("Fluence usage could not be saved: %@", String(describing: error))
        }
    }
}

@MainActor
@Observable
public final class UsageStore {
    public private(set) var snapshot: UsageSnapshot

    @ObservationIgnored private let storage: UsageStorage

    public init(storage: UsageStorage = FileUsageStorage.default) {
        self.storage = storage
        self.snapshot = storage.load()
    }

    public func isFavorite(_ id: String) -> Bool { snapshot.favorites.contains(id) }

    public func toggleFavorite(_ id: String) {
        if !snapshot.favorites.insert(id).inserted { snapshot.favorites.remove(id) }
        storage.save(snapshot)
    }

    public func isDisabled(_ id: String) -> Bool { snapshot.disabled.contains(id) }

    public func setDisabled(_ id: String, _ disabled: Bool) {
        if disabled { snapshot.disabled.insert(id) } else { snapshot.disabled.remove(id) }
        storage.save(snapshot)
    }

    public func clearFavorites() {
        snapshot.favorites = []
        storage.save(snapshot)
    }

    /// Forgets launch history and learned picks. Favorites and disabled items are kept.
    public func resetHistory() {
        snapshot.frecency = [:]
        snapshot.picks = LearnedPicks()
        storage.save(snapshot)
    }

    /// Drops everything remembered about an item, e.g. after it is uninstalled.
    public func forget(_ id: String) {
        snapshot.favorites.remove(id)
        snapshot.disabled.remove(id)
        snapshot.frecency[id] = nil
        snapshot.picks.forget(id)
        storage.save(snapshot)
    }

    /// Call when the user opens an item. `query` is what they had typed, so
    /// the pick can be learned for next time.
    public func recordLaunch(id: String, query: String, now: Date = .now) {
        var history = snapshot.frecency[id] ?? Frecency(value: 0, updated: now)
        history.recordUse(at: now)
        snapshot.frecency[id] = history
        let typed = SearchText.normalized(query)
        if !typed.isEmpty { snapshot.picks.record(id, query: typed, now: now) }
        storage.save(snapshot)
    }
}
