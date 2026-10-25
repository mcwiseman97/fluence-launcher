import AppKit
import SwiftUI

enum CanvasFormat {
    private static let weekday: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE"; return f }()
    private static let monthDay: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d"; return f }()
    private static let time: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f }()

    /// "Today 11:59 PM", "Tomorrow", "Fri 11:59 PM", "Nov 3".
    static func due(_ date: Date?) -> String {
        guard let date else { return "No due date" }
        let calendar = Calendar.current
        let clock = time.string(from: date)
        if calendar.isDateInToday(date) { return "Today " + clock }
        if calendar.isDateInTomorrow(date) { return "Tomorrow " + clock }
        if calendar.isDateInYesterday(date) { return "Yesterday " + clock }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 99
        if days > 0 && days < 7 { return weekday.string(from: date) + " " + clock }
        return monthDay.string(from: date) + " " + clock
    }

    /// Compact, for tiles: "2h", "Tue", "Nov 3".
    static func short(_ date: Date) -> String {
        let interval = date.timeIntervalSinceNow
        if interval < 0 { return "late" }
        if interval < 3600 { return "\(max(1, Int(interval / 60)))m" }
        if interval < 86_400 { return "\(Int(interval / 3600))h" }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: date)).day ?? 0
        if days < 7 { return weekday.string(from: date) }
        return monthDay.string(from: date)
    }

    /// "in 3 hours", "2 days late".
    static func countdown(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func points(_ value: Double?) -> String {
        guard let value else { return "" }
        return CanvasStore.number(value) + (value == 1 ? " pt" : " pts")
    }

    private static let palette: [Color] = [
        Color(light: 0x2D6CDF, dark: 0x6FA0FF), Color(light: 0xD9730D, dark: 0xFFA14D), Color(light: 0x1E8E3E, dark: 0x57D17A),
        Color(light: 0x8E44AD, dark: 0xC58BE6), Color(light: 0xC62828, dark: 0xFF7B7B), Color(light: 0x00838F, dark: 0x4DD0E1),
        Color(light: 0xB59B00, dark: 0xE8CF4A), Color(light: 0x5D4037, dark: 0xBCAAA4),
    ]
    /// A steady colour per course (the same course is always the same colour).
    static func color(for courseId: Int) -> Color { palette[abs(courseId) % palette.count] }

    static func gradeColor(_ percent: Double?) -> Color {
        guard let percent else { return .secondary }
        switch percent {
        case 90...: return WDStyle.good
        case 80..<90: return Color(light: 0x4C9A2A, dark: 0x8AD65C)
        case 70..<80: return WDStyle.warn
        default: return WDStyle.danger
        }
    }

    static func size(_ bytes: Int64?) -> String { bytes.map { ToolFormat.bytes($0) } ?? "" }
}

/// Canvas pages and announcements are HTML. This turns them into safe Markdown (no scripts, no images, only web and
/// mail links) that Text can show, without loading a web view.
enum CanvasHTML {
    static func markdown(_ html: String?) -> String {
        guard var s = html, !s.isEmpty else { return "" }
        func replace(_ pattern: String, _ template: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        replace("<(script|style|head|svg|iframe)[^>]*>.*?</\\1>", "")
        replace("<!--.*?-->", "")
        replace("<a\\s[^>]*href=[\"']([^\"']+)[\"'][^>]*>(.*?)</a>", "\u{1}$1\u{2}$2\u{3}")
        replace("<h[1-2][^>]*>(.*?)</h[1-2]>", "\n\n## $1\n\n")
        replace("<h[3-6][^>]*>(.*?)</h[3-6]>", "\n\n**$1**\n\n")
        replace("<(strong|b)[^>]*>(.*?)</\\1>", "**$2**")
        replace("<(em|i)[^>]*>(.*?)</\\1>", "*$2*")
        replace("<br\\s*/?>", "\n")
        replace("<li[^>]*>", "\n• ")
        replace("</(p|div|tr|ul|ol|table|blockquote)>", "\n\n")
        replace("</t[dh]>", "  ")
        replace("<[^>]+>", "")
        s = decodeEntities(s)
        // Rebuild links after the other tags are gone; only http(s) and mailto survive.
        if let regex = try? NSRegularExpression(pattern: "\u{1}([^\u{2}]*)\u{2}([^\u{3}]*)\u{3}") {
            let ns = s as NSString
            var out = "", last = 0
            for match in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let url = decodeEntities(ns.substring(with: match.range(at: 1))).trimmingCharacters(in: .whitespaces)
                let label = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                let safe = url.lowercased().hasPrefix("http://") || url.lowercased().hasPrefix("https://") || url.lowercased().hasPrefix("mailto:")
                let escaped = url.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: "(", with: "%28")
                out += safe && !label.isEmpty ? "[\(label.replacingOccurrences(of: "]", with: ""))](\(escaped))" : label
                last = match.range.location + match.range.length
            }
            out += ns.substring(from: last)
            s = out
        }
        s = s.replacingOccurrences(of: "\u{1}", with: "").replacingOccurrences(of: "\u{2}", with: "").replacingOccurrences(of: "\u{3}", with: "")
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")
        if let regex = try? NSRegularExpression(pattern: "[ \\t]+\n") { s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n") }
        if let regex = try? NSRegularExpression(pattern: "\n{3,}") { s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "\n\n") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func plain(_ html: String?) -> String {
        let md = markdown(html)
        return md.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "## ", with: "")
    }

    private static func decodeEntities(_ text: String) -> String {
        var s = text
        for (entity, char) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                               ("&ndash;", "–"), ("&mdash;", "—"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = s as NSString
            var out = "", last = 0
            for match in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                let hex = ns.substring(with: match.range(at: 1)) == "x"
                if let code = UInt32(ns.substring(with: match.range(at: 2)), radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) { out.unicodeScalars.append(scalar) }
                last = match.range.location + match.range.length
            }
            s = out + ns.substring(from: last)
        }
        return s
    }
}

/// Renders converted HTML as paragraphs with clickable links.
struct CanvasRichText: View {
    let html: String?
    var empty = "Nothing here."
    var body: some View {
        let md = CanvasHTML.markdown(html)
        if md.isEmpty {
            Text(empty).font(.callout).foregroundStyle(WDStyle.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(md.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, block in
                    if block.hasPrefix("## ") {
                        Text(Self.attributed(String(block.dropFirst(3)))).font(.system(size: 15, weight: .semibold))
                    } else {
                        Text(Self.attributed(block)).font(.system(size: 13)).lineSpacing(2)
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
