import Foundation

/// What to offer when a query matches no app or extension.
public enum FallbackClassifier {
    public enum Result: Equatable, Sendable {
        /// A web address, always with a scheme (https if the user omitted it).
        case url(URL)
        /// A single word to look up.
        case word(String)
    }

    /// Top-level domains accepted for a bare domain like `example.com`. A
    /// short, common list: accepting every TLD would turn file names such as
    /// `main.swift` or `notes.md` into web addresses.
    static let knownTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "io", "dev", "app", "co", "ai", "me", "tv", "xyz", "info",
        "biz", "us", "uk", "ca", "au", "nz", "de", "fr", "es", "it", "nl", "se", "no", "dk", "fi", "pl", "ch", "at",
        "be", "ie", "pt", "ru", "ua", "cz", "jp", "cn", "kr", "in", "br", "mx", "ar", "za", "sg", "hk", "tw", "eu",
        "cloud", "tech", "site", "online", "store", "shop", "blog", "news", "page", "wiki", "design", "studio", "gg",
        "fm", "ly", "sh", "to", "so", "cc", "is", "ink", "run", "new", "rocks", "world", "social", "link", "live",
    ]

    public static func classify(_ query: String) -> Result? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        if let url = webURL(from: text) { return .url(url) }
        if isWord(text) { return .word(text) }
        return nil
    }

    private static func webURL(from text: String) -> URL? {
        // Explicit scheme: only http and https are opened.
        if let schemeEnd = text.range(of: "://") {
            let scheme = text[..<schemeEnd.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https",
                  let components = URLComponents(string: text),
                  let host = components.host, !host.isEmpty, host.contains(".") || host == "localhost",
                  let url = components.url
            else { return nil }
            return url
        }

        // Bare domain, IPv4 address or localhost, with optional port and path.
        let pattern = #"^(?<host>(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}|\d{1,3}(?:\.\d{1,3}){3}|localhost)(?::\d{1,5})?(?:[/?#]\S*)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hostRange = Range(match.range(withName: "host"), in: text)
        else { return nil }

        let host = String(text[hostRange]).lowercased()
        let isIPv4 = host.allSatisfy { $0.isNumber || $0 == "." }
        if !isIPv4 && host != "localhost" {
            guard let tld = host.split(separator: ".").last, knownTLDs.contains(String(tld)) else { return nil }
        }
        guard let components = URLComponents(string: "https://" + text), components.host != nil else { return nil }
        return components.url
    }

    private static func isWord(_ text: String) -> Bool {
        guard text.count >= 2 else { return false }
        return text.first?.isLetter == true && text.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" || $0 == "\u{2019}" }
    }
}
