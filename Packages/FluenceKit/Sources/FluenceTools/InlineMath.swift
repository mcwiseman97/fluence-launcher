import Foundation

public struct InlineResult: Hashable, Sendable {
    /// What the row shows, e.g. "= 42" or "5 km = 3.107 mi".
    public var display: String
    /// What Return copies.
    public var copyText: String
    public var caption: String
}

/// Calculator and unit/currency converter behind the main search field. It
/// answers only when the text clearly is a calculation or a conversion.
public enum InlineMath {
    public static func evaluate(_ text: String) -> InlineResult? {
        let input = text.trimmingCharacters(in: .whitespaces)
        guard !input.isEmpty else { return nil }
        return convert(input) ?? percentOf(input) ?? arithmetic(input)
    }

    // MARK: Arithmetic

    static func arithmetic(_ input: String) -> InlineResult? {
        var text = input.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: "")
        text = text.replacingOccurrences(of: #"(?<=[\d)\s])x(?=[\d(\s])"#, with: "*", options: .regularExpression)
        var parser = MathParser(Array(text.filter { !$0.isWhitespace }))
        guard let value = parser.parse(), parser.sawBinaryOperator, value.isFinite else { return nil }
        let formatted = format(value)
        return InlineResult(display: "= \(formatted)", copyText: formatted, caption: input)
    }

    // MARK: Percent

    private static func percentOf(_ input: String) -> InlineResult? {
        let pattern = #"^(-?\d+(?:\.\d+)?)\s*%\s*of\s*(-?[\d,]+(?:\.\d+)?)$"#
        guard let m = input.lowercased().firstMatch(of: try! Regex(pattern)),
              let p = Double(m.output[1].substring ?? ""), let base = Double((m.output[2].substring ?? "").replacingOccurrences(of: ",", with: ""))
        else { return nil }
        let formatted = format(p / 100 * base)
        return InlineResult(display: "= \(formatted)", copyText: formatted, caption: "\(format(p))% of \(format(base))")
    }

    // MARK: Conversion

    private static func convert(_ input: String) -> InlineResult? {
        let pattern = #"^(-?\d+(?:[.,]\d+)*)\s*([a-z°µ/ ]+?)\s+(?:to|in|as|into)\s+([a-z°µ/ ]+)$"#
        guard let m = input.lowercased().firstMatch(of: try! Regex(pattern)),
              let amount = Double((m.output[1].substring ?? "").replacingOccurrences(of: ",", with: "")),
              let from = (m.output[2].substring).map({ $0.trimmingCharacters(in: .whitespaces) }),
              let to = (m.output[3].substring).map({ $0.trimmingCharacters(in: .whitespaces) })
        else { return nil }

        if let a = Currency.rate(from), let b = Currency.rate(to) {
            let value = amount / a * b
            let text = String(format: "%.2f", value)
            return InlineResult(display: "\(format(amount)) \(from.uppercased()) = \(text) \(to.uppercased())",
                                copyText: text, caption: "Offline rates, \(Currency.asOf) — placeholders, not live")
        }
        guard let source = Units.lookup(from), let target = Units.lookup(to), source.kind == target.kind else { return nil }
        let base = source.toBase(amount)
        let value = target.fromBase(base)
        let text = format(value)
        return InlineResult(display: "\(format(amount)) \(source.symbol) = \(text) \(target.symbol)", copyText: text, caption: source.kind)
    }

    public static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        let s = String(format: "%.10g", value)
        return s.contains("e") ? s : s
    }
}

struct Unit_: Sendable {
    let symbol: String
    let kind: String
    let toBase: @Sendable (Double) -> Double
    let fromBase: @Sendable (Double) -> Double
}

enum Units {
    private static func linear(_ symbol: String, _ kind: String, _ factor: Double) -> Unit_ {
        Unit_(symbol: symbol, kind: kind, toBase: { $0 * factor }, fromBase: { $0 / factor })
    }

