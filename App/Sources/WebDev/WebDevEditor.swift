import AppKit
import SwiftUI
import WebKit

// MARK: - Syntax colouring

enum WDLanguage: String, Sendable { case plain, html, css, js, json }

enum WDHighlighter {
    private struct Rule { let regex: NSRegularExpression; let color: NSColor; let group: Int }

    private static func dyn(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: dark) : NSColor(hex: light)
        }
    }
    static let comment = dyn(0x6A737D, 0x7F8A99)
    static let string = dyn(0xB4372A, 0xF2A27B)
    static let number = dyn(0x1F6FB2, 0x79C0FF)
    static let keyword = dyn(0x8A2BB5, 0xD2A8FF)
    static let tag = dyn(0x116329, 0x7EE787)
    static let attribute = dyn(0x953800, 0xFFA657)
    static let property = dyn(0x0550AE, 0x79C0FF)
    static let function = dyn(0x6639BA, 0xD2A8FF)
    static var propertyColor: Color { Color(nsColor: property) }
    static var stringColor: Color { Color(nsColor: string) }
    static var numberColor: Color { Color(nsColor: number) }
    static var keywordColor: Color { Color(nsColor: keyword) }

    private static func rules(_ language: WDLanguage) -> [Rule] {
        func r(_ p: String, _ c: NSColor, group: Int = 0, _ o: NSRegularExpression.Options = []) -> Rule? {
            (try? NSRegularExpression(pattern: p, options: o)).map { Rule(regex: $0, color: c, group: group) }
        }
        let strings = #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'"#
        switch language {
        case .plain: return []
        case .html:
            return [
                r(#"</?[a-zA-Z][\w:-]*"#, tag), r(#">"#, tag), r(#"\s([a-zA-Z_:@][\w:.-]*)(?==)"#, attribute, group: 1),
                r(strings, string), r(#"<!DOCTYPE[^>]*>"#, keyword, [.caseInsensitive]), r(#"<!--[\s\S]*?-->"#, comment),
            ].compactMap { $0 }
        case .css:
            return [
                r(#"@[\w-]+"#, keyword), r(#"(--[\w-]+|[\w-]+)(?=\s*:(?!:))"#, property, group: 1), r(#"#[0-9a-fA-F]{3,8}\b"#, number),
                r(#"(?<![\w#-])-?\d*\.?\d+(?:px|em|rem|%|s|ms|deg|vh|vw|vmin|vmax|fr|ch|ex|dvh|svh|lvh|cqw)?\b"#, number),
                r(#"[\w-]+(?=\()"#, function), r(strings, string), r(#"/\*[\s\S]*?\*/"#, comment),
            ].compactMap { $0 }
        case .js:
            let kw = "const|let|var|function|return|if|else|for|while|do|switch|case|break|continue|new|class|extends|import|export|from|default|async|await|try|catch|finally|throw|typeof|instanceof|in|of|this|super|null|undefined|true|false|void|yield|static|get|set"
            return [
                r("\\b(?:\(kw))\\b", keyword), r(#"\b\d[\d_]*\.?\d*(?:e[+-]?\d+)?n?\b"#, number, [.caseInsensitive]),
                r(#"[A-Za-z_$][\w$]*(?=\()"#, function), r(#"`(?:[^`\\]|\\.)*`"#, string), r(strings, string),
                r(#"//[^\n]*"#, comment), r(#"/\*[\s\S]*?\*/"#, comment),
            ].compactMap { $0 }
        case .json:
            return [
                r(#"-?\b\d+\.?\d*(?:[eE][+-]?\d+)?\b"#, number), r(#"\b(?:true|false|null)\b"#, keyword),
                r(#""(?:[^"\\\n]|\\.)*"(?=\s*:)"#, property), r(#""(?:[^"\\\n]|\\.)*""#, string),
            ].compactMap { $0 }
        }
    }

    nonisolated(unsafe) private static var cache: [WDLanguage: [Rule]] = [:]
    private static let lock = NSLock()
    private static func cached(_ language: WDLanguage) -> [Rule] {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[language] { return hit }
        let built = rules(language)
        cache[language] = built
        return built
    }

    /// Re-colours a text storage in place. Later rules win, so comments and strings paint over everything else.
    static func apply(to storage: NSTextStorage, language: WDLanguage, font: NSFont) {
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
        // Very large buffers stay plain so typing never lags.
        if storage.length < 400_000 {
            for rule in cached(language) {
                rule.regex.enumerateMatches(in: storage.string, options: [], range: full) { match, _, _ in
                    guard let match else { return }
                    let range = match.range(at: rule.group)
                    if range.location != NSNotFound { storage.addAttribute(.foregroundColor, value: rule.color, range: range) }
                }
            }
        }
        storage.endEditing()
    }

    static func attributed(_ text: String, language: WDLanguage) -> AttributedString {
        let storage = NSTextStorage(string: text)
        apply(to: storage, language: language, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        return (try? AttributedString(storage, including: \.appKit)) ?? AttributedString(text)
    }
}

// MARK: - Editor

/// Lets the owner of an editor move the caret and edit programmatically.
@MainActor
final class WDEditorHandle {
    fileprivate weak var textView: NSTextView?

    func reveal(line: Int, column: Int = 1) {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        var lineStart = 0, current = 1
        while current < line, lineStart < ns.length {
            let r = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            lineStart = NSMaxRange(r); current += 1
        }
        let lineRange = ns.lineRange(for: NSRange(location: min(lineStart, ns.length), length: 0))
        let location = min(lineRange.location + max(0, column - 1), ns.length)
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: location, length: 0))
        tv.scrollRangeToVisible(NSRange(location: location, length: 0))
        tv.showFindIndicator(for: lineRange)
    }

    func insert(_ text: String) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        tv.insertText(text, replacementRange: tv.selectedRange())
    }

    func focus() { textView.map { $0.window?.makeFirstResponder($0) } }
}

/// A code editor: monospaced, colours as you type, Tab indents, Return keeps the indent. No smart quotes or dashes.
struct WDCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var language: WDLanguage
    var handle: WDEditorHandle?
    var identifier = "wd-editor"
    var fontSize: CGFloat = 12
    var wraps = true
    /// Ranges (UTF-16) painted behind the text, such as regex matches.
    var highlights: [NSRange] = []

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.insertionPointColor = .controlAccentColor
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        tv.isHorizontallyResizable = !wraps
        tv.textContainer?.widthTracksTextView = wraps
        if !wraps { tv.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) }
        tv.string = text
        tv.setAccessibilityLabel(identifier)
        tv.setAccessibilityIdentifier(identifier)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        context.coordinator.textView = tv
        handle?.textView = tv
        context.coordinator.restyle()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        handle?.textView = tv
        if tv.string != text {
            let sel = tv.selectedRange()
            tv.string = text
            tv.setSelectedRange(NSRange(location: min(sel.location, (text as NSString).length), length: 0))
            context.coordinator.restyle()
        } else if context.coordinator.language != language || context.coordinator.lastHighlights != highlights {
            context.coordinator.restyle()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: WDCodeEditor
        weak var textView: NSTextView?
        var language: WDLanguage
        var lastHighlights: [NSRange] = []
        init(_ parent: WDCodeEditor) { self.parent = parent; language = parent.language }

        func restyle() {
            guard let tv = textView, let storage = tv.textStorage else { return }
            language = parent.language
            let selection = tv.selectedRanges
            WDHighlighter.apply(to: storage, language: language, font: .monospacedSystemFont(ofSize: parent.fontSize, weight: .regular))
            lastHighlights = parent.highlights
            for (i, r) in parent.highlights.enumerated() where NSMaxRange(r) <= storage.length && r.length > 0 {
                storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(i % 2 == 0 ? 0.42 : 0.24), range: r)
            }
            tv.selectedRanges = selection
            tv.typingAttributes = [.font: NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular), .foregroundColor: NSColor.labelColor]
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            if parent.text != tv.string { parent.text = tv.string }
            restyle()
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertTab(_:)) { tv.insertText("  ", replacementRange: tv.selectedRange()); return true }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let ns = tv.string as NSString
                let caret = tv.selectedRange().location
                let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
                let line = ns.substring(with: NSRange(location: lineRange.location, length: max(0, caret - lineRange.location)))
                var indent = String(line.prefix { $0 == " " || $0 == "\t" })
                if let last = line.trimmingCharacters(in: .whitespaces).last, "{[(".contains(last) { indent += "  " }
                tv.insertText("\n" + indent, replacementRange: tv.selectedRange())
                return true
            }
            return false
        }
    }
}

// MARK: - Web view

/// A WKWebView that shows an HTML string. Links never navigate the preview away; web links open in the browser.
struct WDWebView: NSViewRepresentable {
    var html: String
    var allowScripts = false
    var baseURL: URL? = URL(string: "https://preview.invalid/")
    var identifier = "wd-preview"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = allowScripts
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityIdentifier(identifier)
        context.coordinator.loaded = html
        context.coordinator.scripts = allowScripts
        view.loadHTMLString(html, baseURL: baseURL)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        if c.loaded != html || c.scripts != allowScripts {
            c.loaded = html
            c.scripts = allowScripts
            view.configuration.defaultWebpagePreferences.allowsContentJavaScript = allowScripts
            view.loadHTMLString(html, baseURL: baseURL)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        var scripts = false
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            switch navigationAction.navigationType {
            case .linkActivated:
                if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased()) {
                    await MainActor.run { NSWorkspace.shared.open(url) }
                }
                return .cancel
            case .other, .reload: return .allow
            default: return .cancel
            }
        }
    }
}
