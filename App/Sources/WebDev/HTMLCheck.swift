import Foundation

// MARK: - Result types

struct WDHTMLIssue: Identifiable, Sendable {
    enum Severity: Int, Sendable { case error = 0, warning = 1, info = 2 }
    struct Fix: Sendable { var title: String; var offset: Int; var text: String }
    let id = UUID()
    var severity: Severity
    var message: String
    var hint: String
    var line: Int
    var column: Int
    var fix: Fix?
}

struct WDHTMLElement: Sendable {
    var name: String
    var attrs: [String: String]
    var line: Int
    var column: Int
    var start: Int
    var tagEnd: Int
    var parent: Int?
    var textLength = 0
    var accessibleChild = false
    var closed = false
}

// MARK: - Parser and checks

enum WDHTMLChecker {
    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
    static let optionalEnd: Set<String> = ["li", "p", "dt", "dd", "tr", "td", "th", "option", "thead", "tbody", "tfoot", "html", "head", "body", "colgroup", "optgroup"]
    static let blocksClosingP: Set<String> = ["div", "ul", "ol", "table", "form", "h1", "h2", "h3", "h4", "h5", "h6", "p", "section", "header", "footer", "nav", "main", "aside", "article", "pre", "blockquote", "hr", "fieldset", "figure", "details", "dl"]
    static let obsoleteTags: [String: String] = [
        "font": "Style text with CSS (font-family, color, font-size).", "center": "Use CSS: text-align: center or margin-inline: auto.",
        "marquee": "Use a CSS animation instead.", "blink": "Remove it; blinking content is an accessibility problem.",
        "big": "Use CSS font-size.", "strike": "Use <s> or <del>.", "tt": "Use <code> or <kbd>.", "acronym": "Use <abbr>.",
        "frame": "Use <iframe> or restructure the page.", "frameset": "Use CSS layout and <iframe>.", "applet": "Use <object> or modern web APIs.",
        "basefont": "Use CSS.", "dir": "Use <ul>.", "nobr": "Use CSS white-space: nowrap.",
    ]
    static let obsoleteAttrs: [String: String] = [
        "align": "Use CSS (text-align, margin, or flex/grid alignment).", "bgcolor": "Use CSS background-color.", "valign": "Use CSS vertical-align or flex/grid.",
        "cellpadding": "Use CSS padding on cells.", "cellspacing": "Use CSS border-spacing.", "background": "Use CSS background-image.", "frameborder": "Use CSS border.",
    ]

