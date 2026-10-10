import Foundation

/// Builds the address that searches the web for typed text. Pure, so it can be tested.
public struct SearchEngine: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// Contains `{query}`, replaced by the percent-encoded search text.
    public let template: String

    public init(id: String, name: String, template: String) {
        self.id = id
        self.name = name
        self.template = template
    }

    public static let google = SearchEngine(id: "google", name: "Google", template: "https://www.google.com/search?q={query}")
    public static let duckDuckGo = SearchEngine(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q={query}")
    public static let bing = SearchEngine(id: "bing", name: "Bing", template: "https://www.bing.com/search?q={query}")
    public static let kagi = SearchEngine(id: "kagi", name: "Kagi", template: "https://kagi.com/search?q={query}")
    public static let brave = SearchEngine(id: "brave", name: "Brave Search", template: "https://search.brave.com/search?q={query}")
    public static let ecosia = SearchEngine(id: "ecosia", name: "Ecosia", template: "https://www.ecosia.org/search?q={query}")

    public static let builtIn: [SearchEngine] = [.google, .duckDuckGo, .bing, .kagi, .brave, .ecosia]
    public static let customID = "custom"

    /// The engine for a stored choice; `custom` uses the user's own template.
    public static func resolve(id: String, customTemplate: String) -> SearchEngine {
        if id == customID {
            return SearchEngine(id: customID, name: "Custom", template: customTemplate)
        }
        return builtIn.first { $0.id == id } ?? .google
    }

    /// True when the template is a web address containing `{query}`.
    public static func isValidTemplate(_ template: String) -> Bool {
        guard template.contains("{query}"),
              let url = URL(string: template.replacingOccurrences(of: "{query}", with: "x")),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
        else { return false }
        return true
    }

    /// The search address for `text`, or nil when the text is empty or the template is unusable.
    public func url(for text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.isValidTemplate(template) else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=#?/:;@$,")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "{query}", with: encoded))
    }
}
