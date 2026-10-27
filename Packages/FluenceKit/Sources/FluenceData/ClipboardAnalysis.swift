import Foundation

/// The six columns everything copied is sorted into.
public enum ClipCategory: String, CaseIterable, Identifiable, Sendable {
    case text, code, link, file, media, color

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: "Text"
        case .code: "Code"
        case .link: "Links"
        case .file: "Files"
        case .media: "Media"
        case .color: "Colors"
        }
    }

    public var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .link: "link"
        case .file: "doc"
        case .media: "photo.on.rectangle"
        case .color: "paintpalette"
        }
    }

    public var emptyMessage: String {
        switch self {
        case .text: "Copied text shows up here"
        case .code: "Copied code shows up here, highlighted"
        case .link: "Copied links show up here, cleaned of tracking"
        case .file: "Files and folders you copy show up here"
        case .media: "Images, video and audio show up here"
        case .color: "Color values you copy show up here"
        }
    }
}

// MARK: - Links

/// Takes the tracking out of a copied link and keeps everything the page needs.
public enum LinkCleaner {
    private static let exactParams: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id", "igshid", "igsh",
        "mc_eid", "mc_cid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "_ga", "_gl", "_openstat",
        "wickedid", "oly_enc_id", "oly_anon_id", "vero_id", "vero_conv", "s_cid", "cmpid", "ncid", "srsltid", "ref_src", "ref_url",
        "spm", "scm", "trk", "trkinfo", "rb_clickid", "irclickid", "pk_campaign", "pk_kwd", "piwik_campaign", "piwik_kwd",
        "gad_source", "gad_campaignid", "fb_action_ids", "fb_action_types", "fb_source", "fb_ref", "ml_subscriber", "ml_subscriber_hash",
        "ss_source", "ss_campaign_id", "ss_email_id", "_branch_match_id", "_branch_referrer", "mibextid", "sc_channel", "sc_campaign",
        "campaign_id", "ad_id", "adgroup_id", "adset_id",
    ]

    private static let prefixes = ["utm_", "hsa_", "mtm_", "pf_rd_", "pd_rd_", "vero_", "oly_", "stm_", "itm_"]

    /// Parameters that are tracking only on a few sites (share ids, referrers) and ordinary elsewhere.
    private static let siteParams: [(hosts: [String], params: Set<String>)] = [
        (["youtube.com", "youtu.be", "music.youtube.com"], ["si", "feature", "pp", "kw", "app"]),
        (["spotify.com", "open.spotify.com"], ["si", "nd", "dlsi"]),
        (["twitter.com", "x.com"], ["s", "t", "ref_src", "ref_url"]),
        (["amazon.com", "amazon.co.uk", "amazon.ca", "amazon.de", "amazon.fr", "amazon.es", "amazon.it", "amazon.co.jp", "amazon.in", "amazon.com.au", "amzn.com"],
         ["tag", "ref", "ref_", "linkcode", "linkid", "creative", "creativeasin", "camp", "qid", "sr", "sprefix", "crid", "dib", "dib_tag", "content-id"]),
        (["reddit.com", "redd.it"], ["share_id", "ref", "ref_source"]),
        (["linkedin.com"], ["trackingid", "refid", "midtoken", "midsig", "trk", "eid", "otptoken", "originalsubdomain"]),
        (["facebook.com", "instagram.com", "threads.net"], ["__cft__", "__tn__", "refsrc", "ref", "locale", "sfnsn", "story_fbid_ref"]),
        (["tiktok.com"], ["_t", "_r", "is_from_webapp", "sender_device", "sender_web_id", "web_id", "share_app_id", "share_link_id", "source", "refer", "checksum", "tt_from", "u_code", "user_id", "sec_user_id"]),
        (["medium.com", "substack.com"], ["source", "sk", "r", "utm_source", "showwelcomeonshare"]),
        (["bing.com"], ["form", "cvid", "pq", "sk", "sp", "qs", "ghc", "lq", "sc"]),
        (["google.com", "google.co.uk"], ["ei", "ved", "uact", "sa", "sxsrf", "bih", "biw", "sclient", "oq", "gs_lcp", "gs_lp", "gs_l", "aqs", "rlz"]),
    ]

    /// Returns the link without tracking, and how many parameters were removed. A link that isn't a web link, or has
    /// nothing to remove, comes back as it was.
    public static func clean(_ link: String) -> (link: String, removed: Int) {
        let original = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard original.lowercased().hasPrefix("http"), var components = URLComponents(string: original),
              let items = components.percentEncodedQueryItems, !items.isEmpty else { return (link, 0) }
        let host = (components.host ?? "").lowercased()
        let extra = siteParams.first { entry in entry.hosts.contains { host == $0 || host.hasSuffix("." + $0) } }?.params ?? []

        func isTracking(_ name: String) -> Bool {
            let lower = (name.removingPercentEncoding ?? name).lowercased()
            if exactParams.contains(lower) || extra.contains(lower) { return true }
            return prefixes.contains { lower.hasPrefix($0) }
        }
        let kept = items.filter { !isTracking($0.name) }
        let removed = items.count - kept.count
        guard removed > 0 else { return (link, 0) }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return (components.string ?? link, removed)
    }

    /// Whole text that is one link, or several links one to a line.
    public static func isLinkText(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty, lines.count <= 50 else { return false }
        return lines.allSatisfy { isSingleLink($0) }
    }

    static func isSingleLink(_ text: String) -> Bool {
        text.range(of: #"^(https?|ftp)://[^\s]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || text.range(of: #"^mailto:[^\s]+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The text with each link line cleaned, when the whole text is links.
    public static func cleanText(_ text: String) -> (text: String, removed: Int) {
        guard isLinkText(text) else { return (text, 0) }
        var removed = 0
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard isSingleLink(trimmed) else { return String(line) }
            let result = clean(trimmed)
            removed += result.removed
            return result.link
        }
        return (lines.joined(separator: "\n"), removed)
    }
}

