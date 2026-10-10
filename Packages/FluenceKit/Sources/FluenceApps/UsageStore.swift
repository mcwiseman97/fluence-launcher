import Foundation
import Observation

/// Everything the launcher remembers about how it is used. Plain Codable data
/// so the same shape can move into the shared SwiftData package later.
public struct UsageSnapshot: Codable, Equatable, Sendable {
    /// Item identifiers the user starred.
    public var favorites: Set<String> = []
    public var launchCounts: [String: Int] = [:]
    public var lastUsed: [String: Date] = [:]
    /// Typed query -> item identifier -> how many times that item was picked.
    public var prefixPicks: [String: [String: Int]] = [:]
    /// Item identifiers hidden from launcher results.
    public var disabled: Set<String> = []

    public init() {}

    // Written by hand so files saved before a field existed still load.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        favorites = try container.decodeIfPresent(Set<String>.self, forKey: .favorites) ?? []
        launchCounts = try container.decodeIfPresent([String: Int].self, forKey: .launchCounts) ?? [:]
        lastUsed = try container.decodeIfPresent([String: Date].self, forKey: .lastUsed) ?? [:]
        prefixPicks = try container.decodeIfPresent([String: [String: Int]].self, forKey: .prefixPicks) ?? [:]
        disabled = try container.decodeIfPresent(Set<String>.self, forKey: .disabled) ?? []
    }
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

    /// Forgets launch counts, recent use and learned picks. Favorites and
    /// disabled items are kept.
    public func resetHistory() {
        snapshot.launchCounts = [:]
        snapshot.lastUsed = [:]
        snapshot.prefixPicks = [:]
        storage.save(snapshot)
    }

    /// Drops everything remembered about an item, e.g. after it is uninstalled.
    public func forget(_ id: String) {
        snapshot.favorites.remove(id)
        snapshot.disabled.remove(id)
        snapshot.launchCounts[id] = nil
        snapshot.lastUsed[id] = nil
        for (prefix, picks) in snapshot.prefixPicks {
            var picks = picks
            picks[id] = nil
            snapshot.prefixPicks[prefix] = picks.isEmpty ? nil : picks
        }
        storage.save(snapshot)
    }

    /// Call when the user opens an item. `query` is what they had typed, so
    /// the pick can be learned for next time.
    public func recordLaunch(id: String, query: String, now: Date = .now) {
        snapshot.launchCounts[id, default: 0] += 1
        snapshot.lastUsed[id] = now
        let prefix = AppMatcher.normalized(query)
        if !prefix.isEmpty { snapshot.prefixPicks[prefix, default: [:]][id, default: 0] += 1 }
        storage.save(snapshot)
    }
}
