import CryptoKit
import Foundation

// MARK: - Answers (things that are worked out from the text)

/// One worked-out result for a piece of selected text: a conversion, a sum, a decoded value.
public struct TextAnswer: Identifiable, Hashable, Sendable {
    public var id: String
    /// The result as shown ("€46.00", "3.1069 mi", "= 84").
    public var title: String
    /// What it was worked out from ("50 USD → EUR · live rates").
    public var detail: String
    /// What replaces the selection or gets copied.
    public var text: String
}

/// Reads amounts like "$50", "50 usd", "1.5k eur", "5 km" or "72°F" out of text.
public struct ParsedAmount: Equatable, Sendable {
    public var value: Double
    /// Lower-case ISO code when it is money.
    public var currency: String?
    /// The unit's name as typed, when it is a measurement.
    public var unit: String?
}

public enum AmountParser {
    private static let symbolChars = Set("$€£¥₹₩₽₺₪₫฿₱")

    public static func parse(_ raw: String) -> ParsedAmount? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 40, !text.contains("\n") else { return nil }
        var currency: String?
        // A leading symbol: "$50", "€ 1,299.99", "US$20".
        let lower = text.lowercased()
        for symbol in ["us$", "nz$", "hk$", "r$", "a$", "c$", "s$"] where lower.hasPrefix(symbol) {
            currency = Currency.symbols[symbol]
            text = String(text.dropFirst(symbol.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if currency == nil, let first = text.first, symbolChars.contains(first) {
            currency = Currency.symbols[String(first)]
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // The number: digits with optional grouping and decimals, then an optional k/m/bn multiplier.
        guard let numberEnd = numberRange(in: text) else { return nil }
        let numberText = String(text[text.startIndex..<numberEnd])
        guard var value = number(from: numberText) else { return nil }
        var rest = String(text[numberEnd...]).trimmingCharacters(in: .whitespaces)

        // A trailing symbol: "50$", "20 €".
        if currency == nil, let last = rest.last, symbolChars.contains(last), rest.count == 1 {
            currency = Currency.symbols[String(last)]
            rest = ""
        }
        // Multiplier only for money ("$5k", "2.5m usd").
        let multipliers: [(String, Double)] = [("bn", 1e9), ("k", 1e3), ("m", 1e6), ("b", 1e9)]
        var unitText = rest
        if currency != nil || Currency.code(for: rest.split(separator: " ").dropFirst().joined(separator: " ")) != nil {
            for (suffix, factor) in multipliers where unitText.lowercased().hasPrefix(suffix) {
                let after = unitText.dropFirst(suffix.count)
                if after.isEmpty || after.first == " " {
                    if currency != nil || Currency.code(for: after.trimmingCharacters(in: .whitespaces)) != nil {
                        value *= factor
                        unitText = String(after).trimmingCharacters(in: .whitespaces)
                    }
                    break
                }
            }
        }
        if currency != nil {
            // "$50 USD" is fine if it agrees; anything else after the number isn't an amount.
            if unitText.isEmpty { return ParsedAmount(value: value, currency: currency, unit: nil) }
            if let code = Currency.code(for: unitText) { return ParsedAmount(value: value, currency: code, unit: nil) }
            return nil
        }
        guard !unitText.isEmpty else { return nil }
        if let code = Currency.code(for: unitText) {
            // Plain codes of three letters only count as money when they have a rate ("5 xyz" is nothing).
            return ParsedAmount(value: value, currency: code, unit: nil)
        }
        if Units.lookup(unitText) != nil { return ParsedAmount(value: value, currency: nil, unit: unitText) }
        return nil
    }

    private static func numberRange(in text: String) -> String.Index? {
        var index = text.startIndex
        var sawDigit = false
        if index < text.endIndex, text[index] == "-" || text[index] == "+" { index = text.index(after: index) }
        while index < text.endIndex {
            let c = text[index]
            if c.isNumber && c.isASCII { sawDigit = true }
            else if (c == "," || c == ".") && sawDigit {
                // Only part of the number when a digit follows.
                let next = text.index(after: index)
                guard next < text.endIndex, text[next].isNumber, text[next].isASCII else { break }
            } else { break }
            index = text.index(after: index)
        }
        return sawDigit ? index : nil
    }

    /// "1,299.99" and "1.299,99" and "3,5".
    private static func number(from text: String) -> Double? {
        var t = text.replacingOccurrences(of: "+", with: "")
        let commas = t.filter { $0 == "," }.count, dots = t.filter { $0 == "." }.count
        if commas > 0 && dots > 0 {
            // The last separator is the decimal one.
            if let lastComma = t.lastIndex(of: ","), let lastDot = t.lastIndex(of: "."), lastComma > lastDot {
                t = t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {
                t = t.replacingOccurrences(of: ",", with: "")
            }
        } else if commas > 0 {
            if commas == 1, let comma = t.firstIndex(of: ","), t.distance(from: comma, to: t.endIndex) - 1 != 3 {
                t = t.replacingOccurrences(of: ",", with: ".")   // "3,5" is 3.5
            } else {
                t = t.replacingOccurrences(of: ",", with: "")
            }
        }
        return Double(t)
    }
}

// MARK: - Analysis

public enum TextAnswers {
    /// Currencies shown first in conversions, then these fill the rest.
    public static let defaultCurrencies = ["usd", "eur", "gbp", "jpy", "cad", "aud", "inr", "cny", "chf", "mxn"]

    /// Everything worth showing above the actions for this text. Fast: pure string work.
    public static func answers(for text: String, homeCurrencies: [String] = []) -> [TextAnswer] {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.count <= 5000 else { return [] }
        var out: [TextAnswer] = []

        if let amount = AmountParser.parse(input) {
            if let code = amount.currency { out += currencyAnswers(amount.value, code, homeCurrencies) }
            else if let unit = amount.unit { out += unitAnswers(amount.value, unit) }
        }
        if out.isEmpty, let math = InlineMath.evaluate(input) {
            out.append(TextAnswer(id: "math", title: math.display, detail: math.caption, text: math.copyText))
        }
        if out.isEmpty || input.count > 3 { out += decoded(input) }
        return out
    }

    private static func currencyAnswers(_ value: Double, _ code: String, _ home: [String]) -> [TextAnswer] {
        guard Currency.rate(code) != nil else { return [] }
        var targets: [String] = []
        for c in home.map({ $0.lowercased() }) + defaultCurrencies where c != code && !targets.contains(c) && Currency.rate(c) != nil {
            targets.append(c)
            if targets.count == 6 { break }
        }
        return targets.compactMap { target in
            guard let converted = Currency.convert(value, from: code, to: target) else { return nil }
            let text = formatMoney(converted, code: target)
            return TextAnswer(id: "cur-" + target, title: text, detail: "\(formatMoney(value, code: code)) → \(target.uppercased()) · \(Currency.sourceCaption)",
                              text: text)
        }
    }

    private static let preferredSiblings: [String: [String]] = [
        "length": ["m", "km", "cm", "mm", "mi", "ft", "in", "yd"],
        "mass": ["kg", "g", "mg", "lb", "oz"],
        "volume": ["L", "mL", "gal", "cup", "fl oz"],
        "data": ["B", "KB", "MB", "GB", "TB"],
        "time": ["s", "min", "h", "d", "wk"],
        "speed": ["mph", "km/h", "m/s"],
        "temperature": ["°C", "°F", "K"],
    ]

    private static func unitAnswers(_ value: Double, _ name: String) -> [TextAnswer] {
        guard let source = Units.lookup(name) else { return [] }
        let base = source.toBase(value)
        var seen = Set<String>()
        var out: [TextAnswer] = []
        for symbol in preferredSiblings[source.kind] ?? [] where symbol != source.symbol {
            guard let target = Units.table.values.first(where: { $0.symbol == symbol && $0.kind == source.kind }),
                  seen.insert(symbol).inserted else { continue }
            let result = InlineMath.format(round(target.fromBase(base) * 1e6) / 1e6)
            out.append(TextAnswer(id: "unit-" + symbol, title: "\(result) \(symbol)",
                                  detail: "\(InlineMath.format(value)) \(source.symbol) → \(symbol)", text: "\(result) \(symbol)"))
        }
        return out
    }

    /// Money with its natural number of decimals ("¥1,234", "€46.20").
    public static func formatMoney(_ value: Double, code: String) -> String {
        let zeroDecimals: Set<String> = ["jpy", "krw", "vnd", "clp", "idr", "huf"]
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code.uppercased()
        formatter.locale = Locale(identifier: "en_US")
        let digits = zeroDecimals.contains(code.lowercased()) ? 0 : 2
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f %@", value, code.uppercased())
    }

    private static func decoded(_ input: String) -> [TextAnswer] {
        var out: [TextAnswer] = []
        if let rgb = ColorFormats.parseHex(input) {
            out.append(TextAnswer(id: "color-rgb", title: ColorFormats.rgb(r: rgb.r, g: rgb.g, b: rgb.b), detail: "Colour as RGB", text: ColorFormats.rgb(r: rgb.r, g: rgb.g, b: rgb.b)))
            out.append(TextAnswer(id: "color-hsl", title: ColorFormats.hsl(r: rgb.r, g: rgb.g, b: rgb.b), detail: "Colour as HSL", text: ColorFormats.hsl(r: rgb.r, g: rgb.g, b: rgb.b)))
        }
        if input.count <= 14, let date = DevUtils.timestamp(input), Double(input) != nil, Double(input)! > 100_000 {
            out.append(TextAnswer(id: "timestamp", title: date, detail: "Unix time as a date", text: date))
        }
        if let bases = DevUtils.numberBases(input), input.hasPrefix("0x") || input.hasPrefix("0b") || input.hasPrefix("0o") {
            for row in bases { out.append(TextAnswer(id: "base-" + row.label, title: row.value, detail: row.label, text: row.value)) }
        }
        if input.count >= 2 {
            let words = input.split(whereSeparator: { $0.isWhitespace }).count
            if words >= 8 {
                let minutes = max(1, Int((Double(words) / 220).rounded()))
                out.append(TextAnswer(id: "stats", title: "\(words) words · \(input.count) characters",
                                      detail: "About \(minutes) min to read", text: "\(words) words, \(input.count) characters"))
            }
        }
        return out
    }
}

// MARK: - Actions (things that change the text)

public struct TextAction: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var category: String
    /// SF Symbol.
    public var symbol: String
    /// Extra search words.
    public var keywords: [String]
    let transform: @Sendable (String) -> String?

    /// The changed text, or nil when this action doesn't apply to (or wouldn't change) the input.
    public func apply(_ text: String) -> String? {
        guard let result = transform(text), result != text else { return nil }
        return result
    }
}

public enum TextActionCatalog {
    public static let categories = ["Case", "Clean up", "Lines", "Encode & decode", "Format", "Numbers"]

    /// Every action that changes this text, ready to show.
    public static func available(for text: String) -> [(action: TextAction, result: String)] {
        guard !text.isEmpty, text.count <= 60_000 else { return [] }
        return all.compactMap { action in action.apply(text).map { (action, $0) } }
    }

    public static func action(id: String) -> TextAction? { all.first { $0.id == id } }

    private static func make(_ id: String, _ title: String, _ category: String, _ symbol: String, _ keywords: [String] = [],
                             _ transform: @escaping @Sendable (String) -> String?) -> TextAction {
        TextAction(id: id, title: title, category: category, symbol: symbol, keywords: keywords, transform: transform)
    }

    public static let all: [TextAction] = [
        // Case
        make("upper", "UPPERCASE", "Case", "textformat.size.larger", ["caps", "capital letters"]) { $0.uppercased() },
        make("lower", "lowercase", "Case", "textformat.size.smaller", ["small letters"]) { $0.lowercased() },
        make("title", "Title Case", "Case", "textformat", ["headline"]) { Casing.title($0) },
        make("sentence", "Sentence case", "Case", "text.alignleft", ["capitalise sentences", "capitalize"]) { Casing.sentence($0) },
        make("camel", "camelCase", "Case", "chevron.left.forwardslash.chevron.right", ["code"]) { TextTransform.camelCase.apply($0) },
        make("pascal", "PascalCase", "Case", "chevron.left.forwardslash.chevron.right", ["code", "upper camel"]) { Casing.pascal($0) },
        make("snake", "snake_case", "Case", "chevron.left.forwardslash.chevron.right", ["code", "underscore"]) { TextTransform.snakeCase.apply($0) },
        make("constant", "CONSTANT_CASE", "Case", "chevron.left.forwardslash.chevron.right", ["code", "screaming snake"]) {
            TextTransform.snakeCase.apply($0).uppercased()
        },
        make("kebab", "kebab-case", "Case", "chevron.left.forwardslash.chevron.right", ["code", "dash", "slug"]) { TextTransform.kebabCase.apply($0) },
        make("dot", "dot.case", "Case", "chevron.left.forwardslash.chevron.right", ["code"]) {
            TextTransform.words($0).map { $0.lowercased() }.joined(separator: ".")
        },
        make("swap", "Swap case", "Case", "arrow.up.arrow.down", ["invert", "toggle"]) { text in
            String(text.map { $0.isUppercase ? Character($0.lowercased()) : ($0.isLowercase ? Character($0.uppercased()) : $0) })
        },

        // Clean up
        make("trim", "Trim whitespace", "Clean up", "scissors", ["strip", "spaces"]) { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
        make("collapse", "Collapse extra spaces", "Clean up", "arrow.left.and.right", ["double space", "multiple spaces"]) {
            $0.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        },
        make("punctuation", "Tidy punctuation spacing", "Clean up", "ellipsis", ["comma", "space before"]) { Punctuation.tidy($0) },
        make("straight-quotes", "Straight quotes", "Clean up", "quote.opening", ["smart quotes", "curly"]) {
            $0.replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
                .replacingOccurrences(of: "[\u{201C}\u{201D}]", with: "\"", options: .regularExpression)
        },
        make("smart-quotes", "Curly quotes", "Clean up", "quote.closing", ["smart quotes", "typographic"]) { Punctuation.smartQuotes($0) },
        make("strip-format", "Remove markdown", "Clean up", "doc.plaintext", ["markdown", "plain text", "asterisks"]) { Markdown.strip($0) },
        make("strip-html", "Remove HTML tags", "Clean up", "chevron.left.slash.chevron.right", ["html", "tags"]) {
            $0.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        },
        make("diacritics", "Remove accents", "Clean up", "character", ["diacritics", "umlaut"]) {
            $0.folding(options: .diacriticInsensitive, locale: .current)
        },
        make("one-line", "Join into one line", "Clean up", "arrow.right.to.line", ["unwrap", "single line"]) { TextTransform.singleLine.apply($0) },
        make("slugify", "Make a URL slug", "Clean up", "link", ["slug", "permalink"]) { text in
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        },

        // Lines
        make("sort-az", "Sort lines A → Z", "Lines", "arrow.down.to.line", ["alphabetical"]) { TextTransform.sorted.apply($0) },
        make("sort-za", "Sort lines Z → A", "Lines", "arrow.up.to.line", ["reverse alphabetical"]) {
            String(TextTransform.sorted.apply($0).split(separator: "\n", omittingEmptySubsequences: false).reversed().joined(separator: "\n"))
        },
        make("unique", "Remove duplicate lines", "Lines", "rectangle.stack.badge.minus", ["dedupe", "unique"]) { TextTransform.unique.apply($0) },
        make("blank-lines", "Remove blank lines", "Lines", "text.line.first.and.arrowtriangle.forward", ["empty lines"]) {
            $0.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        },
        make("reverse-lines", "Reverse line order", "Lines", "arrow.up.arrow.down", []) {
            $0.split(separator: "\n", omittingEmptySubsequences: false).reversed().joined(separator: "\n")
        },
        make("number-lines", "Number the lines", "Lines", "list.number", ["numbered list"]) { text in
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        },
        make("bullets", "Make a bullet list", "Lines", "list.bullet", ["bullet points"]) { text in
            text.split(separator: "\n").map { "• " + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        },
        make("commas-to-lines", "Commas to lines", "Lines", "text.insert", ["split", "csv"]) { text in
            text.contains(",") ? text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n") : nil
        },
        make("lines-to-commas", "Lines to commas", "Lines", "text.append", ["join", "csv"]) { text in
            text.contains("\n") ? text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ") : nil
        },

        // Encode & decode
        make("url-encode", "URL encode", "Encode & decode", "link", ["percent"]) { DevUtils.urlEncode($0) },
        make("url-decode", "URL decode", "Encode & decode", "link", ["percent"]) { $0.contains("%") ? DevUtils.urlDecode($0) : nil },
        make("b64-encode", "Base64 encode", "Encode & decode", "lock.rotation", []) { DevUtils.base64Encode($0) },
        make("b64-decode", "Base64 decode", "Encode & decode", "lock.open.rotation", []) { text in
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 4, t.range(of: "^[A-Za-z0-9+/_=-]+$", options: .regularExpression) != nil else { return nil }
            return DevUtils.base64Decode(t)
        },
        make("html-encode", "HTML escape", "Encode & decode", "chevron.left.slash.chevron.right", ["entities"]) { Entities.encode($0) },
        make("html-decode", "HTML unescape", "Encode & decode", "chevron.left.slash.chevron.right", ["entities"]) { text in
            text.contains("&") ? Entities.decode(text) : nil
        },
        make("md5", "MD5 hash", "Encode & decode", "number", ["checksum"]) { DevUtils.hash($0, .md5) },
        make("sha1", "SHA-1 hash", "Encode & decode", "number", ["checksum"]) { DevUtils.hash($0, .sha1) },
        make("sha256", "SHA-256 hash", "Encode & decode", "number", ["checksum"]) { DevUtils.hash($0, .sha256) },
        make("rot13", "ROT13", "Encode & decode", "arrow.triangle.2.circlepath", ["cipher"]) { Casing.rot13($0) },
        make("reverse", "Reverse the text", "Encode & decode", "arrow.left.arrow.right", ["backwards", "mirror"]) { String($0.reversed()) },

        // Format
        make("json-pretty", "Format JSON", "Format", "curlybraces", ["pretty print", "beautify"]) { DevUtils.jsonFormat($0) },
        make("json-min", "Minify JSON", "Format", "curlybraces", ["compact"]) { DevUtils.jsonMinify($0) },

        // Numbers
        make("spell-out", "Spell out the number", "Numbers", "textformat.123", ["words"]) { text in
            let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
            guard let value = Double(t), value.isFinite, abs(value) < 1e15 else { return nil }
            let f = NumberFormatter()
            f.numberStyle = .spellOut
            f.locale = Locale(identifier: "en_US")
            return f.string(from: NSNumber(value: value))
        },
        make("thousands", "Add thousands separators", "Numbers", "number", ["commas", "format number"]) { text in
            let t = text.trimmingCharacters(in: .whitespaces)
            guard t.range(of: #"^-?\d{4,}(\.\d+)?$"#, options: .regularExpression) != nil, let value = Double(t) else { return nil }
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.locale = Locale(identifier: "en_US")
            f.maximumFractionDigits = 10
            return f.string(from: NSNumber(value: value))
        },
        make("percent-of", "Percentage → decimal", "Numbers", "percent", []) { text in
            let t = text.trimmingCharacters(in: .whitespaces)
            guard t.hasSuffix("%"), let value = Double(t.dropLast().trimmingCharacters(in: .whitespaces)) else { return nil }
            return InlineMath.format(value / 100)
        },
    ]
}

// MARK: - Helpers

enum Casing {
    private static let small: Set<String> = ["a", "an", "the", "and", "but", "or", "nor", "for", "so", "yet", "of", "in", "on", "at",
                                              "to", "by", "up", "as", "is", "if", "vs", "via", "per"]

    /// Title case that leaves short joining words small (except first and last).
    static func title(_ text: String) -> String {
        var result = ""
        var word = ""
        var index = 0
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for (i, token) in tokens.enumerated() {
            word = token
            let lower = word.lowercased()
            if i > 0 && i < tokens.count - 1 && small.contains(lower) { result += lower }
            else if word.count > 1, word == word.uppercased(), word.contains(where: \.isLetter), word.count <= 5 { result += word }   // acronyms
            else { result += lower.prefix(1).uppercased() + lower.dropFirst() }
            index += 1
            if i < tokens.count - 1 { result += " " }
        }
        return result
    }

    /// Capital at the start of each sentence and for a lone "i"; the rest is left alone.
    static func sentence(_ text: String) -> String {
        var out = ""
        var capitalizeNext = true
        let characters = Array(text)
        var i = 0
        while i < characters.count {
            let c = characters[i]
            if capitalizeNext, c.isLetter {
                out += c.uppercased()
                capitalizeNext = false
            } else {
                out.append(c)
                if c == "." || c == "!" || c == "?" || c == "\n" { capitalizeNext = true }
                else if !c.isWhitespace && !"\"'”’)]".contains(c) { capitalizeNext = false }
            }
            i += 1
        }
        return out.replacingOccurrences(of: #"\bi\b(?=['’ ]|$|[.,!?])"#, with: "I", options: .regularExpression)
    }

    static func pascal(_ text: String) -> String {
        TextTransform.words(text).map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
    }

    static func rot13(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            switch scalar.value {
            case 65...90: return Character(UnicodeScalar((scalar.value - 65 + 13) % 26 + 65)!)
            case 97...122: return Character(UnicodeScalar((scalar.value - 97 + 13) % 26 + 97)!)
            default: return Character(scalar)
            }
        })
    }
}

enum Punctuation {
    /// "hello ,world" → "hello, world"; "wait ..." → "wait..."; no space before closing marks, one after.
    static func tidy(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"[ \t]+([,.;:!?%)\]])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"([,;:!?])(?=[A-Za-z])"#, with: "$1 ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<=[a-z])\.(?=[A-Z][a-z])"#, with: ". ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\(\s+"#, with: "(", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"!{2,}"#, with: "!", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\?{2,}"#, with: "?", options: .regularExpression)
        return t
    }

    static func smartQuotes(_ text: String) -> String {
        var out = ""
        var previous: Character = " "
        for c in text {
            if c == "\"" { out.append(previous.isWhitespace || "([{—–-".contains(previous) ? "\u{201C}" : "\u{201D}") }
            else if c == "'" { out.append(previous.isWhitespace || "([{—–-".contains(previous) ? "\u{2018}" : "\u{2019}") }
            else { out.append(c) }
            previous = c
        }
        return out
    }
}

enum Markdown {
    static func strip(_ text: String) -> String {
        var t = text
        let rules: [(String, String)] = [
            (#"^#{1,6}\s+"#, ""), (#"\*\*(.+?)\*\*"#, "$1"), (#"__(.+?)__"#, "$1"), (#"(?<![*\w])\*(?!\s)(.+?)(?<!\s)\*(?![*\w])"#, "$1"),
            (#"~~(.+?)~~"#, "$1"), (#"`([^`]+)`"#, "$1"), (#"!\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
            (#"^>\s?"#, ""), (#"^\s*[-*+]\s+"#, ""),
        ]
        for (pattern, template) in rules {
            t = t.replacingOccurrences(of: pattern, with: template, options: [.regularExpression])
        }
        // `^` anchors need per-line matching.
        t = t.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = String(line)
            for (pattern, template) in [(#"^#{1,6}\s+"#, ""), (#"^>\s?"#, ""), (#"^\s*[-*+]\s+"#, "")] {
                l = l.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
            }
            return l
        }.joined(separator: "\n")
        return t
    }
}

enum Entities {
    static func encode(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func decode(_ text: String) -> String {
        var t = text
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " ")] {
            t = t.replacingOccurrences(of: entity, with: char)
        }
        // Numeric entities.
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) {
            let ns = t as NSString
            var result = ""
            var last = 0
            for match in regex.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let code = ns.substring(with: match.range(at: 1))
                let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
                if let value, let scalar = UnicodeScalar(value) { result += String(scalar) } else { result += ns.substring(with: match.range) }
                last = match.range.location + match.range.length
            }
            result += ns.substring(from: last)
            t = result
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }
}
