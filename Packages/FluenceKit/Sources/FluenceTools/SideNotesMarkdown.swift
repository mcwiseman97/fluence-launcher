import Foundation

// Side Notes' Markdown: what each line and span is, and the edits the editor makes. All ranges are UTF-16 (`NSRange`),
// as the text view uses them.

public enum SideMarkdown {
    public enum Kind: Equatable, Sendable {
        case text
        case heading(Int)
        case task(done: Bool)
        case bullet
        case numbered
        case quote
        case separator
        case codeFence
        case code
        /// A line that is only a picture: `![alt](path)`.
        case image(alt: String, path: String)
        /// A line that is only a link to a file or folder: `[name](file:///…)`.
        case file(name: String, path: String)
    }

    public struct Line: Equatable, Sendable {
        /// The line without its newline.
        public let range: NSRange
        public let kind: Kind
        /// Leading spaces and tabs.
        public let indent: Int
        /// Length of the marks after the indent ("- [ ] " is 6).
        public let marker: Int

        public var content: NSRange { NSRange(location: range.location + indent + marker, length: max(0, range.length - indent - marker)) }
        public var markerRange: NSRange { NSRange(location: range.location + indent, length: marker) }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }

    private static let heading = regex(#"^(#{1,6})[ \t]+"#)
    private static let task = regex(#"^(?:(?:[-*+] )?\[([ xX]?)\])(?: |$)"#)
    private static let bullet = regex(#"^[-*+•][ \t]+"#)
    private static let numbered = regex(#"^\d{1,3}[.)][ \t]+"#)
    private static let quote = regex(#"^>[ \t]?"#)
    private static let separator = regex(#"^(?:-{3,}|\*{3,}|_{3,})[ \t]*$"#)
    private static let image = regex(#"^!\[([^\]]*)\]\(([^)\s]+)\)[ \t]*$"#)
    private static let fileLink = regex(#"^\[([^\]]+)\]\((file:[^)\s]+)\)[ \t]*$"#)

    private static func whole(_ text: String) -> NSRange { NSRange(location: 0, length: (text as NSString).length) }

    public static func lines(_ text: String) -> [Line] {
        let ns = text as NSString
        var result: [Line] = []
        var location = 0
        var inCode = false
        repeat {
            var end = 0, contentsEnd = 0
            ns.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            let line = classify(ns.substring(with: range), at: range, inCode: inCode)
            if line.kind == .codeFence { inCode.toggle() }
            result.append(line)
            // A trailing newline leaves one more, empty, line.
            if end == ns.length, end > contentsEnd { result.append(Line(range: NSRange(location: end, length: 0), kind: inCode ? .code : .text, indent: 0, marker: 0)) }
            location = end
        } while location < ns.length
        return result
    }

    private static func classify(_ raw: String, at range: NSRange, inCode: Bool) -> Line {
        let indent = raw.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let rest = (raw as NSString).substring(from: indent)
        func made(_ kind: Kind, _ marker: Int) -> Line { Line(range: range, kind: kind, indent: indent, marker: marker) }
        if rest.hasPrefix("```") { return made(.codeFence, 0) }
        if inCode { return Line(range: range, kind: .code, indent: 0, marker: 0) }
        let all = whole(rest)
        let ns = rest as NSString
        if let m = image.firstMatch(in: rest, range: all) { return made(.image(alt: ns.substring(with: m.range(at: 1)), path: ns.substring(with: m.range(at: 2))), 0) }
        if let m = fileLink.firstMatch(in: rest, range: all) { return made(.file(name: ns.substring(with: m.range(at: 1)), path: ns.substring(with: m.range(at: 2))), 0) }
        if separator.firstMatch(in: rest, range: all) != nil { return made(.separator, 0) }
        if let m = heading.firstMatch(in: rest, range: all) { return made(.heading(m.range(at: 1).length), m.range.length) }
        if let m = task.firstMatch(in: rest, range: all) {
            let mark = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
            return made(.task(done: mark.lowercased() == "x"), m.range.length)
        }
        if let m = bullet.firstMatch(in: rest, range: all) { return made(.bullet, m.range.length) }
        if let m = numbered.firstMatch(in: rest, range: all) { return made(.numbered, m.range.length) }
        if let m = quote.firstMatch(in: rest, range: all) { return made(.quote, m.range.length) }
        return made(.text, 0)
    }

    // MARK: Spans

    public enum SpanKind: Equatable, Sendable {
        case bold, italic, strike, code, highlight, underline
        case link(String)
        case color(String)
    }

    public struct Span: Equatable, Sendable {
        public let kind: SpanKind
        public let range: NSRange
        /// The words between the marks.
        public let content: NSRange
        /// The marks, hidden unless the caret is inside.
        public var marks: [NSRange] {
            var result: [NSRange] = []
            if content.location > range.location { result.append(NSRange(location: range.location, length: content.location - range.location)) }
            if NSMaxRange(range) > NSMaxRange(content) { result.append(NSRange(location: NSMaxRange(content), length: NSMaxRange(range) - NSMaxRange(content))) }
            return result
        }
    }

    private static let codeSpan = regex(#"`([^`\n]+)`"#)
    private static let boldSpan = regex(#"(?<![\\*])\*\*(?=\S)([^\n]+?)(?<=\S)\*\*|(?<![\w\\])__(?=\S)([^\n]+?)(?<=\S)__(?!\w)"#)
    private static let italicSpan = regex(#"(?<![\\*\w])\*(?![\s*])([^*\n]+?)(?<![\s*])\*(?!\*)|(?<![\w\\_])_(?![\s_])([^_\n]+?)(?<![\s_])_(?!\w)"#)
    private static let strikeSpan = regex(#"~~(?=\S)([^\n]+?)(?<=\S)~~"#)
    private static let highlightSpan = regex(#"==(?=\S)([^=\n]+?)(?<=\S)=="#)
    private static let underlineSpan = regex(#"<u>([^<\n]+)</u>"#)
    private static let linkSpan = regex(#"(?<!!)\[([^\]\n]+)\]\(([^)\s]+)\)"#)
    private static let bareLink = regex(#"(?:https?://|fluence://|mailto:)[^\s<>()\[\]"']+[^\s<>()\[\]"'.,;:!?]"#)
    private static let colorCode = regex(#"(?<![\w#&/])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6})(?![\w])"#)

    /// Every span in the lines that take inline formatting.
    public static func spans(_ text: String, lines: [Line]) -> [Span] {
        let ns = text as NSString
        var result: [Span] = []
        for line in lines {
            switch line.kind {
            case .code, .codeFence, .separator, .image, .file: continue
            default: break
            }
            let area = line.content
            guard area.length > 0 else { continue }
            var taken: [NSRange] = []
            func free(_ range: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, range).length > 0 } }
            func group(_ m: NSTextCheckingResult) -> NSRange {
                for i in 1..<m.numberOfRanges where m.range(at: i).location != NSNotFound { return m.range(at: i) }
                return m.range
            }
            // Code and links are opaque: nothing inside them is formatting.
            for m in codeSpan.matches(in: text, range: area) {
                result.append(Span(kind: .code, range: m.range, content: group(m)))
                // A color code written as `#ff8800` still gets its swatch.
                for c in colorCode.matches(in: text, range: group(m)) { result.append(Span(kind: .color(ns.substring(with: c.range)), range: c.range, content: c.range)) }
                taken.append(m.range)
            }
            for m in linkSpan.matches(in: text, range: area) where free(m.range) {
                result.append(Span(kind: .link(ns.substring(with: m.range(at: 2))), range: m.range, content: m.range(at: 1)))
                taken.append(NSRange(location: NSMaxRange(m.range(at: 1)), length: NSMaxRange(m.range) - NSMaxRange(m.range(at: 1))))
            }
            for m in bareLink.matches(in: text, range: area) where free(m.range) {
                result.append(Span(kind: .link(ns.substring(with: m.range)), range: m.range, content: m.range))
                taken.append(m.range)
            }
            for m in colorCode.matches(in: text, range: area) where free(m.range) {
                result.append(Span(kind: .color(ns.substring(with: m.range)), range: m.range, content: m.range))
            }
            for (pattern, kind) in [(boldSpan, SpanKind.bold), (italicSpan, .italic), (strikeSpan, .strike), (highlightSpan, .highlight), (underlineSpan, .underline)] {
                for m in pattern.matches(in: text, range: area) {
                    let inner = group(m)
                    let opening = NSRange(location: m.range.location, length: inner.location - m.range.location)
                    let closing = NSRange(location: NSMaxRange(inner), length: NSMaxRange(m.range) - NSMaxRange(inner))
                    if free(opening) && free(closing) { result.append(Span(kind: kind, range: m.range, content: inner)) }
                }
            }
        }
        return result
    }

    // MARK: Plain words

    public static func title(of text: String) -> String {
        for line in lines(text) {
            switch line.kind {
            case .image(let alt, _): return alt.isEmpty ? "Picture" : alt
            case .file(let name, _): return name
            case .separator, .codeFence: continue
            default:
                let words = strip((text as NSString).substring(with: line.content)).trimmingCharacters(in: .whitespaces)
                if !words.isEmpty { return String(words.prefix(80)) }
            }
        }
        return "Empty note"
    }

    /// Inline marks removed.
    public static func strip(_ line: String) -> String {
        var text = line
        let spans = spans(text, lines: lines(text))
        let marks = spans.flatMap(\.marks).sorted { $0.location > $1.location }
        let mutable = NSMutableString(string: text)
        var floor = Int.max
        for mark in marks where NSMaxRange(mark) <= floor {
            mutable.deleteCharacters(in: mark)
            floor = mark.location
        }
        text = mutable as String
        return text
    }

    public static func taskCounts(_ text: String) -> (done: Int, total: Int) {
        var done = 0, total = 0
        for line in lines(text) {
            if case .task(let checked) = line.kind { total += 1; if checked { done += 1 } }
        }
        return (done, total)
    }

    // MARK: Edits

    /// A change to the text, and where the selection goes after it.
    public struct Edit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
        public let selection: NSRange

        public init(range: NSRange, replacement: String, selection: NSRange) {
            self.range = range; self.replacement = replacement; self.selection = selection
        }

        public func applied(to text: String) -> String { (text as NSString).replacingCharacters(in: range, with: replacement) }
    }

    private static func line(at location: Int, in lines: [Line]) -> Int {
        lines.lastIndex { $0.range.location <= location } ?? 0
    }

    private static func touched(_ selection: NSRange, _ lines: [Line]) -> ClosedRange<Int> {
        let first = line(at: selection.location, in: lines)
        // A selection ending at the start of a line doesn't include that line.
        let last = line(at: selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location, in: lines)
        return first...max(first, last)
    }

    /// Rewrites each selected line and keeps the caret in step with the words.
    private static func rewrite(_ text: String, _ selection: NSRange, _ change: (Line, String, Int) -> String) -> Edit? {
        let all = lines(text)
        let ns = text as NSString
        let span = touched(selection, all)
        let start = all[span.lowerBound].range.location
        let end = NSMaxRange(all[span.upperBound].range)
        let range = NSRange(location: start, length: end - start)
        var parts: [String] = []
        var firstDelta = 0
        for (offset, index) in span.enumerated() {
            let old = ns.substring(with: all[index].range)
            let new = change(all[index], old, offset)
            if offset == 0 { firstDelta = (new as NSString).length - (old as NSString).length }
            parts.append(new)
        }
        let replacement = parts.joined(separator: "\n")
        guard replacement != ns.substring(with: range) else { return nil }
        let after: NSRange
        if selection.length == 0 {
            let caret = max(start, min(selection.location + firstDelta, start + (replacement as NSString).length))
            after = NSRange(location: caret, length: 0)
        } else {
            after = NSRange(location: start, length: (replacement as NSString).length)
        }
        return Edit(range: range, replacement: replacement, selection: after)
    }

    public enum LineStyle: Sendable, Equatable { case plain, task, bullet, numbered, quote, heading(Int) }

    /// Turns the selected lines into a style, or back to plain when they all have it already.
    public static func set(_ style: LineStyle, in text: String, selection: NSRange) -> Edit? {
        let all = lines(text)
        func has(_ line: Line) -> Bool {
            switch (style, line.kind) {
            case (.task, .task), (.bullet, .bullet), (.numbered, .numbered), (.quote, .quote): true
            case (.heading(let a), .heading(let b)): a == b
            default: false
            }
        }
        let remove = style == .plain || touched(selection, all).allSatisfy { has(all[$0]) }
        return rewrite(text, selection) { line, old, offset in
            let ns = old as NSString
            let indent = ns.substring(to: line.indent)
            let body = ns.substring(from: line.indent + line.marker)
            if remove { return indent + body }
            switch style {
            case .plain: return indent + body
            case .task: if case .task = line.kind { return old }; return indent + "- [ ] " + body
            case .bullet: return indent + "- " + body
            case .numbered: return indent + "\(offset + 1). " + body
            case .quote: return indent + "> " + body
            case .heading(let level): return indent + String(repeating: "#", count: level) + " " + body
            }
        }
    }

    /// Checks or unchecks the to-do on the line at `location`.
    public static func toggleTask(in text: String, at location: Int, selection: NSRange) -> Edit? {
        let all = lines(text)
        let line = all[line(at: location, in: all)]
        guard case .task(let done) = line.kind else { return nil }
        let marker = (text as NSString).substring(with: line.markerRange)
        guard let open = marker.firstIndex(of: "["), let close = marker.firstIndex(of: "]") else { return nil }
        let new = String(marker[...open]) + (done ? " " : "x") + String(marker[close...])
        let delta = (new as NSString).length - line.marker
        var after = selection
        if after.location >= NSMaxRange(line.markerRange) { after.location += delta }
        return Edit(range: line.markerRange, replacement: new, selection: after)
    }

    /// Removes every checked to-do line.
    public static func clearCompleted(_ text: String) -> Edit? {
        let kept = lines(text).filter { if case .task(true) = $0.kind { return false }; return true }
        let ns = text as NSString
        let result = kept.map { ns.substring(with: $0.range) }.joined(separator: "\n")
        guard result != text else { return nil }
        return Edit(range: NSRange(location: 0, length: ns.length), replacement: result,
                    selection: NSRange(location: (result as NSString).length, length: 0))
    }

    /// Strips inline marks and line marks from the selected lines (to-dos stay to-dos: they are content, not looks).
    public static func clearFormatting(in text: String, selection: NSRange) -> Edit? {
        rewrite(text, selection) { line, old, _ in
            let ns = old as NSString
            switch line.kind {
            case .task, .bullet, .numbered:
                return ns.substring(to: line.indent + line.marker) + strip(ns.substring(from: line.indent + line.marker))
            case .heading, .quote:
                return strip(ns.substring(from: line.indent + line.marker))
            case .text:
                return strip(old)
            default:
                return old
            }
        }
    }

    public static func indent(in text: String, selection: NSRange, outward: Bool) -> Edit? {
        rewrite(text, selection) { _, old, _ in
            if !outward { return "  " + old }
            if old.hasPrefix("\t") { return String(old.dropFirst()) }
            return String(old.dropFirst(min(2, old.prefix { $0 == " " }.count)))
        }
    }

    /// Moves the selected lines up or down by one.
    public static func moveLines(in text: String, selection: NSRange, down: Bool) -> Edit? {
        let all = lines(text)
        let ns = text as NSString
        let span = touched(selection, all)
        guard down ? span.upperBound < all.count - 1 : span.lowerBound > 0 else { return nil }
        let other = down ? span.upperBound + 1 : span.lowerBound - 1
        let first = min(other, span.lowerBound), last = max(other, span.upperBound)
        let start = all[first].range.location
        let range = NSRange(location: start, length: NSMaxRange(all[last].range) - start)
        let moving = span.map { ns.substring(with: all[$0].range) }
        let swapped = ns.substring(with: all[other].range)
        let replacement = (down ? [swapped] + moving : moving + [swapped]).joined(separator: "\n")
        let shift = down ? (swapped as NSString).length + 1 : -((swapped as NSString).length + 1)
        return Edit(range: range, replacement: replacement, selection: NSRange(location: selection.location + shift, length: selection.length))
    }

    /// Puts marks around the selection, or takes them off when they are already there.
    public static func wrap(_ mark: String, closing: String? = nil, in text: String, selection: NSRange) -> Edit {
        let closing = closing ?? mark
        let ns = text as NSString
        let open = (mark as NSString).length, close = (closing as NSString).length
        let chosen = ns.substring(with: selection)
        if selection.location >= open, NSMaxRange(selection) + close <= ns.length,
           ns.substring(with: NSRange(location: selection.location - open, length: open)) == mark,
           ns.substring(with: NSRange(location: NSMaxRange(selection), length: close)) == closing {
            return Edit(range: NSRange(location: selection.location - open, length: selection.length + open + close), replacement: chosen,
                        selection: NSRange(location: selection.location - open, length: selection.length))
        }
        if chosen.hasPrefix(mark), chosen.hasSuffix(closing), selection.length >= open + close {
            let inner = (chosen as NSString).substring(with: NSRange(location: open, length: selection.length - open - close))
            return Edit(range: selection, replacement: inner, selection: NSRange(location: selection.location, length: (inner as NSString).length))
        }
        return Edit(range: selection, replacement: mark + chosen + closing, selection: NSRange(location: selection.location + open, length: selection.length))
    }

    public static func insertSeparator(in text: String, selection: NSRange) -> Edit {
        let all = lines(text)
        let current = all[line(at: selection.location, in: all)]
        if current.range.length == 0 {
            return Edit(range: current.range, replacement: "---\n", selection: NSRange(location: current.range.location + 4, length: 0))
        }
        let end = NSMaxRange(current.range)
        return Edit(range: NSRange(location: end, length: 0), replacement: "\n---\n", selection: NSRange(location: end + 5, length: 0))
    }

    /// Return inside a list starts the next item; on an empty item it ends the list. Nil means a plain new line.
    public static func returnEdit(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let all = lines(text)
        let line = all[line(at: selection.location, in: all)]
        switch line.kind {
        case .task, .bullet, .numbered, .quote: break
        default: return nil
        }
        guard selection.location >= NSMaxRange(line.markerRange) else { return nil }
        if line.content.length == 0 {
            return Edit(range: line.range, replacement: "", selection: NSRange(location: line.range.location, length: 0))
        }
        let ns = text as NSString
        let indent = ns.substring(with: NSRange(location: line.range.location, length: line.indent))
        var marker = ns.substring(with: line.markerRange)
        if case .task = line.kind {
            marker = marker.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]").replacingOccurrences(of: "[]", with: "[ ]")
        }
        if case .numbered = line.kind, let number = Int(marker.prefix { $0.isNumber }) {
            marker = "\(number + 1)" + marker.drop { $0.isNumber }
        }
        if !marker.hasSuffix(" ") { marker += " " }
        let added = "\n" + indent + marker
        return Edit(range: selection, replacement: added, selection: NSRange(location: selection.location + (added as NSString).length, length: 0))
    }

    /// Backspace right after a line's hidden marks removes the marks, not one invisible character of them.
    public static func backspaceEdit(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0, selection.location > 0 else { return nil }
        let all = lines(text)
        let line = all[line(at: selection.location, in: all)]
        switch line.kind {
        case .task, .bullet, .quote, .heading:
            guard selection.location == NSMaxRange(line.markerRange), line.marker > 0 else { return nil }
            return Edit(range: line.markerRange, replacement: "", selection: NSRange(location: line.markerRange.location, length: 0))
        case .image, .file:
            // The line shows as one object, so it goes as one.
            guard selection.location == NSMaxRange(line.range) else { return nil }
            return Edit(range: line.range, replacement: "", selection: NSRange(location: line.range.location, length: 0))
        default:
            return nil
        }
    }

    // MARK: Links to files

    public static func fileLine(for url: URL) -> String {
        let name = url.lastPathComponent.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "[\(name)](\(escaped(url)))"
    }

    public static func imageLine(alt: String, path: String) -> String {
        "![\(alt.replacingOccurrences(of: "]", with: ")"))](\(path))"
    }

    /// A file URL with the characters a Markdown link can't hold percent-encoded.
    private static func escaped(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }
}

/// Recognizes ⌃⌥⌘ pressed and released with nothing else. Any other modifier on the way (the Hyper key adds ⇧) spoils
/// the whole press until every modifier is up again.
public struct SideModifierTap: Sendable {
    private var downAt: Double?
    private var spoiled = false

    public init() {}

    /// Feed every modifier change. Returns how long the three were held when this change completes a tap.
    public mutating func change(threeDown: Bool, extra: Bool, none: Bool, time: Double) -> Double? {
        if none {
            defer { downAt = nil; spoiled = false }
            guard !spoiled, !extra, let downAt, time - downAt < 0.8 else { return nil }
            return time - downAt
        }
        if extra { spoiled = true }
        if threeDown, downAt == nil { downAt = time }
        return nil
    }
}
