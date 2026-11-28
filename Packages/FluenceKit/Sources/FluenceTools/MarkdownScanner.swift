import Foundation

// The Markdown reading shared by Quick Notes, the notch scratchpad and Side Notes. `LiveMarkdown` in the app styles what
// this finds.

/// One piece of Markdown found in a note: a block marker (heading, quote, list
/// item) or an inline span (bold, italic, strike, code).
public struct MarkdownToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(Int), quote, bullet, ordered, bold, italic, strike, code, fence, fenced
    }
    public var kind: Kind
    /// The line for block tokens, the whole span (markers included) for inline ones.
    public var range: NSRange
    /// Characters that disappear once the token is formatted.
    public var markers: [NSRange]
    /// The text those markers wrap.
    public var content: NSRange

    public init(kind: Kind, range: NSRange, markers: [NSRange], content: NSRange) {
        self.kind = kind; self.range = range; self.markers = markers; self.content = content
    }
}

public enum MarkdownScanner {
    // MARK: Parsing

    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})([ \t]+)(.*)$"#)
    private static let quote = try! NSRegularExpression(pattern: #"^>[ \t]?"#)
    private static let bullet = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+])([ \t]+)(?!\[[ xX]?\](?:[ \t]|$))"#)
    private static let ordered = try! NSRegularExpression(pattern: #"^([ \t]*)(\d{1,9}[.)])([ \t]+)"#)
    private static let fence = try! NSRegularExpression(pattern: #"^[ \t]*(```|~~~)"#)
    private static let code = try! NSRegularExpression(pattern: #"(?<!`)(`)([^`\n]+)(`)(?!`)"#)
    private static let bold = try! NSRegularExpression(pattern: #"(?<![\\*\w])(\*\*)(?=\S)(.+?)(?<=\S)(\*\*)(?![*\w])"#)
    private static let italicStar = try! NSRegularExpression(pattern: #"(?<![\\*\w])(\*)(?=[^\s*])(.+?)(?<=[^\s*])(\*)(?![*\w])"#)
    private static let italicUnderscore = try! NSRegularExpression(pattern: #"(?<![\\_\w])(_)(?=[^\s_])(.+?)(?<=[^\s_])(_)(?![_\w])"#)
    private static let strike = try! NSRegularExpression(pattern: #"(?<![\\~])(~~)(?=\S)(.+?)(?<=\S)(~~)(?!~)"#)

    /// `skip` holds the start offsets of lines in math or code sections, where
    /// `*` and `#` mean something else.
    public static func parse(_ text: String, skippingLinesAt skip: Set<Int> = []) -> [MarkdownToken] {
        let source = text as NSString
        guard source.length > 0 else { return [] }
        var tokens: [MarkdownToken] = []
        var inFence = false
        var location = 0
        while location < source.length {
            if location & 0xFF == 0, Task.isCancelled { return [] }
            let lineRange = source.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            var line = lineRange
            while line.length > 0, [10, 13].contains(source.character(at: NSMaxRange(line) - 1)) { line.length -= 1 }
            if skip.contains(line.location) { continue }
            let content = source.substring(with: line)
            let whole = NSRange(location: 0, length: (content as NSString).length)

            if fence.firstMatch(in: content, range: whole) != nil {
                inFence.toggle()
                tokens.append(MarkdownToken(kind: .fence, range: line, markers: [], content: line))
                continue
            }
            if inFence {
                tokens.append(MarkdownToken(kind: .fenced, range: line, markers: [], content: line))
                continue
            }

            var inline = line
            func shifted(_ range: NSRange) -> NSRange { NSRange(location: line.location + range.location, length: range.length) }
            if let match = heading.firstMatch(in: content, range: whole) {
                let marks = NSRange(location: line.location, length: match.range(at: 1).length + match.range(at: 2).length)
                let level = match.range(at: 1).length
                tokens.append(MarkdownToken(kind: .heading(level), range: line, markers: [marks],
                                            content: shifted(match.range(at: 3))))
                inline = shifted(match.range(at: 3))
            } else if let match = quote.firstMatch(in: content, range: whole) {
                tokens.append(MarkdownToken(kind: .quote, range: line, markers: [shifted(match.range)],
                                            content: NSRange(location: line.location + match.range.length, length: line.length - match.range.length)))
                inline = NSRange(location: line.location + match.range.length, length: line.length - match.range.length)
            } else if let match = bullet.firstMatch(in: content, range: whole) ?? ordered.firstMatch(in: content, range: whole) {
                let isBullet = match.numberOfRanges > 2 && "-*+".contains((content as NSString).substring(with: match.range(at: 2)))
                let marker = shifted(match.range(at: 2))
                let end = match.range.location + match.range.length
                tokens.append(MarkdownToken(kind: isBullet ? .bullet : .ordered, range: line, markers: [marker],
                                            content: NSRange(location: line.location + end, length: line.length - end)))
                inline = NSRange(location: line.location + end, length: line.length - end)
            }
            guard inline.length > 0 else { continue }

            // Code spans win: nothing inside backticks is formatted.
            var claimed: [NSRange] = []
            var spans: [MarkdownToken] = []
            func collect(_ regex: NSRegularExpression, _ kind: MarkdownToken.Kind, respecting claim: Bool) {
                for match in regex.matches(in: text, range: inline) {
                    guard match.range(at: 2).length > 0 else { continue }
                    if claim, claimed.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
                    spans.append(MarkdownToken(kind: kind, range: match.range,
                                               markers: [match.range(at: 1), match.range(at: 3)], content: match.range(at: 2)))
                }
            }
            collect(code, .code, respecting: false)
            claimed = spans.map(\.range)
            collect(bold, .bold, respecting: true)
            collect(italicStar, .italic, respecting: true)
            collect(italicUnderscore, .italic, respecting: true)
            collect(strike, .strike, respecting: true)
            tokens += spans
        }
        return tokens
    }
}
