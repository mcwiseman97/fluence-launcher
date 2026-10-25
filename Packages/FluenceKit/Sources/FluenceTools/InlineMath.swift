import Foundation

public struct InlineResult: Hashable, Sendable {
    /// What the row shows, e.g. "= 42" or "5 km = 3.107 mi".
    public var display: String
    /// What Return copies.
    public var copyText: String
    public var caption: String
    /// SF Symbol for the row.
    public var symbol: String
    /// The input behind the answer, for "copy with the working" and the history.
    public var expression: String

    public init(display: String, copyText: String, caption: String, symbol: String = "equal.circle.fill", expression: String = "") {
        self.display = display
        self.copyText = copyText
        self.caption = caption
        self.symbol = symbol
        self.expression = expression
    }

    /// "243 - 24% = 184.68": the working and the answer on one line.
    public var equation: String {
        expression.isEmpty ? copyText : "\(expression) = \(copyText)"
    }
}

/// Calculator and converter behind the main search field: arithmetic, units, currency and time zones. It answers
/// only when the text clearly is a calculation or a conversion.
public enum InlineMath {
    /// The first answer, if any.
    public static func evaluate(_ text: String, ans: Double? = nil) -> InlineResult? { evaluateAll(text, ans: ans).first }

    /// Every answer: one per target for "3pm est in tokyo, london" and "200 eur in usd, gbp", several rows for a
    /// tip, a number base or a list. `ans` is what the word "ans" stands for.
    public static func evaluateAll(_ text: String, now: Date = Date(), timeZone: TimeZone = .current, ans: Double? = nil) -> [InlineResult] {
        let input = text.trimmingCharacters(in: .whitespaces)
        guard !input.isEmpty, input.count <= MathEngine.maxLength else { return [] }
        let times = TimeConversion.evaluate(input, now: now, local: timeZone)
        if !times.isEmpty { return stamp(times, input) }
        let conversions = convert(input)
        if !conversions.isEmpty { return stamp(conversions, input) }
        let phrases = MathPhrases.evaluate(input, ans: ans)
        if !phrases.isEmpty { return stamp(phrases, input) }
        if let outcome = arithmetic(input, ans: ans) { return stamp(outcome, input) }
        return []
    }

    /// Remembers the typed input on each answer, for "copy with the working".
    private static func stamp(_ results: [InlineResult], _ input: String) -> [InlineResult] {
        results.map { var r = $0; if r.expression.isEmpty { r.expression = input }; return r }
    }

    // MARK: Arithmetic

    /// An expression with operators, functions, percentages or constants. Nil unless the text clearly is one.
    static func arithmetic(_ input: String, ans: Double? = nil) -> [InlineResult]? {
        guard let outcome = MathEngine.evaluate(input, ans: ans), outcome.isCalculation else { return nil }
        let formatted = format(outcome.value)
        var caption = input
        if let note = outcome.percentNote { caption += " · " + note }
        var rows = [InlineResult(display: "= \(display(outcome.value))", copyText: formatted, caption: caption)]
        if outcome.usedRadix { rows += MathPhrases.baseRows(for: outcome.value) }
        return rows
    }

    // MARK: Conversion

    private static let sepWords = #"(?:to|in|into|as|=|->|→)"#

