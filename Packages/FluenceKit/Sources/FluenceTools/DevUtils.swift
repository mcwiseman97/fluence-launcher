import CryptoKit
import Foundation

public enum DevUtils {
    public enum HashKind: String, CaseIterable, Sendable { case md5 = "MD5", sha1 = "SHA-1", sha256 = "SHA-256", sha512 = "SHA-512" }

    public static func hash(_ text: String, _ kind: HashKind) -> String {
        let data = Data(text.utf8)
        func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }
        switch kind {
        case .md5: return hex(Insecure.MD5.hash(data: data))
        case .sha1: return hex(Insecure.SHA1.hash(data: data))
        case .sha256: return hex(SHA256.hash(data: data))
        case .sha512: return hex(SHA512.hash(data: data))
        }
    }

    public static func uuid() -> String { UUID().uuidString }

    /// Decodes a JWT's header and payload (no signature check): both pretty-printed JSON.
    public static func jwtDecode(_ token: String) -> (header: String, payload: String, expires: Date?)? {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let h = base64Decode(String(parts[0])), let p = base64Decode(String(parts[1])),
              let header = jsonFormat(h), let payload = jsonFormat(p) else { return nil }
        var expires: Date?
        if let data = p.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let exp = object["exp"] as? Double {
            expires = Date(timeIntervalSince1970: exp)
        }
        return (header, payload, expires)
    }

    /// Reads "255", "0xFF", "0b1010" or "0o17" and shows it in every base.
    public static func numberBases(_ text: String) -> [(label: String, value: String)]? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "")
        var value: UInt64?
        if t.hasPrefix("0x") { value = UInt64(t.dropFirst(2), radix: 16) }
        else if t.hasPrefix("0b") { value = UInt64(t.dropFirst(2), radix: 2) }
        else if t.hasPrefix("0o") { value = UInt64(t.dropFirst(2), radix: 8) }
        else { value = UInt64(t) }
        guard let v = value else { return nil }
        return [("Decimal", String(v)), ("Hexadecimal", "0x" + String(v, radix: 16, uppercase: true)),
                ("Binary", "0b" + String(v, radix: 2)), ("Octal", "0o" + String(v, radix: 8))]
    }

    /// The parts of a URL, one per row: scheme, host, port, path, each query item and the fragment.
    public static func urlParts(_ text: String) -> [(label: String, value: String)]? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespaces)), c.scheme != nil, c.host != nil else { return nil }
        var rows: [(String, String)] = [("Scheme", c.scheme ?? ""), ("Host", c.host ?? "")]
        if let port = c.port { rows.append(("Port", String(port))) }
        if !c.path.isEmpty { rows.append(("Path", c.path)) }
        for item in c.queryItems ?? [] { rows.append(("Query · " + item.name, item.value ?? "")) }
        if let fragment = c.fragment { rows.append(("Fragment", fragment)) }
        return rows
    }

    public static func base64Encode(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    public static func base64Decode(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s).flatMap { String(data: $0, encoding: .utf8) }
    }

    public static func urlEncode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?/:@"))) ?? text
    }

    public static func urlDecode(_ text: String) -> String? { text.removingPercentEncoding }

    public static func jsonFormat(_ text: String) -> String? { json(text, [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) }
    public static func jsonMinify(_ text: String) -> String? { json(text, [.sortedKeys, .withoutEscapingSlashes]) }

    private static func json(_ text: String, _ options: JSONSerialization.WritingOptions) -> String? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let out = try? JSONSerialization.data(withJSONObject: object, options: options.union([.fragmentsAllowed]))
        else { return nil }
        return String(data: out, encoding: .utf8)
    }

    /// "1700000000" -> ISO date, or an ISO date -> seconds since 1970.
    public static func timestamp(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = Double(t) {
            let seconds = n > 1e11 ? n / 1000 : n   // accept milliseconds
            return ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
        }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: t) ?? ISO8601DateFormatter.date(t) { return String(Int(date.timeIntervalSince1970)) }
        return nil
    }

    static let words = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua enim ad minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in reprehenderit voluptate velit esse cillum fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt culpa qui officia deserunt mollit anim id est laborum".split(separator: " ").map(String.init)

    public static func lorem(words count: Int) -> String {
        guard count > 0 else { return "" }
        var out: [String] = []
        for i in 0..<count { out.append(words[i % words.count]) }
        out[0] = out[0].capitalized
        return out.joined(separator: " ") + "."
    }
}

extension ISO8601DateFormatter {
    fileprivate static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withFullDate]
        return f.date(from: text)
    }
}

/// Text transformations offered on clipboard items and in the developer tools.
public enum TextTransform: String, CaseIterable, Sendable, Identifiable {
    case uppercase = "UPPERCASE", lowercase = "lowercase", titleCase = "Title Case"
    case camelCase = "camelCase", snakeCase = "snake_case", kebabCase = "kebab-case"
    case trimmed = "Trim whitespace", singleLine = "Join into one line", sorted = "Sort lines", unique = "Remove duplicate lines"

    public var id: String { rawValue }

    public func apply(_ text: String) -> String {
        switch self {
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        case .titleCase: return text.capitalized
        case .camelCase:
            let w = Self.words(text)
            return w.enumerated().map { $0.offset == 0 ? $0.element.lowercased() : $0.element.capitalized }.joined()
        case .snakeCase: return Self.words(text).map { $0.lowercased() }.joined(separator: "_")
        case .kebabCase: return Self.words(text).map { $0.lowercased() }.joined(separator: "-")
        case .trimmed: return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .singleLine: return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        case .sorted: return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: "\n")
        case .unique:
            var seen = Set<String>()
            return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { seen.insert($0).inserted }.joined(separator: "\n")
        }
    }

    /// Splits on spaces, punctuation and lower-to-upper case changes.
    public static func words(_ text: String) -> [String] {
        let spaced = text.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        return spaced.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
