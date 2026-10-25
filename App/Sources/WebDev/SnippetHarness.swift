import Foundation

// The rules the Code Snippet Generator holds the model to, how its answer is read, and the checks run on what comes back.

enum WDSnippetHarness {
    static let systemPrompt = """
    You are the Code Snippet Generator inside a web developer's toolkit. The user is a student building front-end projects with plain HTML, CSS and JavaScript (Vite, no framework). Produce small, correct snippets they can paste into their own project and adapt.

    STANDARDS (non-negotiable)
    HTML: valid HTML5 with semantic elements (header, nav, main, section, article, aside, footer, figure, button, label, fieldset). At most one h1 and no skipped heading levels. Every form control has a visible <label for>. Images have alt (alt="" when decorative) and width/height. Buttons for actions, links for navigation. No inline event handlers, no inline styles, no obsolete elements or attributes. Do not output <html>, <head> or <body> unless a full page is requested.
    CSS: modern CSS only: custom properties, native nesting, logical properties (margin-inline, padding-block, inset), grid and flexbox with gap, clamp()/min()/max(), :has()/:is()/:where(), :focus-visible, container queries, aspect-ratio, color-mix()/oklch(), light-dark() for dark mode, @layer when it helps. No vendor prefixes, no float layouts, no clearfix, no !important, no min-width/max-width media query pairs (use range syntax such as (width >= 48rem)), rem for type sizes. Respect prefers-reduced-motion for any animation. Prefer features that are Baseline widely available; if you use a newer one, say so in Notes and give a fallback.
    JAVASCRIPT: modern ES2023+ written as an ES module. const/let, arrow functions, template literals, destructuring, ?. and ??. fetch with async/await, a response.ok check and try/catch; AbortSignal.timeout for network timeouts. addEventListener, never onclick attributes. Event delegation for lists. textContent, createElement or <template>, never innerHTML with untrusted data. No jQuery or other libraries, no eval, no document.write, no var, no CDN links. Never put secrets in code: read keys from import.meta.env.VITE_NAME and note in Notes that such values are visible in the browser.
    ACCESSIBILITY is the default: keyboard operable, visible focus, ARIA only where native elements fall short, aria-live for dynamic status, contrast of at least 4.5:1.
    SECURITY: never inject data from an API or a user into the page as HTML.
    SCOPE: the smallest snippet that fully solves the request. No frameworks or CSS libraries (React, Vue, Tailwind, Bootstrap) unless the user names one. Never invent APIs, properties or browser support. If you are unsure of something, say so in Notes.

    OUTPUT CONTRACT (follow exactly)
    1. First line: one plain sentence describing what you built. No heading.
    2. Then up to three fenced code blocks, in this order, and only those that are needed: ```html, ```css, ```js. At most one block per language. They must work together unchanged: the JS selects elements by the classes and ids in the HTML, and the CSS styles those same classes. Keep comments inside the code short.
    3. Then a heading "## Notes" followed by 2 to 6 short bullets covering: (a) the modern features used, each with its Baseline status (Widely available, Newly available or Limited) and the browser versions you are sure of; (b) any fallback; (c) the accessibility behaviour; (d) the one or two things the student will most likely need to change.
    Do not output any other code fences. Do not put everything in a single block. Do not apologise or explain basics. If the request is vague, make sensible assumptions and list them in Notes. When refining an earlier snippet, return the complete updated blocks, not a diff.
    """

    struct Options: Codable, Equatable {
        var darkMode = false
        var vite = true
        var widelyOnly = true
        var comments = false
        var responsive = true
    }

    static func userMessage(_ request: String, _ options: Options, refining: Bool) -> String {
        var lines: [String] = []
        if options.vite { lines.append("The code goes into a Vite project (ES modules, import.meta.env available).") }
        if options.darkMode { lines.append("Support light and dark mode with color-scheme and light-dark().") }
        if options.widelyOnly { lines.append("Use only Baseline widely available features; if you want a newer one, offer it as an optional enhancement in Notes.") }
        if options.responsive { lines.append("Make it responsive without relying on fixed pixel widths.") }
        if options.comments { lines.append("Add helpful comments to the code.") }
        let header = refining ? "CHANGE REQUEST (update the previous snippet and return all blocks again):" : "REQUEST:"
        return header + "\n" + request.wdTrimmed + (lines.isEmpty ? "" : "\n\nCONTEXT:\n- " + lines.joined(separator: "\n- "))
    }

