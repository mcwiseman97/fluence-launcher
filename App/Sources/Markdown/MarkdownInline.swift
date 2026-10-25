import Foundation

extension MarkdownEngine {
    // MARK: - Inline

    /// Spans inside a block: emphasis, code, links, images, autolinks and the allowed bits of raw HTML.
    final class Inline {
        unowned let context: Context
        init(context: Context) { self.context = context }

        private enum Node {
            case text(String)
            case raw(String)
            case delim(Delim)
        }

        private struct Delim {
            var char: Character
            var count: Int
            let original: Int
            let canOpen: Bool
            let canClose: Bool
        }

        /// Where code spans close and brackets pair up, worked out once per piece of text so scanning stays linear.
        private struct Scan {
            var runs: [Int: [Int]] = [:]
            var pairs: [Int: Int] = [:]

            init(_ c: [Character]) {
                var i = 0
                while i < c.count {
                    if c[i] == "\\" { i += 2; continue }
                    if c[i] == "`" {
                        var n = 0
                        while i + n < c.count, c[i + n] == "`" { n += 1 }
                        runs[n, default: []].append(i)
                        i += n
                    } else { i += 1 }
                }
                var stack: [Int] = []
                i = 0
                while i < c.count {
                    switch c[i] {
                    case "\\": i += 2; continue
                    case "`":
                        var n = 0
                        while i + n < c.count, c[i + n] == "`" { n += 1 }
                        if let close = Self.close(runs, from: i + n, length: n) { i = close + n } else { i += n }
                        continue
                    case "[": stack.append(i)
                    case "]": if let open = stack.popLast() { pairs[open] = i }
                    default: break
                    }
                    i += 1
                }
            }

            static func close(_ runs: [Int: [Int]], from start: Int, length: Int) -> Int? {
                guard let positions = runs[length] else { return nil }
                var low = 0, high = positions.count
                while low < high {
                    let mid = (low + high) / 2
                    if positions[mid] >= start { high = mid } else { low = mid + 1 }
                }
                return low < positions.count ? positions[low] : nil
            }
        }

