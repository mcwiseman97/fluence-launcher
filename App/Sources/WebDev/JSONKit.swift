import Foundation

/// A JSON value that keeps key order and number text exactly as written.
indirect enum WDJSONValue: Sendable {
    case object([(key: String, value: WDJSONValue)])
    case array([WDJSONValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    var typeName: String {
        switch self {
        case .object: "object"
        case .array: "array"
        case .string: "string"
        case .number: "number"
        case .bool: "boolean"
        case .null: "null"
        }
    }

    var childCount: Int {
        switch self {
        case .object(let o): o.count
        case .array(let a): a.count
        default: 0
        }
    }
}

struct WDJSONError: Error, Sendable {
    var message: String
    var line: Int
    var column: Int
    var offset: Int
    var description: String { "\(message) (line \(line), column \(column))" }
}

enum WDJSON {
    // MARK: Parse

    static func parse(_ text: String) -> Result<WDJSONValue, WDJSONError> {
        var parser = Parser(bytes: Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()).utf8 : text.utf8))
        do {
            parser.skipSpace()
            if parser.atEnd { throw parser.error("Nothing to parse: the input is empty") }
            let value = try parser.value(depth: 0)
            parser.skipSpace()
            if !parser.atEnd { throw parser.error("Unexpected \(parser.describeCurrent()) after the end of the JSON value") }
            return .success(value)
        } catch let e as WDJSONError {
            return .failure(e)
        } catch {
            return .failure(WDJSONError(message: "\(error)", line: 1, column: 1, offset: 0))
        }
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0
        init(bytes: [UInt8]) { self.bytes = bytes }
        var atEnd: Bool { i >= bytes.count }

        func error(_ message: String, at offset: Int? = nil) -> WDJSONError {
            let o = min(offset ?? i, bytes.count)
            var line = 1, col = 1
            var k = 0
            while k < o {
                if bytes[k] == 0x0A { line += 1; col = 1 } else if bytes[k] & 0xC0 != 0x80 { col += 1 }
                k += 1
            }
            return WDJSONError(message: message, line: line, column: col, offset: o)
        }

        func describeCurrent() -> String {
            guard i < bytes.count else { return "end of input" }
            let b = bytes[i]
            if b == 0x27 { return "single quote" }
            return "“" + String(decoding: bytes[i..<min(i + 1, bytes.count)], as: UTF8.self) + "”"
        }

        mutating func skipSpace() {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        }

        mutating func value(depth: Int) throws -> WDJSONValue {
            if depth > 512 { throw error("Nested too deeply") }
            skipSpace()
            guard i < bytes.count else { throw error("Unexpected end of input: a value is missing") }
            switch bytes[i] {
            case 0x7B: return try object(depth: depth)
            case 0x5B: return try array(depth: depth)
            case 0x22: return .string(try string())
            case 0x27: throw error("Strings must use double quotes (\"), not single quotes")
            case 0x74: try literal("true"); return .bool(true)
            case 0x66: try literal("false"); return .bool(false)
            case 0x6E: try literal("null"); return .null
            case 0x2D, 0x30...0x39: return .number(try number())
            case 0x2F: throw error("Comments aren't allowed in JSON")
            default:
                if (bytes[i] >= 0x41 && bytes[i] <= 0x5A) || (bytes[i] >= 0x61 && bytes[i] <= 0x7A) {
                    var j = i
                    while j < bytes.count, (bytes[j] >= 0x41 && bytes[j] <= 0x5A) || (bytes[j] >= 0x61 && bytes[j] <= 0x7A) { j += 1 }
                    let word = String(decoding: bytes[i..<j], as: UTF8.self)
                    if word == "undefined" || word == "NaN" || word == "Infinity" { throw error("\(word) isn't valid JSON; use null") }
                    throw error("Unexpected word “\(word)”. Text values need double quotes")
                }
                throw error("Unexpected \(describeCurrent()), expected a value")
            }
        }

        mutating func literal(_ word: String) throws {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else {
                throw error("Misspelled “\(word)”")
            }
            i += w.count
        }

        mutating func number() throws -> String {
            let start = i
            if bytes[i] == 0x2D { i += 1 }
            guard i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 else { throw error("A digit must follow “-”") }
            if bytes[i] == 0x30 {
                i += 1
                if i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 { throw error("Numbers can't have leading zeros") }
            } else { while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 { i += 1 } }
            if i < bytes.count, bytes[i] == 0x2E {
                i += 1
                guard i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 else { throw error("Digits must follow the decimal point") }
                while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 { i += 1 }
            }
            if i < bytes.count, bytes[i] == 0x65 || bytes[i] == 0x45 {
                i += 1
                if i < bytes.count, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
                guard i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 else { throw error("Digits must follow the exponent") }
                while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 { i += 1 }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        mutating func string() throws -> String {
            let open = i
            i += 1
            var out = [UInt8]()
            while true {
                guard i < bytes.count else { throw error("This string is never closed", at: open) }
                let b = bytes[i]
                if b == 0x22 { i += 1; return String(decoding: out, as: UTF8.self) }
                if b == 0x0A { throw error("A string can't contain a raw line break; use \\n", at: i) }
                if b < 0x20 { throw error("Control characters inside strings must be escaped") }
                if b == 0x5C {
                    i += 1
                    guard i < bytes.count else { throw error("Unfinished escape sequence") }
                    switch bytes[i] {
                    case 0x22: out.append(0x22)
                    case 0x5C: out.append(0x5C)
                    case 0x2F: out.append(0x2F)
                    case 0x62: out.append(0x08)
                    case 0x66: out.append(0x0C)
                    case 0x6E: out.append(0x0A)
                    case 0x72: out.append(0x0D)
                    case 0x74: out.append(0x09)
                    case 0x75:
                        guard i + 4 < bytes.count, let unit = UInt32(String(decoding: bytes[i + 1...i + 4], as: UTF8.self), radix: 16) else {
                            throw error("\\u must be followed by four hex digits")
                        }
                        i += 4
                        var scalar = unit
                        if (0xD800...0xDBFF).contains(unit), i + 6 < bytes.count, bytes[i + 1] == 0x5C, bytes[i + 2] == 0x75,
                           let low = UInt32(String(decoding: bytes[i + 3...i + 6], as: UTF8.self), radix: 16), (0xDC00...0xDFFF).contains(low) {
                            scalar = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                            i += 6
                        }
                        out.append(contentsOf: Array(String(Unicode.Scalar(scalar) ?? "\u{FFFD}").utf8))
                    default: throw error("“\\\(String(decoding: [bytes[i]], as: UTF8.self))” isn't a valid escape")
                    }
                    i += 1
                    continue
                }
                out.append(b)
                i += 1
            }
        }

        mutating func array(depth: Int) throws -> WDJSONValue {
            i += 1
            var items: [WDJSONValue] = []
            skipSpace()
            if i < bytes.count, bytes[i] == 0x5D { i += 1; return .array([]) }
            while true {
                items.append(try value(depth: depth + 1))
                skipSpace()
                guard i < bytes.count else { throw error("Unexpected end of input: the array is never closed") }
                if bytes[i] == 0x2C {
                    i += 1
                    skipSpace()
                    if i < bytes.count, bytes[i] == 0x5D { throw error("Trailing comma before “]” isn't allowed in JSON") }
                    continue
                }
                if bytes[i] == 0x5D { i += 1; return .array(items) }
                throw error("Expected “,” or “]” after an array item, found \(describeCurrent())")
            }
        }

        mutating func object(depth: Int) throws -> WDJSONValue {
            i += 1
            var members: [(key: String, value: WDJSONValue)] = []
            skipSpace()
            if i < bytes.count, bytes[i] == 0x7D { i += 1; return .object([]) }
            while true {
                skipSpace()
                guard i < bytes.count else { throw error("Unexpected end of input: the object is never closed") }
                if bytes[i] == 0x7D { throw error("Trailing comma before “}” isn't allowed in JSON") }
                if bytes[i] == 0x27 { throw error("Keys must use double quotes (\"), not single quotes") }
                guard bytes[i] == 0x22 else {
                    throw error(((bytes[i] >= 0x41 && bytes[i] <= 0x5A) || (bytes[i] >= 0x61 && bytes[i] <= 0x7A))
                        ? "Keys must be in double quotes" : "Expected a key in double quotes, found \(describeCurrent())")
                }
                let key = try string()
                skipSpace()
                guard i < bytes.count, bytes[i] == 0x3A else { throw error("Expected “:” after the key “\(key)”") }
                i += 1
                members.append((key, try value(depth: depth + 1)))
                skipSpace()
                guard i < bytes.count else { throw error("Unexpected end of input: the object is never closed") }
                if bytes[i] == 0x2C { i += 1; continue }
                if bytes[i] == 0x7D { i += 1; return .object(members) }
                throw error("Expected “,” or “}” after a value, found \(describeCurrent())")
            }
        }
    }

    // MARK: Print

    static func escape(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    static func print(_ value: WDJSONValue, indent: String? = "  ", sortKeys: Bool = false, level: Int = 0) -> String {
        let nl = indent == nil ? "" : "\n"
        let pad = indent.map { String(repeating: $0, count: level + 1) } ?? ""
        let closePad = indent.map { String(repeating: $0, count: level) } ?? ""
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n
        case .string(let s): return escape(s)
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[" + nl + a.map { pad + print($0, indent: indent, sortKeys: sortKeys, level: level + 1) }.joined(separator: "," + nl) + nl + closePad + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            let members = sortKeys ? o.sorted { $0.key < $1.key } : o
            let colon = indent == nil ? ":" : ": "
            return "{" + nl + members.map { pad + escape($0.key) + colon + print($0.value, indent: indent, sortKeys: sortKeys, level: level + 1) }.joined(separator: "," + nl) + nl + closePad + "}"
        }
    }

    // MARK: Repair

    /// Fixes the usual hand-written mistakes: comments, trailing commas, single quotes and bare keys.
    static func repair(_ text: String) -> String {
        trailingCommasRemoved(repairPass(text))
    }

    /// Drops commas that sit directly before a closing bracket (outside strings), after comments are gone.
    private static func trailingCommasRemoved(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        var inString = false
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if c == "\\", i + 1 < chars.count { out.append(chars[i + 1]); i += 2; continue }
                if c == "\"" { inString = false }
                i += 1
                continue
            }
            if c == "\"" { inString = true; out.append(c); i += 1; continue }
            if c == "," {
                var j = i + 1
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" { i += 1; continue }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func repairPass(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        var i = 0
        func isIdentStart(_ c: Character) -> Bool { c.isLetter || c == "_" || c == "$" }
        while i < chars.count {
            let c = chars[i]
            if c == "\"" || c == "'" {
                let quote = c
                var body = ""
                i += 1
                while i < chars.count, chars[i] != quote {
                    if chars[i] == "\\", i + 1 < chars.count {
                        if chars[i + 1] == "'" { body.append("'") } else { body.append(chars[i]); body.append(chars[i + 1]) }
                        i += 2
                        continue
                    }
                    if quote == "'" && chars[i] == "\"" { body += "\\\"" } else if chars[i] == "\n" { body += "\\n" } else { body.append(chars[i]) }
                    i += 1
                }
                i += 1
                out += "\"" + body + "\""
            } else if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { i += 1 }
            } else if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
            } else if c == ",", true {
                var j = i + 1
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" { i += 1 } else { out.append(c); i += 1 }
            } else if isIdentStart(c) {
                var j = i
                while j < chars.count, isIdentStart(chars[j]) || chars[j].isNumber { j += 1 }
                let word = String(chars[i..<j])
                var k = j
                while k < chars.count, chars[k].isWhitespace { k += 1 }
                if k < chars.count, chars[k] == ":", !["true", "false", "null"].contains(word) { out += "\"" + word + "\"" }
                else if word == "undefined" { out += "null" }
                else { out += word }
                i = j
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    // MARK: Helpers

    static func summary(_ v: WDJSONValue) -> String {
        switch v {
        case .object(let o): "{ \(o.count) \(o.count == 1 ? "key" : "keys") }"
        case .array(let a): "[ \(a.count) \(a.count == 1 ? "item" : "items") ]"
        default: ""
        }
    }

    /// `data.items[0].name`-style path for a child.
    static func childPath(_ parent: String, key: String) -> String {
        let simple = !key.isEmpty && key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" } && !(key.first!.isNumber)
        if parent.isEmpty { return simple ? key : "[\(escape(key))]" }
        return simple ? "\(parent).\(key)" : "\(parent)[\(escape(key))]"
    }

    static func childPath(_ parent: String, index: Int) -> String { "\(parent)[\(index)]" }

    /// Keys of an object, or of the first object in an array, that are valid JS identifiers.
    static func destructurableKeys(_ v: WDJSONValue) -> (keys: [String], isList: Bool)? {
        func ids(_ o: [(key: String, value: WDJSONValue)]) -> [String] {
            o.map(\.key).filter { k in !k.isEmpty && !k.first!.isNumber && k.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" } }
        }
        switch v {
        case .object(let o): return (Array(ids(o).prefix(8)), false)
        case .array(let a):
            if case .object(let o)? = a.first { return (Array(ids(o).prefix(6)), true) }
            return nil
        default: return nil
        }
    }
}