// MARK: - What is kept out of history

/// Links and sources that never go into history. Checked before anything is stored, so a blocked copy leaves no trace.
public enum ClipboardPrivacy {
    /// Words that mark an adult site when they appear in a host name.
    private static let adultTokens = [
        "pornhub", "xvideos", "xnxx", "xhamster", "redtube", "youporn", "spankbang", "brazzers", "chaturbate", "stripchat", "livejasmin",
        "camsoda", "bongacams", "onlyfans", "fansly", "erome", "hentai", "rule34", "e621", "tnaflix", "motherless", "eporner", "porn", "xxx",
        "nsfw", "sexcam", "camgirl", "javhd", "fapello", "thothub", "pornpics", "efukt", "hqporner", "tube8", "txxx",
    ]
    private static let adultSuffixes = [".xxx", ".porn", ".adult", ".sex", ".sexy"]

    public static func isAdult(host: String) -> Bool {
        let host = host.lowercased()
        if adultSuffixes.contains(where: host.hasSuffix) { return true }
        return adultTokens.contains { host.contains($0) }
    }

    /// Every web link in the text, as (host, path).
    static func links(in text: String) -> [(host: String, path: String)] {
        guard text.count <= 20_000 else { return [] }
        var found: [(String, String)] = []
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: #"https?://[^\s<>"')\]]+"#, options: [.regularExpression, .caseInsensitive], range: searchRange) {
            if let url = URL(string: String(text[range])), let host = url.host { found.append((host.lowercased(), url.path)) }
            searchRange = range.upperBound..<text.endIndex
            if found.count >= 100 { break }
        }
        return found
    }

    /// An entry like "example.com", "*.bank.com", "https://site.com/account" matches a host (and a path start, if one is given).
    public static func matches(rule: String, host: String, path: String) -> Bool {
        var rule = rule.trimmingCharacters(in: .whitespaces).lowercased()
        guard !rule.isEmpty else { return false }
        if let range = rule.range(of: "://") { rule = String(rule[range.upperBound...]) }
        if rule.hasPrefix("*.") { rule.removeFirst(2) }
        var rulePath = ""
        if let slash = rule.firstIndex(of: "/") { rulePath = String(rule[slash...]); rule = String(rule[..<slash]) }
        guard !rule.isEmpty, host == rule || host.hasSuffix("." + rule) else { return false }
        return rulePath.isEmpty || rulePath == "/" || path.lowercased().hasPrefix(rulePath)
    }

    /// True when the copy must not be recorded: it holds an adult link, or a link or source page the user excluded.
    public static func blocks(text: String?, sourceURL: String?, blockAdult: Bool, excluded: [String]) -> Bool {
        var targets: [(host: String, path: String)] = []
        if let sourceURL, let url = URL(string: sourceURL), let host = url.host { targets.append((host.lowercased(), url.path)) }
        if let text { targets += links(in: text) }
        for target in targets {
            if blockAdult, isAdult(host: target.host) { return true }
            if excluded.contains(where: { matches(rule: $0, host: target.host, path: target.path) }) { return true }
        }
        return false
    }
}