        private static let autolink = try! NSRegularExpression(pattern: #"^<([a-zA-Z][a-zA-Z0-9+.-]{1,31}:[^\s<>]*)>"#)
        private static let emailLink = try! NSRegularExpression(pattern: #"^<([a-zA-Z0-9._%+-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)>"#)
        private static let entity = try! NSRegularExpression(pattern: #"^&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z][a-zA-Z0-9]{1,31});"#)

        static func punctuation(_ c: Character?) -> Bool {
            guard let c else { return false }
            return c.isPunctuation || c.isSymbol
        }

        static func whitespace(_ c: Character?) -> Bool { c == nil || c!.isWhitespace }

        func render(_ text: String, links: Bool = true) -> String {
            let c = Array(text)
            let scan = Scan(c)
            var nodes: [Node] = []
            var buffer = ""
            func flush() {
                if !buffer.isEmpty { nodes.append(.text(MarkdownEngine.escape(buffer))); buffer = "" }
            }
            var i = 0
            while i < c.count {
                let ch = c[i]
                switch ch {
                case "\\":
                    if i + 1 < c.count, c[i + 1].isASCII, c[i + 1].isPunctuation || c[i + 1].isSymbol { buffer.append(c[i + 1]); i += 2 }
                    else if i + 1 < c.count, c[i + 1] == "\n" { flush(); nodes.append(.raw("<br>\n")); i += 2 }
                    else { buffer.append(ch); i += 1 }

                case "`":
                    var n = 0
                    while i + n < c.count, c[i + n] == "`" { n += 1 }
                    if let close = Scan.close(scan.runs, from: i + n, length: n) {
                        flush()
                        var code = String(c[(i + n)..<close]).replacingOccurrences(of: "\n", with: " ")
                        if code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" "), !code.allSatisfy({ $0 == " " }) { code = String(code.dropFirst().dropLast()) }
                        nodes.append(.raw("<code>\(MarkdownEngine.escape(code))</code>"))
                        i = close + n
                    } else {
                        buffer += String(repeating: "`", count: n)
                        i += n
                    }

                case "*", "_", "~":
                    var n = 0
                    while i + n < c.count, c[i + n] == ch { n += 1 }
                    if ch == "~", n > 2 { buffer += String(repeating: "~", count: n); i += n; break }
                    let before: Character? = i > 0 ? c[i - 1] : nil
                    let after: Character? = i + n < c.count ? c[i + n] : nil
                    let leftFlanking = !Self.whitespace(after) && (!Self.punctuation(after) || Self.whitespace(before) || Self.punctuation(before))
                    let rightFlanking = !Self.whitespace(before) && (!Self.punctuation(before) || Self.whitespace(after) || Self.punctuation(after))
                    let open: Bool, close: Bool
                    if ch == "_" {
                        open = leftFlanking && (!rightFlanking || Self.punctuation(before))
                        close = rightFlanking && (!leftFlanking || Self.punctuation(after))
                    } else { open = leftFlanking; close = rightFlanking }
                    flush()
                    nodes.append(.delim(Delim(char: ch, count: n, original: n, canOpen: open, canClose: close)))
                    i += n

                case "[", "!":
                    if ch == "!", !(i + 1 < c.count && c[i + 1] == "[") { buffer.append(ch); i += 1; break }
                    let isImage = ch == "!"
                    if !isImage && !links { buffer.append(ch); i += 1; break }
                    let open = isImage ? i + 1 : i
                    if let close = scan.pairs[open], let target = linkTarget(c, labelEnd: close, label: String(c[(open + 1)..<close])) {
                        flush()
                        let label = String(c[(open + 1)..<close])
                        if isImage {
                            nodes.append(.raw(image(alt: Self.plainText(label), url: target.url, title: target.title)))
                        } else if let href = Context.safeLink(target.url) {
                            let title = target.title.map { " title=\"\(MarkdownEngine.escape($0))\"" } ?? ""
                            nodes.append(.raw("<a href=\"\(href)\"\(title)>\(render(label, links: false))</a>"))
                        } else {
                            nodes.append(.raw(render(label, links: false)))
                        }
                        i = target.end
                    } else { buffer.append(ch); i += 1 }

                case "<":
                    let rest = String(c[i...].prefix(2000))
                    if links, let m = Context.match(Self.autolink, rest), let url = Context.group(m, 1, in: rest) {
                        if let href = Context.safeLink(url) {
                            flush()
                            nodes.append(.raw("<a href=\"\(href)\">\(MarkdownEngine.escape(url))</a>"))
                            i += m.range.length
                            break
                        }
                    }
                    if links, let m = Context.match(Self.emailLink, rest), let address = Context.group(m, 1, in: rest) {
                        flush()
                        nodes.append(.raw("<a href=\"mailto:\(MarkdownEngine.escape(address))\">\(MarkdownEngine.escape(address))</a>"))
                        i += m.range.length
                        break
                    }
                    if let (html, length) = Sanitizer.cleanTag(rest, context: context) {
                        flush()
                        nodes.append(.raw(html))
                        i += length
                    } else { buffer.append(ch); i += 1 }

                case "&":
                    let rest = String(c[i...].prefix(40))
                    if let m = Context.match(Self.entity, rest) {
                        flush()
                        nodes.append(.raw(String(rest.prefix(m.range.length))))
                        i += m.range.length
                    } else { buffer.append(ch); i += 1 }

                case "\n":
                    var trailing = 0
                    while buffer.hasSuffix(" ") { buffer.removeLast(); trailing += 1 }
                    flush()
                    nodes.append(trailing >= 2 ? .raw("<br>\n") : .text("\n"))
                    i += 1
                    while i < c.count, c[i] == " " { i += 1 }

                case "h", "w":
                    if links, i == 0 || !(c[i - 1].isLetter || c[i - 1].isNumber), let (url, length) = bareURL(c, at: i) {
                        flush()
                        let target = url.hasPrefix("www.") ? "https://" + url : url
                        if let href = Context.safeLink(target) {
                            nodes.append(.raw("<a href=\"\(href)\">\(MarkdownEngine.escape(url))</a>"))
                            i += length
                            break
                        }
                    }
                    buffer.append(ch)
                    i += 1

                default:
                    buffer.append(ch)
                    i += 1
                }
            }
            flush()
            resolveEmphasis(&nodes)
            return nodes.map(Self.html).joined()
        }

        private static func html(_ node: Node) -> String {
            switch node {
            case .text(let s), .raw(let s): return s
            case .delim(let d): return String(repeating: d.char, count: d.count)
            }
        }

        // MARK: Emphasis

        private func resolveEmphasis(_ nodes: inout [Node]) {
            var i = 0
            while i < nodes.count {
                guard case .delim(var closer) = nodes[i], closer.canClose, closer.count > 0 else { i += 1; continue }
                var found: Int?
                var j = i - 1
                while j >= 0 {
                    if case .delim(let opener) = nodes[j], opener.char == closer.char, opener.canOpen, opener.count > 0 {
                        let ruleOfThree = (opener.canClose || closer.canOpen) && (opener.original + closer.original) % 3 == 0 && !(opener.original % 3 == 0 && closer.original % 3 == 0)
                        let tildeMismatch = closer.char == "~" && opener.count != closer.count
                        if !ruleOfThree && !tildeMismatch { found = j; break }
                    }
                    j -= 1
                }
                guard let at = found, case .delim(var opener) = nodes[at] else { i += 1; continue }
                let use = closer.char == "~" ? closer.count : (opener.count >= 2 && closer.count >= 2 ? 2 : 1)
                let inner = nodes[(at + 1)..<i].map(Self.html).joined()
                let tag = closer.char == "~" ? "del" : (use == 2 ? "strong" : "em")
                nodes.replaceSubrange((at + 1)..<i, with: [.raw("<\(tag)>\(inner)</\(tag)>")])
                opener.count -= use
                closer.count -= use
                nodes[at] = .delim(opener)
                let closerIndex = at + 2
                nodes[closerIndex] = .delim(closer)
                i = closer.count == 0 ? closerIndex + 1 : closerIndex
            }
        }

        // MARK: Links and images

        private struct Target { var url: String; var title: String?; var end: Int }

        private func linkTarget(_ c: [Character], labelEnd: Int, label: String) -> Target? {
            let next = labelEnd + 1
            if next < c.count, c[next] == "(" { if let t = inlineTarget(c, from: next + 1) { return t } }
            if next < c.count, c[next] == "[", let close = (next + 1..<c.count).first(where: { c[$0] == "]" }) {
                let key = String(c[(next + 1)..<close])
                let reference = Context.refKey(key.isEmpty ? label : key)
                if let ref = context.references[reference] { return Target(url: ref.url, title: ref.title, end: close + 1) }
                return nil
            }
            if let ref = context.references[Context.refKey(label)], !label.isEmpty { return Target(url: ref.url, title: ref.title, end: labelEnd + 1) }
            return nil
        }

        private func inlineTarget(_ c: [Character], from start: Int) -> Target? {
            var i = start
            func skipSpace() { while i < c.count, c[i] == " " || c[i] == "\n" { i += 1 } }
            skipSpace()
            var url = ""
            if i < c.count, c[i] == "<" {
                i += 1
                while i < c.count, c[i] != ">", c[i] != "\n" { url.append(c[i]); i += 1 }
                guard i < c.count, c[i] == ">" else { return nil }
                i += 1
            } else {
                var depth = 0
                while i < c.count {
                    let ch = c[i]
                    if ch == "\\", i + 1 < c.count, c[i + 1].isPunctuation { url.append(c[i + 1]); i += 2; continue }
                    if ch == " " || ch == "\n" { break }
                    if ch == "(" { depth += 1 }
                    if ch == ")" { if depth == 0 { break }; depth -= 1 }
                    url.append(ch)
                    i += 1
                }
            }
            skipSpace()
            var title: String?
            if i < c.count, c[i] == "\"" || c[i] == "'" || c[i] == "(" {
                let closer: Character = c[i] == "(" ? ")" : c[i]
                i += 1
                var t = ""
                while i < c.count, c[i] != closer { if c[i] == "\\", i + 1 < c.count { i += 1 }; t.append(c[i]); i += 1 }
                guard i < c.count else { return nil }
                i += 1
                title = t
                skipSpace()
            }
            guard i < c.count, c[i] == ")" else { return nil }
            return Target(url: url, title: title, end: i + 1)
        }

        private func image(alt: String, url: String, title: String?) -> String {
            let titleAttr = title.map { " title=\"\(MarkdownEngine.escape($0))\"" } ?? ""
            if let source = context.imageSource(url) {
                let original = source.remote ? "" : " data-src=\"\(MarkdownEngine.escape(url))\""
                return "<img src=\"\(source.src)\"\(original) alt=\"\(MarkdownEngine.escape(alt))\"\(titleAttr)>"
            }
            let host = URL(string: url)?.host
            let note = host.map { "Image from \($0) not loaded" } ?? "Image not shown"
            let source = "![\(alt)](\(url)" + (title.map { " \"\($0)\"" } ?? "") + ")"
            return "<span class=\"blocked-img\" data-md=\"\(MarkdownEngine.escape(source))\" title=\"\(MarkdownEngine.escape(note))\">\(MarkdownEngine.escape(alt.isEmpty ? note : alt))</span>"
        }

        /// `https://…` or `www.…` in running text, without the punctuation that ends a sentence.
        private func bareURL(_ c: [Character], at i: Int) -> (String, Int)? {
            let head = String(c[i...].prefix(8)).lowercased()
            guard head.hasPrefix("http://") || head.hasPrefix("https://") || head.hasPrefix("www.") else { return nil }
            var end = i
            while end < c.count, !c[end].isWhitespace, c[end] != "<" { end += 1 }
            var chars = Array(c[i..<end])
            while let last = chars.last {
                if ".,:;!?\"'*_~".contains(last) { chars.removeLast() }
                else if last == ")" {
                    let opens = chars.filter { $0 == "(" }.count, closes = chars.filter { $0 == ")" }.count
                    if closes > opens { chars.removeLast() } else { break }
                } else { break }
            }
            let text = String(chars)
            guard text.count > 8 || (text.hasPrefix("www.") && text.count > 6) else { return nil }
            return (text, chars.count)
        }

        // MARK: Plain text

        /// The words of some Markdown, without its markup: for heading anchors, outlines and image descriptions.
        static func plainText(_ markdown: String) -> String {
            var s = markdown
            s = s.replacingOccurrences(of: #"!\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\[([^\]]*)\]\[[^\]]*\]"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"[`*~]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])"#, with: "", options: .regularExpression)
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - Raw HTML allow-list

    /// Rebuilds the raw HTML a document contains from a short list of tags and attributes. Everything else is shown as text.
    enum Sanitizer {
        static let allowed: Set<String> = [
            "a", "abbr", "b", "blockquote", "br", "caption", "center", "cite", "code", "dd", "del", "details", "div", "dl", "dt", "em",
            "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i", "img", "ins", "kbd", "li", "mark", "ol", "p", "pre",
            "q", "s", "samp", "small", "span", "strike", "strong", "sub", "summary", "sup", "table", "tbody", "td", "tfoot", "th", "thead",
            "tr", "u", "ul", "var",
        ]
        private static let voids: Set<String> = ["br", "hr", "img"]
        private static let tag = try! NSRegularExpression(
            pattern: #"^<(/?)([a-zA-Z][a-zA-Z0-9]*)((?:\s+[a-zA-Z_:][-a-zA-Z0-9_:.]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*)\s*(/?)>"#)
        private static let attribute = try! NSRegularExpression(pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#)
        private static let comment = try! NSRegularExpression(pattern: #"^<!--[\s\S]*?-->"#)
        private static let alignValues: Set<String> = ["left", "right", "center", "justify"]

        /// Cleans a stretch of HTML: allowed tags are rebuilt, comments dropped, everything else escaped.
        static func clean(_ html: String, context: Context) -> String {
            let chars = Array(html)
            var out = ""
            var text = ""
            func flush() { out += escapeKeepingEntities(text); text = "" }
            var i = 0
            while i < chars.count {
                if chars[i] == "<" {
                    let rest = String(chars[i...].prefix(4000))
                    if let m = Context.match(comment, rest) { flush(); i += m.range.length; continue }
                    if let (rebuilt, length) = cleanTag(rest, context: context) { flush(); out += rebuilt; i += length; continue }
                }
                text.append(chars[i])
                i += 1
            }
            flush()
            return out
        }

        static func escapeKeepingEntities(_ text: String) -> String {
            var out = ""
            let chars = Array(text)
            var i = 0
            while i < chars.count {
                if chars[i] == "&" {
                    let rest = String(chars[i...].prefix(40))
                    if let end = rest.firstIndex(of: ";"), rest.distance(from: rest.startIndex, to: end) > 1,
                       rest[rest.index(after: rest.startIndex)..<end].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "#" }) {
                        let length = rest.distance(from: rest.startIndex, to: end) + 1
                        out += String(chars[i..<(i + length)])
                        i += length
                        continue
                    }
                }
                out += MarkdownEngine.escape(String(chars[i]))
                i += 1
            }
            return out
        }

        /// One tag at the start of `text`: rebuilt with only the attributes allowed for it, and how many characters it took.
        static func cleanTag(_ text: String, context: Context) -> (String, Int)? {
            guard let m = Context.match(tag, text), let name = Context.group(m, 2, in: text)?.lowercased(), allowed.contains(name) else { return nil }
            let closing = !(Context.group(m, 1, in: text) ?? "").isEmpty
            let length = m.range.length
            if closing { return voids.contains(name) ? ("", length) : ("</\(name)>", length) }
            let attributeText = Context.group(m, 3, in: text) ?? ""
            var attrs: [String: String] = [:]
            for a in attribute.matches(in: attributeText, range: NSRange(attributeText.startIndex..., in: attributeText)) {
                guard let key = Context.group(a, 1, in: attributeText)?.lowercased() else { continue }
                attrs[key] = Context.group(a, 2, in: attributeText) ?? Context.group(a, 3, in: attributeText) ?? Context.group(a, 4, in: attributeText) ?? ""
            }
            var out = "<\(name)"
            func add(_ key: String, _ value: String) { out += " \(key)=\"\(MarkdownEngine.escape(value))\"" }
            func digits(_ v: String?) -> String? {
                guard let v, !v.isEmpty, v.count <= 6, v.allSatisfy({ $0.isNumber || $0 == "%" }) else { return nil }
                return v
            }
            if let title = attrs["title"] { add("title", title) }
            if let align = attrs["align"]?.lowercased(), alignValues.contains(align), ["p", "div", "td", "th", "img", "h1", "h2", "h3", "h4", "h5", "h6", "table", "tr"].contains(name) { add("align", align) }
            switch name {
            case "a":
                if let href = attrs["href"].flatMap({ Context.safeLink(Self.decode($0)) }) { out += " href=\"\(href)\"" }
            case "img":
                let alt = attrs["alt"] ?? ""
                if let source = context.imageSource(Self.decode(attrs["src"] ?? "")) {
                    out += " src=\"\(source.src)\""
                    add("alt", alt)
                    if let w = digits(attrs["width"]) { add("width", w) }
                    if let h = digits(attrs["height"]) { add("height", h) }
                } else {
                    return ("<span class=\"blocked-img\">\(MarkdownEngine.escape(alt.isEmpty ? "Image not shown" : alt))</span>", length)
                }
            case "td", "th":
                if let v = digits(attrs["colspan"]) { add("colspan", v) }
                if let v = digits(attrs["rowspan"]) { add("rowspan", v) }
            case "ol":
                if let v = digits(attrs["start"]) { add("start", v) }
            case "details":
                if attrs["open"] != nil { out += " open" }
            default: break
            }
            return (out + ">", length)
        }

        private static func decode(_ s: String) -> String {
            s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#38;", with: "&")
        }
    }

    // MARK: - Code colouring

    /// A small, fast highlighter for fenced code: comments, strings, numbers, keywords and calls, for common languages.
    enum Highlighter {
        private struct Language {
            var keywords: Set<String>
            var line: [String]
            var block: (String, String)?
            var extra: String = ""
            var caseless = false
        }

        private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

        private static let cLike = words("if else for while do switch case break continue return new class struct enum extends implements interface import export from default async await try catch finally throw typeof instanceof in of this super static const let var func function fn pub mod use impl trait where mut ref self Self type typealias protocol extension init deinit public private protected internal fileprivate open override final guard defer is as some any package go chan select range map del nil null undefined void true false yes no int float double bool char long short unsigned signed string byte using namespace template typename virtual operator inline sizeof extern volatile abstract readonly declare module require lambda def")
        private static let python = words("def class return if elif else for while in not and or is import from as with try except finally raise pass break continue lambda yield global nonlocal async await None True False self print del assert match case")
        private static let shell = words("if then else elif fi for while do done case esac function in echo cd export local return exit set unset source alias sudo git npm yarn pnpm brew cat grep sed awk curl ls mkdir rm cp mv chmod xcodebuild swift python python3 node make")
        private static let sql = words("select from where insert into values update set delete create table drop alter add join left right inner outer on group by order having limit offset and or not null as distinct union index primary key foreign references default is in like between exists case when then else end count sum avg min max")

        private static let languages: [String: Language] = {
            let slash = Language(keywords: cLike, line: ["//"], block: ("/*", "*/"))
            var table: [String: Language] = [:]
            for name in ["js", "javascript", "jsx", "ts", "typescript", "tsx", "swift", "c", "cpp", "c++", "h", "java", "kotlin", "go", "rust", "rs", "cs", "csharp", "php", "dart", "scala", "json", "json5", "jsonc", "objc", "m"] { table[name] = slash }
            table["css"] = Language(keywords: words("important"), line: [], block: ("/*", "*/"), extra: #"|(?<at>@[\w-]+)|(?<prop>[\w-]+(?=\s*:(?!:)))"#)
            table["scss"] = table["css"]; table["less"] = table["css"]
            for name in ["py", "python"] { table[name] = Language(keywords: python, line: ["#"], block: nil) }
            for name in ["sh", "bash", "zsh", "shell", "console", "fish"] { table[name] = Language(keywords: shell, line: ["#"], block: nil) }
            for name in ["rb", "ruby", "yaml", "yml", "toml", "ini", "conf", "dockerfile", "makefile", "make", "r", "perl", "pl"] { table[name] = Language(keywords: python.union(words("end do module begin unless elsif puts require true false nil")), line: ["#"], block: nil) }
            table["sql"] = Language(keywords: sql, line: ["--"], block: ("/*", "*/"), caseless: true)
            for name in ["html", "xml", "svg", "xhtml", "vue"] { table[name] = Language(keywords: [], line: [], block: ("<!--", "-->"), extra: #"|(?<tag></?[A-Za-z][\w:-]*)|(?<attr>[A-Za-z_:@][\w:.-]*(?==))"#) }
            return table
        }()

        nonisolated(unsafe) private static var cache: [String: NSRegularExpression] = [:]
        private static let lock = NSLock()

        private static func regex(for name: String, _ language: Language) -> NSRegularExpression? {
            lock.lock(); defer { lock.unlock() }
            if let cached = cache[name] { return cached }
            var parts: [String] = []
            if let block = language.block { parts.append("(?<c>" + NSRegularExpression.escapedPattern(for: block.0) + "[\\s\\S]*?(?:" + NSRegularExpression.escapedPattern(for: block.1) + "|\\z))") }
            if !language.line.isEmpty { parts.append("(?<c2>(?:" + language.line.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")[^\\n]*)") }
            parts.append(#"(?<s>"(?:[^"\\\n]|\\.)*"?|'(?:[^'\\\n]|\\.)*'?|`(?:[^`\\]|\\.)*`?)"#)
            var pattern = parts.joined(separator: "|")
            if !language.extra.isEmpty { pattern += language.extra }
            pattern += #"|(?<n>\b0[xX][0-9a-fA-F_]+\b|\b\d[\d_]*\.?\d*(?:[eE][+-]?\d+)?\b|#[0-9a-fA-F]{3,8}\b)|(?<w>[A-Za-z_$][\w$]*)"#
            let compiled = try? NSRegularExpression(pattern: pattern)
            if let compiled { cache[name] = compiled }
            return compiled
        }

        static func highlight(_ code: String, language name: String) -> String {
            guard let language = languages[name], code.utf16.count <= 60_000, let expression = regex(for: name, language) else {
                return MarkdownEngine.escape(code)
            }
            let ns = code as NSString
            var out = ""
            var position = 0
            func emit(_ kind: String?, _ range: NSRange) {
                let piece = MarkdownEngine.escape(ns.substring(with: range))
                out += kind.map { "<span class=\"\($0)\">\(piece)</span>" } ?? piece
            }
            for match in expression.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
                if match.range.location > position { emit(nil, NSRange(location: position, length: match.range.location - position)) }
                position = NSMaxRange(match.range)
                func has(_ group: String) -> Bool { match.range(withName: group).location != NSNotFound }
                var kind: String?
                if has("c") || has("c2") { kind = "tk-c" }
                else if has("s") { kind = "tk-s" }
                else if has("n") { kind = "tk-n" }
                else if name == "css", has("at") { kind = "tk-k" }
                else if name == "css", has("prop") { kind = "tk-p" }
                else if has("tag") { kind = "tk-t" }
                else if has("attr") { kind = "tk-a" }
                else if has("w") {
                    let word = ns.substring(with: match.range)
                    let key = language.caseless ? word.lowercased() : word
                    if language.keywords.contains(key) { kind = "tk-k" }
                    else if NSMaxRange(match.range) < ns.length, ns.character(at: NSMaxRange(match.range)) == 40 { kind = "tk-f" }
                    else if let first = word.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first), name != "json" { kind = "tk-t" }
                }
                emit(kind, match.range)
            }
            if position < ns.length { emit(nil, NSRange(location: position, length: ns.length - position)) }
            return out
        }
    }
}
