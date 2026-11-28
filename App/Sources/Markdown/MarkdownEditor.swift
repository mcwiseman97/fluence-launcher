import AppKit
import SwiftUI

/// What the editor needs to know to look right.
struct MDEditorConfig: Equatable {
    var fontSize: CGFloat = 13
    var wraps = true
    var monospaced = true
    var spellcheck = false
    var continueLists = true
}

/// Lets the screen and Jarvis drive the editor: formatting, moving around and replacing text, all through the text view so
/// Undo keeps working.
@MainActor
final class MDEditorHandle {
    fileprivate weak var textView: MDTextView?
    fileprivate weak var scrollView: NSScrollView?
    /// The editor reports the line at the top of its window as it scrolls: whole number plus fraction.
    var onScroll: ((Double) -> Void)?

    var isAlive: Bool { textView != nil }

    func focus() { textView.map { $0.window?.makeFirstResponder($0) } }

    var topLine: Double { textView?.topLine() ?? 1 }

    // MARK: Inline formatting

    func wrap(_ prefix: String, _ suffix: String? = nil, placeholder: String) {
        guard let tv = textView else { return }
        tv.wrapSelection(prefix: prefix, suffix: suffix ?? prefix, placeholder: placeholder)
    }

    func link() { textView?.makeLink() }

    // MARK: Line formatting

    func heading(_ level: Int) { textView?.setHeading(level) }
    func togglePrefix(_ prefix: String) { textView?.toggleLinePrefix(prefix) }
    func numberedList() { textView?.toggleNumberedList() }

    /// Puts a block (table, code fence, rule) on its own lines at the caret.
    func insertBlock(_ block: String, selectingFrom offset: Int? = nil, length: Int = 0) {
        textView?.insertBlock(block, select: offset.map { NSRange(location: $0, length: length) })
    }

    @discardableResult
    func insertAtStart(_ text: String, select: NSRange) -> Bool {
        guard let tv = textView else { return false }
        tv.insertAtStart(text, select: select)
        return true
    }

    func insertText(_ text: String) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        tv.insertText(text, replacementRange: tv.selectedRange())
    }

    // MARK: Navigation

    func reveal(line: Int) { textView?.reveal(line: line) }
    func scroll(toLine line: Double) { textView?.scrollTo(line: line) }

    func showFind() { textView?.showFind(.showFindInterface) }
    func showReplace() { textView?.showFind(.showReplaceInterface) }

    // MARK: Outside edits

    @discardableResult
    func append(_ text: String) -> Bool {
        guard let tv = textView else { return false }
        let end = (tv.string as NSString).length
        tv.insertText(text, replacementRange: NSRange(location: end, length: 0))
        return true
    }

    @discardableResult
    func replaceAll(_ text: String) -> Bool {
        guard let tv = textView else { return false }
        tv.insertText(text, replacementRange: NSRange(location: 0, length: (tv.string as NSString).length))
        return true
    }
}

// MARK: - Text view

class MDTextView: NSTextView {
    var continueLists = true
    var lineStarts: [Int] = [0]
    private var lineStartsValid = false

    // MARK: Lines

    func invalidateLines() { lineStartsValid = false }

    private func ensureLineStarts() {
        guard !lineStartsValid else { return }
        var starts = [0]
        let ns = string as NSString
        var index = 0
        while index < ns.length {
            let range = ns.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(range)
            if index < ns.length || (index == ns.length && ns.length > 0 && ns.character(at: ns.length - 1) == 10) { starts.append(index) }
        }
        lineStarts = starts
        lineStartsValid = true
    }

    /// 1-based line number and 1-based column of a character index.
    func position(of index: Int) -> (line: Int, column: Int) {
        ensureLineStarts()
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return (low + 1, index - lineStarts[low] + 1)
    }

    func topLine() -> Double {
        guard let layout = layoutManager, let container = textContainer, let scroll = enclosingScrollView else { return 1 }
        let top = scroll.contentView.bounds.minY - textContainerInset.height
        let point = NSPoint(x: 0, y: max(0, top))
        let glyph = layout.glyphIndex(for: point, in: container)
        guard glyph < layout.numberOfGlyphs else { return Double(position(of: (string as NSString).length).line) }
        let character = layout.characterIndexForGlyph(at: glyph)
        let lineNumber = position(of: character).line
        let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let fraction = fragment.height > 0 ? min(1, max(0, (point.y - fragment.minY) / fragment.height)) : 0
        return Double(lineNumber) + fraction
    }

