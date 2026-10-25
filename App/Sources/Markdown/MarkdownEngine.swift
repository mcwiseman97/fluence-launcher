import Foundation

// MARK: - Results

struct MDHeading: Identifiable, Equatable, Sendable {
    /// The anchor the heading gets in the preview.
    let id: String
    let level: Int
    let text: String
    /// 1-based line in the whole file (front matter included).
    let line: Int
}

struct MDProperty: Equatable, Sendable {
    let key: String
    let value: String
}

struct MDStats: Equatable, Sendable {
    var words = 0
    var characters = 0
    var lines = 0
    /// Minutes to read, at 230 words a minute, never less than one for any text.
    var readingMinutes: Int { words == 0 ? 0 : max(1, Int((Double(words) / 230).rounded())) }
}

struct MDOptions: Sendable {
    /// The folder of the open file; local images are looked up relative to it.
    var baseDirectory: URL?
    /// Whether `https` images may load. Off until the person allows it.
    var allowRemoteImages = false
    /// Whether images next to the file are read and shown.
    var embedLocalImages = true
}

struct MDOutput: Sendable {
    var html = ""
    var headings: [MDHeading] = []
    var properties: [MDProperty] = []
    var hasFrontMatter = false
    var title: String?
    /// Remote images that were left out.
    var blockedRemoteImages = 0
    var stats = MDStats()
    /// The 1-based line each top-level block starts on, in order; what lets an edit in the preview find its lines.
    var blockLines: [Int] = []
}

// MARK: - Engine

/// Turns Markdown (CommonMark plus GitHub's tables, task lists, strikethrough, autolinks and alerts) into HTML.
///
/// Safety is built into the output, not bolted on: every character of the source is escaped, raw HTML goes through a
/// strict allow-list that rebuilds each tag, links keep only web, mail and phone schemes, and images are either
/// read from next to the file and embedded (only when they really are images) or held back until allowed.
enum MarkdownEngine {
    static func render(_ source: String, options: MDOptions = MDOptions()) -> MDOutput {
        let text = normalise(source)
        let split = splitFrontMatter(text)
        var output = MDOutput()
        output.hasFrontMatter = split.properties != nil
        output.properties = split.properties ?? []
        output.title = output.properties.first { $0.key.lowercased() == "title" }?.value
        let context = Context(options: options)
        let lines = split.body.enumerated().map { Line(text: $0.element, number: $0.offset + split.bodyStart) }
        context.collectReferences(lines)
        output.html = context.blocks(lines, tight: false)
        output.headings = context.headings
        output.blockLines = context.topLevel
        output.blockedRemoteImages = context.blockedRemote
        output.stats = stats(of: split.body.joined(separator: "\n"))
        if output.title == nil { output.title = output.headings.first { $0.level == 1 }?.text }
        return output
    }

    /// Words, characters, lines and reading time for Markdown text.
    static func stats(of text: String) -> MDStats {
        var stats = MDStats()
        stats.characters = text.count
        stats.lines = text.isEmpty ? 0 : text.reduce(into: 1) { if $1 == "\n" { $0 += 1 } }
        var inWord = false
        for scalar in text.unicodeScalars {
            let part = CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "’"
            if part, !inWord { stats.words += 1 }
            inWord = part
        }
        return stats
    }