// MARK: - Code

/// Spots source code in copied text and names its language, all on the device.
public enum CodeDetector {
    private struct Signature { let language: String; let patterns: [String] }

    private static let signatures: [Signature] = [
        Signature(language: "swift", patterns: [
            #"\bfunc\s+\w+\s*[<(]"#, #"\b(let|var)\s+\w+\s*(:\s*[\w\[\]<>?]+\s*)?="#, #"\bguard\s+(let\s+)?[^\n]*\belse\b"#, #"\bstruct\s+\w+\s*[:{]"#,
            #"\bimport\s+(SwiftUI|Foundation|UIKit|AppKit|Combine|SwiftData)\b"#, #"@(State|Binding|Published|main|Observable|MainActor|Environment)\b"#,
            #"\bif\s+let\b"#, #"\bextension\s+\w+"#, #"\)\s*->\s*[\w\[\]<>?]+\s*\{"#, #"\.self\b"#, #"\bprivate\s+(static\s+)?(let|var|func)\b"#,
        ]),
        Signature(language: "typescript", patterns: [
            #":\s*(string|number|boolean|any|unknown|void)\b"#, #"\binterface\s+\w+\s*\{"#, #"\btype\s+\w+\s*="#, #"\bas\s+(string|number|const|any)\b"#, #"<[A-Z]\w*>\("#,
        ]),
        Signature(language: "javascript", patterns: [
            #"\b(const|let|var)\s+\w+\s*="#, #"=>\s*[{(\w]"#, #"\bfunction\s*\w*\s*\("#, #"\bconsole\.(log|error|warn)\b"#, #"\brequire\("#,
            #"\bimport\s+[^\n]*\bfrom\s+['"]"#, #"\bexport\s+(default|const|function|class)\b"#, #"\bdocument\.\w+"#, #"\bawait\s+\w+"#, #"===|!=="#,
        ]),
        Signature(language: "python", patterns: [
            #"(?m)^\s*def\s+\w+\s*\(.*\)\s*(->\s*[\w\[\], .]+)?\s*:"#, #"(?m)^\s*class\s+\w+(\(.*\))?\s*:"#, #"(?m)^\s*import\s+\w+"#,
            #"(?m)^\s*from\s+[\w.]+\s+import\b"#, #"\bprint\("#, #"\bself\.\w+"#, #"(?m)^\s*(elif|else)\b.*:\s*$"#, #"__name__\s*==|__init__"#,
            #"(?m)^\s*if\s+.*:\s*$"#, #"(?m)^\s*for\s+\w+\s+in\s+.*:\s*$"#, #"\bNone\b|\bTrue\b|\bFalse\b"#,
        ]),
        Signature(language: "shell", patterns: [
            #"(?m)^\s*(sudo|git|npm|npx|yarn|pnpm|brew|cd|ls|cat|grep|curl|wget|docker|kubectl|pip3?|chmod|chown|mkdir|rm|mv|cp|echo|export|source|ssh|scp|rsync|xcodebuild|swift|cargo|make|tar|killall|open|defaults|launchctl|python3?|node)\s+[\w.\-/~$'"@:=]"#,
            #"\$\([^)]*\)"#, #"(?m)^\s*\$\s+\w+"#, #"\s\|\s*\w+"#, #"(?m)^\s*(if|for|while)\s+.*;\s*(then|do)\b"#, #"\s(-{1,2}[a-zA-Z][\w-]*)(\s|=|$)"#, #"&&\s*\w+"#,
        ]),
        Signature(language: "sql", patterns: [
            #"(?i)\bselect\b[\s\S]+\bfrom\b"#, #"(?i)\binsert\s+into\b"#, #"(?i)\bupdate\s+\w+\s+set\b"#, #"(?i)\bcreate\s+(table|index|view)\b"#,
            #"(?i)\bdelete\s+from\b"#, #"(?i)\bwhere\b[\s\S]+(=|like|in\s*\()"#, #"(?i)\b(inner|left|right)\s+join\b"#, #"(?i)\border\s+by\b|\bgroup\s+by\b"#,
        ]),
        Signature(language: "c", patterns: [
            #"#include\s*[<"]"#, #"\bint\s+main\s*\("#, #"\bprintf\s*\("#, #"\bmalloc\s*\("#, #"\bstruct\s+\w+\s*\{"#, #"\bvoid\s+\w+\s*\("#, #"\btypedef\b"#, #"#define\s+\w+"#,
        ]),
        Signature(language: "cpp", patterns: [
            #"\bstd::\w+"#, #"\btemplate\s*<"#, #"\bnullptr\b"#, #"#include\s*<(iostream|vector|string|map)>"#, #"\bcout\s*<<|\bcin\s*>>"#, #"\bnamespace\s+\w+"#, #"\bclass\s+\w+\s*(:\s*public\s+\w+)?\s*\{"#,
        ]),
        Signature(language: "java", patterns: [
            #"\bpublic\s+(static\s+)?(final\s+)?(class|void|int|String)\b"#, #"System\.out\.print"#, #"@Override\b"#, #"\bimport\s+java\."#, #"\bnew\s+[A-Z]\w*\s*\("#, #"\bprivate\s+(final\s+)?\w+\s+\w+\s*;"#,
        ]),
        Signature(language: "kotlin", patterns: [#"\bfun\s+\w+\s*\("#, #"\bval\s+\w+\s*(:\s*\w+)?\s*="#, #"\bprintln\("#, #"\bdata\s+class\b"#, #"\bwhen\s*\("#]),
        Signature(language: "go", patterns: [#"(?m)^package\s+\w+"#, #"\bfunc\s+(\(\w+\s+\*?\w+\)\s*)?\w+\s*\("#, #":=\s"#, #"\bfmt\.\w+\("#, #"\bgo\s+func\b"#, #"\bdefer\s+\w+"#]),
        Signature(language: "rust", patterns: [#"\bfn\s+\w+\s*[<(]"#, #"\blet\s+mut\b"#, #"\bprintln!\("#, #"\bimpl(<.*>)?\s+\w+"#, #"\buse\s+std::"#, #"\bpub\s+(fn|struct|enum)\b"#, #"->\s*Result<"#]),
        Signature(language: "ruby", patterns: [#"(?m)^\s*def\s+\w+[?!]?(\(.*\))?\s*$"#, #"(?m)^\s*end\s*$"#, #"\bputs\s+"#, #"\battr_(accessor|reader|writer)\b"#, #"\bdo\s*\|\w+\|"#, #"\brequire\s+['"]"#]),
        Signature(language: "php", patterns: [#"<\?php"#, #"\$\w+\s*=\s*"#, #"\becho\s+"#, #"->\w+\("#, #"\bfunction\s+\w+\s*\(\s*\$"#]),
    ]

    /// The language of the code in `text`, or nil when the text doesn't read as code.
    public static func language(of text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 6, t.count <= 200_000 else { return nil }
        let lines = t.split(separator: "\n", omittingEmptySubsequences: true)

        // Fenced block: the tag names the language.
        if t.hasPrefix("```") {
            let tag = t.dropFirst(3).prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces).lowercased()
            return tag.isEmpty ? "code" : normalized(tag)
        }
        if t.hasPrefix("#!") {
            let line = lines.first.map(String.init) ?? ""
            if line.contains("python") { return "python" }
            if line.contains("node") { return "javascript" }
            if line.contains("ruby") { return "ruby" }
            return "shell"
        }
        // JSON: a whole object or array that parses.
        if let first = t.first, first == "{" || first == "[", t.count >= 6, let data = t.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil, t.contains(":") || t.contains(",") || t.contains("{") {
            return "json"
        }
        if t.hasPrefix("<"), t.hasSuffix(">") {
            let tags = t.matches(of: #/<\/?[A-Za-z][^>]*>/#).count
            if tags >= 2 {
                let lower = t.lowercased()
                let htmlish = ["<!doctype html", "<html", "<div", "<span", "<body", "<head", "<p>", "<p ", "<a ", "<ul", "<li", "<img", "<script", "<h1", "<button", "<section", "<input"]
                return htmlish.contains { lower.contains($0) } ? "html" : "xml"
            }
        }
        // CSS: "selector { property: value; }".
        if t.range(of: #"(?s)^[^{}]{1,120}\{[^{}]*:[^{}]*\}"#, options: .regularExpression) != nil,
           t.range(of: #"[\w-]+\s*:\s*[^;{}]+;"#, options: .regularExpression) != nil { return "css" }

        var best = (language: "", score: 0)
        for signature in signatures {
            var score = 0
            for pattern in signature.patterns where t.range(of: pattern, options: .regularExpression) != nil { score += 2 }
            if score > best.score { best = (signature.language, score) }
        }
        // TypeScript is JavaScript with types; give it the call when both fire strongly.
        if best.language == "javascript", t.range(of: #":\s*(string|number|boolean)\b|\binterface\s+\w+"#, options: .regularExpression) != nil { best.language = "typescript" }

        let structure = structuralScore(lines)
        if lines.count == 1 {
            // One line is code only when a language is clear, or it is a shell command with options.
            if best.score >= 4 || (best.language == "shell" && best.score >= 2 && t.count < 400) { return best.language }
            return nil
        }
        if best.score >= 4 { return best.language }
        if best.score >= 2, structure >= 2 { return best.language }
        if structure >= 4 { return "code" }
        return nil
    }

    /// Braces, semicolons, indentation and brackets: how much a block is shaped like code, whatever the language.
    private static func structuralScore(_ lines: [Substring]) -> Int {
        guard lines.count >= 2 else { return 0 }
        var endings = 0, indented = 0, braces = 0, prose = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(";") || trimmed.hasSuffix("{") || trimmed.hasSuffix("}") || trimmed.hasSuffix(")") || trimmed.hasSuffix(",") && trimmed.contains("(") { endings += 1 }
            if line.hasPrefix("    ") || line.hasPrefix("\t") || line.hasPrefix("  ") { indented += 1 }
            if trimmed.contains("{") || trimmed.contains("}") || trimmed.contains("();") || trimmed.contains("=>") || trimmed.contains("==") { braces += 1 }
            if trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!") { prose += 1 }
        }
        let n = Double(lines.count)
        var score = 0
        if Double(endings) / n >= 0.5 { score += 2 }
        if Double(indented) / n >= 0.3 { score += 1 }
        if Double(braces) / n >= 0.3 { score += 2 }
        if Double(prose) / n >= 0.4 { score -= 3 }
        return score
    }

    private static func normalized(_ tag: String) -> String {
        switch tag {
        case "js", "jsx", "node": "javascript"
        case "ts", "tsx": "typescript"
        case "py", "python3": "python"
        case "sh", "bash", "zsh", "fish", "console", "terminal": "shell"
        case "c++", "cc", "hpp": "cpp"
        case "objc", "objective-c": "c"
        case "yml": "yaml"
        case "rb": "ruby"
        case "rs": "rust"
        case "kt": "kotlin"
        default: tag
        }
    }

    public static func title(for language: String) -> String {
        switch language {
        case "javascript": "JavaScript"
        case "typescript": "TypeScript"
        case "json": "JSON"
        case "html": "HTML"
        case "xml": "XML"
        case "css": "CSS"
        case "sql": "SQL"
        case "cpp": "C++"
        case "php": "PHP"
        case "yaml": "YAML"
        case "code": "Code"
        default: language.prefix(1).uppercased() + language.dropFirst()
        }
    }
}

// MARK: - Files

public enum ClipFiles {
    /// "photo.png", "3 files", "Projects" for a folder.
    public static func summary(paths: [String]) -> String {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        switch names.count {
        case 0: return "No files"
        case 1: return names[0]
        case 2...3: return names.joined(separator: ", ")
        default: return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
    }

    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "svg", "ico", "icns", "avif", "raw", "dng", "cr2", "nef", "arw", "psd"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "3gp", "wmv", "flv"]
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "ogg", "opus", "caf", "wma", "m4b", "amr"]

    /// "image", "video" or "audio" for a path with a media extension.
    public static func mediaKind(path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        if imageExtensions.contains(ext) { return "image" }
        if videoExtensions.contains(ext) { return "video" }
        if audioExtensions.contains(ext) { return "audio" }
        return nil
    }
}
