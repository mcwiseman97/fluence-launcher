import Foundation

/// Scores how well a query matches a name. Higher is better; `nil` means no match.
///
/// Ranking, best first: exact name, name prefix, a later word's prefix,
/// initials ("vsc" for "Visual Studio Code"), substring, then loose
/// in-order character matches ("sfri" for "Safari").
public enum AppMatcher {
    public static func score(query: String, name: String) -> Int? {
        let query = normalize(query)
        guard !query.isEmpty else { return nil }
        let name = normalize(name)

        if name == query { return 1000 }
        if name.hasPrefix(query) { return 900 - min(name.count - query.count, 100) }

        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if let index = words.firstIndex(where: { $0.hasPrefix(query) }) { return 700 - min(index, 50) }

        let initials = String(words.compactMap(\.first))
        if initials.hasPrefix(query) { return 600 }

        if name.contains(query) { return 400 }

        return subsequenceScore(query: query, in: name)
    }

    /// Filters and orders `items` by score, then shorter name, then name.
    public static func rank<Item>(
        query: String,
        items: [Item],
        name: (Item) -> String,
        limit: Int = .max
    ) -> [Item] {
        var scored: [(item: Item, name: String, score: Int)] = []
        for item in items {
            let title = name(item)
            if let score = score(query: query, name: title) { scored.append((item, title, score)) }
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return scored.prefix(limit).map(\.item)
    }

    /// The form queries are compared and remembered in.
    public static func normalized(_ string: String) -> String { normalize(string) }

    private static func normalize(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespaces)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func subsequenceScore(query: String, in name: String) -> Int? {
        var remaining = query[...]
        var gaps = 0
        var lastMatch = false
        for character in name {
            guard let next = remaining.first else { break }
            if character == next {
                remaining = remaining.dropFirst()
                lastMatch = true
            } else if lastMatch || remaining.count < query.count {
                gaps += lastMatch ? 1 : 0
                lastMatch = false
            }
        }
        guard remaining.isEmpty else { return nil }
        return max(1, 300 - gaps * 20)
    }
}
