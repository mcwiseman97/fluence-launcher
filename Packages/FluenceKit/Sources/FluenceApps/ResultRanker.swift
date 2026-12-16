import Foundation

public struct SearchHit: Equatable, Sendable {
    /// Position in the catalog.
    public let index: Int
    /// Nil when nothing is typed.
    public let tier: MatchTier?
    public let score: Int
}

/// Ranks a catalog keystroke by keystroke.
///
/// With a query, an item's score is its match (tier × 1000 + detail) plus its
/// kind's weight, how often and recently it was used, a favorite boost, and its
/// share of what was chosen for exactly this text. Above all scores come the
/// user's own alias, then what they last settled on for this text, even if its
/// name only contains it ("dia" for Ardia). With nothing typed: favorites, then
/// usage, then name.
///
/// It keeps two things between calls: the candidates for recent queries, so
/// typing and backspacing only rescan what could still match, and the previous
/// top row, so the highlight does not flicker between near-equal items. Asking
/// again with the same query returns the same answer, so a view may ask as
/// often as it likes.
public struct ResultRanker: Sendable {
    private static let favoriteBoost = 200
    private static let aliasBoost = 1000
    /// A new leader must beat the previous top row by this much to displace it.
    private static let stickyMargin = 300
    private static let maximumSnapshots = 16

    public let catalog: SearchCatalog
    private var snapshots: [(query: [UInt8], candidates: [Int])] = []
    private var query: [UInt8] = []
    private var top: (index: Int, tier: MatchTier)?
    private var previousTop: (index: Int, tier: MatchTier)?

    public init(catalog: SearchCatalog) {
        self.catalog = catalog
    }

    /// Groups that outrank any score.
    private enum Band: Int {
        case scored, learnedLeader, alias
    }

    private struct Ranked {
        let hit: SearchHit
        let band: Band
        /// Orders learned leaders among themselves.
        let learnedWeight: Double
        let frecency: Double
        let length: Int
        let name: Int

        func precedes(_ other: Ranked) -> Bool {
            if band != other.band { return band.rawValue > other.band.rawValue }
            if band == .learnedLeader, learnedWeight != other.learnedWeight { return learnedWeight > other.learnedWeight }
            if hit.score != other.hit.score { return hit.score > other.hit.score }
            if frecency != other.frecency { return frecency > other.frecency }
            if length != other.length { return length < other.length }
            return name < other.name
        }
    }

    /// Lets the next ranking pick its top row freely, for when what the user
    /// has chosen or favorited changed since the last one.
    public mutating func releaseTopRow() {
        top = nil
        previousTop = nil
    }

    public mutating func rank(_ text: String, usage: UsageSnapshot, limit: Int, now: Date = .now) -> [SearchHit] {
        let typed = SearchQuery(text)
        guard !typed.isEmpty else {
            query = []
            top = nil
            previousTop = nil
            snapshots = []
            return browse(usage: usage, limit: limit, now: now)
        }
        if typed.bytes != query {
            // Stickiness only makes sense while the same word is being typed or erased.
            let related = !query.isEmpty && (typed.bytes.starts(with: query) || query.starts(with: typed.bytes))
            previousTop = related ? top : nil
            query = typed.bytes
        }
        while let last = snapshots.last, !typed.bytes.starts(with: last.query) { snapshots.removeLast() }

        let learned = usage.picks.preferences(for: typed.text)
        let narrowed = snapshots.last?.candidates
        let count = narrowed?.count ?? catalog.items.count
        var candidates: [Int] = []
        candidates.reserveCapacity(count)
        var best: [Ranked] = []
        best.reserveCapacity(min(limit, count) + 1)
        var sticky: Ranked?

        for position in 0..<count {
            let index = narrowed?[position] ?? position
            let item = catalog.items[index]
            guard item.isSearchable else { continue }
            let (match, aliasHit) = Self.match(typed, item)
            guard let match else {
                if Self.couldMatchLater(typed, item) { candidates.append(index) }
                continue
            }
            candidates.append(index)
            let preference = learned[item.id]
            var score = match.score + item.kind.weight + (preference?.boost ?? 0)
            if aliasHit { score += Self.aliasBoost }
            if match.tier >= .boundary, usage.favorites.contains(item.id) { score += Self.favoriteBoost }
            let history = usage.frecency[item.id]
            if let history { score += history.boost(at: now) }
            let ranked = Ranked(
                hit: SearchHit(index: index, tier: match.tier, score: score),
                band: aliasHit ? .alias : preference?.leads == true ? .learnedLeader : .scored,
                learnedWeight: preference?.weight ?? 0,
                frecency: history?.value(at: now) ?? 0, length: item.title.bytes.count, name: catalog.nameRank[index]
            )
            if index == previousTop?.index { sticky = ranked }
            Self.insert(ranked, into: &best, limit: limit)
        }

        if snapshots.last?.query != typed.bytes {
            snapshots.append((typed.bytes, candidates))
            if snapshots.count > Self.maximumSnapshots { snapshots.removeFirst() }
        }

        // Steadiness never overrides an alias or a learned leader.
        if let sticky, let previousTop, let leader = best.first, leader.band == .scored, leader.hit.index != sticky.hit.index,
           let tier = sticky.hit.tier, tier >= previousTop.tier, leader.hit.score - sticky.hit.score < Self.stickyMargin {
            best.removeAll { $0.hit.index == sticky.hit.index }
            best.insert(sticky, at: 0)
            if best.count > limit { best.removeLast() }
        }
        top = best.first.flatMap { first in first.hit.tier.map { (first.hit.index, $0) } }
        return best.map(\.hit)
    }

