import Foundation

/// The expression engine behind the launcher's calculator. It is a hand-written tokenizer and
/// recursive-descent parser: nothing is ever handed to NSExpression, a script engine or `eval`, and
/// any word it does not know makes the whole input "not math", so ordinary searches are left alone.
enum MathEngine {
    struct Outcome {
        var value: Double
        /// True when the input was a calculation rather than a bare number.
        var isCalculation: Bool
        /// An expression used a 0x, 0b or 0o literal.
        var usedRadix: Bool
        /// "24% of 243 is 58.32", set when a percentage was added to or taken off a value.
        var percentNote: String?
    }

    static let maxLength = 300
    private static let maxTokens = 400
    private static let maxDepth = 40

    /// Evaluates one expression. `ans` is the value the word "ans" stands for (the last answer copied).
    static func evaluate(_ text: String, ans: Double? = nil) -> Outcome? {
        let cleaned = clean(text)
        guard !cleaned.isEmpty, cleaned.count <= maxLength, let lexed = lex(cleaned), !lexed.tokens.isEmpty else { return nil }
        var parser = Parser(tokens: lexed.tokens, ans: ans)
        guard let value = parser.parse(), value.isFinite else { return nil }
        let bareConstant: Bool = {
            if lexed.tokens.count == 1, case .id(let name) = lexed.tokens[0] { return name == "pi" || name == "tau" }
            return false
        }()
        return Outcome(value: value, isCalculation: parser.compound || lexed.usedRadix || bareConstant,
                       usedRadix: lexed.usedRadix, percentNote: parser.percentNote)
    }

    /// Any number or expression, whether or not it is a calculation ("42", "0xff", "2^8").
    static func value(_ text: String, ans: Double? = nil) -> Double? { evaluate(text, ans: ans)?.value }

    // MARK: Cleaning

    private static let prefixes = ["what is ", "what's ", "whats ", "calculate ", "calc ", "compute ", "solve ", "evaluate ", "eval ", "math ", "="]