    /// Reads the document into elements, reporting unbalanced tags along the way.
    static func parse(_ text: String) -> (elements: [WDHTMLElement], issues: [WDHTMLIssue], doctype: Bool, doctypeLine: Int, titles: [String]) {
        let b = Array(text.utf8)
        var elements: [WDHTMLElement] = []
        var issues: [WDHTMLIssue] = []
        var stack: [Int] = []
        var line = 1, lineStart = 0
        var hasDoctype = false, doctypeLine = 0
        var titles: [String] = []
        var i = 0

        func col(_ pos: Int) -> Int { pos - lineStart + 1 }
        func advance(to end: Int) {
            var k = i
            while k < end && k < b.count { if b[k] == 0x0A { line += 1; lineStart = k + 1 }; k += 1 }
            i = min(end, b.count)
        }
        func isNameStart(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
        func isNameChar(_ c: UInt8) -> Bool { isNameStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x3A || c == 0x5F || c == 0x2E }
        func find(_ needle: String, from: Int, caseInsensitive: Bool = false) -> Int? {
            let n = Array(needle.utf8)
            guard !n.isEmpty, b.count >= n.count else { return nil }
            var k = from
            while k <= b.count - n.count {
                var ok = true
                for j in 0..<n.count {
                    var x = b[k + j]
                    if caseInsensitive, x >= 0x41, x <= 0x5A { x += 32 }
                    if x != n[j] { ok = false; break }
                }
                if ok { return k }
                k += 1
            }
            return nil
        }
        func closeP() { if let top = stack.last, elements[top].name == "p" { elements[top].closed = true; stack.removeLast() } }
        func pop(_ name: String) {
            while let top = stack.last, elements[top].name == name { elements[top].closed = true; stack.removeLast(); break }
        }

        while i < b.count {
            if b[i] != 0x3C {
                // Text up to the next tag.
                var j = i
                var visible = 0
                while j < b.count, b[j] != 0x3C { if b[j] > 0x20 { visible += 1 }; j += 1 }
                if visible > 0 { for s in stack { elements[s].textLength += visible } }
                advance(to: j)
                continue
            }
            let tagStart = i, tagLine = line, tagCol = col(i)
            if i + 3 < b.count, b[i + 1] == 0x21, b[i + 2] == 0x2D, b[i + 3] == 0x2D {
                advance(to: (find("-->", from: i + 4) ?? b.count - 3) + 3)
                continue
            }
            if i + 1 < b.count, b[i + 1] == 0x21 {   // <!doctype ...>
                let end = find(">", from: i) ?? b.count - 1
                if String(decoding: b[i..<min(end, b.count)], as: UTF8.self).lowercased().hasPrefix("<!doctype") { hasDoctype = true; doctypeLine = tagLine }
                advance(to: end + 1)
                continue
            }
            if i + 1 < b.count, b[i + 1] == 0x2F {   // closing tag
                var j = i + 2
                while j < b.count, isNameChar(b[j]) { j += 1 }
                let name = String(decoding: b[(i + 2)..<j], as: UTF8.self).lowercased()
                let end = (find(">", from: j) ?? b.count - 1) + 1
                if let depth = stack.lastIndex(where: { elements[$0].name == name }) {
                    for s in stack[(depth + 1)...].reversed() where !optionalEnd.contains(elements[s].name) {
                        issues.append(WDHTMLIssue(severity: .error, message: "<\(elements[s].name)> is never closed before </\(name)>",
                                                  hint: "Add </\(elements[s].name)> where that element should end.", line: elements[s].line, column: elements[s].column))
                    }
                    for s in stack[depth...] { elements[s].closed = true }
                    stack.removeSubrange(depth...)
                } else if !name.isEmpty {
                    issues.append(WDHTMLIssue(severity: .error, message: "Stray closing tag </\(name)>", hint: "There is no open <\(name)> to close. Remove it or add the opening tag.", line: tagLine, column: tagCol))
                }
                advance(to: end)
                continue
            }
            guard i + 1 < b.count, isNameStart(b[i + 1]) else { advance(to: i + 1); continue }
            // Opening tag.
            var j = i + 1
            while j < b.count, isNameChar(b[j]) { j += 1 }
            let name = String(decoding: b[(i + 1)..<j], as: UTF8.self).lowercased()
            var attrs: [String: String] = [:]
            var selfClosing = false
            var unterminated = true
            while j < b.count {
                while j < b.count, b[j] == 0x20 || b[j] == 0x0A || b[j] == 0x09 || b[j] == 0x0D { j += 1 }
                guard j < b.count else { break }
                if b[j] == 0x3E { j += 1; unterminated = false; break }
                if b[j] == 0x2F { if j + 1 < b.count, b[j + 1] == 0x3E { selfClosing = true; j += 2; unterminated = false; break }; j += 1; continue }
                var k = j
                while k < b.count, b[k] != 0x3D, b[k] != 0x3E, b[k] != 0x20, b[k] != 0x0A, b[k] != 0x09, b[k] != 0x0D, b[k] != 0x2F { k += 1 }
                if k == j { j += 1; continue }
                let attr = String(decoding: b[j..<k], as: UTF8.self).lowercased()
                j = k
                while j < b.count, b[j] == 0x20 || b[j] == 0x0A || b[j] == 0x09 { j += 1 }
                var value = ""
                if j < b.count, b[j] == 0x3D {
                    j += 1
                    while j < b.count, b[j] == 0x20 || b[j] == 0x0A || b[j] == 0x09 { j += 1 }
                    if j < b.count, b[j] == 0x22 || b[j] == 0x27 {
                        let q = b[j]
                        var e = j + 1
                        while e < b.count, b[e] != q { e += 1 }
                        value = String(decoding: b[(j + 1)..<min(e, b.count)], as: UTF8.self)
                        j = min(e + 1, b.count)
                    } else {
                        var e = j
                        while e < b.count, b[e] != 0x20, b[e] != 0x3E, b[e] != 0x0A, b[e] != 0x09 { e += 1 }
                        value = String(decoding: b[j..<e], as: UTF8.self)
                        j = e
                    }
                }
                if attrs[attr] == nil { attrs[attr] = value }
            }
            if unterminated {
                issues.append(WDHTMLIssue(severity: .error, message: "The <\(name)> tag is never finished with “>”", hint: "Add the missing > character.", line: tagLine, column: tagCol))
            }
            // Implied end tags.
            if blocksClosingP.contains(name) { closeP() }
            if ["li", "dt", "dd", "option"].contains(name) { if let t = stack.last, elements[t].name == name { pop(name) } }
            if ["td", "th"].contains(name), let t = stack.last, ["td", "th"].contains(elements[t].name) { elements[t].closed = true; stack.removeLast() }
            if name == "tr" { if let t = stack.last, ["td", "th"].contains(elements[t].name) { elements[t].closed = true; stack.removeLast() }; if let t = stack.last, elements[t].name == "tr" { elements[t].closed = true; stack.removeLast() } }

            var el = WDHTMLElement(name: name, attrs: attrs, line: tagLine, column: tagCol, start: tagStart, tagEnd: j, parent: stack.last)
            // Marks ancestors when this element gives them an accessible name.
            let namesParent = (name == "img" && !(attrs["alt"] ?? "").wdTrimmed.isEmpty) || attrs["aria-label"] != nil || (name == "svg" && attrs["aria-label"] != nil)
            if namesParent { for s in stack { elements[s].accessibleChild = true } }
            advance(to: j)
            if voidTags.contains(name) || selfClosing && !["div", "span", "a", "p", "button"].contains(name) {
                el.closed = true
                elements.append(el)
                continue
            }
            elements.append(el)
            let idx = elements.count - 1
            if ["script", "style", "textarea", "title"].contains(name) {
                let closeAt = find("</" + name, from: i, caseInsensitive: true) ?? b.count
                let content = String(decoding: b[i..<min(closeAt, b.count)], as: UTF8.self)
                if name == "title" { titles.append(content.wdTrimmed) }
                if name == "textarea" || name == "title" { elements[idx].textLength = content.wdTrimmed.count }
                advance(to: closeAt)
                let end = (find(">", from: closeAt) ?? b.count - 1) + 1
                advance(to: end)
                elements[idx].closed = true
                continue
            }
            stack.append(idx)
        }
        for s in stack where !optionalEnd.contains(elements[s].name) {
            issues.append(WDHTMLIssue(severity: .error, message: "<\(elements[s].name)> is never closed", hint: "Add </\(elements[s].name)> where it should end.", line: elements[s].line, column: elements[s].column))
        }
        return (elements, issues, hasDoctype, doctypeLine, titles)
    }

    static func check(_ text: String) -> [WDHTMLIssue] {
        guard !text.wdTrimmed.isEmpty else { return [] }
        let parsed = parse(text)
        let els = parsed.elements
        var issues = parsed.issues
        func add(_ s: WDHTMLIssue.Severity, _ msg: String, _ hint: String, _ el: WDHTMLElement, fix: WDHTMLIssue.Fix? = nil) {
            issues.append(WDHTMLIssue(severity: s, message: msg, hint: hint, line: el.line, column: el.column, fix: fix))
        }
        func ancestors(_ i: Int) -> [WDHTMLElement] {
            var out: [WDHTMLElement] = []
            var p = els[i].parent
            while let q = p { out.append(els[q]); p = els[q].parent }
            return out
        }

        let isFullDocument = els.contains { ["html", "head", "body"].contains($0.name) } || parsed.doctype
        let htmlEl = els.first { $0.name == "html" }
        let headEl = els.first { $0.name == "head" }

        // MARK: Document
        if isFullDocument {
            if !parsed.doctype {
                issues.append(WDHTMLIssue(severity: .warning, message: "Missing <!doctype html>", hint: "Without it browsers use quirks mode, which changes how CSS is applied.", line: 1, column: 1,
                                          fix: .init(title: "Add doctype", offset: 0, text: "<!doctype html>\n")))
            }
            if let h = htmlEl, (h.attrs["lang"] ?? "").wdTrimmed.isEmpty {
                add(.error, "<html> has no lang attribute", "Screen readers use lang to pick the right pronunciation (WCAG 3.1.1).", h,
                    fix: .init(title: "Add lang=\"en\"", offset: h.start + 5, text: " lang=\"en\""))
            }
            if parsed.titles.isEmpty {
                issues.append(WDHTMLIssue(severity: .error, message: "The page has no <title>", hint: "The title names the tab, bookmarks and search results (WCAG 2.4.2).", line: headEl?.line ?? 1, column: 1,
                                          fix: headEl.map { .init(title: "Add a title", offset: $0.tagEnd, text: "\n  <title>Untitled</title>") }))
            } else if parsed.titles.allSatisfy(\.isEmpty) {
                issues.append(WDHTMLIssue(severity: .error, message: "The <title> is empty", hint: "Describe the page in a few words.", line: els.first { $0.name == "title" }?.line ?? 1, column: 1))
            }
            if !els.contains(where: { $0.name == "meta" && $0.attrs["name"]?.lowercased() == "viewport" }) {
                issues.append(WDHTMLIssue(severity: .warning, message: "No viewport meta tag", hint: "Without it mobile browsers show a zoomed-out desktop layout and media queries misfire.", line: headEl?.line ?? 1, column: 1,
                                          fix: headEl.map { .init(title: "Add viewport", offset: $0.tagEnd, text: "\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">") }))
            }
            if !els.contains(where: { $0.name == "meta" && ($0.attrs["charset"] != nil || $0.attrs["http-equiv"]?.lowercased() == "content-type") }) {
                issues.append(WDHTMLIssue(severity: .warning, message: "No character encoding declared", hint: "Add <meta charset=\"utf-8\"> as the first thing in <head> so accents and emoji display correctly.", line: headEl?.line ?? 1, column: 1,
                                          fix: headEl.map { .init(title: "Add charset", offset: $0.tagEnd, text: "\n  <meta charset=\"utf-8\">") }))
            }
            if !els.contains(where: { $0.name == "main" }), els.contains(where: { $0.name == "body" }) {
                issues.append(WDHTMLIssue(severity: .info, message: "No <main> landmark", hint: "Wrap the page's primary content in <main> so assistive tech users can jump to it.", line: els.first { $0.name == "body" }?.line ?? 1, column: 1))
            }
        }
        let mains = els.filter { $0.name == "main" }
        if mains.count > 1 { add(.error, "More than one <main>", "A page has a single main landmark.", mains[1]) }

        // MARK: Headings
        let headings = els.filter { $0.name.count == 2 && $0.name.first == "h" && ($0.name.last?.isNumber ?? false) && $0.name != "hr" }
        if !headings.isEmpty {
            let h1s = headings.filter { $0.name == "h1" }
            if h1s.isEmpty { add(.warning, "The page has no <h1>", "Give the page one top-level heading that names its topic.", headings[0]) }
            if h1s.count > 1 { add(.warning, "More than one <h1>", "Use a single h1 for the page title and h2–h6 below it.", h1s[1]) }
            var last = 0
            for h in headings {
                let level = Int(String(h.name.last!)) ?? 1
                if last > 0, level > last + 1 {
                    add(.warning, "Heading level skips from h\(last) to h\(level)", "Don't skip levels: after h\(last) use h\(last + 1). Pick headings for structure, not size; use CSS for size.", h)
                }
                last = level
            }
        }
        for h in els where headings.contains(where: { $0.start == h.start }) && h.textLength == 0 && !h.accessibleChild {
            add(.error, "Empty <\(h.name)>", "Empty headings confuse screen reader navigation. Add text or remove it.", h)
        }

        // MARK: Ids, labels and controls
        var ids: [String: WDHTMLElement] = [:]
        for h in els {
            guard let id = h.attrs["id"] else { continue }
            if id.contains(" ") { add(.error, "id “\(id)” contains a space", "ids can't contain spaces.", h) }
            if id.isEmpty { add(.warning, "Empty id attribute", "Remove it or give it a value.", h); continue }
            if let first = ids[id] { add(.error, "Duplicate id “\(id)” (first used on line \(first.line))", "Each id must be unique; label for= and aria-labelledby depend on it.", h) } else { ids[id] = h }
        }
        let labelFors = Set(els.filter { $0.name == "label" }.compactMap { $0.attrs["for"] })
        for l in els where l.name == "label" {
            if let target = l.attrs["for"], ids[target] == nil { add(.error, "<label for=\"\(target)\"> points to an id that doesn't exist", "Give the input id=\"\(target)\" or fix the for value.", l) }
        }
        let controls = ["input", "select", "textarea"]
        var radiosByName: [String: [WDHTMLElement]] = [:]
        for (i, c) in els.enumerated() where controls.contains(c.name) {
            let type = (c.attrs["type"] ?? "text").lowercased()
            if c.name == "input", ["hidden", "submit", "button", "reset", "image"].contains(type) {
                if type == "image", (c.attrs["alt"] ?? "").isEmpty { add(.error, "Image button has no alt text", "Add alt=\"…\" describing the action.", c) }
                if ["submit", "button", "reset"].contains(type), c.attrs["value"] == nil, type == "button" { add(.warning, "Button input has no value", "Its value is the visible label.", c) }
                continue
            }
            let hasName = (c.attrs["aria-label"] ?? "").wdTrimmed.isEmpty == false || c.attrs["aria-labelledby"] != nil || (c.attrs["title"] ?? "").isEmpty == false
            let labelled = (c.attrs["id"].map { labelFors.contains($0) } ?? false) || ancestors(i).contains { $0.name == "label" }
            if !labelled && !hasName {
                let hint = c.attrs["placeholder"] != nil ? "A placeholder disappears as you type and isn't a label. Add a visible <label for=\"id\">." : "Add <label for=\"id\">Text</label> with a matching id, or wrap the input in a <label>."
                add(.error, "Form control has no label", hint, c)
            }
            if c.name == "input", ["text", "search"].contains(type) {
                let probe = ((c.attrs["name"] ?? "") + (c.attrs["id"] ?? "")).lowercased()
                if probe.contains("email") { add(.info, "This looks like an email field but type=\"text\"", "type=\"email\" gives the right keyboard, built-in validation and autofill.", c) }
                else if probe.contains("phone") || probe.contains("tel") { add(.info, "This looks like a phone field but type=\"text\"", "Use type=\"tel\" for the phone keyboard and autofill.", c) }
                else if probe.contains("url") || probe.contains("website") { add(.info, "This looks like a URL field but type=\"text\"", "Use type=\"url\" for validation.", c) }
            }
            if c.name == "input", ["email", "password", "tel"].contains(type), c.attrs["autocomplete"] == nil {
                add(.info, "No autocomplete on a \(type) field", "Add autocomplete (e.g. \"email\", \"current-password\", \"new-password\", \"tel\") so password managers and autofill work (WCAG 1.3.5).", c)
            }
            if c.attrs["name"] == nil && ancestors(i).contains(where: { $0.name == "form" }) && c.attrs["form"] == nil {
                add(.warning, "Form control has no name", "Controls without a name are left out of the submitted form data and FormData.", c)
            }
            if type == "radio", let n = c.attrs["name"] { radiosByName[n, default: []].append(c) }
        }
        for (name, group) in radiosByName where group.count > 1 {
            if let first = group.first, let idx = els.firstIndex(where: { $0.start == first.start }), !ancestors(idx).contains(where: { $0.name == "fieldset" }) {
                add(.info, "Radio group “\(name)” isn't in a <fieldset>", "Wrap related radios in <fieldset><legend>Question</legend>…</fieldset> so the group has a name.", first)
            }
        }
        for f in els where f.name == "form" {
            let inside = els.enumerated().filter { _, e in e.start > f.start && ancestors(els.firstIndex { $0.start == e.start }!).contains { $0.start == f.start } }.map(\.element)
            let hasSubmit = inside.contains { ($0.name == "button" && ($0.attrs["type"] ?? "submit") == "submit") || ($0.name == "input" && ["submit", "image"].contains($0.attrs["type"] ?? "")) }
            if !hasSubmit { add(.info, "This form has no submit button", "Add <button type=\"submit\">Send</button> so keyboard users can submit it.", f) }
        }

        // MARK: Images and media
        for img in els where img.name == "img" {
            if let alt = img.attrs["alt"] {
                let lower = alt.lowercased()
                if lower.range(of: #"\.(png|jpe?g|gif|webp|svg|avif)$"#, options: .regularExpression) != nil || lower.hasPrefix("img_") || lower.hasPrefix("dsc") {
                    add(.warning, "The alt text looks like a file name", "Describe what the image shows, or use alt=\"\" if it's purely decorative.", img)
                } else if lower.hasPrefix("image of") || lower.hasPrefix("picture of") || lower.hasPrefix("photo of") || lower.hasPrefix("graphic of") {
                    add(.info, "The alt text starts with “\(alt.split(separator: " ").prefix(2).joined(separator: " "))”", "Screen readers already announce it as an image. Start with what it shows.", img)
                }
            } else if img.attrs["role"] != "presentation" && img.attrs["aria-hidden"] != "true" {
                add(.error, "Image has no alt attribute", "Describe the image, or use alt=\"\" if it's decorative (WCAG 1.1.1).", img,
                    fix: .init(title: "Mark decorative (alt=\"\")", offset: img.start + 4, text: " alt=\"\""))
            }
            if img.attrs["width"] == nil || img.attrs["height"] == nil {
                add(.info, "Image has no width and height", "Set both attributes so the browser reserves space and the page doesn't jump while loading.", img)
            }
        }
        for v in els where v.name == "video" || v.name == "audio" {
            if v.attrs["controls"] == nil && v.attrs["autoplay"] == nil { add(.warning, "<\(v.name)> has no controls", "Add the controls attribute so people can play and pause.", v) }
            if v.attrs["autoplay"] != nil && v.attrs["muted"] == nil { add(.warning, "<\(v.name)> autoplays with sound", "Autoplay with audio is blocked and annoying. Use muted, or remove autoplay.", v) }
        }
        for f in els where f.name == "iframe" && (f.attrs["title"] ?? "").wdTrimmed.isEmpty { add(.error, "<iframe> has no title", "Add title=\"…\" so screen readers can describe the embedded content.", f) }

        // MARK: Links and buttons
        for a in els where a.name == "a" {
            let named = a.textLength > 0 || a.accessibleChild || (a.attrs["aria-label"] ?? "").isEmpty == false || a.attrs["aria-labelledby"] != nil || (a.attrs["title"] ?? "").isEmpty == false
            if a.attrs["href"] == nil {
                if a.attrs["name"] == nil && a.attrs["id"] == nil { add(.warning, "<a> without href", "Without href it isn't a link or keyboard-focusable. Add href, or use <button> if it triggers an action.", a) }
            } else {
                let href = a.attrs["href"] ?? ""
                if href == "#" || href.lowercased().hasPrefix("javascript:") { add(.warning, "Link goes nowhere (href=\"\(href)\")", "Use a real URL, or a <button type=\"button\"> for actions.", a) }
                if !named { add(.error, "Link has no text", "Add visible text or aria-label so people know where it goes (WCAG 2.4.4).", a) }
            }
        }
        // Generic link text needs the text itself; scan the source for it.
        for g in genericLinks(text) { issues.append(g) }
        for btn in els where btn.name == "button" {
            let named = btn.textLength > 0 || btn.accessibleChild || (btn.attrs["aria-label"] ?? "").isEmpty == false || btn.attrs["aria-labelledby"] != nil || (btn.attrs["title"] ?? "").isEmpty == false
            if !named { add(.error, "Button has no accessible name", "Add text inside the button, or aria-label for icon-only buttons.", btn) }
            if btn.attrs["type"] == nil, let idx = els.firstIndex(where: { $0.start == btn.start }), ancestors(idx).contains(where: { $0.name == "form" }) {
                add(.info, "<button> inside a form has no type", "It defaults to type=\"submit\". Write type=\"submit\" or type=\"button\" to be explicit.", btn)
            }
        }
        for e in els where ["div", "span", "li", "img", "p"].contains(e.name) && e.attrs["onclick"] != nil && e.attrs["role"] == nil && e.attrs["tabindex"] == nil {
            add(.warning, "Clickable <\(e.name)> isn't keyboard accessible", "Use a <button> (or <a href>) so it can be focused and activated with Enter/Space.", e)
        }

        // MARK: Tables
        for t in els.enumerated() where t.element.name == "table" {
            let inner = els.enumerated().filter { _, e in ancestors(els.firstIndex { $0.start == e.start }!).contains { $0.start == t.element.start } }.map(\.element)
            if !inner.contains(where: { $0.name == "th" }) { add(.warning, "Table has no header cells", "Mark header cells with <th> (and scope=\"col\" / \"row\") so screen readers can relate data to headings.", t.element) }
            if !inner.contains(where: { $0.name == "caption" }) { add(.info, "Table has no <caption>", "A caption tells users what the table is about.", t.element) }
        }

        // MARK: Semantics and obsolete code
        let semanticHints: [(String, String)] = [("header", "header"), ("footer", "footer"), ("nav", "nav"), ("navigation", "nav"), ("main", "main"), ("sidebar", "aside"), ("article", "article")]
        for d in els where d.name == "div" || d.name == "span" {
            let id = (d.attrs["id"] ?? "").lowercased()
            let classes = (d.attrs["class"] ?? "").lowercased().split(separator: " ").map(String.init)
            if d.name == "div", let hit = semanticHints.first(where: { id == $0.0 || classes.contains($0.0) }) {
                add(.info, "<div class=\"\(hit.0)\"> could be <\(hit.1)>", "Semantic elements give landmarks to assistive tech and search engines for free.", d)
            }
        }
        for e in els {
            if let hint = obsoleteTags[e.name] { add(.warning, "<\(e.name)> is obsolete", hint, e) }
            for (attr, hint) in obsoleteAttrs where e.attrs[attr] != nil {
                if attr == "background" && e.name != "body" && e.name != "table" && e.name != "td" { continue }
                add(.warning, "The \(attr) attribute on <\(e.name)> is obsolete", hint, e)
            }
            if e.name == "table", let b = e.attrs["border"], b != "0" { add(.warning, "The border attribute on <table> is obsolete", "Use CSS border.", e) }
            if let ti = e.attrs["tabindex"], let n = Int(ti), n > 0 { add(.warning, "tabindex=\"\(ti)\" changes the natural tab order", "Use tabindex=\"0\" or \"-1\" only. Fix the DOM order instead of forcing one.", e) }
            if let r = e.attrs["role"] {
                let redundant: [String: String] = ["button": "button", "navigation": "nav", "main": "main", "banner": "header", "contentinfo": "footer", "list": "ul", "listitem": "li", "link": "a", "heading": "h1"]
                if redundant[r] == e.name { add(.info, "role=\"\(r)\" is redundant on <\(e.name)>", "It already has that role. Remove the attribute.", e) }
            }
        }
        let navs = els.filter { $0.name == "nav" }
        if navs.count > 1, navs.contains(where: { ($0.attrs["aria-label"] ?? "").isEmpty && $0.attrs["aria-labelledby"] == nil }) {
            add(.info, "Several <nav> landmarks without labels", "Give each an aria-label (e.g. \"Main\", \"Footer\") so they can be told apart.", navs.first { ($0.attrs["aria-label"] ?? "").isEmpty }!)
        }
        let brRuns = els.enumerated().filter { _, e in e.name == "br" }
        var consecutive = 0
        var lastEnd = -10
        for (_, br) in brRuns {
            consecutive = br.start - lastEnd < 12 ? consecutive + 1 : 1
            lastEnd = br.tagEnd
            if consecutive == 3 { add(.info, "Several <br> in a row", "Use CSS margin or padding for spacing, and <p> for paragraphs.", br) }
        }

        return issues.sorted { ($0.line, $0.severity.rawValue) < ($1.line, $1.severity.rawValue) }
    }

    /// “click here”, “read more”… as link text.
    private static func genericLinks(_ text: String) -> [WDHTMLIssue] {
        guard let regex = try? NSRegularExpression(pattern: #"<a\b[^>]*>\s*(click here|here|read more|more|learn more|link|this)\s*</a>"#, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let prefix = ns.substring(to: m.range.location)
            let line = prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            let col = m.range.location - ((prefix as NSString).range(of: "\n", options: .backwards).location == NSNotFound ? -1 : (prefix as NSString).range(of: "\n", options: .backwards).location)
            return WDHTMLIssue(severity: .warning, message: "Vague link text “\(ns.substring(with: m.range(at: 1)))”",
                               hint: "Link text should make sense out of context (screen readers list all links). Say where it goes, e.g. “Read the camping guide”.", line: line, column: max(col, 1))
        }
    }

    static func apply(_ fix: WDHTMLIssue.Fix, to text: String) -> String {
        let utf8 = text.utf8
        guard fix.offset >= 0, fix.offset <= utf8.count else { return text }
        let idx = utf8.index(utf8.startIndex, offsetBy: fix.offset)
        guard let at = idx.samePosition(in: text) else { return text }
        var out = text
        out.insert(contentsOf: fix.text, at: at)
        return out
    }
}
