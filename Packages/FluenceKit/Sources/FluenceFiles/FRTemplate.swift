import Foundation

/// What a template can draw on when it is filled in.
public struct FRTemplateContext: Sendable {
    public var facts: FRFacts
    public var insight: FRInsight?
    /// The pick of an AI category condition, if a rule had one.
    public var category: String?
    public var now: Date
    public init(facts: FRFacts, insight: FRInsight? = nil, category: String? = nil, now: Date = Date()) {
        self.facts = facts; self.insight = insight; self.category = category; self.now = now
    }
}

/// Name and folder templates: `{ai.title}`, `{date:MMM d, yyyy}`, `{name}` and the rest. A token with nothing to say
/// (no camera on a PDF) disappears, and the separators around it are tidied away.
public enum FRTemplate {
    public struct Token: Sendable, Identifiable {
        public var id: String { token }
        public let token: String
        public let insert: String
        public let title: String
        public let detail: String
    }

    public static let defaultDateFormat = "MMM d, yyyy"

    public static let tokens: [Token] = [
        Token(token: "ai.title", insert: "{ai.title}", title: "AI title", detail: "3 to 8 plain words saying what it is, like “Golden retriever on the beach”"),
        Token(token: "ai.description", insert: "{ai.description}", title: "AI description", detail: "One sentence describing the file"),
        Token(token: "ai.category", insert: "{ai.category}", title: "AI category", detail: "The category an “AI picks a category” condition chose"),
        Token(token: "ai.date", insert: "{ai.date}", title: "Date in the content", detail: "A date the file itself is about (a receipt's date), in words"),
        Token(token: "name", insert: "{name}", title: "Current name", detail: "The name without its extension"),
        Token(token: "date", insert: "{date}", title: "Date", detail: "Date taken, else created, in words. {date:yyyy-MM-dd} for any other format"),
        Token(token: "taken", insert: "{taken}", title: "Date taken", detail: "When a photo or video was taken"),
        Token(token: "created", insert: "{created}", title: "Date created", detail: "When the file was created"),
        Token(token: "modified", insert: "{modified}", title: "Date modified", detail: "When the file last changed"),
        Token(token: "added", insert: "{added}", title: "Date added", detail: "When the file arrived in its folder"),
        Token(token: "now", insert: "{now}", title: "Today", detail: "Today's date"),
        Token(token: "camera", insert: "{camera}", title: "Camera", detail: "Make and model, like Apple iPhone 16 Pro"),
        Token(token: "size", insert: "{size}", title: "Dimensions", detail: "Pixels, like 4032 x 3024"),
        Token(token: "text", insert: "{text}", title: "First line of text", detail: "The title-like first line of a document or screenshot"),
        Token(token: "words", insert: "{words:6}", title: "First words", detail: "The first words of the file's text"),
        Token(token: "source", insert: "{source}", title: "Website", detail: "The site a download came from, like canvas.instructure.com"),
        Token(token: "parent", insert: "{parent}", title: "Folder name", detail: "The folder the file is in"),
        Token(token: "kind", insert: "{kind}", title: "Kind", detail: "Image, PDF, Screenshot…"),
        Token(token: "ext", insert: "{ext}", title: "Extension", detail: "Without the dot; the extension is kept on the file anyway"),
    ]

    public static func usesAI(_ template: String) -> Bool { template.contains("{ai.") }

    /// Fills in a template. Unknown tokens are left out.
    public static func render(_ template: String, _ ctx: FRTemplateContext) -> String {
        var out = ""
        var i = template.startIndex
        while i < template.endIndex {
            let c = template[i]
            if c == "{", let close = template[i...].firstIndex(of: "}") {
                let body = String(template[template.index(after: i)..<close])
                let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
                out += value(parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? "", parts.count > 1 ? parts[1] : nil, ctx)
                i = template.index(after: close)
            } else {
                out.append(c)
                i = template.index(after: i)
            }
        }
        return tidy(out)
    }

    static func value(_ token: String, _ arg: String?, _ ctx: FRTemplateContext) -> String {
        let f = ctx.facts
        func date(_ d: Date?) -> String {
            guard let d else { return "" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = (arg?.isEmpty == false ? arg! : defaultDateFormat)
            return formatter.string(from: d)
        }
        switch token {
        case "ai.title": return ctx.insight.map { FRNames.plainTitle($0.title) } ?? ""
        case "ai.description": return ctx.insight?.summary ?? ""
        case "ai.category": return ctx.category ?? ""
        case "ai.date": return ctx.insight?.contentDate ?? ""
        case "name": return f.baseName
        case "ext": return f.fileExtension
        case "parent": return f.parentName
        case "kind": return f.kind.title
        case "date": return date(f.taken ?? f.content?.taken ?? f.created ?? f.added)
        case "taken": return date(f.taken ?? f.content?.taken)
        case "created": return date(f.created)
        case "modified": return date(f.modified)
        case "added": return date(f.added)
        case "now": return date(ctx.now)
        case "camera": return f.camera ?? f.content?.camera ?? ""
        case "size", "dimensions":
            guard let w = f.width ?? f.content?.width, let h = f.height ?? f.content?.height else { return "" }
            return "\(w) x \(h)"
        case "width": return (f.width ?? f.content?.width).map(String.init) ?? ""
        case "height": return (f.height ?? f.content?.height).map(String.init) ?? ""
        case "text": return firstLine(f.content)
        case "words":
            let n = Int(arg ?? "") ?? 6
            let words = (f.content?.text ?? "").split(whereSeparator: { $0.isWhitespace }).prefix(max(1, min(n, 30)))
            return words.joined(separator: " ")
        case "source":
            guard let first = f.sourceURLs.first(where: { URL(string: $0)?.host != nil }), let host = URL(string: first)?.host else { return "" }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        default: return ""
        }
    }

    /// The title-like first line: a PDF's own title, else the first line of text with at least two letters.
    static func firstLine(_ content: FRContent?) -> String {
        guard let content else { return "" }
        if let title = content.title?.trimmingCharacters(in: .whitespacesAndNewlines), title.count >= 3 { return String(title.prefix(80)) }
        for line in content.text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.filter(\.isLetter).count >= 2 { return String(t.prefix(80)) }
        }
        return ""
    }

    /// Removes the doubled spaces and dangling separators left where a token was empty.
    static func tidy(_ s: String) -> String {
        var t = s
        let rules: [(String, String)] = [
            (#"\(\s*\)"#, ""), (#"\[\s*\]"#, ""),
            (#"\s+"#, " "),
            (#" ([,;])"#, "$1"),
            (#"([,;])(\s*[,;])+"#, "$1"),
            (#"( [-–])( [-–])+"#, "$1"),
        ]
        for (pattern, replacement) in rules {
            t = t.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let edge = CharacterSet(charactersIn: " ,;-–_").union(.whitespacesAndNewlines)
        return t.trimmingCharacters(in: edge)
    }
}