    static let table: [String: Unit_] = {
        var t: [String: Unit_] = [:]
        func add(_ names: [String], _ u: Unit_) { for n in names { t[n] = u } }
        // length (metres)
        add(["m", "meter", "meters", "metre", "metres"], linear("m", "length", 1))
        add(["km", "kilometer", "kilometers", "kilometre", "kilometres"], linear("km", "length", 1000))
        add(["cm", "centimeter", "centimeters"], linear("cm", "length", 0.01))
        add(["mm", "millimeter", "millimeters"], linear("mm", "length", 0.001))
        add(["mi", "mile", "miles"], linear("mi", "length", 1609.344))
        add(["ft", "foot", "feet"], linear("ft", "length", 0.3048))
        add(["in", "inch", "inches"], linear("in", "length", 0.0254))
        add(["yd", "yard", "yards"], linear("yd", "length", 0.9144))
        // mass (grams)
        add(["g", "gram", "grams"], linear("g", "mass", 1))
        add(["kg", "kilogram", "kilograms", "kilo", "kilos"], linear("kg", "mass", 1000))
        add(["mg", "milligram", "milligrams"], linear("mg", "mass", 0.001))
        add(["lb", "lbs", "pound", "pounds"], linear("lb", "mass", 453.59237))
        add(["oz", "ounce", "ounces"], linear("oz", "mass", 28.349523125))
        // volume (litres)
        add(["l", "liter", "liters", "litre", "litres"], linear("L", "volume", 1))
        add(["ml", "milliliter", "milliliters"], linear("mL", "volume", 0.001))
        add(["gal", "gallon", "gallons"], linear("gal", "volume", 3.785411784))
        add(["cup", "cups"], linear("cup", "volume", 0.2365882365))
        add(["floz", "fl oz"], linear("fl oz", "volume", 0.0295735295625))
        // data (bytes)
        add(["b", "byte", "bytes"], linear("B", "data", 1))
        add(["kb", "kilobyte", "kilobytes"], linear("KB", "data", 1000))
        add(["mb", "megabyte", "megabytes"], linear("MB", "data", 1_000_000))
        add(["gb", "gigabyte", "gigabytes"], linear("GB", "data", 1_000_000_000))
        add(["tb", "terabyte", "terabytes"], linear("TB", "data", 1_000_000_000_000))
        // time (seconds)
        add(["s", "sec", "secs", "second", "seconds"], linear("s", "time", 1))
        add(["min", "mins", "minute", "minutes"], linear("min", "time", 60))
        add(["h", "hr", "hrs", "hour", "hours"], linear("h", "time", 3600))
        add(["d", "day", "days"], linear("d", "time", 86400))
        add(["wk", "week", "weeks"], linear("wk", "time", 604_800))
        // speed (m/s)
        add(["mph"], linear("mph", "speed", 0.44704))
        add(["kph", "km/h", "kmh"], linear("km/h", "speed", 1000.0 / 3600))
        add(["m/s", "mps"], linear("m/s", "speed", 1))
        // temperature (kelvin)
        add(["c", "°c", "celsius"], Unit_(symbol: "°C", kind: "temperature", toBase: { $0 + 273.15 }, fromBase: { $0 - 273.15 }))
        add(["f", "°f", "fahrenheit"], Unit_(symbol: "°F", kind: "temperature", toBase: { ($0 - 32) * 5 / 9 + 273.15 }, fromBase: { ($0 - 273.15) * 9 / 5 + 32 }))
        add(["k", "kelvin"], Unit_(symbol: "K", kind: "temperature", toBase: { $0 }, fromBase: { $0 }))
        return t
    }()

    static func lookup(_ name: String) -> Unit_? { table[name.lowercased()] }
}

/// Fixed, offline exchange rates (units per US dollar). They are placeholders:
/// the launcher makes no network requests, so they do not move.
public enum Currency {
    public static let asOf = "2026-10-01"
    static let perUSD: [String: Double] = [
        "usd": 1, "eur": 0.92, "gbp": 0.78, "jpy": 149.5, "cad": 1.36, "aud": 1.52, "chf": 0.88,
        "cny": 7.25, "inr": 83.2, "mxn": 17.1, "brl": 5.0, "krw": 1340, "sek": 10.7, "nzd": 1.65,
    ]
    public static func rate(_ code: String) -> Double? { perUSD[code.lowercased()] }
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