    /// Lowercases and turns the ways people write maths in words and symbols into plain expression text.
    static func clean(_ text: String) -> String {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for (from, to) in [("×", "*"), ("·", "*"), ("⋅", "*"), ("∙", "*"), ("÷", "/"), ("−", "-"), ("–", "-"), ("—", "-"),
                           ("**", "^"), ("√", " sqrt "), ("∛", " cbrt "), ("²", "^2"), ("³", "^3"), ("π", " pi "), ("τ", " tau ")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where s.hasPrefix(prefix) && s.count > prefix.count {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                stripped = true
            }
        }
        while let last = s.last, last == "=" || last == "?" || last == " " { s.removeLast() }
        s = s.replacingOccurrences(of: #"\$(?=\s*[\d.])"#, with: "", options: .regularExpression)
        let replacements: [(String, String)] = [
            (#"\bsquare root(?: of)?\b"#, "sqrt "),
            (#"\bcube root(?: of)?\b"#, "cbrt "),
            (#"^(\d+)(?:st|nd|rd|th) root of (.+)$"#, "root($2, $1)"),
            (#"^log base (\d+(?:\.\d+)?) of (.+)$"#, "log($2, $1)"),
            (#"^half of (.+)$"#, "($1)/2"),
            (#"\s+to the power of\s+"#, "^"),
            (#"\s+raised to(?: the power of)?\s+"#, "^"),
            (#"\s+to the (\d+)(?:st|nd|rd|th) power(?: of)?\b"#, "^$1"),
            (#"\b(\d+)\s+(?:choose|nck)\s+(\d+)\b"#, "comb($1, $2)"),
            (#"(\d)\s*(?:percent|per cent)\b"#, "$1%"),
        ]
        for (pattern, template) in replacements {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        // "1,000" and "2,500,000" are thousands separators; "max(2,100)" and "1, 2" are not.
        if let regex = try? NSRegularExpression(pattern: #"(?<![\d.,(])\d{1,3}(?:,\d{3})+(?![\d,])"#) {
            let range = NSRange(s.startIndex..., in: s)
            for match in regex.matches(in: s, range: range).reversed() {
                guard let r = Range(match.range, in: s) else { continue }
                s.replaceSubrange(r, with: s[r].replacingOccurrences(of: ",", with: ""))
            }
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Tokens

    enum Token: Equatable {
        case num(Double)
        case id(String)
        case op(Character)     // + - * / ^ and % for modulo
        case lp, rp, comma
        case pct               // postfix percent
        case bang              // postfix factorial
        case deg               // postfix degrees
        case radians           // postfix "rad": already radians
        case of                // "20% of 150"
    }

    private static func lex(_ chars: String) -> (tokens: [Token], usedRadix: Bool)? {
        let c = Array(chars)
        var tokens: [Token] = []
        var usedRadix = false
        var i = 0
        var skipBy = false

        func isValue(_ t: Token?) -> Bool {
            switch t {
            case .num, .rp, .pct, .bang, .deg, .radians: true
            default: false
            }
        }
        func nextNonSpace(_ from: Int) -> Character? {
            var j = from
            while j < c.count, c[j] == " " { j += 1 }
            return j < c.count ? c[j] : nil
        }
        func isHexDigit(_ ch: Character) -> Bool { ch.isASCII && ch.isHexDigit }

        while i < c.count {
            guard tokens.count <= maxTokens else { return nil }
            let ch = c[i]
            if ch == " " { i += 1; continue }

            // Numbers: decimals with exponents, 0x / 0b / 0o literals, and a "k" thousands suffix.
            if ch.isASCII && ch.isNumber || (ch == "." && i + 1 < c.count && c[i + 1].isASCII && c[i + 1].isNumber) {
                if ch == "0", i + 2 < c.count, "xbo".contains(c[i + 1]) {
                    let radix = c[i + 1] == "x" ? 16 : c[i + 1] == "b" ? 2 : 8
                    var j = i + 2
                    while j < c.count, isHexDigit(c[j]) || c[j] == "_" { j += 1 }
                    let digits = String(c[(i + 2)..<j]).replacingOccurrences(of: "_", with: "")
                    // A binary literal ends at its last 0 or 1: "0b101" is one, "0bad" is not.
                    if !digits.isEmpty, let v = Int64(digits, radix: radix) {
                        tokens.append(.num(Double(v)))
                        usedRadix = true
                        i = j
                        continue
                    }
                    if !digits.isEmpty { return nil }
                }
                var j = i
                while j < c.count, c[j].isASCII && c[j].isNumber || c[j] == "_" { j += 1 }
                if j < c.count, c[j] == ".", j + 1 < c.count, c[j + 1].isASCII && c[j + 1].isNumber {
                    j += 1
                    while j < c.count, c[j].isASCII && c[j].isNumber || c[j] == "_" { j += 1 }
                } else if j < c.count, c[j] == ".", j == i { return nil }
                // 1e6, 2.5e-3
                if j < c.count, c[j] == "e" {
                    var k = j + 1
                    if k < c.count, c[k] == "+" || c[k] == "-" { k += 1 }
                    if k < c.count, c[k].isASCII && c[k].isNumber {
                        while k < c.count, c[k].isASCII && c[k].isNumber { k += 1 }
                        j = k
                    }
                }
                guard var value = Double(String(c[i..<j]).replacingOccurrences(of: "_", with: "")) else { return nil }
                if j < c.count, c[j] == "k", !(j + 1 < c.count && (c[j + 1].isLetter || c[j + 1].isNumber)) { value *= 1000; j += 1 }
                tokens.append(.num(value))
                i = j
                continue
            }

            if ch.isLetter || ch == "_" {
                var j = i
                while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" { j += 1 }
                let word = String(c[i..<j])
                let previous = tokens.last
                // "2x3" is 2 × 3.
                if word.hasPrefix("x"), word.count > 1, isValue(previous), word.dropFirst().allSatisfy(\.isNumber) {
                    tokens.append(.op("*"))
                    i += 1
                    continue
                }
                i = j
                if skipBy, word == "by" { skipBy = false; continue }
                skipBy = false
                switch word {
                case "of":
                    if case .id = previous { continue }   // "sqrt of 16", "log of 100"
                    tokens.append(.of)
                case "plus": tokens.append(.op("+"))
                case "minus": tokens.append(.op("-"))
                case "times": tokens.append(.op("*"))
                case "over": tokens.append(.op("/"))
                case "mod", "modulo": tokens.append(.op("%"))
                case "divided": tokens.append(.op("/")); skipBy = true
                case "multiplied": tokens.append(.op("*")); skipBy = true
                case "x" where isValue(previous): tokens.append(.op("*"))
                case "squared" where isValue(previous): tokens += [.op("^"), .num(2)]
                case "cubed" where isValue(previous): tokens += [.op("^"), .num(3)]
                case "factorial" where isValue(previous): tokens.append(.bang)
                case "percent" where isValue(previous): tokens.append(.pct)
                case "deg", "degree", "degrees":
                    tokens.append(isValue(previous) && nextNonSpace(i) != "(" ? .deg : .id("deg"))
                case "rad", "radian", "radians":
                    tokens.append(isValue(previous) && nextNonSpace(i) != "(" ? .radians : .id("rad"))
                default: tokens.append(.id(word))
                }
                continue
            }

            switch ch {
            case "+", "-", "*", "/", "^": tokens.append(.op(ch))
            case "(": tokens.append(.lp)
            case ")": tokens.append(.rp)
            case ",": tokens.append(.comma)
            case "!": tokens.append(.bang)
            case "°": tokens.append(.deg)
            case "%":
                // "10 % 3" is a remainder; "24%", "20% of", "5% + 1" are percentages.
                var j = i + 1
                while j < c.count, c[j] == " " { j += 1 }
                var isPercent = true
                if j < c.count {
                    if c[j].isNumber || c[j] == "(" || c[j] == "." { isPercent = false }
                    else if c[j].isLetter {
                        var k = j
                        while k < c.count, c[k].isLetter { k += 1 }
                        isPercent = String(c[j..<k]) == "of"
                    }
                }
                tokens.append(isPercent && isValue(tokens.last) ? .pct : .op("%"))
            default: return nil
            }
            i += 1
        }
        return (tokens, usedRadix)
    }

    // MARK: Parser

    private struct Val {
        var v: Double
        /// A bare "24%": adding or subtracting it means "24% of the left side".
        var pct = false
    }

    private struct Parser {
        let tokens: [Token]
        let ans: Double?
        var index = 0
        var depth = 0
        var compound = false
        var percentNote: String?

        init(tokens: [Token], ans: Double?) { self.tokens = tokens; self.ans = ans }

        private var peek: Token? { index < tokens.count ? tokens[index] : nil }

        mutating func parse() -> Double? {
            guard let result = expression(), index == tokens.count else { return nil }
            return result.v
        }

        private mutating func expression() -> Val? {
            guard depth < MathEngine.maxDepth else { return nil }
            depth += 1
            defer { depth -= 1 }
            guard var lhs = term() else { return nil }
            while case .op(let c)? = peek, c == "+" || c == "-" {
                index += 1
                compound = true
                guard let rhs = term() else { return nil }
                var amount = rhs.v
                if rhs.pct {
                    amount = lhs.v * rhs.v
                    percentNote = "\(InlineMath.format(rhs.v * 100))% of \(InlineMath.format(lhs.v)) is \(InlineMath.format(amount))"
                }
                lhs = Val(v: c == "+" ? lhs.v + amount : lhs.v - amount)
            }
            return lhs
        }

        private func startsOperand(_ t: Token?) -> Bool {
            switch t {
            case .id, .lp: true
            default: false
            }
        }

        private mutating func term() -> Val? {
            guard var lhs = unary() else { return nil }
            while true {
                var multiply = false
                switch peek {
                case .op(let c)? where c == "*" || c == "/" || c == "%":
                    index += 1
                    guard let rhs = unary() else { return nil }
                    switch c {
                    case "*": lhs = Val(v: lhs.v * rhs.v)
                    case "/": guard rhs.v != 0 else { return nil }; lhs = Val(v: lhs.v / rhs.v)
                    default: guard rhs.v != 0 else { return nil }; lhs = Val(v: lhs.v.truncatingRemainder(dividingBy: rhs.v))
                    }
                    compound = true
                    continue
                case .of?:
                    index += 1
                    multiply = true
                    guard let rhs = unary() else { return nil }
                    lhs = Val(v: lhs.v * rhs.v)
                case .num? where index > 0 && tokens[index - 1] == .rp:
                    multiply = true
                    guard let rhs = unary() else { return nil }
                    lhs = Val(v: lhs.v * rhs.v)
                case let t where startsOperand(t):
                    multiply = true   // "2pi", "3(4+1)", "(1+2)(3+4)"
                    guard let rhs = unary() else { return nil }
                    lhs = Val(v: lhs.v * rhs.v)
                default:
                    break
                }
                if !multiply { break }
                compound = true
            }
            return lhs
        }

        private mutating func unary() -> Val? {
            if case .op("-")? = peek { index += 1; return unary().map { Val(v: -$0.v, pct: $0.pct) } }
            if case .op("+")? = peek { index += 1; return unary() }
            return power()
        }

        private mutating func power() -> Val? {
            guard let base = postfix() else { return nil }
            guard case .op("^")? = peek else { return base }
            index += 1
            compound = true
            guard let exponent = unary() else { return nil }
            let result = pow(base.v, exponent.v)
            return result.isFinite ? Val(v: result) : nil
        }

        private mutating func postfix() -> Val? {
            guard var value = primary() else { return nil }
            while true {
                switch peek {
                case .bang?:
                    index += 1
                    guard let f = MathEngine.factorial(value.v) else { return nil }
                    value = Val(v: f)
                    compound = true
                case .pct?:
                    index += 1
                    value = Val(v: value.v / 100, pct: true)
                case .deg?:
                    index += 1
                    value = Val(v: value.v * .pi / 180)
                    compound = true
                case .radians?:
                    index += 1
                    compound = true
                default:
                    return value
                }
            }
        }

        private mutating func primary() -> Val? {
            switch peek {
            case .num(let d)?:
                index += 1
                return Val(v: d)
            case .lp?:
                index += 1
                guard let inner = expression(), peek == .rp else { return nil }
                index += 1
                return Val(v: inner.v)
            case .id(let name)?:
                index += 1
                switch name {
                case "pi": return Val(v: .pi)
                case "tau": return Val(v: 2 * .pi)
                case "e": return Val(v: M_E)
                case "phi": return Val(v: (1 + 5.0.squareRoot()) / 2)
                case "ans", "last", "prev": return ans.map { Val(v: $0) }
                default: break
                }
                guard let function = MathEngine.functions[name] else { return nil }
                var args: [Double] = []
                if peek == .lp {
                    index += 1
                    guard depth < MathEngine.maxDepth else { return nil }
                    if peek == .rp { return nil }
                    while true {
                        depth += 1
                        let arg = expression()
                        depth -= 1
                        guard let arg else { return nil }
                        args.append(arg.v)
                        if peek == .comma { index += 1; continue }
                        guard peek == .rp else { return nil }
                        index += 1
                        break
                    }
                } else {
                    // "sqrt 16", "sin 30°": one argument without brackets.
                    guard let arg = unary() else { return nil }
                    args = [arg.v]
                }
                guard args.count >= function.min, args.count <= function.max, args.allSatisfy(\.isFinite),
                      let result = function.run(args), result.isFinite else { return nil }
                compound = true
                return Val(v: result)
            default:
                return nil
            }
        }
    }

    // MARK: Functions

    struct Function: Sendable {
        let min: Int
        let max: Int
        let run: @Sendable ([Double]) -> Double?
    }

    static func factorial(_ x: Double) -> Double? {
        guard x >= 0, x == x.rounded(), x <= 170 else { return nil }
        return x < 2 ? 1 : (2...Int(x)).reduce(1.0) { $0 * Double($1) }
    }

    private static func isInteger(_ x: Double) -> Bool { x == x.rounded() && abs(x) <= 1e15 }

    static func mean(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }

    static func median(_ xs: [Double]) -> Double {
        let sorted = xs.sorted(), n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : sorted[n / 2 - 1] / 2 + sorted[n / 2] / 2
    }

    /// Sample standard deviation (n − 1); nil for fewer than two values.
    static func standardDeviation(_ xs: [Double]) -> Double? {
        guard xs.count > 1 else { return nil }
        var mean = 0.0, squares = 0.0
        for (i, x) in xs.enumerated() {
            let delta = x - mean
            mean += delta / Double(i + 1)
            squares += delta * (x - mean)
        }
        return (squares / Double(xs.count - 1)).squareRoot()
    }

    /// The most frequent value (the smallest on a tie); nil when nothing repeats.
    static func mode(_ xs: [Double]) -> Double? {
        let counts = Dictionary(xs.map { ($0, 1) }, uniquingKeysWith: +)
        guard let largest = counts.values.max(), largest > 1 else { return nil }
        return counts.filter { $0.value == largest }.keys.min()
    }

    private static func combinations(_ n: Double, _ k: Double) -> Double? {
        guard isInteger(n), isInteger(k), n >= 0, k >= 0, k <= n, n <= 1000 else { return nil }
        let k = Swift.min(k, n - k)
        var result = 1.0
        if k >= 1 { for i in 1...Int(k) { result = result * (n - k + Double(i)) / Double(i) } }
        return result.rounded()
    }

    private static func fn(_ lo: Int, _ hi: Int, _ run: @escaping @Sendable ([Double]) -> Double?) -> Function { Function(min: lo, max: hi, run: run) }
    private static func one(_ run: @escaping @Sendable (Double) -> Double?) -> Function { Function(min: 1, max: 1) { run($0[0]) } }
    private static let many = 64

    static let functions: [String: Function] = {
        var f: [String: Function] = [
            "sqrt": one { $0 >= 0 ? $0.squareRoot() : nil },
            "cbrt": one { cbrt($0) },
            "root": fn(2, 2) { $0[1] != 0 ? ($0[0] < 0 && $0[1].truncatingRemainder(dividingBy: 2) != 0 && isInteger($0[1]) ? -pow(-$0[0], 1 / $0[1]) : ($0[0] >= 0 ? pow($0[0], 1 / $0[1]) : nil)) : nil },
            "abs": one { abs($0) },
            "sign": one { $0 > 0 ? 1 : $0 < 0 ? -1 : 0 },
            "floor": one { floor($0) },
            "ceil": one { ceil($0) },
            "trunc": one { trunc($0) },
            "round": fn(1, 2) { args in
                guard args.count == 2 else { return args[0].rounded() }
                guard isInteger(args[1]), (-10...12).contains(args[1]) else { return nil }
                let scale = pow(10, args[1])
                return (args[0] * scale).rounded() / scale
            },
            "sin": one { sin($0) }, "cos": one { cos($0) }, "tan": one { tan($0) },
            "cot": one { let t = tan($0); return t == 0 ? nil : 1 / t },
            "asin": one { abs($0) <= 1 ? asin($0) : nil }, "acos": one { abs($0) <= 1 ? acos($0) : nil }, "atan": one { atan($0) },
            "atan2": fn(2, 2) { atan2($0[0], $0[1]) },
            "sinh": one { sinh($0) }, "cosh": one { cosh($0) }, "tanh": one { tanh($0) },
            "asinh": one { asinh($0) }, "acosh": one { $0 >= 1 ? acosh($0) : nil }, "atanh": one { abs($0) < 1 ? atanh($0) : nil },
            "ln": one { $0 > 0 ? log($0) : nil },
            "log": fn(1, 2) { args in
                guard args[0] > 0 else { return nil }
                guard args.count == 2 else { return log10(args[0]) }
                guard args[1] > 0, args[1] != 1 else { return nil }
                return log(args[0]) / log(args[1])
            },
            "log2": one { $0 > 0 ? log2($0) : nil }, "log10": one { $0 > 0 ? log10($0) : nil },
            "exp": one { exp($0) },
            "pow": fn(2, 2) { pow($0[0], $0[1]) },
            "hypot": fn(2, 2) { hypot($0[0], $0[1]) },
            "mod": fn(2, 2) { $0[1] != 0 ? $0[0].truncatingRemainder(dividingBy: $0[1]) : nil },
            "fact": one { factorial($0) },
            "comb": fn(2, 2) { combinations($0[0], $0[1]) },
            "perm": fn(2, 2) { args in
                guard isInteger(args[0]), isInteger(args[1]), args[0] >= 0, args[1] >= 0, args[1] <= args[0], args[0] <= 170,
                      let a = factorial(args[0]), let b = factorial(args[0] - args[1]) else { return nil }
                return (a / b).rounded()
            },
            "gcd": fn(2, 2) { args in
                guard isInteger(args[0]), isInteger(args[1]) else { return nil }
                var x = Int64(abs(args[0])), y = Int64(abs(args[1]))
                while y != 0 { (x, y) = (y, x % y) }
                return Double(x)
            },
            "lcm": fn(2, 2) { args in
                guard isInteger(args[0]), isInteger(args[1]) else { return nil }
                var x = Int64(abs(args[0])), y = Int64(abs(args[1]))
                guard x != 0, y != 0 else { return 0 }
                let product = Double(x) * Double(y)
                while y != 0 { (x, y) = (y, x % y) }
                return product / Double(x)
            },
            "rad": one { $0 * .pi / 180 },
            "deg": one { $0 * 180 / .pi },
            "sum": fn(1, many) { $0.reduce(0, +) },
            "product": fn(1, many) { $0.reduce(1, *) },
            "avg": fn(1, many) { mean($0) },
            "median": fn(1, many) { median($0) },
            "min": fn(1, many) { $0.min() },
            "max": fn(1, many) { $0.max() },
            "range": fn(1, many) { ($0.max() ?? 0) - ($0.min() ?? 0) },
            "stdev": fn(2, many) { standardDeviation($0) },
        ]
        for (alias, name) in [("factorial", "fact"), ("ncr", "comb"), ("npr", "perm"), ("average", "avg"), ("mean", "avg"), ("total", "sum"),
                              ("minimum", "min"), ("maximum", "max"), ("floor", "floor"), ("ceiling", "ceil"), ("cuberoot", "cbrt"),
                              ("lg", "log2"), ("sd", "stdev"), ("stddev", "stdev"), ("remainder", "mod"), ("power", "pow")] {
            f[alias] = f[name]
        }
        return f
    }()
}