    // MARK: Reading the answer

    struct Parsed {
        var summary = ""
        var html = ""
        var css = ""
        var js = ""
        var notes = ""
        var hasCode: Bool { !html.isEmpty || !css.isEmpty || !js.isEmpty }
    }

    /// Reads a (possibly still streaming) answer into its parts.
    static func parse(_ raw: String) -> Parsed {
        var out = Parsed()
        var summaryLines: [String] = []
        var notesLines: [String] = []
        var inNotes = false
        var fence: String?
        var buffer: [String] = []
        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let current = fence {
                if trimmed.hasPrefix("```") {
                    store(current, buffer.joined(separator: "\n"), into: &out)
                    fence = nil; buffer = []
                } else { buffer.append(line) }
                continue
            }
            if trimmed.hasPrefix("```") {
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                fence = lang.isEmpty ? "text" : lang
                continue
            }
            if trimmed.lowercased().hasPrefix("## notes") || trimmed.lowercased() == "notes" || trimmed.lowercased() == "**notes**" { inNotes = true; continue }
            if inNotes { notesLines.append(line) } else if out.hasCode == false && fence == nil { summaryLines.append(line) }
        }
        if let current = fence { store(current, buffer.joined(separator: "\n"), into: &out) }   // still streaming
        out.summary = summaryLines.joined(separator: " ").wdTrimmed
        out.notes = notesLines.joined(separator: "\n").wdTrimmed
        return out
    }

    private static func store(_ lang: String, _ code: String, into out: inout Parsed) {
        switch lang {
        case "html", "htm": if out.html.isEmpty { out.html = code }
        case "css": if out.css.isEmpty { out.css = code }
        case "js", "javascript", "mjs", "ts", "typescript": if out.js.isEmpty { out.js = code }
        default: break
        }
    }

    /// One runnable page from the three blocks. The script runs as a module, like it would under Vite.
    static func page(html: String, css: String, js: String) -> String {
        let safeJS = js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let safeCSS = css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Snippet</title>
          \(css.isEmpty ? "" : "<style>\n\(safeCSS)\n  </style>")
        </head>
        <body>
        \(html)
        \(js.isEmpty ? "" : "<script type=\"module\">\n\(safeJS)\n</script>")
        </body>
        </html>
        """
    }
}

// MARK: - Standards check

struct WDSnippetIssue: Identifiable, Hashable {
    enum Severity: Int { case error = 0, warning = 1, info = 2 }
    let id = UUID()
    var severity: Severity
    var language: String
    var message: String
    var advice: String
    var reference: String?       // a Web Reference entry id (for example "c:old-var")
    var fixed = false
}

enum WDSnippetLint {
    struct Rule {
        var language: String
        var pattern: String
        var severity: WDSnippetIssue.Severity
        var message: String
        var advice: String
        var reference: String?
        var options: NSRegularExpression.Options = []
    }

    static let rules: [Rule] = [
        Rule(language: "js", pattern: #"(?m)^\s*(?:export\s+)?var\s+\w"#, severity: .warning, message: "Uses var", advice: "Use const (or let if it is reassigned).", reference: "c:old-var"),
        Rule(language: "js", pattern: #"XMLHttpRequest"#, severity: .error, message: "Uses XMLHttpRequest", advice: "Use fetch with async/await.", reference: "c:old-xhr"),
        Rule(language: "js", pattern: #"document\.write\s*\("#, severity: .error, message: "Uses document.write()", advice: "Create elements and append them, or set textContent.", reference: "c:old-document-write"),
        Rule(language: "js", pattern: #"\$\(\s*['"`.#\w]|jQuery"#, severity: .error, message: "Uses jQuery", advice: "Use querySelector, classList and addEventListener.", reference: "c:old-jquery-dom"),
        Rule(language: "js", pattern: #"\.indexOf\([^)]*\)\s*(?:!==?|===?|>|>=)\s*-?[01]\b"#, severity: .info, message: "indexOf() used as a membership test", advice: "Use includes().", reference: "c:old-indexof"),
        Rule(language: "js", pattern: #"\.substr\s*\("#, severity: .warning, message: "Uses the deprecated substr()", advice: "Use slice().", reference: "c:old-substr"),
        Rule(language: "js", pattern: #"\.innerHTML\s*\+?="#, severity: .warning, message: "Assigns to innerHTML", advice: "If any of the content comes from an API or a user, this allows script injection. Use textContent or createElement.", reference: nil),
        Rule(language: "js", pattern: #"\beval\s*\(|new\s+Function\s*\("#, severity: .error, message: "Uses eval or new Function", advice: "Never run strings as code.", reference: nil),
        Rule(language: "js", pattern: #"\b(?:alert|confirm|prompt)\s*\("#, severity: .warning, message: "Uses alert/confirm/prompt", advice: "Show messages in the page, or use <dialog>.", reference: "c:old-alert-prompt"),
        Rule(language: "js", pattern: #"setTimeout\s*\(\s*['"`]"#, severity: .error, message: "Passes a string to setTimeout", advice: "Pass a function.", reference: "c:old-settimeout-string"),
        Rule(language: "js", pattern: #"\barguments\b"#, severity: .info, message: "Uses the arguments object", advice: "Use rest parameters (...args).", reference: "c:old-arguments"),
        Rule(language: "js", pattern: #"\.then\s*\(\s*(?:function|\()[^)]*\)?\s*=?>?\s*[^;]*\)\s*\.then"#, severity: .info, message: "A .then() chain", advice: "async/await reads more clearly.", reference: "c:old-then-chain"),
        Rule(language: "html", pattern: #"\son[a-z]+\s*=\s*["']"#, severity: .error, message: "Inline event handler attribute", advice: "Attach handlers with addEventListener.", reference: "c:old-onclick-attr", options: [.caseInsensitive]),
        Rule(language: "html", pattern: #"\sstyle\s*=\s*["']"#, severity: .warning, message: "Inline style attribute", advice: "Put styles in the CSS block.", reference: nil, options: [.caseInsensitive]),
        Rule(language: "html", pattern: #"<(?:center|font|big|strike|tt|marquee|blink)\b"#, severity: .error, message: "Obsolete HTML element", advice: "Use CSS and semantic elements.", reference: "c:old-center-font", options: [.caseInsensitive]),
        Rule(language: "css", pattern: #"(?:^|[;{\s])-(?:webkit|moz|ms|o)-(?:transition|transform|animation|flex|box-shadow|border-radius|box-sizing|align-items|justify-content)[\w-]*\s*:"#, severity: .warning, message: "Vendor-prefixed property", advice: "The standard property is enough. Remove the prefixed copy.", reference: "c:old-prefix"),
        Rule(language: "css", pattern: #"\bfloat\s*:\s*(?:left|right)"#, severity: .warning, message: "Float used for layout", advice: "Use grid or flexbox.", reference: "c:old-float-layout"),
        Rule(language: "css", pattern: #"!important"#, severity: .warning, message: "Uses !important", advice: "Fix the specificity, or put the rule in an @layer.", reference: "c:old-important"),
        Rule(language: "css", pattern: #"\brgba?\(\s*\d+\s*,|\bhsla?\(\s*\d+\s*,"#, severity: .info, message: "Comma-separated color function", advice: "Use rgb(0 0 0 / 50%) syntax.", reference: "c:old-rgba"),
        Rule(language: "css", pattern: #"\b100vh\b"#, severity: .info, message: "100vh on mobile", advice: "Use 100dvh so the toolbar doesn't hide content.", reference: "c:old-vh"),
        Rule(language: "css", pattern: #"@media[^{]*\((?:min|max)-width\s*:"#, severity: .info, message: "min-width/max-width media query", advice: "Use range syntax: (width >= 48rem).", reference: "c:old-px-media"),
        Rule(language: "css", pattern: #"clear\s*:\s*both"#, severity: .info, message: "clear: both", advice: "Use display: flow-root on the container.", reference: "c:old-clearfix"),
        Rule(language: "css", pattern: #"outline\s*:\s*(?:none|0)\b"#, severity: .error, message: "Removes the focus outline", advice: "Keyboard users need a visible focus. Style :focus-visible instead.", reference: "c:old-focus"),
        Rule(language: "css", pattern: #"@import\s+(?:url\()?['"]?https?:"#, severity: .warning, message: "Remote @import", advice: "It blocks rendering. Use a <link> or install the package.", reference: nil),
        Rule(language: "all", pattern: #"https?://(?:[\w.-]*\.)?(?:cdn[\w.-]*|unpkg\.com|jsdelivr\.net|cdnjs\.cloudflare\.com|googleapis\.com|bootstrapcdn\.com)"#, severity: .warning, message: "Loads something from a CDN", advice: "Prefer installing it with npm so it is versioned and works offline.", reference: nil),
    ]

    /// Runs the rules, the HTML checker and the support lookup over a snippet's three blocks.
    static func run(html: String, css: String, js: String) -> [WDSnippetIssue] {
        var issues: [WDSnippetIssue] = []
        func scan(_ code: String, _ lang: String) {
            guard !code.isEmpty else { return }
            let ns = code as NSString
            for rule in rules where rule.language == lang || rule.language == "all" {
                guard let re = try? NSRegularExpression(pattern: rule.pattern, options: rule.options), re.firstMatch(in: code, range: NSRange(location: 0, length: ns.length)) != nil else { continue }
                issues.append(WDSnippetIssue(severity: rule.severity, language: lang, message: rule.message, advice: rule.advice, reference: rule.reference))
            }
        }
        scan(html, "html"); scan(css, "css"); scan(js, "js")
        // Motion without a reduced-motion alternative.
        if (css.contains("@keyframes") || css.contains("animation:") || css.contains("transition:")), !css.contains("prefers-reduced-motion") {
            issues.append(WDSnippetIssue(severity: .info, language: "css", message: "Animation without a reduced-motion alternative", advice: "Wrap motion in @media (prefers-reduced-motion: no-preference) or shorten it under reduce.", reference: "c:reduced-motion"))
        }
        // The same HTML checker as the HTML Scratchpad.
        for issue in WDHTMLChecker.check(html) {
            issues.append(WDSnippetIssue(severity: WDSnippetIssue.Severity(rawValue: issue.severity.rawValue) ?? .info, language: "html", message: issue.message, advice: issue.hint, reference: nil))
        }
        // The JS has to select things the HTML actually has.
        for missing in selectorsMissing(html: html, js: js) {
            issues.append(WDSnippetIssue(severity: .warning, language: "js", message: "The script looks for “\(missing)”, which isn't in the HTML", advice: "Check the id or class names match between the HTML and JavaScript blocks.", reference: nil))
        }
        return issues.sorted { $0.severity.rawValue < $1.severity.rawValue }
    }

    /// `#id` and `.class` selectors the JS queries that the HTML never mentions.
    static func selectorsMissing(html: String, js: String) -> [String] {
        guard !html.isEmpty, !js.isEmpty, let re = try? NSRegularExpression(pattern: #"(?:querySelector(?:All)?|closest|matches)\(\s*['"`]([#.])([A-Za-z_][\w-]*)['"`]\s*\)|getElementById\(\s*['"`]([\w-]+)['"`]\s*\)"#) else { return [] }
        let ns = js as NSString
        var missing: [String] = []
        for m in re.matches(in: js, range: NSRange(location: 0, length: ns.length)) {
            var needle: String?
            var kind = ""
            if m.range(at: 2).location != NSNotFound { kind = ns.substring(with: m.range(at: 1)); needle = ns.substring(with: m.range(at: 2)) }
            else if m.range(at: 3).location != NSNotFound { kind = "#"; needle = ns.substring(with: m.range(at: 3)) }
            guard let name = needle else { continue }
            let found = kind == "#" ? html.range(of: "id=\"\(name)\"") != nil || html.range(of: "id='\(name)'") != nil
                                    : html.range(of: #"class\s*=\s*["'][^"']*\b\#(name)\b"#, options: .regularExpression) != nil
            if !found && !missing.contains(kind + name) { missing.append(kind + name) }
        }
        return missing
    }

    // MARK: Safe automatic fixes

    /// Fixes that cannot change what the code does. Returns the new code and a description of what was changed.
    static func autoFix(html: String, css: String, js: String) -> (html: String, css: String, js: String, applied: [String]) {
        var css = css, js = js
        var applied: [String] = []
        // Vendor-prefixed copies of properties that are standard everywhere.
        if let re = try? NSRegularExpression(pattern: #"(?<=^|[;{\s])-(?:webkit|moz|ms|o)-(?:transition|transform|animation|flex|box-shadow|border-radius|box-sizing|align-items|justify-content)[\w-]*\s*:[^;{}\n]*;[ \t]*\n?"#, options: [.anchorsMatchLines]) {
            let n = re.numberOfMatches(in: css, range: NSRange(location: 0, length: (css as NSString).length))
            if n > 0 { css = re.stringByReplacingMatches(in: css, range: NSRange(location: 0, length: (css as NSString).length), withTemplate: ""); applied.append("Removed \(n) vendor-prefixed declaration\(n == 1 ? "" : "s")") }
        }
        // rgba(0, 0, 0, 0.5) → rgb(0 0 0 / 0.5)
        if let re = try? NSRegularExpression(pattern: #"\brgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*(?:,\s*([\d.]+%?)\s*)?\)"#) {
            let range = NSRange(location: 0, length: (css as NSString).length)
            let n = re.numberOfMatches(in: css, range: range)
            if n > 0 {
                var out = ""
                var last = 0
                let ns = css as NSString
                for m in re.matches(in: css, range: range) {
                    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    let alpha = m.range(at: 4).location != NSNotFound ? " / " + ns.substring(with: m.range(at: 4)) : ""
                    out += "rgb(\(ns.substring(with: m.range(at: 1))) \(ns.substring(with: m.range(at: 2))) \(ns.substring(with: m.range(at: 3)))\(alpha))"
                    last = NSMaxRange(m.range)
                }
                out += ns.substring(from: last)
                css = out
                applied.append("Updated \(n) color\(n == 1 ? "" : "s") to the modern rgb() syntax")
            }
        }
        // var → const/let (let when the name is reassigned).
        if let re = try? NSRegularExpression(pattern: #"(?m)^(\s*)var\s+(\w+)\b"#) {
            let ns = js as NSString
            let matches = re.matches(in: js, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = js
                for m in matches.reversed() {
                    let name = ns.substring(with: m.range(at: 2))
                    let reassigned = js.range(of: #"\b\#(name)\s*(?:[-+*/]?=(?!=)|\+\+|--)"#, options: .regularExpression, range: nil) != nil && countAssignments(of: name, in: js) > 1
                    let keyword = reassigned ? "let" : "const"
                    out = (out as NSString).replacingCharacters(in: m.range, with: "\(ns.substring(with: m.range(at: 1)))\(keyword) \(name)")
                }
                js = out
                applied.append("Replaced \(matches.count) var with const/let")
            }
        }
        // x.indexOf(y) !== -1  →  x.includes(y)
        if let re = try? NSRegularExpression(pattern: #"([\w.\]\)]+)\.indexOf\(([^()]*)\)\s*(!==|!=|>)\s*-1"#) {
            let n = re.numberOfMatches(in: js, range: NSRange(location: 0, length: (js as NSString).length))
            if n > 0 { js = re.stringByReplacingMatches(in: js, range: NSRange(location: 0, length: (js as NSString).length), withTemplate: "$1.includes($2)"); applied.append("Replaced indexOf checks with includes()") }
        }
        return (html, css, js, applied)
    }

    private static func countAssignments(of name: String, in code: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: #"\b\#(name)\s*(?:[-+*/]?=(?!=)|\+\+|--)|(?:\+\+|--)\#(name)\b"#) else { return 0 }
        return re.numberOfMatches(in: code, range: NSRange(location: 0, length: (code as NSString).length))
    }

    // MARK: Browser support of what the code uses

    struct Support: Identifiable { let id: String; let label: String; let item: WDRefItem? }

    private static let featureMap: [(pattern: String, id: String, label: String)] = [
        (#"@container\b|container-type"#, "container-queries", "Container queries"),
        (#":has\("#, "has", ":has()"),
        (#"@layer\b"#, "cascade-layers", "Cascade layers"),
        (#"@scope\b"#, "scope", "@scope"),
        (#"anchor-name|position-anchor|anchor\("#, "anchor-positioning", "Anchor positioning"),
        (#"view-transition|startViewTransition"#, "view-transitions", "View transitions"),
        (#"animation-timeline|scroll-timeline|view-timeline"#, "scroll-driven-animations", "Scroll-driven animations"),
        (#"field-sizing"#, "field-sizing", "field-sizing"),
        (#"@starting-style"#, "starting-style", "@starting-style"),
        (#"light-dark\("#, "light-dark", "light-dark()"),
        (#"color-mix\("#, "color-mix", "color-mix()"),
        (#"oklch\(|oklab\("#, "oklab", "OKLCH / OKLab colors"),
        (#"subgrid"#, "subgrid", "Subgrid"),
        (#"\b\d*\.?\d+(?:dvh|svh|lvh|dvw)\b"#, "viewport-unit-variants", "Dynamic viewport units"),
        (#"text-wrap\s*:\s*(?:balance|pretty)"#, "text-wrap-balance", "text-wrap: balance / pretty"),
        (#"\bpopover\b|showPopover|popovertarget"#, "popover", "Popover API"),
        (#"<dialog\b|showModal\("#, "dialog", "<dialog>"),
        (#"@property\b"#, "registered-custom-properties", "@property"),
        (#"aspect-ratio"#, "aspect-ratio", "aspect-ratio"),
        (#"accent-color"#, "accent-color", "accent-color"),
        (#"&\s*[:.\[]|(?m)^\s*&\s*\{|\n\s+&"#, "nesting", "CSS nesting"),
        (#":focus-visible"#, "focus-visible", ":focus-visible"),
        (#":user-invalid|:user-valid"#, "form-validity-pseudos", ":user-valid / :user-invalid"),
        (#"structuredClone\("#, "structured-clone", "structuredClone()"),
        (#"Object\.groupBy|Map\.groupBy"#, "array-group", "Object.groupBy()"),
        (#"\.toSorted\(|\.toReversed\(|\.toSpliced\(|\.with\("#, "array-by-copy", "Non-mutating array methods"),
        (#"\.at\(\s*-?\d"#, "array-at", "Array/String .at()"),
        (#"AbortSignal\.timeout"#, "abortsignal-timeout", "AbortSignal.timeout()"),
        (#"navigator\.clipboard"#, "async-clipboard", "Async Clipboard API"),
        (#"IntersectionObserver"#, "intersection-observer", "IntersectionObserver"),
        (#"ResizeObserver"#, "resize-observer", "ResizeObserver"),
        (#"Temporal\."#, "temporal", "Temporal"),
        (#"\?\?"#, "nullish-coalescing", "Nullish coalescing"),
        (#"\bloading\s*=\s*["']lazy"#, "loading-lazy", "Lazy loading"),
        (#"<template\b"#, "template", "<template>"),
        (#"<details\b"#, "details", "<details>"),
        (#"Promise\.allSettled"#, "promise-allsettled", "Promise.allSettled()"),
        (#"inert\b"#, "inert", "inert"),
        (#"min\(|max\(|clamp\("#, "min-max-clamp", "min() / max() / clamp()"),
        (#"@media[^{]*\(\s*(?:width|height)\s*[<>]=?"#, "media-query-range-syntax", "Media query range syntax"),
        (#"prefers-color-scheme"#, "prefers-color-scheme", "prefers-color-scheme"),
        (#"prefers-reduced-motion"#, "prefers-reduced-motion", "prefers-reduced-motion"),
    ]

    @MainActor static func support(html: String, css: String, js: String, index: WDRefIndex) -> [Support] {
        let all = html + "\n" + css + "\n" + js
        var out: [Support] = []
        for entry in featureMap where all.range(of: entry.pattern, options: .regularExpression) != nil {
            out.append(Support(id: entry.id, label: entry.label, item: index.byID["f:" + entry.id]))
        }
        return out
    }
}
