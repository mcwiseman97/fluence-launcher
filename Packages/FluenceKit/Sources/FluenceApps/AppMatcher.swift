import Foundation

/// How well a name matches, from weakest to strongest. The tier decides the
/// order; usage and favorites mostly reorder within it.
public enum MatchTier: Int, Comparable, Sendable {
    /// Characters in order with gaps ("sfri" for Safari).
    case fuzzy = 1
    /// Inside a word ("far" in Safari).
    case substring = 2
    /// At a camelCase or digit boundary ("phone" in iPhone).
    case boundary = 3
    /// Initials, whole or partial ("vsc", "vscode").
    case acronym = 4
    /// The start of a later word, or every typed word starting some word.
    case wordPrefix = 5
    case prefix = 6
    case exact = 7

    public static func < (lhs: MatchTier, rhs: MatchTier) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct SearchMatch: Equatable, Sendable {
    public let tier: MatchTier
    /// 0–300, ordering matches within a tier.
    public let detail: Int

    public var score: Int { tier.rawValue * 1000 + detail }

    init(_ tier: MatchTier, wordsBefore: Int = 0) {
        self.init(tier: tier, detail: 300 - 10 * wordsBefore)
    }

    init(tier: MatchTier, detail: Int) {
        self.tier = tier
        self.detail = min(max(detail, 0), 300)
    }
}

/// Matches a query against prepared keys without allocating.
public enum AppMatcher {
    /// Fuzzy matching on one or two letters matches nearly everything.
    static let minimumFuzzyLength = 3
    /// A fuzzy match spread over more than this many times the query is noise.
    static let maximumFuzzySpread = 3
    private static let maximumAcronymLength = 24

    /// Convenience for one-off comparisons such as file names.
    public static func score(query: String, name: String) -> Int? {
        let query = SearchQuery(query)
        guard !query.isEmpty else { return nil }
        return match(query, SearchKey(name))?.score
    }

    public static func match(_ query: SearchQuery, _ key: SearchKey, allowFuzzy: Bool = true) -> SearchMatch? {
        let needle = query.bytes, hay = key.bytes
        guard !needle.isEmpty else { return nil }
        if hasPrefix(hay, needle, at: 0) { return SearchMatch(needle.count == hay.count ? .exact : .prefix) }

        for boundary in key.boundaries where boundary.startsWord && boundary.offset > 0 {
            if hasPrefix(hay, needle, at: boundary.offset) { return SearchMatch(.wordPrefix, wordsBefore: boundary.word) }
        }
        if !query.words.isEmpty {
            if let word = anyOrderMatch(query.words, key) { return SearchMatch(.wordPrefix, wordsBefore: word) }
        } else if needle.count >= 2, needle.count <= maximumAcronymLength {
            for start in key.boundaries.indices where acronym(needle, from: 0, key, boundary: start, used: 0) {
                return SearchMatch(.acronym, wordsBefore: key.boundaries[start].word)
            }
        }
        for boundary in key.boundaries where !boundary.startsWord {
            if hasPrefix(hay, needle, at: boundary.offset) { return SearchMatch(.boundary, wordsBefore: boundary.word) }
        }
        if needle.count <= hay.count {
            for offset in 0...(hay.count - needle.count) where hasPrefix(hay, needle, at: offset) {
                let word = key.boundaries.last { $0.offset <= offset }?.word ?? 0
                return SearchMatch(.substring, wordsBefore: word)
            }
        }
        guard allowFuzzy, query.characterCount >= minimumFuzzyLength else { return nil }
        return fuzzy(needle, hay)
    }

    /// Whether the query's bytes appear in order. Every match of a longer query
    /// also passes this for a shorter one, which is what makes narrowing safe.
    static func isSubsequence(_ needle: [UInt8], of hay: [UInt8]) -> Bool {
        var next = 0
        for byte in hay where next < needle.count && byte == needle[next] { next += 1 }
        return next == needle.count
    }

    private static func hasPrefix(_ hay: [UInt8], _ needle: [UInt8], at offset: Int) -> Bool {
        guard offset + needle.count <= hay.count else { return false }
        for index in 0..<needle.count where hay[offset + index] != needle[index] { return false }
        return true
    }

    /// Every typed word starts a different title word. Returns the earliest word used.
    private static func anyOrderMatch(_ words: [[UInt8]], _ key: SearchKey) -> Int? {
        var taken: UInt64 = 0
        var earliest = Int.max
        for word in words {
            var found = false
            for index in 0..<min(key.boundaries.count, 64) {
                let boundary = key.boundaries[index]
                guard boundary.startsWord, taken & (1 << index) == 0, hasPrefix(key.bytes, word, at: boundary.offset)
                else { continue }
                taken |= 1 << index
                earliest = min(earliest, boundary.word)
                found = true
                break
            }
            if !found { return nil }
        }
        return earliest
    }

    /// Consumes the query as the leading letters of consecutive words, at least two of them.
    private static func acronym(_ needle: [UInt8], from position: Int, _ key: SearchKey, boundary: Int, used: Int) -> Bool {
        if position == needle.count { return used >= 2 }
        guard boundary < key.boundaries.count else { return false }
        let start = key.boundaries[boundary].offset
        let end = boundary + 1 < key.boundaries.count ? key.boundaries[boundary + 1].offset : key.bytes.count
        var length = 0
        while position + length < needle.count, start + length < end, key.bytes[start + length] == needle[position + length] {
            length += 1
        }
        while length > 0 {
            if acronym(needle, from: position + length, key, boundary: boundary + 1, used: used + 1) { return true }
            length -= 1
        }
        return false
    }

    /// The best in-order match, penalized for gaps and for starting late.
    private static func fuzzy(_ needle: [UInt8], _ hay: [UInt8]) -> SearchMatch? {
        let limit = needle.count * maximumFuzzySpread
        var best: Int?
        for start in 0..<hay.count where hay[start] == needle[0] {
            var next = 1
            var index = start + 1
            while next < needle.count, index < hay.count, index - start < limit {
                if hay[index] == needle[next] { next += 1 }
                index += 1
            }
            guard next == needle.count else { continue }
            best = max(best ?? Int.min, 300 - 20 * (index - start - needle.count) - 5 * start)
        }
        return best.map { SearchMatch(tier: .fuzzy, detail: $0) }
    }
}
