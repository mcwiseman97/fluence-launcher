import Foundation

/// The calculator's "say it in words" layer: percentage questions, tips and splitting a bill, number bases,
/// scientific notation, rounding, fractions and statistics on a list. Each pattern is anchored to the whole
/// input, so it only answers when the text really is that question.
enum MathPhrases {
    // MARK: Matching

    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }

    /// A number as typed: "$1,200.50", "-3", ".5".
    private static let N = #"(-?\$?\d[\d,]*(?:\.\d+)?|-?\$?\.\d+)"#
    private static let P = #"(-?\d+(?:\.\d+)?|-?\.\d+)"#

    private static func num(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: ""))
    }

    // MARK: Formatting

    private static func plain(_ value: Double) -> String { InlineMath.format(value) }
    private static func shown(_ value: Double) -> String { InlineMath.display(value) }

    /// Money-like amounts round to cents and drop a pointless ".00".
    private static func cents(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    private static func answer(_ value: Double, caption: String, symbol: String = "equal.circle.fill", rounded: Bool = false) -> InlineResult {
        let v = rounded ? cents(value) : value
        return InlineResult(display: "= \(shown(v))", copyText: plain(v), caption: caption, symbol: symbol)
    }

    private static func percentAnswer(_ value: Double, caption: String, signed: Bool = false) -> InlineResult {
        let v = Double(String(format: "%.8g", value)) ?? value
        let text = (signed && v > 0 ? "+" : "") + shown(v) + "%"
        return InlineResult(display: "= \(text)", copyText: plain(v) + "%", caption: caption, symbol: "percent")
    }

    private static func amount(_ text: String) -> String { shown(num(text) ?? 0) }

    // MARK: Entry

    static func evaluate(_ input: String, ans: Double?) -> [InlineResult] {
        let s = MathEngine.clean(input)
        guard !s.isEmpty, s.count <= MathEngine.maxLength else { return [] }
        // Lists keep their commas as separators, so they read the text before thousands separators are removed.
        let raw = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let handlers: [(String, Double?) -> [InlineResult]] = [percentage, tip, bases, scientific, rounding, { _, ans in statistics(raw, ans) }, fraction, asPercent]
        for handler in handlers {
            let results = handler(s, ans)
            if !results.isEmpty { return results }
        }
        return []
    }

    // MARK: Percentages

    private static func percentage(_ s: String, _ ans: Double?) -> [InlineResult] {
        // 15% off 80
        if let m = match("^\(P) ?% (?:off|discount(?: off| on)?) (?:of )?\(N)$", s), let p = num(m[1]), let price = num(m[2]) {
            let saved = price * p / 100
            return [answer(price - saved, caption: "\(amount(m[2])) − \(shown(p))% · you save \(shown(cents(saved)))", rounded: true),
                    answer(saved, caption: "Amount saved", symbol: "tag.fill", rounded: true)]
        }
        // add 10% to 50, 50 plus 10% is handled by the engine
        if let m = match("^(?:add|plus|increase) \(P) ?% (?:to|on) \(N)$", s) ?? match("^\(P) ?% (?:tax|vat|markup|on top|more|increase) (?:on|of|to) \(N)$", s),
           let p = num(m[1]), let base = num(m[2]) {
            return [answer(base * (1 + p / 100), caption: "\(amount(m[2])) + \(shown(p))% · adds \(shown(cents(base * p / 100)))", rounded: true),
                    answer(base * p / 100, caption: "The \(shown(p))% itself", symbol: "plus.circle.fill", rounded: true)]
        }
        // subtract 10% from 50
        if let m = match("^(?:subtract|minus|take|remove|reduce) \(P) ?% (?:from|off|of) \(N)$", s), let p = num(m[1]), let base = num(m[2]) {
            return [answer(base * (1 - p / 100), caption: "\(amount(m[2])) − \(shown(p))% · takes off \(shown(cents(base * p / 100)))", rounded: true)]
        }
        // increase 50 by 10% / decrease 50 by 10%
        if let m = match("^(increase|raise|decrease|reduce|lower|discount) \(N) by \(P) ?%$", s), let base = num(m[2]), let p = num(m[3]) {
            let up = ["increase", "raise"].contains(m[1])
            return [answer(base * (1 + (up ? p : -p) / 100), caption: "\(amount(m[2])) \(up ? "+" : "−") \(shown(p))%", rounded: true)]
        }
        // 20 is what % of 80 · what % is 20 of 80 · 20 as a % of 80 · 3 out of 4 as a percent
        let ratio = [
            "^\(N) (?:is|as) (?:what|a) ?(?:percent(?:age)?|%) of \(N)$",
            "^\(N) as (?:a )?(?:percent(?:age)?|%) of \(N)$",
            "^(?:what )?(?:percent(?:age)?|%) is \(N) of \(N)$",
            "^(?:what )?(?:percent(?:age)?|%) of \(N) is \(N)$",
            "^\(N) out of \(N)(?: as| in| to)?(?: a)?(?: ?percent(?:age)?| ?%)?$",
        ]
        for (index, pattern) in ratio.enumerated() {
            guard let m = match(pattern, s), var a = num(m[1]), var b = num(m[2]) else { continue }
            if index == 3 { (a, b) = (b, a) }
            guard b != 0 else { return [] }
            return [percentAnswer(a / b * 100, caption: "\(shown(a)) is \(shown(a / b * 100))% of \(shown(b))")]
        }
        // 20 is 25% of what
        if let m = match("^\(N) is \(P) ?% of what$", s), let part = num(m[1]), let p = num(m[2]), p != 0 {
            return [answer(part / (p / 100), caption: "\(shown(part)) is \(shown(p))% of this", rounded: false)]
        }
        // percent change from 50 to 75 · % change 50 to 75 · from 50 to 75 percent change
        let change = [
            "^(?:percent(?:age)?|%) (?:change|increase|decrease) (?:from |between )?\(N) (?:to|and|->|→) \(N)$",
            "^(?:from )?\(N) (?:to|->|→) \(N) (?:percent(?:age)? |% )(?:change|increase|decrease)$",
            "^(?:percent(?:age)?|%) (?:change|increase|decrease) (?:from )?\(N) (?:to|->|→) \(N)$",
        ]
        for pattern in change {
            guard let m = match(pattern, s), let a = num(m[1]), let b = num(m[2]) else { continue }
            guard a != 0 else { return [] }
            let delta = (b - a) / abs(a) * 100
            let word = delta > 0 ? "Increase" : delta < 0 ? "Decrease" : "No change"
            return [percentAnswer(delta, caption: "\(word) from \(shown(a)) to \(shown(b))", signed: true)]
        }
        // percent difference between 50 and 75 (symmetric: relative to the average)
        if let m = match("^(?:percent(?:age)?|%) difference (?:between |of )?\(N) (?:and|to|vs\\.?|&) \(N)$", s), let a = num(m[1]), let b = num(m[2]) {
            let average = (abs(a) + abs(b)) / 2
            guard average != 0 else { return [] }
            return [percentAnswer(abs(a - b) / average * 100, caption: "Difference between \(shown(a)) and \(shown(b)), relative to their average")]
        }
        return []
    }

    // MARK: Tip and split

    private static let splitTail = #"(?: (?:split|divided?|shared?|between|among|for) (\d+)(?: ways| people| persons| friends| ppl)?)?"#

    private static func tip(_ s: String, _ ans: Double?) -> [InlineResult] {
        var bill: Double?, rate: Double?, people = 1, defaulted = false
        if let m = match("^tip (?:of |on |for |calculator )?\(N)(?: (?:at |@ )?\(P) ?%)?\(splitTail)$", s) {
            bill = num(m[1]); rate = num(m[2]); people = Int(m[3]) ?? 1
        } else if let m = match("^tip \(P) ?% (?:on|of|for) \(N)\(splitTail)$", s) {
            rate = num(m[1]); bill = num(m[2]); people = Int(m[3]) ?? 1
        } else if let m = match("^\(P) ?% tip (?:on|of|for) \(N)\(splitTail)$", s) {
            rate = num(m[1]); bill = num(m[2]); people = Int(m[3]) ?? 1
        } else if let m = match("^(?:split|divide) (?:the )?(?:bill |check |tab )?(?:of )?\(N) (?:between |among |by |into |for )?(\\d+)(?: ways| people| persons| ppl)?(?: with (?:a )?\(P) ?% tip)?$", s) {
            bill = num(m[1]); people = Int(m[2]) ?? 1; rate = num(m[3]); if rate == nil { rate = 0; defaulted = true }
        } else if let m = match("^\(N) (?:split|divided?|shared?) (\\d+)(?: ways| people| persons| ppl)?$", s) {
            bill = num(m[1]); people = Int(m[2]) ?? 1; rate = 0; defaulted = true
        } else { return [] }
        guard let bill, bill > 0, bill < 1e12, (1...1000).contains(people) else { return [] }
        let n = Double(people)

        // "tip 85" with no percentage: the usual three.
        guard let rate else {
            return [18.0, 15, 20].map { r in
                let t = cents(bill * r / 100)
                return InlineResult(display: "\(shown(r))% tip = \(shown(t))", copyText: plain(t),
                                    caption: "Bill \(shown(bill)) + tip = \(shown(cents(bill + t)))", symbol: "dollarsign.circle.fill")
            }
        }
        guard rate >= 0, rate <= 1000 else { return [] }
        let tipAmount = cents(bill * rate / 100)
        let total = cents(bill + tipAmount)
        var rows: [InlineResult] = []
        let perPerson = people > 1 ? (total / n * 100).rounded(.up) / 100 : total
        if people > 1 {
            rows.append(InlineResult(display: "= \(shown(perPerson)) each", copyText: plain(perPerson),
                                     caption: "\(shown(total)) split \(people) ways" + (defaulted ? "" : " · \(shown(rate))% tip, rounded up to the cent"),
                                     symbol: "person.2.fill"))
        }
        if !defaulted || people == 1 {
            rows.append(InlineResult(display: "Total \(shown(total))", copyText: plain(total),
                                     caption: "Bill \(shown(bill)) + \(shown(rate))% tip (\(shown(tipAmount)))", symbol: "dollarsign.circle.fill"))
            rows.append(InlineResult(display: "Tip \(shown(tipAmount))", copyText: plain(tipAmount),
                                     caption: "\(shown(rate))% of \(shown(bill))", symbol: "plus.circle.fill"))
        }
        return rows
    }

    // MARK: Number bases

    private struct Base {
        let radix: Int
        let name: String
        let prefix: String
    }

    private static func base(named word: String) -> Base? {
        switch word {
        case "hex", "hexadecimal": return Base(radix: 16, name: "Hexadecimal", prefix: "0x")
        case "bin", "binary": return Base(radix: 2, name: "Binary", prefix: "0b")
        case "oct", "octal": return Base(radix: 8, name: "Octal", prefix: "0o")
        case "dec", "decimal": return Base(radix: 10, name: "Decimal", prefix: "")
        default:
            guard word.hasPrefix("base"), let r = Int(word.dropFirst(4).trimmingCharacters(in: .whitespaces)), (2...36).contains(r) else { return nil }
            return Base(radix: r, name: "Base \(r)", prefix: "")
        }
    }

    private static let baseWord = #"(hex|hexadecimal|binary|bin|octal|oct|decimal|dec|base ?\d{1,2})"#

    private static func rows(for value: Int64, target: Base) -> [InlineResult] {
        func render(_ b: Base) -> InlineResult {
            let negative = value < 0
            let digits = String(value.magnitude, radix: b.radix, uppercase: true)
            var shownDigits = digits
            if b.radix == 2 || b.radix == 16 {
                let group = b.radix == 2 ? 4 : 2
                let pad = (group - digits.count % group) % group
                let padded = String(repeating: "0", count: b.radix == 2 ? pad : 0) + digits
                shownDigits = stride(from: 0, to: padded.count, by: group).map { i in
                    let start = padded.index(padded.startIndex, offsetBy: i)
                    return String(padded[start..<padded.index(start, offsetBy: min(group, padded.count - i))])
                }.joined(separator: " ")
                if b.radix == 16 { shownDigits = digits }
            }
            let sign = negative ? "-" : ""
            return InlineResult(display: "\(sign)\(b.prefix)\(shownDigits)", copyText: "\(sign)\(b.prefix)\(digits)",
                                caption: "\(b.name) · \(value)", symbol: "number.circle.fill")
        }
        var rows = [render(target)]
        let others = [Base(radix: 10, name: "Decimal", prefix: ""), Base(radix: 16, name: "Hexadecimal", prefix: "0x"),
                      Base(radix: 2, name: "Binary", prefix: "0b"), Base(radix: 8, name: "Octal", prefix: "0o")].filter { $0.radix != target.radix }
        rows += others.prefix(3).map(render)
        return rows
    }

    static func baseRows(for value: Double) -> [InlineResult] {
        guard value == value.rounded(), abs(value) < 9e18 else { return [] }
        return Array(rows(for: Int64(value), target: Base(radix: 10, name: "Decimal", prefix: "")).dropFirst())
    }

    private static func bases(_ s: String, _ ans: Double?) -> [InlineResult] {
        let sep = #"(?:to|in|as|into|->|→)"#
        // 255 to hex · 0xff in binary · 2^8 - 1 in hex
        if let m = match("^(.+?) \(sep) \(baseWord)$", s), let target = base(named: m[2].replacingOccurrences(of: " ", with: "")) {
            // ff hex to decimal
            if let from = match("^([0-9a-f]+) \(baseWord)$", m[1]), let source = base(named: from[2].replacingOccurrences(of: " ", with: "")),
               let v = Int64(from[1], radix: source.radix) {
                return rows(for: v, target: target)
            }
            if !m[1].contains("e"), let v = MathEngine.value(m[1], ans: ans), v == v.rounded(), abs(v) < 9e18 {
                return rows(for: Int64(v), target: target)
            }
        }
        // hex ff to decimal
        if let m = match("^\(baseWord) ([0-9a-f]+) \(sep) \(baseWord)$", s),
           let source = base(named: m[1].replacingOccurrences(of: " ", with: "")), let target = base(named: m[3].replacingOccurrences(of: " ", with: "")),
           let v = Int64(m[2], radix: source.radix) {
            return rows(for: v, target: target)
        }
        // hex 255 · binary of 10
        if let m = match("^(hex|hexadecimal|binary|bin|octal|oct) (?:of )?(.+)$", s), let target = base(named: m[1]),
           !m[2].contains("e"), let v = MathEngine.value(m[2], ans: ans), v == v.rounded(), abs(v) < 9e18 {
            return rows(for: Int64(v), target: target)
        }
        return []
    }

    // MARK: Scientific notation

    private static func superscript(_ n: Int) -> String {
        let map: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻"]
        return String(String(n).map { map[$0] ?? $0 })
    }

    /// Mantissa and exponent: 12345 → ("1.2345", 4).
    private static func scientificParts(_ value: Double, engineering: Bool) -> (String, Int)? {
        guard value != 0, value.isFinite else { return nil }
        let parts = String(format: "%.9e", value).components(separatedBy: "e")
        guard parts.count == 2, var exponent = Int(parts[1]), var mantissa = Double(parts[0]) else { return nil }
        if engineering {
            let shift = ((exponent % 3) + 3) % 3
            mantissa *= pow(10, Double(shift))
            exponent -= shift
        }
        var text = String(format: "%.9f", mantissa)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return (text, exponent)
    }

    private static func scientific(_ s: String, _ ans: Double?) -> [InlineResult] {
        let sep = #"(?:to|in|as|into|->|→)"#
        if let m = match("^(.+?) \(sep) (?:scientific(?: notation)?|sci|exponent(?:ial)?|engineering|eng)$", s),
           let v = MathEngine.value(m[1], ans: ans), let sci = scientificParts(v, engineering: false), let eng = scientificParts(v, engineering: true) {
            var rows = [InlineResult(display: "\(sci.0) × 10\(superscript(sci.1))", copyText: "\(sci.0)e\(sci.1)",
                                     caption: "Scientific notation · \(shown(v))", symbol: "textformat.superscript"),
                        InlineResult(display: "\(eng.0) × 10\(superscript(eng.1))", copyText: "\(eng.0)e\(eng.1)",
                                     caption: "Engineering notation", symbol: "textformat.superscript")]
            if eng.1 == sci.1 { rows.removeLast() }
            return rows
        }
        // 1.5e6 to decimal · 6.02e23 in standard form
        if let m = match("^(.+?) \(sep) (?:decimal|standard form|standard|plain|normal|a number|number)$", s), m[1].range(of: #"\de[+-]?\d"#, options: .regularExpression) != nil,
           let v = MathEngine.value(m[1], ans: ans), let text = expanded(v) {
            return [InlineResult(display: text, copyText: text.replacingOccurrences(of: ",", with: ""), caption: "Written out in full", symbol: "textformat.123")]
        }
        return []
    }

    /// 1.5e6 → "1,500,000", 2.5e-4 → "0.00025".
    private static func expanded(_ v: Double) -> String? {
        guard let decimal = Decimal(string: String(format: "%.10g", v)) else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 20
        return formatter.string(from: decimal as NSDecimalNumber)
    }

    // MARK: Rounding

    private static func rounding(_ s: String, _ ans: Double?) -> [InlineResult] {
        let places = #"(\d{1,2}) (?:decimals?|decimal places?|places?|dp|d\.p\.|digits?)"#
        var value: Double?, digits: Int?, nearest: Double?
        if let m = match("^round (?:up|down) (.+)$", s), let v = MathEngine.value(m[1], ans: ans) {
            let up = s.hasPrefix("round up")
            let r = up ? ceil(v) : floor(v)
            return [answer(r, caption: "\(shown(v)) rounded \(up ? "up" : "down")")]
        }
        if let m = match("^round (.+?) to (?:the )?nearest \(P)$", s) ?? match("^(.+?) rounded to (?:the )?nearest \(P)$", s) {
            value = MathEngine.value(m[1], ans: ans); nearest = num(m[2])
        } else if let m = match("^round (.+?) to \(places)$", s) ?? match("^(.+?) rounded to \(places)$", s) {
            value = MathEngine.value(m[1], ans: ans); digits = Int(m[2])
        } else if let m = match("^round to \(places) (.+)$", s) {
            digits = Int(m[1]); value = MathEngine.value(m[2], ans: ans)
        } else { return [] }
        guard let value else { return [] }
        if let digits, digits <= 12 {
            let scale = pow(10, Double(digits))
            let r = (value * scale).rounded() / scale
            let text = String(format: "%.\(digits)f", r)
            return [InlineResult(display: "= \(text)", copyText: text, caption: "\(shown(value)) to \(digits) decimal place\(digits == 1 ? "" : "s")", symbol: "equal.circle.fill")]
        }
        if let nearest, nearest > 0 {
            return [answer((value / nearest).rounded() * nearest, caption: "\(shown(value)) to the nearest \(shown(nearest))")]
        }
        return []
    }

    // MARK: Lists

    /// Numbers separated by spaces, commas, semicolons or "and"; nil when anything else is in the way.
    private static func list(_ text: String) -> [Double]? {
        var t = text.replacingOccurrences(of: " and ", with: " ").replacingOccurrences(of: "&", with: " ").replacingOccurrences(of: ";", with: " ")
        let chunks = t.split(separator: " ").map(String.init)
        // "1,000 2,500" is a list of two thousands; "100,200,300" is a comma list of three.
        if chunks.count > 1, chunks.allSatisfy({ $0.range(of: #"^\d{1,3}(?:,\d{3})*$"#, options: .regularExpression) != nil }) {
            t = chunks.map { $0.replacingOccurrences(of: ",", with: "") }.joined(separator: " ")
        } else {
            t = t.replacingOccurrences(of: ",", with: " ")
        }
        var values: [Double] = []
        for chunk in t.split(separator: " ") {
            guard let v = Double(chunk.replacingOccurrences(of: "$", with: "")), v.isFinite else { return nil }
            values.append(v)
        }
        return values.isEmpty || values.count > 500 ? nil : values
    }

    private static func statistics(_ s: String, _ ans: Double?) -> [InlineResult] {
        guard let m = match(#"^(sum|total|add|avg|average|mean|median|mode|min|minimum|max|maximum|product|range|count|stdev|std ?dev|stddev|stats|statistics)(?: of)?[ :]+(.+)$"#, s),
              let values = list(m[2]), values.count > 1 || m[1] == "count" else { return [] }
        let sum = values.reduce(0, +)
        let count = Double(values.count)
        struct Stat { let key: String; let label: String; let value: Double?; let symbol: String }
        let all: [Stat] = [
            Stat(key: "sum", label: "Sum", value: sum, symbol: "sum"),
            Stat(key: "avg", label: "Average", value: sum / count, symbol: "chart.bar.fill"),
            Stat(key: "median", label: "Median", value: MathEngine.median(values), symbol: "chart.bar.fill"),
            Stat(key: "min", label: "Smallest", value: values.min(), symbol: "arrow.down.circle.fill"),
            Stat(key: "max", label: "Largest", value: values.max(), symbol: "arrow.up.circle.fill"),
            Stat(key: "count", label: "Count", value: count, symbol: "number.circle.fill"),
            Stat(key: "range", label: "Range", value: (values.max() ?? 0) - (values.min() ?? 0), symbol: "arrow.left.and.right.circle.fill"),
            Stat(key: "product", label: "Product", value: values.reduce(1, *), symbol: "multiply.circle.fill"),
            Stat(key: "mode", label: "Mode", value: MathEngine.mode(values), symbol: "chart.bar.fill"),
            Stat(key: "stdev", label: "Standard deviation", value: MathEngine.standardDeviation(values), symbol: "chart.bar.fill"),
        ]
        let key: String
        switch m[1] {
        case "sum", "total", "add": key = "sum"
        case "avg", "average", "mean": key = "avg"
        case "min", "minimum": key = "min"
        case "max", "maximum": key = "max"
        case "stdev", "std dev", "stddev": key = "stdev"
        case "stats", "statistics": key = "sum"
        default: key = m[1]
        }
        guard let first = all.first(where: { $0.key == key }), first.value != nil else { return [] }
        let described = values.count <= 8 ? values.map(shown).joined(separator: ", ") : "\(values.count) numbers"
        let companions = key == "sum" ? ["avg", "median", "min", "max", "count"] : ["sum", "avg", "median", "min", "max"]
        let ordered = [first] + companions.compactMap { k in all.first { $0.key == k && $0.key != key } }
        return ordered.compactMap { stat in
            guard let value = stat.value, value.isFinite else { return nil }
            return InlineResult(display: stat.key == first.key ? "= \(shown(value))" : "\(stat.label) \(shown(value))",
                                copyText: plain(value), caption: stat.key == first.key ? "\(stat.label) of \(described)" : stat.label,
                                symbol: stat.symbol)
        }
    }

    // MARK: Fractions and percent forms

    private static func fraction(_ s: String, _ ans: Double?) -> [InlineResult] {
        guard let m = match("^(.+?) (?:as|to|in|into) (?:a )?fraction$", s), let v = MathEngine.value(m[1], ans: ans), v.isFinite, abs(v) < 1e9 else { return [] }
        let typedDecimals = m[1].range(of: #"^-?\d*\.(\d+)$"#, options: .regularExpression).map { String(m[1][$0]).split(separator: ".").last?.count ?? 0 }
        let tolerance = typedDecimals.map { max(1e-9, 0.5 * pow(10, -Double(min($0, 9)))) } ?? 1e-9
        let magnitude = abs(v)
        for denominator in 1...10_000 {
            let numerator = (magnitude * Double(denominator)).rounded()
            guard abs(magnitude - numerator / Double(denominator)) < tolerance else { continue }
            let n = Int(numerator), sign = v < 0 ? "-" : ""
            if denominator == 1 { return [InlineResult(display: "\(sign)\(n)", copyText: "\(sign)\(n)", caption: "Whole number", symbol: "divide.circle.fill")] }
            var caption = "\(shown(v)) as a fraction"
            if n > denominator { caption += " · \(sign)\(n / denominator) \(n % denominator)/\(denominator)" }
            return [InlineResult(display: "= \(sign)\(n)/\(denominator)", copyText: "\(sign)\(n)/\(denominator)", caption: caption, symbol: "divide.circle.fill")]
        }
        return []
    }

    /// 0.25 as a percent · 3/8 in percent
    private static func asPercent(_ s: String, _ ans: Double?) -> [InlineResult] {
        guard let m = match("^(.+?) (?:as|to|in|into) (?:a )?(?:percent(?:age)?|%)$", s), let v = MathEngine.value(m[1], ans: ans), v.isFinite else { return [] }
        return [percentAnswer(v * 100, caption: "\(shown(v)) as a percentage")]
    }
}
