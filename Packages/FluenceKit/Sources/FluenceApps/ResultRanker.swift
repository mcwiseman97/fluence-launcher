import Foundation

/// Orders launcher results using the match score and what the user has done
/// before.
///
/// With nothing typed: favorites first, then everything by launch count, then
/// recency, then name.
///
/// With a query: favorites that genuinely match (at least a substring) come
/// first, then results by match score plus learned boosts. A pick remembered
/// for the same typed text outranks any plain match; picks remembered for
/// longer or shorter text that shares a prefix get a smaller boost. A loose
/// character match never jumps ahead just because it is a favorite.
public enum ResultRanker {
    private struct Entry<Item> {
        let item: Item
        let name: String
        let isFavorite: Bool
        let score: Int
        let count: Int
        let lastUsed: Date
    }

    /// Lowest match score that still counts as a real match for the favorites tier.
    static let favoriteMatchFloor = 400

    public static func rank<Item>(
        query: String,
        items: [Item],
        id: (Item) -> String,
        name: (Item) -> String,
        usage: UsageSnapshot,
        limit: Int = .max
    ) -> [Item] {
        let query = AppMatcher.normalized(query)
        let learned = query.isEmpty ? [:] : learnedBoosts(for: query, picks: usage.prefixPicks)

        var entries: [Entry<Item>] = []
        entries.reserveCapacity(items.count)
        for item in items {
            let itemID = id(item)
            let title = name(item)
            let count = usage.launchCounts[itemID, default: 0]
            let isFavorite = usage.favorites.contains(itemID)
            var score = 0
            var favoriteTier = isFavorite
            if !query.isEmpty {
                guard let match = AppMatcher.score(query: query, name: title) else { continue }
                score = match + learned[itemID, default: 0] + min(count, 30) * 2
                favoriteTier = isFavorite && match >= favoriteMatchFloor
            }
            entries.append(Entry(
                item: item, name: title, isFavorite: favoriteTier, score: score, count: count,
                lastUsed: usage.lastUsed[itemID] ?? .distantPast
            ))
        }

        entries.sort {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
            if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return entries.prefix(limit).map(\.item)
    }

    /// Boost per item for what was picked after typing similar text before.
    private static func learnedBoosts(for query: String, picks: [String: [String: Int]]) -> [String: Int] {
        var boosts: [String: Int] = [:]
        for (recorded, ids) in picks {
            let base: Int
            let weight: Int
            if recorded == query {
                base = 3000; weight = 100
            } else if query.hasPrefix(recorded) {
                base = 2500; weight = 50
            } else if recorded.hasPrefix(query) {
                base = 1500; weight = 50
            } else {
                continue
            }
            for (itemID, count) in ids {
                boosts[itemID] = max(boosts[itemID, default: 0], base + weight * min(count, 20))
            }
        }
        return boosts
    }
}
