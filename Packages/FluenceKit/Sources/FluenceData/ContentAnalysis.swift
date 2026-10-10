import Foundation

/// What a piece of copied text is, for the icon and label in clipboard history.
public enum ContentKind: String, Sendable, CaseIterable {
    case text, link, email, color, number, code, path, image

    public var title: String {
        switch self {
        case .text: "Text"
        case .link: "Link"
        case .email: "Email"
        case .color: "Color"
        case .number: "Number"
        case .code: "Code"
        case .path: "File path"
        case .image: "Image"
        }
    }

    public var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .email: "envelope"
        case .color: "paintpalette"
        case .number: "number"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .path: "folder"
        case .image: "photo"
        }
    }

    public static func detect(_ text: String) -> ContentKind {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .text }
        let singleLine = !t.contains("\n")
        if singleLine {
            if t.range(of: #"^(https?|ftp|mailto):[^\s]+$"#, options: [.regularExpression, .caseInsensitive]) != nil { return .link }
            if t.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil { return .email }
            if t.range(of: #"^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#, options: .regularExpression) != nil, t.hasPrefix("#") { return .color }
            if t.range(of: #"^(rgb|hsl)a?\([^)]+\)$"#, options: [.regularExpression, .caseInsensitive]) != nil { return .color }
            if Double(t.replacingOccurrences(of: ",", with: "")) != nil { return .number }
            if t.hasPrefix("/") || t.hasPrefix("~/"), !t.contains("  ") { return .path }
        }
        let markers = ["{", "}", ";", "func ", "let ", "var ", "import ", "def ", "class ", "=>", "</", "->", "const ", "return ", "#include", "public ", "private "]
        let hits = markers.filter { t.contains($0) }.count
        if !singleLine, hits >= 3 { return .code }
        if singleLine, hits >= 3, t.contains("(") { return .code }
        return .text
    }
}

/// Characters, words and lines of some text, as shown in clipboard history and notes.
public struct TextStats: Equatable, Sendable {
    public var characters: Int
    public var words: Int
    public var lines: Int
    public var bytes: Int

    public init(_ text: String) {
        characters = text.count
        words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        bytes = text.utf8.count
    }

    /// "1,204 characters · 187 words · 23 lines"
    public var summary: String {
        func n(_ value: Int, _ one: String) -> String { "\(value.formatted()) \(one)\(value == 1 ? "" : "s")" }
        return [n(characters, "character"), n(words, "word"), n(lines, "line")].joined(separator: " · ")
    }

    /// Roughly how long the text takes to read at 220 words a minute.
    public var readingMinutes: Int { max(1, Int((Double(words) / 220).rounded(.up))) }
}

/// Spots text that is almost certainly a secret, so it never lands in history. This is
/// deliberately narrow (well-known key shapes and card numbers) to avoid dropping ordinary copies.
public enum SecretDetector {
    public static func looksSensitive(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 8192 else { return false }
        if t.contains("PRIVATE KEY-----") && t.contains("-----BEGIN") { return true }
        guard !t.contains("\n") else { return false }

        let prefixes = #"^(sk-[A-Za-z0-9_\-]{20,}|sk_live_[A-Za-z0-9]{16,}|rk_live_[A-Za-z0-9]{16,}|pk_live_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_\-]{35}|glpat-[A-Za-z0-9_\-]{20,}|npm_[A-Za-z0-9]{30,})$"#
        if t.range(of: prefixes, options: .regularExpression) != nil { return true }
        if t.range(of: #"^eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}$"#, options: .regularExpression) != nil { return true }

        let digits = t.filter(\.isNumber)
        let onlyCardChars = t.allSatisfy { $0.isNumber || $0 == " " || $0 == "-" }
        if onlyCardChars, (13...19).contains(digits.count), luhn(digits) { return true }
        return false
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (index, character) in digits.reversed().enumerated() {
            guard var d = character.wholeNumberValue else { return false }
            if index % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }
}
