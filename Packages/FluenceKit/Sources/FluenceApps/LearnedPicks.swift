import Foundation

/// What the user chose after typing each prefix. Looked up by the exact typed
/// text only, so a pick never leaks to a different query.
///
/// The latest choice wins: choosing something for a text halves everything else
/// remembered for it and adds one, so what was just chosen is always the
/// heaviest. The shorter prefixes of that text only get a hint, capped below the
/// weight of a real choice, so longer text never displaces what was chosen for
/// the shorter one.
public struct LearnedPicks: Codable, Equatable, Sendable {
    static let maximumPrefixLength = 12
    static let capacity = 2000
    /// The most that history saved by an earlier version may weigh, so it cannot outlast a new choice or two.
    static let carriedOverLimit = 3.0
    private static let decay = 0.5
    private static let choiceWeight = 1.0
    private static let hintWeight = 0.25
    private static let hintLimit = 0.5
    private static let negligible = 0.02

    private struct Entry: Codable, Equatable, Sendable {
        var weights: [String: Double]
        var used: Date
        private enum CodingKeys: String, CodingKey { case weights = "w", used = "t" }
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        entries = try decoder.singleValueContainer().decode([String: Entry].self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(entries)
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public func weights(for query: String) -> [String: Double] {
        entries[Self.key(query)]?.weights ?? [:]
    }

    /// How much one item should be preferred for the typed text.
    struct Preference: Equatable {
        let weight: Double
        /// Added to the score: the item's share of what is remembered for this text.
        let boost: Int
        /// The heaviest real choice for this text, which goes first however its name matches.
        let leads: Bool
    }

    func preferences(for query: String) -> [String: Preference] {
        let weights = weights(for: query)
        let total = weights.values.reduce(0, +)
        guard total > 0, let heaviest = weights.values.max() else { return [:] }
        return weights.mapValues { weight in
            Preference(
                weight: weight,
                boost: Int((650 * weight / total).rounded()),
                leads: weight == heaviest && weight >= Self.choiceWeight
            )
        }
    }

    /// `query` must already be normalized.
    mutating func record(_ id: String, query: String, now: Date) {
        let full = Self.key(query)
        for prefix in Self.prefixes(of: full) {
            var entry = entries[prefix] ?? Entry(weights: [:], used: now)
            if prefix == full {
                entry.weights = entry.weights.mapValues { $0 * Self.decay }.filter { $0.value >= Self.negligible }
                entry.weights[id, default: 0] += Self.choiceWeight
            } else {
                let current = entry.weights[id] ?? 0
                entry.weights[id] = max(current, min(current + Self.hintWeight, Self.hintLimit))
            }
            entry.used = now
            entries[prefix] = entry
        }
        evict()
    }

    /// Carries picks saved by the first format (plain counts for one query) into
    /// this table. Call `evict()` once after the last import.
    mutating func importLegacy(query: String, picks: [String: Int], lastUsed: [String: Date]) {
        let full = Self.key(SearchText.normalized(query))
        let used = picks.keys.compactMap { lastUsed[$0] }.max() ?? .distantPast
        for prefix in Self.prefixes(of: full) {
            var entry = entries[prefix] ?? Entry(weights: [:], used: used)
            for (id, count) in picks where count > 0 {
                let carried = min(Double(count), Self.carriedOverLimit)
                entry.weights[id, default: 0] += carried * (prefix == full ? Self.choiceWeight : Self.hintWeight)
            }
            entry.used = max(entry.used, used)
            if !entry.weights.isEmpty { entries[prefix] = entry }
        }
    }

    /// Caps weights built up by an earlier version or by adding several old queries together.
    mutating func limitCarriedOverWeights() {
        entries = entries.mapValues { entry in
            var entry = entry
            entry.weights = entry.weights.mapValues { min($0, Self.carriedOverLimit) }
            return entry
        }
    }

    mutating func forget(_ id: String) {
        for (prefix, entry) in entries where entry.weights[id] != nil {
            var entry = entry
            entry.weights[id] = nil
            entries[prefix] = entry.weights.isEmpty ? nil : entry
        }
    }

    /// Drops the least recently used prefixes beyond the cap.
    mutating func evict() {
        let excess = entries.count - Self.capacity
        guard excess > 0 else { return }
        let oldest = entries.sorted { ($0.value.used, $0.key) < ($1.value.used, $1.key) }.prefix(excess)
        for (prefix, _) in oldest { entries[prefix] = nil }
    }

    private static func key(_ query: String) -> String {
        String(query.prefix(maximumPrefixLength)).trimmingCharacters(in: .whitespaces)
    }

    private static func prefixes(of key: String) -> [String] {
        guard !key.isEmpty else { return [] }
        return (1...key.count).map { String(key.prefix($0)) }.filter { !$0.hasSuffix(" ") }
    }
}