    /// With nothing typed: favorites, then what is used most and most recently, then by name.
    private func browse(usage: UsageSnapshot, limit: Int, now: Date) -> [SearchHit] {
        var listed: [(index: Int, favorite: Bool, frecency: Double)] = []
        for (index, item) in catalog.items.enumerated() {
            let favorite = usage.favorites.contains(item.id)
            switch item.browsing {
            case .always: break
            case .onceUsedOrFavorite: if !favorite && usage.frecency[item.id] == nil { continue }
            case .never: continue
            }
            listed.append((index, favorite, usage.frecency[item.id]?.value(at: now) ?? 0))
        }
        listed.sort {
            if $0.favorite != $1.favorite { return $0.favorite }
            if $0.frecency != $1.frecency { return $0.frecency > $1.frecency }
            return catalog.nameRank[$0.index] < catalog.nameRank[$1.index]
        }
        return listed.prefix(limit).map { SearchHit(index: $0.index, tier: nil, score: 0) }
    }

    /// The item's best match, and whether it was the user's own alias typed in full.
    private static func match(_ query: SearchQuery, _ item: SearchItem) -> (SearchMatch?, aliasHit: Bool) {
        if let alias = item.alias, alias.bytes == query.bytes { return (SearchMatch(.exact), true) }
        var best = AppMatcher.match(query, item.title)
        // Keywords are capped below the name tiers, so skip them when the name already matched better.
        if let best, best.tier > .acronym { return (best, false) }
        for keyword in item.keywords {
            if let found = keywordMatch(query, keyword), found.score > best?.score ?? 0 { best = found }
        }
        if let alias = item.alias, let found = keywordMatch(query, alias), found.score > best?.score ?? 0 { best = found }
        return (best, false)
    }

    /// A keyword is never the item's name: it ranks at most with initials, and
    /// letters buried inside a keyword do not count at all.
    private static func keywordMatch(_ query: SearchQuery, _ key: SearchKey) -> SearchMatch? {
        guard let raw = AppMatcher.match(query, key, allowFuzzy: false), raw.tier >= .boundary else { return nil }
        switch raw.tier {
        case .exact: return SearchMatch(tier: .acronym, detail: 220)
        case .prefix, .wordPrefix: return SearchMatch(tier: .acronym, detail: 200)
        default: return SearchMatch(tier: raw.tier, detail: 100)
        }
    }

    private static func couldMatchLater(_ query: SearchQuery, _ item: SearchItem) -> Bool {
        if AppMatcher.isSubsequence(query.bytes, of: item.title.bytes) { return true }
        if let alias = item.alias, AppMatcher.isSubsequence(query.bytes, of: alias.bytes) { return true }
        return item.keywords.contains { AppMatcher.isSubsequence(query.bytes, of: $0.bytes) }
    }

    /// Keeps `best` sorted and at most `limit` long, without sorting the whole catalog.
    private static func insert(_ entry: Ranked, into best: inout [Ranked], limit: Int) {
        if best.count >= limit, let last = best.last, !entry.precedes(last) { return }
        var low = 0, high = best.count
        while low < high {
            let middle = (low + high) / 2
            if entry.precedes(best[middle]) { high = middle } else { low = middle + 1 }
        }
        best.insert(entry, at: low)
        if best.count > limit { best.removeLast() }
    }
}
