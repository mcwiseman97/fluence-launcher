import Foundation

/// One thing the launcher can find, with its match keys already built.
public struct SearchItem: Sendable {
    public enum Kind: Sendable {
        case app, tool, extensionCommand, system, script, shortcut

        /// Breaks ties between equally good matches: apps are what people usually mean.
        var weight: Int {
            switch self {
            case .app: 100
            case .tool, .extensionCommand: 60
            case .system, .script: 40
            case .shortcut: 20
            }
        }
    }

    /// When the item is listed with nothing typed.
    public enum Browsing: Sendable { case always, onceUsedOrFavorite, never }

    public let id: String
    let kind: Kind
    let browsing: Browsing
    let isSearchable: Bool
    let title: SearchKey
    /// Extra words that find the item but never count as its name.
    let keywords: [SearchKey]
    /// The short name the user gave it.
    let alias: SearchKey?
    let displayTitle: String

    public init(
        id: String, title: String, kind: Kind, keywords: [String] = [], alias: String = "",
        browsing: Browsing = .always, isSearchable: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.browsing = browsing
        self.isSearchable = isSearchable
        displayTitle = title
        let titleKey = SearchKey(title)
        self.title = titleKey
        self.keywords = keywords.map { SearchKey($0) }.filter { !$0.bytes.isEmpty && $0.bytes != titleKey.bytes }
        let aliasKey = SearchKey(alias)
        self.alias = aliasKey.bytes.isEmpty ? nil : aliasKey
    }
}

/// Everything searchable, built once and reused until its inputs change.
public struct SearchCatalog: Sendable {
    public let items: [SearchItem]
    /// Each item's alphabetical position, so sorting never compares strings.
    let nameRank: [Int]

    public init(_ items: [SearchItem]) {
        self.items = items
        var rank = [Int](repeating: 0, count: items.count)
        let order = items.indices.sorted {
            items[$0].displayTitle.localizedStandardCompare(items[$1].displayTitle) == .orderedAscending
        }
        for (position, index) in order.enumerated() { rank[index] = position }
        nameRank = rank
    }
}