    func scrollTo(line: Double) {
        guard let layout = layoutManager, let scroll = enclosingScrollView else { return }
        ensureLineStarts()
        let whole = max(1, min(lineStarts.count, Int(line)))
        let character = min(lineStarts[whole - 1], max(0, (string as NSString).length - 1))
        let glyph = layout.glyphIndexForCharacter(at: character)
        let rect = layout.lineFragmentRect(forGlyphAt: min(glyph, max(0, layout.numberOfGlyphs - 1)), effectiveRange: nil)
        let y = max(0, rect.minY + textContainerInset.height + rect.height * (line - Double(whole)))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func reveal(line: Int) {
        ensureLineStarts()
        let index = lineStarts[max(0, min(lineStarts.count - 1, line - 1))]
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: index, length: 0))
        scrollTo(line: Double(max(1, line - 2)))
        let ns = string as NSString
        showFindIndicator(for: ns.lineRange(for: NSRange(location: min(index, ns.length), length: 0)))
    }

    func showFind(_ action: NSTextFinder.Action) {
        window?.makeFirstResponder(self)
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    // MARK: Editing helpers

    private func replace(_ range: NSRange, with text: String, select: NSRange? = nil) {
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        if let select { setSelectedRange(select) }
    }

    func wrapSelection(prefix: String, suffix: String, placeholder: String) {
        window?.makeFirstResponder(self)
        let ns = string as NSString
        let range = selectedRange()
        let selected = ns.substring(with: range)
        let pl = (prefix as NSString).length, sl = (suffix as NSString).length
        // Already wrapped just outside the selection: take the marks off.
        if range.location >= pl, NSMaxRange(range) + sl <= ns.length,
           ns.substring(with: NSRange(location: range.location - pl, length: pl)) == prefix,
           ns.substring(with: NSRange(location: NSMaxRange(range), length: sl)) == suffix, !selected.isEmpty {
            let whole = NSRange(location: range.location - pl, length: range.length + pl + sl)
            replace(whole, with: selected, select: NSRange(location: whole.location, length: range.length))
            return
        }
        // Wrapped inside the selection.
        if selected.count > pl + sl, selected.hasPrefix(prefix), selected.hasSuffix(suffix) {
            let inner = String(selected.dropFirst(prefix.count).dropLast(suffix.count))
            replace(range, with: inner, select: NSRange(location: range.location, length: (inner as NSString).length))
            return
        }
        if selected.isEmpty {
            replace(range, with: prefix + placeholder + suffix, select: NSRange(location: range.location + pl, length: (placeholder as NSString).length))
        } else {
            replace(range, with: prefix + selected + suffix, select: NSRange(location: range.location + pl, length: range.length))
        }
    }

    func makeLink() {
        window?.makeFirstResponder(self)
        let ns = string as NSString
        let range = selectedRange()
        let selected = ns.substring(with: range)
        let isURL = selected.hasPrefix("http://") || selected.hasPrefix("https://")
        if isURL {
            replace(range, with: "[](\(selected))", select: NSRange(location: range.location + 1, length: 0))
        } else if selected.isEmpty {
            replace(range, with: "[text](https://)", select: NSRange(location: range.location + 1, length: 4))
        } else {
            let url = "https://"
            let text = "[\(selected)](\(url))"
            replace(range, with: text, select: NSRange(location: range.location + (selected as NSString).length + 3, length: (url as NSString).length))
        }
    }

    private func selectedLinesRange() -> NSRange {
        let ns = string as NSString
        var range = selectedRange()
        if range.length > 0, NSMaxRange(range) > 0, ns.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
        return ns.lineRange(for: range)
    }

    private func transformLines(_ transform: ([String]) -> [String]) {
        window?.makeFirstResponder(self)
        let ns = string as NSString
        let lines = selectedLinesRange()
        var text = ns.substring(with: lines)
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { text.removeLast() }
        var out = transform(text.components(separatedBy: "\n")).joined(separator: "\n")
        if endsWithNewline { out += "\n" }
        replace(lines, with: out, select: NSRange(location: lines.location, length: (out as NSString).length - (endsWithNewline ? 1 : 0)))
    }

    private static let listMarker = try! NSRegularExpression(pattern: #"^(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?"#)

    func toggleLinePrefix(_ prefix: String) {
        transformLines { lines in
            func split(_ line: String) -> (String, String) {
                let indent = String(line.prefix { $0 == " " })
                return (indent, String(line.dropFirst(indent.count)))
            }
            let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            // A to-do starts with "- " too, but it is not a plain bullet: "bulleted list" turns it into one.
            let all = !nonEmpty.isEmpty && nonEmpty.allSatisfy { line in
                let rest = split(line).1
                return rest.hasPrefix(prefix) && !(prefix == "- " && rest.range(of: #"^- \[[ xX]\]"#, options: .regularExpression) != nil)
            }
            return lines.map { line in
                if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                var (indent, rest) = split(line)
                if all { return indent + rest.dropFirst(prefix.count) }
                if prefix != "> ", let m = Self.listMarker.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let r = Range(m.range, in: rest) {
                    rest = String(rest[r.upperBound...])
                }
                return indent + prefix + rest
            }
        }
    }

    func toggleNumberedList() {
        transformLines { lines in
            let numbered = try! NSRegularExpression(pattern: #"^\d+[.)]\s+"#)
            func split(_ line: String) -> (String, String) {
                let indent = String(line.prefix { $0 == " " })
                return (indent, String(line.dropFirst(indent.count)))
            }
            func strip(_ rest: String, _ regex: NSRegularExpression) -> String? {
                guard let m = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let r = Range(m.range, in: rest) else { return nil }
                return String(rest[r.upperBound...])
            }
            let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            let all = !nonEmpty.isEmpty && nonEmpty.allSatisfy { strip(split($0).1, numbered) != nil }
            var n = 0
            return lines.map { line in
                if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                let (indent, rest) = split(line)
                if all { return indent + (strip(rest, numbered) ?? rest) }
                n += 1
                return indent + "\(n). " + (strip(rest, Self.listMarker) ?? rest)
            }
        }
    }

    func setHeading(_ level: Int) {
        transformLines { lines in
            let pattern = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})\s+"#)
            return lines.map { line in
                var body = line
                var current = 0
                if let m = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let r = Range(m.range, in: line) {
                    current = m.range(at: 1).length
                    body = String(line[r.upperBound...])
                }
                if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
                return level == 0 || current == level ? body : String(repeating: "#", count: level) + " " + body
            }
        }
    }

    func insertAtStart(_ text: String, select: NSRange) {
        window?.makeFirstResponder(self)
        replace(NSRange(location: 0, length: 0), with: text, select: select)
        scrollTo(line: 1)
    }

    func insertBlock(_ block: String, select: NSRange?) {
        window?.makeFirstResponder(self)
        let ns = string as NSString
        let range = selectedRange()
        var before = ""
        var after = ""
        if range.location > 0 {
            let previous = ns.substring(with: NSRange(location: max(0, range.location - 2), length: min(2, range.location)))
            before = previous.hasSuffix("\n\n") || previous == "\n" && range.location == 1 ? "" : (previous.hasSuffix("\n") ? "\n" : "\n\n")
        }
        if NSMaxRange(range) < ns.length {
            let next = ns.substring(with: NSRange(location: NSMaxRange(range), length: min(2, ns.length - NSMaxRange(range))))
            after = next.hasPrefix("\n\n") ? "" : (next.hasPrefix("\n") ? "\n" : "\n\n")
        } else { after = "\n" }
        let text = before + block + after
        let start = range.location + (before as NSString).length
        replace(range, with: text, select: select.map { NSRange(location: start + $0.location, length: $0.length) } ?? NSRange(location: start + (block as NSString).length, length: 0))
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command {
            switch key {
            case "b": wrapSelection(prefix: "**", suffix: "**", placeholder: "bold"); return true
            case "i": wrapSelection(prefix: "*", suffix: "*", placeholder: "italic"); return true
            case "e": wrapSelection(prefix: "`", suffix: "`", placeholder: "code"); return true
            case "k": makeLink(); return true
            case "f": showFind(.showFindInterface); return true
            case "g": showFind(.nextMatch); return true
            default: break
            }
        } else if mods == [.command, .shift] {
            switch key {
            case "x": wrapSelection(prefix: "~~", suffix: "~~", placeholder: "text"); return true
            case "g": showFind(.previousMatch); return true
            default: break
            }
        } else if mods == [.command, .option], key == "f" {
            showFind(.showReplaceInterface)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static let listLine = try! NSRegularExpression(pattern: #"^(\s*)((?:[-*+])|(?:\d+)([.)]))(\s+)(\[[ xX]\]\s+)?(.*)$"#)
    private static let quoteLine = try! NSRegularExpression(pattern: #"^(\s*(?:>\s?)+)(.*)$"#)

    override func insertNewline(_ sender: Any?) {
        guard continueLists, selectedRange().length == 0, !hasMarkedText() else { return super.insertNewline(sender) }
        let ns = string as NSString
        let caret = selectedRange().location
        let lineRange = ns.lineRange(for: NSRange(location: caret, length: 0))
        let line = ns.substring(with: lineRange).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        let full = NSRange(line.startIndex..., in: line)
        if let m = Self.listLine.firstMatch(in: line, range: full) {
            func group(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : (line as NSString).substring(with: m.range(at: i)) }
            let indent = group(1), marker = group(2), delimiter = group(3), gap = group(4), task = group(5), rest = group(6)
            let prefixLength = indent.count + marker.count + gap.count + task.count
            if caret - lineRange.location < prefixLength { return super.insertNewline(sender) }
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                // An empty item ends the list.
                let contentEnd = lineRange.location + (line as NSString).length
                replace(NSRange(location: lineRange.location, length: contentEnd - lineRange.location), with: "", select: NSRange(location: lineRange.location, length: 0))
                return
            }
            var next = marker
            if let number = Int(marker.dropLast(delimiter.count)), !delimiter.isEmpty { next = "\(number + 1)\(delimiter)" }
            let box = task.isEmpty ? "" : "[ ] "
            insertText("\n" + indent + next + gap + box, replacementRange: selectedRange())
            return
        }
        if let m = Self.quoteLine.firstMatch(in: line, range: full) {
            let quote = (line as NSString).substring(with: m.range(at: 1))
            let rest = (line as NSString).substring(with: m.range(at: 2))
            if caret - lineRange.location < quote.count { return super.insertNewline(sender) }
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                let contentEnd = lineRange.location + (line as NSString).length
                replace(NSRange(location: lineRange.location, length: contentEnd - lineRange.location), with: "", select: NSRange(location: lineRange.location, length: 0))
                return
            }
            insertText("\n" + quote, replacementRange: selectedRange())
            return
        }
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        let range = selectedRange()
        let ns = string as NSString
        let line = ns.substring(with: ns.lineRange(for: NSRange(location: range.location, length: 0)))
        if range.length > 0 || Self.listLine.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
            indentLines(by: 1)
        } else {
            insertText("  ", replacementRange: range)
        }
    }

    override func insertBacktab(_ sender: Any?) { indentLines(by: -1) }

    func indentLines(by direction: Int) {
        transformLines { lines in
            lines.map { line in
                if direction > 0 { return line.isEmpty ? line : "  " + line }
                if line.hasPrefix("  ") { return String(line.dropFirst(2)) }
                if line.hasPrefix(" ") || line.hasPrefix("\t") { return String(line.dropFirst()) }
                return line
            }
        }
    }

    override func paste(_ sender: Any?) {
        let range = selectedRange()
        if range.length > 0, let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pasted.contains(" "), !pasted.contains("\n"), pasted.hasPrefix("http://") || pasted.hasPrefix("https://"), URL(string: pasted) != nil {
            let selected = (string as NSString).substring(with: range)
            if !selected.contains("\n") {
                replace(range, with: "[\(selected)](\(pasted))", select: NSRange(location: range.location + (selected as NSString).length + 4 + (pasted as NSString).length, length: 0))
                return
            }
        }
        // Plain text only: pasting from a web page must not bring styling or hidden markup into a Markdown file.
        if let plain = NSPasteboard.general.string(forType: .string) {
            insertText(plain, replacementRange: range)
        } else {
            super.paste(sender)
        }
    }
}

// MARK: - Editor view

struct MarkdownEditorView: NSViewRepresentable {
    @Binding var text: String
    var config: MDEditorConfig
    var handle: MDEditorHandle
    var resetToken: Int
    var onCaret: (Int, Int, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true

        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let tv = MDTextView(frame: .zero, textContainer: container)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.insertionPointColor = .controlAccentColor
        tv.setAccessibilityLabel("Markdown text")
        tv.setAccessibilityIdentifier("md-editor")
        scroll.documentView = tv

        context.coordinator.textView = tv
        context.coordinator.scroll = scroll
        handle.textView = tv
        handle.scrollView = scroll
        context.coordinator.lastReset = resetToken
        tv.string = text
        context.coordinator.configure(tv, scroll: scroll, config: config)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        context.coordinator.restyle()
        context.coordinator.observeScroll(scroll)
        context.coordinator.reportCaret()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let tv = c.textView else { return }
        handle.textView = tv
        handle.scrollView = scroll
        var needsStyle = false
        if c.lastReset != resetToken {
            c.lastReset = resetToken
            tv.string = text
            tv.undoManager?.removeAllActions()
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.scroll(.zero)
            needsStyle = true
        } else if tv.string != text {
            tv.string = text
            needsStyle = true
        }
        if c.config != config {
            c.configure(tv, scroll: scroll, config: config)
            needsStyle = true
        }
        if needsStyle { tv.invalidateLines(); c.restyle(); c.reportCaret() }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stopObserving()
        coordinator.parent.handle.onScroll = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditorView
        weak var textView: MDTextView?
        weak var scroll: NSScrollView?
        var config = MDEditorConfig()
        var lastReset = 0
        private var observer: NSObjectProtocol?
        private var restyleTask: Task<Void, Never>?

        init(_ parent: MarkdownEditorView) { self.parent = parent }

        func configure(_ tv: MDTextView, scroll: NSScrollView, config: MDEditorConfig) {
            self.config = config
            tv.continueLists = config.continueLists
            tv.isContinuousSpellCheckingEnabled = config.spellcheck
            tv.isAutomaticSpellingCorrectionEnabled = false
            tv.isHorizontallyResizable = !config.wraps
            tv.textContainer?.widthTracksTextView = config.wraps
            if !config.wraps {
                tv.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                scroll.hasHorizontalScroller = true
            } else {
                scroll.hasHorizontalScroller = false
                tv.textContainer?.size = NSSize(width: max(1, scroll.contentSize.width), height: CGFloat.greatestFiniteMagnitude)
            }
        }

        func observeScroll(_ scroll: NSScrollView) {
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let tv = self.textView else { return }
                    self.parent.handle.onScroll?(tv.topLine())
                }
            }
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            tv.invalidateLines()
            if parent.text != tv.string { parent.text = tv.string }
            restyle()
            reportCaret()
        }

        func textViewDidChangeSelection(_ notification: Notification) { reportCaret() }

        func reportCaret() {
            guard let tv = textView else { return }
            let range = tv.selectedRange()
            let position = tv.position(of: range.location)
            var words = 0
            if range.length > 0 { words = MarkdownEngine.stats(of: (tv.string as NSString).substring(with: range)).words }
            parent.onCaret(position.line, position.column, words)
        }

        // MARK: Colouring

        private static func dyn(_ light: UInt32, _ dark: UInt32) -> NSColor {
            NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            }
        }
        private static let heading = dyn(0x0A64D8, 0x64A8FF)
        private static let marker = dyn(0x9A9AA2, 0x7B7B84)
        private static let codeInk = dyn(0xB4372A, 0xF2A27B)
        private static let linkInk = dyn(0x0A64D8, 0x64A8FF)
        private static let quoteInk = dyn(0x6E6E73, 0xA1A1A8)
        private static let listInk = dyn(0xB35500, 0xFFA657)

        private static let patterns: [(NSRegularExpression, Kind)] = {
            func r(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
            return [
                (r(#"\*\*[^*\n]+?\*\*|__[^_\n]+?__"#), .bold),
                (r(#"(?<![*\w])\*(?!\s)[^*\n]+?(?<!\s)\*(?!\*)|(?<![_\w])_(?!\s)[^_\n]+?(?<!\s)_(?![_\w])"#), .italic),
                (r(#"~~[^~\n]+?~~"#), .strike),
                (r(#"`[^`\n]+`"#), .code),
                (r(#"!?\[[^\]\n]*\]\([^)\n]*\)"#), .link),
                (r(#"<https?://[^>\s]+>|(?<![\w(\[<])https?://[^\s<>)\]]+"#), .url),
            ]
        }()
        private enum Kind { case bold, italic, strike, code, link, url }
        private static let headingLine = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})([ \t].*)?$"#)
        private static let listLine = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d+[.)])(\s+)(\[[ xX]\])?"#)
        private static let fenceLine = try! NSRegularExpression(pattern: #"^ {0,3}(```|~~~)"#)

        func restyle() {
            restyleTask?.cancel()
            guard let tv = textView, let storage = tv.textStorage else { return }
            let ns = storage.string as NSString
            let size = config.fontSize
            let base: NSFont = config.monospaced ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
            let mono: NSFont = .monospacedSystemFont(ofSize: size * 0.96, weight: .regular)
            let whole = NSRange(location: 0, length: ns.length)
            let selection = tv.selectedRanges
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = config.monospaced ? 1.25 : 1.32
            paragraph.paragraphSpacing = 0
            storage.beginEditing()
            storage.setAttributes([.font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph], range: whole)
            if ns.length <= 400_000 {
                var inFence = false
                var inFront = false
                var lineNumber = 0
                ns.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
                    defer { lineNumber += 1 }
                    let line = ns.substring(with: range)
                    if lineNumber == 0, line.trimmingCharacters(in: .whitespaces) == "---" { inFront = true; storage.addAttribute(.foregroundColor, value: Self.marker, range: range); return }
                    if inFront {
                        storage.addAttribute(.foregroundColor, value: Self.quoteInk, range: range)
                        if let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") {
                            let keyLength = line.distance(from: line.startIndex, to: colon)
                            storage.addAttribute(.foregroundColor, value: Self.heading, range: NSRange(location: range.location, length: keyLength))
                        }
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if t == "---" || t == "..." { inFront = false; storage.addAttribute(.foregroundColor, value: Self.marker, range: range) }
                        return
                    }
                    let lineRange = NSRange(location: 0, length: (line as NSString).length)
                    if Self.fenceLine.firstMatch(in: line, range: lineRange) != nil {
                        inFence.toggle()
                        storage.addAttributes([.font: mono, .foregroundColor: Self.marker], range: range)
                        return
                    }
                    if inFence {
                        storage.addAttributes([.font: mono, .foregroundColor: Self.codeInk], range: range)
                        return
                    }
                    if let m = Self.headingLine.firstMatch(in: line, range: lineRange) {
                        let level = m.range(at: 1).length
                        let sizes: [CGFloat] = [1.55, 1.38, 1.22, 1.1, 1.04, 1.0]
                        let font = NSFont.systemFont(ofSize: size * sizes[level - 1], weight: .bold)
                        let useFont: NSFont = self.config.monospaced ? .monospacedSystemFont(ofSize: size * sizes[level - 1], weight: .bold) : font
                        storage.addAttributes([.font: useFont, .foregroundColor: Self.heading], range: range)
                        storage.addAttribute(.foregroundColor, value: Self.marker, range: NSRange(location: range.location + m.range(at: 1).location, length: level))
                        return
                    }
                    if line.drop(while: { $0 == " " }).hasPrefix(">") {
                        storage.addAttribute(.foregroundColor, value: Self.quoteInk, range: range)
                    }
                    if let m = Self.listLine.firstMatch(in: line, range: lineRange) {
                        storage.addAttribute(.foregroundColor, value: Self.listInk, range: NSRange(location: range.location + m.range(at: 2).location, length: m.range(at: 2).length))
                        if m.range(at: 4).location != NSNotFound {
                            storage.addAttribute(.foregroundColor, value: Self.listInk, range: NSRange(location: range.location + m.range(at: 4).location, length: m.range(at: 4).length))
                        }
                    }
                    if line.count >= 3, line.allSatisfy({ "-*_ ".contains($0) }), Set(line.filter { $0 != " " }).count == 1 {
                        storage.addAttribute(.foregroundColor, value: Self.marker, range: range)
                        return
                    }
                    for (expression, kind) in Self.patterns {
                        for m in expression.matches(in: line, range: lineRange) {
                            let r = NSRange(location: range.location + m.range.location, length: m.range.length)
                            switch kind {
                            case .bold:
                                let weight: NSFont = self.config.monospaced ? .monospacedSystemFont(ofSize: size, weight: .bold) : .systemFont(ofSize: size, weight: .bold)
                                storage.addAttribute(.font, value: weight, range: r)
                            case .italic: storage.addAttribute(.obliqueness, value: 0.18, range: r)
                            case .strike:
                                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Self.quoteInk], range: r)
                            case .code: storage.addAttributes([.font: mono, .foregroundColor: Self.codeInk], range: r)
                            case .link: storage.addAttribute(.foregroundColor, value: Self.linkInk, range: r)
                            case .url: storage.addAttributes([.foregroundColor: Self.linkInk, .underlineStyle: NSUnderlineStyle.single.rawValue], range: r)
                            }
                        }
                    }
                }
            }
            storage.endEditing()
            tv.selectedRanges = selection
            tv.typingAttributes = [.font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        }
    }
}