    /// Line endings become `\n`, tabs at the start of a line become four spaces, and a leading byte-order mark goes.
    static func normalise(_ source: String) -> String {
        var text = source
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.utf8.contains(13) { text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return text
    }

    // MARK: Front matter

    struct FrontMatterSplit {
        var properties: [MDProperty]?
        /// Lines after the front matter.
        var body: [String]
        /// 0-based line of the first body line.
        var bodyStart: Int
    }

    /// A `---` block at the very top: simple `key: value` pairs, lists as `- item` or `[a, b]`.
    static func splitFrontMatter(_ text: String) -> FrontMatterSplit {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else { return FrontMatterSplit(properties: nil, body: lines, bodyStart: 0) }
        var close: Int?
        for index in 1..<max(1, min(lines.count, 400)) {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { close = index; break }
        }
        guard let end = close else { return FrontMatterSplit(properties: nil, body: lines, bodyStart: 0) }
        var properties: [MDProperty] = []
        var key: String?
        var parts: [String] = []
        func finish() {
            if let key { properties.append(MDProperty(key: key, value: parts.joined(separator: ", "))) }
            key = nil; parts = []
        }
        for raw in lines[1..<end] {
            let line = raw.replacingOccurrences(of: "\t", with: "  ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indented = line.hasPrefix(" ")
            if !indented, let colon = line.firstIndex(of: ":") {
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty, !name.contains(" ") || name.allSatisfy({ $0.isLetter || $0.isNumber || " _-.".contains($0) }) {
                    finish()
                    key = name
                    var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if value.hasPrefix("["), value.hasSuffix("]") {
                        value = String(value.dropFirst().dropLast())
                        parts = value.split(separator: ",").map { unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
                    } else if value == "|" || value == ">" || value == "|-" || value == ">-" {
                        parts = []
                    } else if !value.isEmpty {
                        parts = [unquote(value)]
                    }
                    continue
                }
            }
            if key != nil {
                var item = trimmed
                if item.hasPrefix("- ") { item = String(item.dropFirst(2)) }
                parts.append(unquote(item))
            }
        }
        finish()
        return FrontMatterSplit(properties: properties, body: Array(lines[(end + 1)...]), bodyStart: end + 1)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }

    // MARK: Pieces shared by the parser and the exporter

    static func escape(_ text: String) -> String {
        guard text.contains(where: { "&<>\"'".contains($0) }) else { return text }
        var out = ""
        out.reserveCapacity(text.count + 16)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    /// A GitHub-style anchor for a heading.
    static func slug(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" { out.append(ch) } else if ch == " " { out.append("-") }
        }
        return out.isEmpty ? "section" : out
    }

    struct Line {
        var text: String
        /// 0-based line in the whole file.
        var number: Int
    }

    // MARK: - Parser

    /// One rendering pass. Holds the link definitions, the heading list and the image policy.
    final class Context {
        let options: MDOptions
        var references: [String: (url: String, title: String?)] = [:]
        var headings: [MDHeading] = []
        var topLevel: [Int] = []
        var blockedRemote = 0
        private var usedSlugs: [String: Int] = [:]
        private var embeddedBytes = 0
        private static let embedBudget = 40_000_000
        private lazy var inline = Inline(context: self)

        init(options: MDOptions) { self.options = options }

        // MARK: Line classification

        static func indent(_ s: String) -> Int {
            var n = 0
            for ch in s.utf8 { if ch == 32 { n += 1 } else { break } }
            return n
        }

        static func isBlank(_ s: String) -> Bool { s.utf8.allSatisfy { $0 == 32 || $0 == 9 } }

        private static let hrPattern = try! NSRegularExpression(pattern: #"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
        private static let atxPattern = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$"#)
        private static let fencePattern = try! NSRegularExpression(pattern: #"^( {0,3})(`{3,}|~{3,})[ \t]*([^`]*)$"#)
        private static let listPattern = try! NSRegularExpression(pattern: #"^( {0,3})([-+*]|\d{1,9}[.)])( +|$)"#)
        private static let setextPattern = try! NSRegularExpression(pattern: #"^ {0,3}(=+|-+)[ \t]*$"#)
        private static let tableDelimiter = try! NSRegularExpression(pattern: #"^[ \t]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*$"#)
        private static let referencePattern = try! NSRegularExpression(pattern: #"^ {0,3}\[([^\]\n]+)\]:[ \t]*<?([^\s>]+)>?(?:[ \t]+(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*$"#)
        private static let htmlStart = try! NSRegularExpression(pattern: #"^ {0,3}(?:<!--|</?([a-zA-Z][a-zA-Z0-9]*)(?=[\s/>]|$))"#)
        private static let alertPattern = try! NSRegularExpression(pattern: #"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*$"#, options: .caseInsensitive)

        static func match(_ regex: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
            regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
        }

        static func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String? {
            guard i < m.numberOfRanges, m.range(at: i).location != NSNotFound, let r = Range(m.range(at: i), in: s) else { return nil }
            return String(s[r])
        }

        static func isHR(_ s: String) -> Bool { match(hrPattern, s) != nil }
        static func isFence(_ s: String) -> Bool { match(fencePattern, s) != nil }
        static func isQuote(_ s: String) -> Bool { indent(s) <= 3 && s.drop { $0 == " " }.hasPrefix(">") }

        struct Marker { var indent: Int; var text: String; var ordered: Bool; var number: Int; var delimiter: Character; var contentIndent: Int; var rest: String; var empty: Bool }

        static func marker(_ s: String) -> Marker? {
            guard let m = match(listPattern, s), let lead = group(m, 1, in: s), let mark = group(m, 2, in: s), let gap = group(m, 3, in: s) else { return nil }
            let rest = String(s.dropFirst(lead.count + mark.count + gap.count))
            let empty = isBlank(rest)
            var spaces = gap.count
            var kept = rest
            if spaces > 4 || empty { kept = String(repeating: " ", count: max(0, spaces - 1)) + rest; spaces = 1 }
            let ordered = mark.last == "." || mark.last == ")"
            return Marker(indent: lead.count, text: mark, ordered: ordered, number: ordered ? Int(mark.dropLast()) ?? 1 : 0,
                          delimiter: mark.last ?? "-", contentIndent: lead.count + mark.count + spaces, rest: kept, empty: empty)
        }

        /// Whether a line begins something that ends a paragraph.
        func interruptsParagraph(_ s: String) -> Bool {
            if Self.isBlank(s) || Self.isHR(s) || Self.match(Self.atxPattern, s) != nil || Self.isFence(s) || Self.isQuote(s) { return true }
            if let m = Self.marker(s), !m.empty, !m.ordered || m.number == 1 { return true }
            if Self.indent(s) <= 3, let m = Self.match(Self.htmlStart, s), let tag = Self.group(m, 1, in: s)?.lowercased(), Self.blockTags.contains(tag) { return true }
            return false
        }

        static let blockTags: Set<String> = ["div", "details", "summary", "p", "table", "center", "section", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "blockquote", "figure", "figcaption", "picture", "hr", "br", "img", "a"]

        // MARK: Link definitions

        func collectReferences(_ lines: [Line]) {
            var fence: (Character, Int)?
            for line in lines {
                if let m = Self.match(Self.fencePattern, line.text), let marks = Self.group(m, 2, in: line.text) {
                    if let open = fence {
                        if marks.first == open.0, marks.count >= open.1 { fence = nil }
                    } else { fence = (marks.first ?? "`", marks.count) }
                    continue
                }
                if fence != nil { continue }
                guard let m = Self.match(Self.referencePattern, line.text), let label = Self.group(m, 1, in: line.text), let url = Self.group(m, 2, in: line.text) else { continue }
                let title = Self.group(m, 3, in: line.text) ?? Self.group(m, 4, in: line.text) ?? Self.group(m, 5, in: line.text)
                let key = Self.refKey(label)
                if references[key] == nil { references[key] = (url, title) }
            }
        }

        static func refKey(_ label: String) -> String {
            label.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
        }

        // MARK: Blocks

        private var depth = 0

        func blocks(_ lines: [Line], tight: Bool) -> String {
            // Quotes and lists nested absurdly deep are shown as text rather than risking the stack.
            depth += 1
            defer { depth -= 1 }
            if depth > 28 { return "<p>\(MarkdownEngine.escape(lines.map(\.text).joined(separator: "\n")))</p>\n" }
            var out = ""
            var i = 0
            var mark = 0
            var markLine = 0
            while i < lines.count {
                if depth == 1, out.utf8.count > mark { topLevel.append(markLine) }
                mark = out.utf8.count
                markLine = lines[i].number + 1
                let line = lines[i]
                let text = line.text
                if Self.isBlank(text) { i += 1; continue }
                let at = line.number + 1

                // Fenced code
                if let m = Self.match(Self.fencePattern, text), let lead = Self.group(m, 1, in: text), let marks = Self.group(m, 2, in: text) {
                    let info = (Self.group(m, 3, in: text) ?? "").trimmingCharacters(in: .whitespaces)
                    var body: [String] = []
                    var j = i + 1
                    while j < lines.count {
                        let t = lines[j].text
                        let stripped = t.drop { $0 == " " }
                        if Self.indent(t) <= 3, stripped.first == marks.first, stripped.prefix { $0 == marks.first }.count >= marks.count,
                           stripped.drop { $0 == marks.first }.allSatisfy({ $0 == " " || $0 == "\t" }) { break }
                        body.append(String(t.dropFirst(min(lead.count, Self.indent(t)))))
                        j += 1
                    }
                    out += codeBlock(body.joined(separator: "\n"), language: info.split(separator: " ").first.map(String.init) ?? "", line: at)
                    i = min(lines.count, j + 1)
                    continue
                }

                // ATX heading
                if let m = Self.match(Self.atxPattern, text), let hashes = Self.group(m, 1, in: text) {
                    out += heading(level: hashes.count, text: Self.group(m, 2, in: text) ?? "", line: at)
                    i += 1
                    continue
                }

                if Self.isHR(text) { out += "<hr data-l=\"\(at)\">\n"; i += 1; continue }

                // Indented code
                if Self.indent(text) >= 4 {
                    var body: [String] = []
                    var j = i
                    while j < lines.count, Self.isBlank(lines[j].text) || Self.indent(lines[j].text) >= 4 {
                        body.append(Self.isBlank(lines[j].text) ? "" : String(lines[j].text.dropFirst(4)))
                        j += 1
                    }
                    while body.last?.isEmpty == true { body.removeLast() }
                    out += codeBlock(body.joined(separator: "\n"), language: "", line: at)
                    i = j
                    continue
                }

                // Blockquote and alerts
                if Self.isQuote(text) {
                    var inner: [Line] = []
                    var j = i
                    while j < lines.count {
                        let t = lines[j].text
                        if Self.isQuote(t) {
                            var rest = String(t.drop { $0 == " " }.dropFirst())
                            if rest.hasPrefix(" ") { rest.removeFirst() }
                            inner.append(Line(text: rest, number: lines[j].number))
                        } else if !Self.isBlank(t), let last = inner.last, !Self.isBlank(last.text), !interruptsParagraph(t), !Self.isFence(last.text) {
                            inner.append(Line(text: t, number: lines[j].number))
                        } else { break }
                        j += 1
                    }
                    out += quote(inner, line: at)
                    i = j
                    continue
                }

                // Lists
                if let marker = Self.marker(text) {
                    let (html, next) = list(lines, from: i, marker: marker)
                    out += html
                    i = next
                    continue
                }

                // Raw HTML (sanitised)
                if Self.indent(text) <= 3, let m = Self.match(Self.htmlStart, text) {
                    let tag = Self.group(m, 1, in: text)?.lowercased()
                    if tag == nil || Self.blockTags.contains(tag!) || Sanitizer.allowed.contains(tag!) {
                        var j = i
                        var chunk: [String] = []
                        while j < lines.count, !Self.isBlank(lines[j].text) { chunk.append(lines[j].text); j += 1 }
                        let html = Sanitizer.clean(chunk.joined(separator: "\n"), context: self)
                        out += "<div class=\"html\" data-l=\"\(at)\">\(html)</div>\n"
                        i = j
                        continue
                    }
                }

                // Table
                if i + 1 < lines.count, text.contains("|"), Self.match(Self.tableDelimiter, lines[i + 1].text) != nil, lines[i + 1].text.contains("-") {
                    if let (html, next) = table(lines, from: i) { out += html; i = next; continue }
                }

                // Paragraph (or setext heading)
                var para: [String] = [text]
                var j = i + 1
                var setext: Int?
                while j < lines.count {
                    let t = lines[j].text
                    if let m = Self.match(Self.setextPattern, t), let bar = Self.group(m, 1, in: t) {
                        setext = bar.first == "=" ? 1 : 2
                        j += 1
                        break
                    }
                    if interruptsParagraph(t) { break }
                    para.append(t)
                    j += 1
                }
                var trimmed = para.map { String($0.drop { $0 == " " || $0 == "\t" }) }
                if let last = trimmed.last { trimmed[trimmed.count - 1] = last.trimmingCharacters(in: .whitespaces) }
                let joined = trimmed.joined(separator: "\n")
                if let level = setext {
                    out += heading(level: level, text: joined, line: at)
                } else {
                    let rendered = inline.render(joined)
                    out += tight ? rendered + "\n" : "<p data-l=\"\(at)\">\(rendered)</p>\n"
                }
                i = j
            }
            if depth == 1, out.utf8.count > mark { topLevel.append(markLine) }
            return out
        }

        // MARK: Heading, code, quote

        private func heading(level: Int, text: String, line: Int) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let plain = Inline.plainText(trimmed)
            var id = MarkdownEngine.slug(plain)
            if let count = usedSlugs[id] { usedSlugs[id] = count + 1; id += "-\(count)" } else { usedSlugs[id] = 1 }
            headings.append(MDHeading(id: id, level: level, text: plain, line: line))
            return "<h\(level) id=\"\(id)\" data-l=\"\(line)\">\(inline.render(trimmed))</h\(level)>\n"
        }

        private func codeBlock(_ code: String, language: String, line: Int) -> String {
            let lang = language.filter { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "#" }.lowercased()
            let body = Highlighter.highlight(code, language: lang)
            let label = lang.isEmpty ? "" : " data-lang=\"\(MarkdownEngine.escape(lang))\""
            return "<div class=\"code\"\(label) data-l=\"\(line)\"><pre><code>\(body)</code></pre></div>\n"
        }

        private func quote(_ lines: [Line], line: Int) -> String {
            if let first = lines.first, let m = Self.match(Self.alertPattern, first.text), let kind = Self.group(m, 1, in: first.text) {
                let name = kind.lowercased()
                let body = blocks(Array(lines.dropFirst()), tight: false)
                return "<div class=\"alert alert-\(name)\" data-l=\"\(line)\"><p class=\"alert-title\">\(name.capitalized)</p>\(body)</div>\n"
            }
            return "<blockquote data-l=\"\(line)\">\n\(blocks(lines, tight: false))</blockquote>\n"
        }

        // MARK: Lists

        private func list(_ lines: [Line], from start: Int, marker first: Marker) -> (String, Int) {
            var items: [(lines: [Line], loose: Bool, task: Bool?)] = []
            var i = start
            var listLoose = false
            var current = first
            while true {
                var itemLines = [Line(text: current.rest, number: lines[i].number)]
                var j = i + 1
                var sawBlankInside = false
                var next: Int?
                var ended = false
                while j < lines.count {
                    let t = lines[j].text
                    if Self.isBlank(t) {
                        var k = j
                        while k < lines.count, Self.isBlank(lines[k].text) { k += 1 }
                        if k >= lines.count { j = k; ended = true; break }
                        let following = lines[k].text
                        if Self.indent(following) >= current.contentIndent {
                            for b in j..<k { itemLines.append(Line(text: "", number: lines[b].number)) }
                            if !(Self.marker(String(following.dropFirst(current.contentIndent))) != nil) { sawBlankInside = true }
                            j = k
                            continue
                        }
                        if let m = Self.marker(following), m.indent < current.contentIndent, sameList(m, first) {
                            listLoose = true
                            next = k
                        }
                        ended = true
                        j = k
                        break
                    }
                    if Self.indent(t) >= current.contentIndent {
                        itemLines.append(Line(text: String(t.dropFirst(current.contentIndent)), number: lines[j].number))
                        j += 1
                        continue
                    }
                    if let m = Self.marker(t), m.indent < current.contentIndent {
                        if sameList(m, first) { next = j }
                        ended = true
                        break
                    }
                    // Lazy continuation of a paragraph.
                    if let last = itemLines.last, !Self.isBlank(last.text), !interruptsParagraph(t), !Self.isFence(last.text), Self.indent(last.text) < 4 {
                        itemLines.append(Line(text: t.trimmingCharacters(in: .whitespaces), number: lines[j].number))
                        j += 1
                        continue
                    }
                    ended = true
                    break
                }
                _ = ended
                var task: Bool?
                if let firstLine = itemLines.first?.text {
                    if firstLine.hasPrefix("[ ] ") || firstLine == "[ ]" { task = false; itemLines[0].text = String(firstLine.dropFirst(min(4, firstLine.count))) }
                    else if firstLine.hasPrefix("[x] ") || firstLine.hasPrefix("[X] ") || firstLine == "[x]" || firstLine == "[X]" { task = true; itemLines[0].text = String(firstLine.dropFirst(min(4, firstLine.count))) }
                }
                while itemLines.last.map({ Self.isBlank($0.text) }) == true { itemLines.removeLast() }
                items.append((itemLines, sawBlankInside, task))
                guard let n = next else { i = j; break }
                i = n
                current = Self.marker(lines[n].text) ?? current
            }
            let loose = listLoose || items.contains { $0.loose }
            let tag = first.ordered ? "ol" : "ul"
            let startAttr = first.ordered && first.number != 1 ? " start=\"\(first.number)\"" : ""
            let hasTasks = items.contains { $0.task != nil }
            var html = "<\(tag)\(startAttr)\(hasTasks ? " class=\"tasks\"" : "") data-l=\"\(lines[start].number + 1)\">\n"
            for item in items {
                let body = blocks(item.lines, tight: !loose)
                let box = item.task.map { "<input type=\"checkbox\" disabled\($0 ? " checked" : "")> " } ?? ""
                let line = (item.lines.first?.number ?? 0) + 1
                html += "<li\(item.task != nil ? " class=\"task\"" : "") data-l=\"\(line)\">\(box)\(body.hasSuffix("\n") && !loose ? String(body.dropLast()) : body)</li>\n"
            }
            return (html + "</\(tag)>\n", i)
        }

        private func sameList(_ m: Marker, _ first: Marker) -> Bool { m.ordered == first.ordered && m.delimiter == first.delimiter && (m.ordered || m.text == first.text) }

        // MARK: Tables

        private func table(_ lines: [Line], from start: Int) -> (String, Int)? {
            let headerCells = Self.cells(lines[start].text)
            let delimiterCells = Self.cells(lines[start + 1].text)
            guard headerCells.count == delimiterCells.count, !headerCells.isEmpty else { return nil }
            let aligns: [String] = delimiterCells.map { cell in
                let c = cell.trimmingCharacters(in: .whitespaces)
                switch (c.hasPrefix(":"), c.hasSuffix(":")) {
                case (true, true): return "center"
                case (false, true): return "right"
                case (true, false): return "left"
                default: return ""
                }
            }
            func row(_ cells: [String], tag: String) -> String {
                var html = "<tr>"
                for index in 0..<headerCells.count {
                    let content = index < cells.count ? cells[index].trimmingCharacters(in: .whitespaces) : ""
                    let style = aligns[index].isEmpty ? "" : " style=\"text-align:\(aligns[index])\""
                    html += "<\(tag)\(style)>\(inline.render(content))</\(tag)>"
                }
                return html + "</tr>\n"
            }
            var html = "<div class=\"table-wrap\" data-l=\"\(lines[start].number + 1)\"><table>\n<thead>\n" + row(headerCells, tag: "th") + "</thead>\n<tbody>\n"
            var j = start + 2
            while j < lines.count, !Self.isBlank(lines[j].text), !Self.isFence(lines[j].text), Self.match(Self.atxPattern, lines[j].text) == nil, !Self.isQuote(lines[j].text) {
                html += row(Self.cells(lines[j].text), tag: "td")
                j += 1
            }
            return (html + "</tbody>\n</table></div>\n", j)
        }

        /// Splits a table row on pipes that are not escaped or inside a code span.
        static func cells(_ line: String) -> [String] {
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("|") { text.removeFirst() }
            var cells: [String] = []
            var current = ""
            var escaped = false
            var ticks = 0
            var chars = Array(text)
            if chars.last == "|", chars.dropLast().last != "\\" { chars.removeLast() }
            var index = 0
            while index < chars.count {
                let ch = chars[index]
                if escaped { current.append(ch); escaped = false; index += 1; continue }
                if ch == "\\" {
                    if index + 1 < chars.count, chars[index + 1] == "|" { current.append("|"); index += 2; continue }
                    current.append(ch); escaped = true; index += 1; continue
                }
                if ch == "`" { ticks = ticks == 0 ? 1 : 0 }
                if ch == "|", ticks == 0 { cells.append(current); current = "" } else { current.append(ch) }
                index += 1
            }
            cells.append(current)
            return cells
        }

        // MARK: Images

        /// The `src` to put on an image, or nil when it must not be shown (and why is counted).
        func imageSource(_ raw: String) -> (src: String, remote: Bool)? {
            let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            let lower = url.lowercased()
            if lower.hasPrefix("https://") {
                if options.allowRemoteImages { return (MarkdownEngine.escape(url.replacingOccurrences(of: " ", with: "%20")), true) }
                blockedRemote += 1
                return nil
            }
            if lower.hasPrefix("http://") || lower.hasPrefix("//") { blockedRemote += 1; return nil }
            if lower.hasPrefix("data:") { return nil }
            guard options.embedLocalImages else { return nil }
            var path = url
            if lower.hasPrefix("file://") { path = URL(string: url)?.path ?? "" }
            else if lower.contains(":") && !path.hasPrefix("/") { return nil }
            path = path.removingPercentEncoding ?? path
            if let q = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<q]) }
            let fileURL: URL
            if path.hasPrefix("/") { fileURL = URL(fileURLWithPath: path) }
            else if path.hasPrefix("~") { fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
            else if let base = options.baseDirectory { fileURL = base.appendingPathComponent(path) }
            else { return nil }
            guard let data = Self.readImage(fileURL.standardizedFileURL), embeddedBytes + data.count <= Self.embedBudget else { return nil }
            embeddedBytes += data.count
            guard let mime = Self.imageType(data) else { return nil }
            return ("data:\(mime);base64,\(data.base64EncodedString())", false)
        }

        private static func readImage(_ url: URL) -> Data? {
            guard ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "heic", "tif", "tiff"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
                  let size = values.fileSize, size > 0, size <= 12_000_000 else { return nil }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }

        /// What the bytes really are; a file that only has an image's name is never embedded.
        static func imageType(_ d: Data) -> String? {
            let b = [UInt8](d.prefix(16))
            guard b.count >= 4 else { return nil }
            if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
            if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
            if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
            if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
            if b.starts(with: [0x42, 0x4D]) { return "image/bmp" }
            if b.starts(with: [0x49, 0x49, 0x2A, 0x00]) || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
            if let head = String(data: d.prefix(512), encoding: .utf8)?.lowercased(), head.contains("<svg") { return "image/svg+xml" }
            return nil
        }

        // MARK: URLs in links

        /// A link target that is safe to put in `href`: web, mail and phone links, or something relative.
        static func safeLink(_ raw: String) -> String? {
            var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            if url.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) { return nil }
            if let colon = url.firstIndex(of: ":") {
                let scheme = url[..<colon].lowercased()
                let looksLikeScheme = !scheme.isEmpty && scheme.allSatisfy { $0.isLetter || $0.isNumber || "+.-".contains($0) } && (scheme.first?.isLetter ?? false)
                if looksLikeScheme, !["http", "https", "mailto", "tel"].contains(scheme) { return nil }
            }
            url = url.replacingOccurrences(of: " ", with: "%20")
            return MarkdownEngine.escape(url)
        }
    }
}
