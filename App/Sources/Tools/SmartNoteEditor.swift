import AppKit
import FluenceTools
import SwiftUI

/// The Quick Notes editor: plain text that understands `math`, `sum`, `average`, `list` and `to do`.
/// Answers are drawn at the right edge of their lines, bullets and checkboxes continue as you
/// press Return, and finished to-dos are struck through.
struct SmartNoteEditor: NSViewRepresentable {
    @Binding var text: String
    /// Changing this asks the editor to take the keyboard (the first value, at creation, does not).
    var focusToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)

        let textView = SmartTextView(frame: .zero, textContainer: container)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.delegate = context.coordinator
        textView.string = text
        textView.restyle()
        textView.setAccessibilityLabel("Note text")
        textView.setAccessibilityIdentifier("note-editor")
        context.coordinator.textView = textView
        context.coordinator.lastFocusToken = focusToken

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        context.coordinator.parent = self
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            textView.restyle()
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SmartNoteEditor
        weak var textView: SmartTextView?
        var lastFocusToken = 0

        init(_ parent: SmartNoteEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            textView.restyle()
        }
    }
}

final class SmartTextView: NSTextView {
    private var lines: [SmartNote.Line] = []
    private var markdown: [MarkdownToken] = []
    private var markdownDecorations: [MarkdownDecoration] = []
    private var markdownReveal: [Int] = []
    private var styling = false
    private var checkboxes: [NoteCheckbox] = []
    /// Chosen under Settings → Quick Notes.
    static let fontSizeKey = "noteFontSize"
    private var fontSize: CGFloat {
        let saved = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        return saved >= 10 ? CGFloat(saved) : 14
    }
    private var bodyFont: NSFont { NSFont.systemFont(ofSize: fontSize) }

    // MARK: Styling

    func restyle() {
        guard !hasMarkedText(), let storage = textStorage else { return }
        let ns = string as NSString
        lines = SmartNote.analyze(string)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let base: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]