    /// "200 eur in usd", "$5 to yen", "12 stone in kg", "5 miles to km, m", "convert 2 cups to ml",
    /// "how many km in 5 miles". Empty when the text is not a conversion between things that can be converted.
    private static func convert(_ original: String) -> [InlineResult] {
        var input = original.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["convert ", "what is ", "what's ", "whats ", "how much is ", "how much are "] where input.hasPrefix(prefix) { input.removeFirst(prefix.count) }
        if input.hasSuffix("?") { input.removeLast() }
        if let m = input.firstMatch(of: try! Regex(#"^how many (.+?) (?:are |is )?(?:in|per) ([\d.,/]+) ?(.+)$"#)),
           let a = m.output[1].substring, let n = m.output[2].substring, let b = m.output[3].substring {
            input = "\(n) \(b) to \(a)"
        }
        // "$200 in eur", "€5.50 to usd"
        if let m = input.firstMatch(of: try! Regex(#"^([^\d\s.,+\-]{1,3})\s*(-?[\d,]*\.?\d+)\s*([a-z]*)\s+(?:to|in|into|as|=|->|→)\s+(.+)$"#)),
           let sym = m.output[1].substring.map(String.init), let code = Currency.symbols[sym], let number = m.output[2].substring, let tail = m.output[4].substring {
            let suffix = m.output[3].substring.map(String.init) ?? ""
            input = "\(number)\(suffix.isEmpty ? "" : " " + suffix) \(code) to \(tail)"
        }
        let pattern = #"^(-?[\d,]*\.?\d+(?:\s*/\s*\d+(?:\.\d+)?)?)\s*([a-z°µ'"/][a-z0-9°µ²³/'"\-. ]*?)\s+"# + sepWords + #"\s+(.+)$"#
        guard let m = input.firstMatch(of: try! Regex(pattern)),
              let amountText = m.output[1].substring.map(String.init), var from = m.output[2].substring.map({ String($0).trimmingCharacters(in: .whitespaces) }),
              let targetText = m.output[3].substring.map(String.init)
        else { return [] }
        guard var amount = number(amountText) else { return [] }
        let targets = targetText.components(separatedBy: ",").flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !targets.isEmpty, targets.count <= 6 else { return [] }

        // Currency: every word must be a currency ("pound" means sterling only next to another currency).
        var fromCode = Currency.code(for: from)
        if fromCode == nil, let (scale, rest) = magnitude(from), let code = Currency.code(for: rest) { fromCode = code; amount *= scale; from = rest }
        var toCodes = targets.map { Currency.code(for: $0) }
        let anyOtherCurrency = toCodes.contains { $0 != nil }
        if fromCode == nil, anyOtherCurrency, isPound(from) { fromCode = "gbp" }
        if fromCode != nil { toCodes = zip(targets, toCodes).map { $1 ?? (isPound($0) ? "gbp" : nil) } }
        if let fromCode, toCodes.allSatisfy({ $0 != nil }), let a = Currency.rate(fromCode) {
            var results: [InlineResult] = []
            for code in toCodes.compactMap({ $0 }) {
                guard let b = Currency.rate(code) else { return [] }
                let value = amount / a * b
                guard value.isFinite else { return [] }
                let rate = b / a
                let shown = money(value, code)
                let caption = "1 \(fromCode.uppercased()) = \(rateText(rate)) \(code.uppercased()) · \(Currency.sourceCaption)"
                results.append(InlineResult(display: "\(shownNumber(amount)) \(fromCode.uppercased()) = \(shown.display) \(code.uppercased())",
                                            copyText: shown.plain, caption: caption, symbol: "dollarsign.circle.fill"))
            }
            Currency.noteUse()
            return results
        }

        // Units.
        guard let source = Units.lookup(from) else { return [] }
        var results: [InlineResult] = []
        for target in targets {
            guard let unit = Units.lookup(target), unit.kind == source.kind else { return [] }
            let value = unit.fromBase(source.toBase(amount))
            guard value.isFinite else { return [] }
            var caption = source.kind.prefix(1).uppercased() + source.kind.dropFirst()
            if source.kind != "temperature", source.kind != "fuel economy" {
                let ratio = unit.fromBase(source.toBase(1))
                caption += " · 1 \(source.symbol) = \(shownNumber(ratio)) \(unit.symbol)"
            }
            results.append(InlineResult(display: "\(shownNumber(amount)) \(source.symbol) = \(shownNumber(value)) \(unit.symbol)",
                                        copyText: format(value), caption: caption, symbol: symbolForKind(source.kind)))
        }
        return results
    }

    private static func isPound(_ text: String) -> Bool { ["pound", "pounds", "quid"].contains(text) }

    /// "k", "m", "bn" … written between the number and a currency: "2m eur" is two million euros.
    private static func magnitude(_ text: String) -> (Double, String)? {
        let scales: [(String, Double)] = [("thousand", 1e3), ("million", 1e6), ("billion", 1e9), ("mil", 1e6), ("bn", 1e9), ("mm", 1e6), ("k", 1e3), ("m", 1e6), ("b", 1e9)]
        for (word, scale) in scales where text.hasPrefix(word + " ") { return (scale, String(text.dropFirst(word.count + 1)).trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func symbolForKind(_ kind: String) -> String {
        switch kind {
        case "length": "ruler.fill"
        case "mass": "scalemass.fill"
        case "volume": "drop.fill"
        case "area": "square.dashed"
        case "temperature": "thermometer.medium"
        case "time": "hourglass"
        case "speed": "speedometer"
        case "data": "externaldrive.fill"
        case "energy": "bolt.fill"
        case "power": "bolt.circle.fill"
        case "pressure": "gauge.with.dots.needle.33percent"
        case "angle": "angle"
        case "frequency": "waveform"
        case "fuel economy": "fuelpump.fill"
        case "force": "arrow.right.circle.fill"
        default: "arrow.left.arrow.right.circle.fill"
        }
    }

    /// "1,000", "2.5", "1/2".
    private static func number(_ text: String) -> Double? {
        let clean = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        if clean.contains("/") {
            let parts = clean.split(separator: "/")
            guard parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b != 0 else { return nil }
            return a / b
        }
        return Double(clean)
    }

    // MARK: Number formatting

    /// For copying: up to 10 significant digits, no grouping.
    public static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.10g", value)
    }

    /// For answers: up to 10 significant digits with thousands separators; huge and tiny values use exponents.
    public static func display(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-9 {
            let text = String(format: "%.10g", value)
            return text.replacingOccurrences(of: "e+0", with: "e").replacingOccurrences(of: "e+", with: "e").replacingOccurrences(of: "e-0", with: "e-")
        }
        let rounded = Double(String(format: "%.10g", value)) ?? value
        return answerFormatter.string(from: NSNumber(value: rounded)) ?? format(value)
    }

    private static let answerFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.maximumFractionDigits = 10
        return f
    }()

    private static let grouped: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.maximumFractionDigits = 12
        return f
    }()

    /// For showing: 7 significant digits with thousands separators; very large or small values use exponents.
    static func shownNumber(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-6 { return String(format: "%.6g", value).replacingOccurrences(of: "e+", with: "e") }
        let rounded = Double(String(format: "%.7g", value)) ?? value
        return grouped.string(from: NSNumber(value: rounded)) ?? format(value)
    }

    private static func rateText(_ rate: Double) -> String {
        shownNumber(Double(String(format: "%.5g", rate)) ?? rate)
    }

    /// An amount of money: the usual number of decimals for the currency, more when the value is tiny.
    private static func money(_ value: Double, _ code: String) -> (display: String, plain: String) {
        var digits = Currency.fractionDigits(code)
        if abs(value) > 0, abs(value) < 0.01 { digits = 4 }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        let display = f.string(from: NSNumber(value: value)) ?? String(format: "%.\(digits)f", value)
        return (display, String(format: "%.\(digits)f", value))
    }
}

/// A small recursive-descent calculator. It replaces NSExpression, which raises
/// an uncatchable Objective-C exception (and would crash the launcher) on input
/// like "2++3" or "10 % 3".
struct MathParser {
    private let chars: [Character]
    private var index = 0
    private(set) var sawBinaryOperator = false

    init(_ chars: [Character]) { self.chars = chars }

    mutating func parse() -> Double? {
        guard !chars.isEmpty, let value = expression(), index == chars.count else { return nil }
        return value
    }

    private var current: Character? { index < chars.count ? chars[index] : nil }

    private mutating func expression() -> Double? {
        guard var value = term() else { return nil }
        while let c = current, c == "+" || c == "-" {
            index += 1
            sawBinaryOperator = true
            guard let rhs = term() else { return nil }
            value = c == "+" ? value + rhs : value - rhs
        }
        return value
    }

    private mutating func term() -> Double? {
        guard var value = unary() else { return nil }
        while let c = current, c == "*" || c == "/" || c == "%" {
            index += 1
            sawBinaryOperator = true
            guard let rhs = unary() else { return nil }
            switch c {
            case "*": value *= rhs
            case "/": guard rhs != 0 else { return nil }; value /= rhs
            default: guard rhs != 0 else { return nil }; value = value.truncatingRemainder(dividingBy: rhs)
            }
        }
        return value
    }

    private mutating func unary() -> Double? {
        if current == "-" { index += 1; return unary().map { -$0 } }
        if current == "+" { index += 1; return unary() }
        return power()
    }

    private mutating func power() -> Double? {
        guard let base = primary() else { return nil }
        if current == "^" {
            index += 1
            sawBinaryOperator = true
            guard let exponent = unary() else { return nil }
            return pow(base, exponent)
        }
        return base
    }

    private mutating func primary() -> Double? {
        if current == "(" {
            index += 1
            guard let value = expression(), current == ")" else { return nil }
            index += 1
            return value
        }
        let start = index
        while let c = current, c.isNumber || c == "." { index += 1 }
        guard index > start else { return nil }
        return Double(String(chars[start..<index]))
    }
}
