import Foundation

struct SelectorError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Reads a page the way a watcher needs: visible text, or the text of whatever a CSS selector matches. Pages are parsed
/// by libxml2 (through XMLDocument), which copes with broken HTML and never loads anything from the network.
enum HTMLQuery {
    // MARK: CSS → XPath

    /// Supports tag, `*`, `#id`, `.class`, `[attr]`, `[attr=v]`, `[attr^=v]`, `[attr$=v]`, `[attr*=v]`, `[attr~=v]`,
    /// `:first-child`, `:last-child`, `:nth-child(n)`, descendant ` `, child `>`, adjacent `+`, and `,` lists.
    static func xpath(for css: String) throws -> String {
        let trimmed = css.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SelectorError(message: "Enter a CSS selector, for example .price or #stock span.") }
        guard trimmed.count <= 500 else { throw SelectorError(message: "That selector is too long.") }
        var alternatives: [String] = []
        for part in splitTopLevel(trimmed, on: ",") { alternatives.append(try single(part.trimmingCharacters(in: .whitespaces))) }
        return alternatives.joined(separator: " | ")
    }

    private static func splitTopLevel(_ text: String, on separator: Character) -> [String] {
        var parts: [String] = [], current = "", depth = 0
        var quote: Character?
        for c in text {
            if let q = quote { current.append(c); if c == q { quote = nil }; continue }
            if c == "\"" || c == "'" { quote = c; current.append(c); continue }
            if c == "[" || c == "(" { depth += 1 }
            if c == "]" || c == ")" { depth -= 1 }
            if c == separator && depth == 0 { parts.append(current); current = "" } else { current.append(c) }
        }
        parts.append(current)
        return parts
    }

    private static func literal(_ value: String) throws -> String {
        if !value.contains("'") { return "'\(value)'" }
        if !value.contains("\"") { return "\"\(value)\"" }
        throw SelectorError(message: "A value in the selector contains both kinds of quote marks, which isn't supported.")
    }

    private static func single(_ selector: String) throws -> String {
        guard !selector.isEmpty else { throw SelectorError(message: "The selector has an empty part. Check for a stray comma.") }
        let chars = Array(selector)
        var i = 0
        var result = ""
        var axis = "//"          // before the first compound
        var pendingCombinator: Character? = nil

        func skipSpaces() -> Bool {
            var skipped = false
            while i < chars.count, chars[i] == " " { i += 1; skipped = true }
            return skipped
        }
        _ = skipSpaces()
        while i < chars.count {
            // One compound: a tag or *, then any number of #id .class [attr] :pseudo
            var predicates: [String] = []
            var name = "*"
            if chars[i] == "*" { i += 1 }
            else if chars[i].isLetter {
                var tag = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == "_" { tag.append(chars[i]); i += 1 }
                name = tag.lowercased()
            }
            var consumed = name != "*" || (i > 0 && chars[i - 1] == "*")
            func identifier() -> String {
                var s = ""
                while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "-" || chars[i] == "_" { s.append(chars[i]); i += 1 }
                return s
            }
            loop: while i < chars.count {
                switch chars[i] {
                case "#":
                    i += 1; let id = identifier()
                    guard !id.isEmpty else { throw SelectorError(message: "A # in the selector isn't followed by an id.") }
                    predicates.append("@id=\(try literal(id))"); consumed = true
                case ".":
                    i += 1; let cls = identifier()
                    guard !cls.isEmpty else { throw SelectorError(message: "A . in the selector isn't followed by a class name.") }
                    predicates.append("contains(concat(' ', normalize-space(@class), ' '), \(try literal(" " + cls + " ")))"); consumed = true
                case "[":
                    guard let close = chars[i...].firstIndex(of: "]") else { throw SelectorError(message: "A [ in the selector is never closed.") }
                    let inner = String(chars[(i + 1)..<close]).trimmingCharacters(in: .whitespaces)
                    i = close + 1; consumed = true
                    predicates.append(try attribute(inner))
                case ":":
                    i += 1; let pseudo = identifier()
                    var argument = ""
                    if i < chars.count, chars[i] == "(" {
                        guard let close = chars[i...].firstIndex(of: ")") else { throw SelectorError(message: "A ( in the selector is never closed.") }
                        argument = String(chars[(i + 1)..<close]).trimmingCharacters(in: .whitespaces); i = close + 1
                    }
                    consumed = true
                    switch pseudo {
                    case "first-child": predicates.append("not(preceding-sibling::*)")
                    case "last-child": predicates.append("not(following-sibling::*)")
                    case "nth-child":
                        guard let n = Int(argument), n >= 1 else { throw SelectorError(message: ":nth-child needs a number, like :nth-child(2).") }
                        predicates.append("count(preceding-sibling::*) = \(n - 1)")
                    default: throw SelectorError(message: ":\(pseudo) isn't supported. Use tags, #ids, .classes, [attributes], :first-child, :last-child or :nth-child(n).")
                    }
                default: break loop
                }
            }
            guard consumed else {
                throw SelectorError(message: "I couldn't read the selector near “\(String(chars[i...].prefix(12)))”.")
            }
            var step: String
            if name != "*" { predicates.insert("local-name()=\(try literal(name))", at: 0) }
            let test = predicates.isEmpty ? "*" : "*[" + predicates.joined(separator: "][") + "]"
            switch pendingCombinator {
            case ">": step = "/" + test
            case "+": step = "/following-sibling::*[1]" + (predicates.isEmpty ? "" : "[" + predicates.joined(separator: "][") + "]")
            default: step = axis + test
            }
            result += step
            axis = "//"; pendingCombinator = nil

            let hadSpace = skipSpaces()
            guard i < chars.count else { break }
            if chars[i] == ">" || chars[i] == "+" { pendingCombinator = chars[i]; i += 1; _ = skipSpaces() }
            else if !hadSpace { throw SelectorError(message: "I couldn't read the selector near “\(String(chars[i...].prefix(12)))”.") }
        }
        if pendingCombinator != nil { throw SelectorError(message: "The selector ends with a combinator.") }
        return result
    }

    private static func attribute(_ inner: String) throws -> String {
        let operators = ["^=", "$=", "*=", "~=", "="]
        for op in operators {
            guard let range = inner.range(of: op) else { continue }
            let name = inner[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            var value = inner[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, let l = value.last, (f == "\"" || f == "'"), f == l { value = String(value.dropFirst().dropLast()) }
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" }) else { throw SelectorError(message: "“\(inner)” isn't a valid attribute test.") }
            let v = try literal(value)
            switch op {
            case "=": return "@\(name)=\(v)"
            case "^=": return "starts-with(@\(name), \(v))"
            case "$=": return "substring(@\(name), string-length(@\(name)) - string-length(\(v)) + 1) = \(v)"
            case "*=": return "contains(@\(name), \(v))"
            default: return "contains(concat(' ', normalize-space(@\(name)), ' '), \(try literal(" " + value + " ")))"
            }
        }
        guard !inner.isEmpty, inner.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" }) else { throw SelectorError(message: "“\(inner)” isn't a valid attribute test.") }
        return "@\(inner)"
    }

    // MARK: Parsing and extraction

    struct Extraction: Sendable {
        var text: String
        var matches: Int
        var title: String?
    }

    static func parse(_ data: Data, isXML: Bool) throws -> XMLDocument {
        let options: XMLNode.Options = isXML ? [.nodeLoadExternalEntitiesNever] : [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
        return try XMLDocument(data: data, options: options)
    }

    static func looksLikeXML(_ data: Data, contentType: String?) -> Bool {
        if let ct = contentType?.lowercased(), ct.contains("xml") && !ct.contains("html") { return true }
        let head = String(decoding: data.prefix(300), as: UTF8.self).lowercased()
        return head.contains("<?xml") && (head.contains("<rss") || head.contains("<feed") || head.contains("<rdf"))
    }

    /// Pages arrive in whatever encoding their server chose. They are decoded first, so the parser is handed UTF-8 and
    /// told so; a leftover `<meta charset>` or XML encoding declaration would make it decode them a second time.
    static func extract(text: String, selector: String?, contentType: String? = nil) throws -> Extraction {
        let data = Data(text.utf8)
        let xml = looksLikeXML(data, contentType: contentType)
        var prepared = text
        if xml {
            if let range = prepared.range(of: #"<\?xml[^>]*\?>"#, options: .regularExpression) {
                prepared.replaceSubrange(range, with: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
            }
        } else {
            prepared = prepared.replacingOccurrences(of: #"<meta[^>]*charset[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
            prepared = "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">" + prepared
        }
        return try extract(Data(prepared.utf8), selector: selector, contentType: contentType)
    }

    /// The visible text of the page, or of what `selector` matches (one match per line).
    static func extract(_ data: Data, selector: String?, contentType: String? = nil) throws -> Extraction {
        let xml = looksLikeXML(data, contentType: contentType)
        let document = try parse(data, isXML: xml)
        for junk in (try? document.nodes(forXPath: "//*[local-name()='script' or local-name()='style' or local-name()='noscript' or local-name()='template']")) ?? [] { junk.detach() }
        let title = (try? document.nodes(forXPath: "//*[local-name()='title']"))?.first?.stringValue.map(normalize)
        if let selector, !selector.trimmingCharacters(in: .whitespaces).isEmpty {
            let nodes = try document.nodes(forXPath: try xpath(for: selector))
            let texts = nodes.compactMap { node -> String? in
                let t = normalize(node.stringValue ?? "")
                return t.isEmpty ? nil : t
            }
            return Extraction(text: texts.joined(separator: "\n"), matches: nodes.count, title: title)
        }
        let body = (try? document.nodes(forXPath: "//*[local-name()='body']"))?.first ?? document.rootElement()
        return Extraction(text: pageText(body), matches: body == nil ? 0 : 1, title: title)
    }

    /// Block-level elements start new lines, so a changed paragraph shows up as one changed line.
    private static func pageText(_ node: XMLNode?) -> String {
        guard let node else { return "" }
        let blocks: Set<String> = ["p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "header", "footer", "nav", "ul", "ol", "table", "br", "main", "aside", "form", "pre", "blockquote", "dd", "dt", "item", "entry", "title", "description"]
        var lines: [String] = []
        var current = ""
        func flush() { let t = normalize(current); if !t.isEmpty { lines.append(t) }; current = "" }
        func walk(_ n: XMLNode, depth: Int) {
            guard depth < 200 else { return }
            if n.kind == .text { current += " " + (n.stringValue ?? ""); return }
            guard n.kind == .element else { return }
            let name = (n.localName ?? n.name ?? "").lowercased()
            let isBlock = blocks.contains(name)
            if isBlock { flush() }
            for child in n.children ?? [] { walk(child, depth: depth + 1) }
            if isBlock { flush() }
        }
        walk(node, depth: 0)
        flush()
        return lines.joined(separator: "\n")
    }

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