        storage.beginEditing()
        storage.setAttributes(base, range: NSRange(location: 0, length: ns.length))
        for line in lines where line.range.length > 0 {
            switch line.role {
            case .header:
                storage.addAttributes([.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: NSColor.controlAccentColor], range: line.range)
            case .todo(let done):
                if done {
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: NSColor.secondaryLabelColor,
                                           .foregroundColor: NSColor.secondaryLabelColor], range: line.range)
                }
            case .listItem:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: line.range.location, length: min(2, line.range.length)))
            default: break
            }
        }
        // Markdown only applies to plain lines; smart sections keep their own marks.
        var skipped = Set<Int>()
        for line in lines { if case .normal = line.role {} else { skipped.insert(line.range.location) } }
        markdown = LiveMarkdown.parse(string, skippingLinesAt: skipped)
        let selection = selectedRanges.map(\.rangeValue)
        styling = true
        markdownDecorations = LiveMarkdown.style(storage, tokens: markdown, font: bodyFont, color: .labelColor,
                                                 selection: selection, lineSpacing: paragraph.lineSpacing)
        markdownReveal = LiveMarkdown.revealedSignature(markdown, selection: selection)
        styling = false
        // `[]`, `[ ]`, `- [ ]` and `[x]` become checkboxes on plain lines.
        let plain = Set(lines.compactMap { line -> Int? in if case .normal = line.role { return line.range.location }; return nil })
        checkboxes = NoteCheckbox.find(in: string).filter { box in
            !box.implicit && plain.contains(ns.lineRange(for: box.marker).location)
        }
        for box in checkboxes where NSMaxRange(box.marker) <= storage.length && NSMaxRange(box.body) <= storage.length {
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: box.marker)
            let width = ns.substring(with: box.marker).size(withAttributes: [.font: bodyFont]).width
            storage.addAttribute(.kern, value: max(0, fontSize + 7 - width), range: NSRange(location: NSMaxRange(box.marker) - 1, length: 1))
            if box.checked, box.body.length > 0 {
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: box.body)
            }
        }
        storage.endEditing()
        window?.invalidateCursorRects(for: self)
        typingAttributes = base
        needsDisplay = true
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Marks return on the line being edited and fade when the caret leaves.
        if !stillSelecting, !styling, !markdown.isEmpty,
           LiveMarkdown.revealedSignature(markdown, selection: selectedRanges.map(\.rangeValue)) != markdownReveal {
            restyle()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    // MARK: Drawing the answers

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        LiveMarkdown.draw(markdownDecorations, in: self, color: .labelColor, font: bodyFont)
        drawCheckboxes()
        guard let layout = layoutManager, let container = textContainer else { return }
        if string.isEmpty {
            let hint = "Start typing. A line that says math, list, to do, sum or average makes the lines below it smart."
            (hint as NSString).draw(in: NSRect(x: textContainerOrigin.x + 5, y: textContainerOrigin.y, width: bounds.width - 30, height: 60),
                                    withAttributes: [.font: bodyFont, .foregroundColor: NSColor.tertiaryLabelColor])
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium), .foregroundColor: NSColor.controlAccentColor,
        ]
        for line in lines {
            guard let result = line.result else { continue }
            let glyph = layout.glyphIndexForCharacter(at: min(line.range.location, max(0, (string as NSString).length - 1)))
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let size = (result as NSString).size(withAttributes: attributes)
            let x = bounds.width - textContainerInset.width - size.width - 4
            // Only draw when it fits beside the text.
            guard x > textContainerOrigin.x + used.maxX + 16, container.size.width > 0 else { continue }
            (result as NSString).draw(at: NSPoint(x: x, y: textContainerOrigin.y + used.minY + (used.height - size.height) / 2), withAttributes: attributes)
        }
    }

    // MARK: Markdown checkboxes

    private func boxRect(_ box: NoteCheckbox) -> NSRect {
        guard let layout = layoutManager, let container = textContainer,
              NSMaxRange(box.marker) <= (string as NSString).length else { return .zero }
        let glyphs = layout.glyphRange(forCharacterRange: box.marker, actualCharacterRange: nil)
        let marker = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let side = min(max(fontSize + 1, 12), marker.height)
        return NSRect(x: marker.minX, y: marker.midY - side / 2, width: side, height: side)
    }

    private func hitRect(_ box: NoteCheckbox) -> NSRect { boxRect(box).insetBy(dx: -3, dy: -2) }

    override func resetCursorRects() {
        super.resetCursorRects()
        for box in checkboxes { addCursorRect(hitRect(box), cursor: .pointingHand) }
    }

    private func drawCheckboxes() {
        for box in checkboxes {
            let rect = boxRect(box)
            guard rect.width > 0 else { continue }
            let tint = box.checked ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.7)
            let config = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
            guard let image = NSImage(systemSymbolName: box.checked ? "checkmark.square.fill" : "square",
                                      accessibilityDescription: box.checked ? "Checked" : "Unchecked")?
                .withSymbolConfiguration(config) else { continue }
            image.draw(in: NSRect(x: rect.minX, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: Smart editing

    private func apply(_ edit: SmartNote.Edit) {
        if shouldChangeText(in: edit.range, replacementString: edit.replacement) {
            replaceCharacters(in: edit.range, with: edit.replacement)
            didChangeText()
        }
        setSelectedRange(NSRange(location: edit.caret, length: 0))
    }

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let edit = SmartNote.returnEdit(text: string, caret: selection.location) { apply(edit) }
        else if !continueMarkdownList() { super.insertNewline(sender) }
    }

    private static let markdownItem = try! NSRegularExpression(pattern: #"^(\s*)(- ?\[[ xX]?\]|\[[ xX]?\]|[-*+>]|\d+\.)\s+"#)

    /// Return in a Markdown bullet, numbered list or quote starts the next item;
    /// Return on an empty item ends the list.
    private func continueMarkdownList() -> Bool {
        let source = string as NSString
        let selection = selectedRange()
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = source.substring(with: lineRange).trimmingCharacters(in: .newlines)
        guard let match = Self.markdownItem.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)),
              markdown.contains(where: { $0.range.location == lineRange.location }) || checkboxes.contains(where: { source.lineRange(for: $0.marker).location == lineRange.location }),
              selection.location - lineRange.location >= match.range.length else { return false }
        if (line as NSString).length == match.range.length {
            insertText("", replacementRange: NSRange(location: lineRange.location, length: match.range.length))
            return true
        }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        var marker = (line as NSString).substring(with: match.range(at: 2))
            .replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        if let number = Int(marker.dropLast()), marker.hasSuffix(".") { marker = "\(number + 1)." }
        insertText("\n" + indent + marker + " ", replacementRange: selection)
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, let edit = SmartNote.backspaceEdit(text: string, caret: selection.location) { apply(edit) } else { super.deleteBackward(sender) }
    }

    /// ⌘Return checks or unchecks the to-do on the caret's line.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.keyCode == 36,
           window?.firstResponder === self, let edit = SmartNote.toggleTodo(text: string, caret: selectedRange().location) {
            apply(edit)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Clicking a checkbox toggles it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let box = checkboxes.first(where: { hitRect($0).contains(point) }) {
            window?.makeFirstResponder(self)
            let edit = box.toggle
            if shouldChangeText(in: edit.range, replacementString: edit.replacement) {
                textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
                didChangeText()
            }
            return
        }
        if point.x < textContainerOrigin.x + 24, let layout = layoutManager {
            let index = layout.characterIndexForGlyph(at: layout.glyphIndex(for: NSPoint(x: 2, y: point.y - textContainerOrigin.y), in: textContainer!))
            if let line = lines.first(where: { $0.range.location <= index && index <= $0.range.location + $0.range.length }),
               case .todo = line.role, let edit = SmartNote.toggleTodo(text: string, caret: line.range.location) {
                apply(edit)
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// The answers in reading order, for VoiceOver and tests.
    var resultsSummary: String {
        lines.enumerated().compactMap { index, line in line.result.map { "line \(index + 1) \($0)" } }.joined(separator: "; ")
    }
}
