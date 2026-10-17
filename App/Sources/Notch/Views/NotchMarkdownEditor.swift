import AppKit
import SwiftUI

/// The notch scratchpad's text field. It renders Markdown live (headings, bold,
/// italic, code, lists, checkboxes and quotes) the way the launcher's Quick
/// Notes do, and the note still saves as plain Markdown text.
struct NotchMarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    /// Changing this value moves the caret into the editor.
    var focusRequest = 0
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let view = NotchMarkdownTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.inlinePredictionType = .no
        view.textContainerInset = NSSize(width: 2, height: 2)
        view.insertionPointColor = .controlAccentColor
        view.setAccessibilityLabel(String(localized: "Scratchpad"))
        view.setAccessibilityIdentifier("notch-notes-editor")
        view.delegate = context.coordinator
        view.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocusChange($0) }
        view.string = text
        view.restyle()
        scroll.documentView = view
        context.coordinator.focusRequest = focusRequest
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NotchMarkdownTextView else { return }
        if view.string != text {
            // A different note was loaded; start its undo history fresh.
            view.string = text
            view.undoManager?.removeAllActions()
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            view.restyle()
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                guard let view, let window = view.window else { return }
                window.makeFirstResponder(view)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotchMarkdownEditor
        var focusRequest = 0
        init(_ parent: NotchMarkdownEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NotchMarkdownTextView else { return }
            view.restyle()
            if parent.text != view.string { parent.text = view.string }
        }
    }
}

final class NotchMarkdownTextView: NSTextView {
    var onFocusChange: (Bool) -> Void = { _ in }
    private var tokens: [MarkdownToken] = []
    private var decorations: [MarkdownDecoration] = []
    private var checkboxes: [NoteCheckbox] = []
    private var reveal: [Int] = []
    private var styling = false
    private let bodyFont = NSFont.systemFont(ofSize: 13)

    /// Longer notes keep plain text; the notch is for quick jottings.
    private static let styleLimit = 60_000

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange(false) }
        return accepted
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    // MARK: Styling

    func restyle() {
        guard let storage = textStorage else { return }
        let text = string
        let small = (text as NSString).length <= Self.styleLimit
        tokens = small ? LiveMarkdown.tokens(in: text) : []
        checkboxes = small ? NoteCheckbox.find(in: text) : []
        let color = NSColor.labelColor
        let selection = selectedRanges.map(\.rangeValue)
        styling = true
        defer { styling = false }
        storage.beginEditing()
        storage.setAttributes([.font: bodyFont, .foregroundColor: color], range: NSRange(location: 0, length: storage.length))
        decorations = LiveMarkdown.style(storage, tokens: tokens, font: bodyFont, color: color, selection: selection)
        for box in checkboxes where NSMaxRange(box.marker) <= storage.length && NSMaxRange(box.body) <= storage.length {
            if box.implicit {
                let paragraph = NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent = bodyFont.pointSize + 7
                paragraph.headIndent = bodyFont.pointSize + 7
                storage.addAttribute(.paragraphStyle, value: paragraph, range: box.body)
            } else {
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: box.marker)
                let width = (text as NSString).substring(with: box.marker).size(withAttributes: [.font: bodyFont]).width
                storage.addAttribute(.kern, value: max(0, bodyFont.pointSize + 7 - width),
                                     range: NSRange(location: NSMaxRange(box.marker) - 1, length: 1))
            }
            if box.checked, box.body.length > 0 {
                storage.addAttributes([.foregroundColor: color.withAlphaComponent(0.45),
                                       .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: box.body)
            }
        }
        storage.endEditing()
        reveal = LiveMarkdown.revealedSignature(tokens, selection: selection)
        typingAttributes = [.font: bodyFont, .foregroundColor: color]
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, !styling, !tokens.isEmpty,
           LiveMarkdown.revealedSignature(tokens, selection: selectedRanges.map(\.rangeValue)) != reveal {
            restyle()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    // MARK: Checkboxes

    private func markerRect(_ box: NoteCheckbox) -> NSRect {
        guard let manager = layoutManager, let container = textContainer,
              NSMaxRange(box.marker) <= (string as NSString).length else { return .zero }
        let origin = textContainerOrigin
        if box.implicit {
            guard box.body.length > 0 else { return .zero }
            let glyph = manager.glyphIndexForCharacter(at: box.body.location)
            let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            return NSRect(x: rect.minX + origin.x - bodyFont.pointSize - 7, y: rect.minY + origin.y,
                          width: bodyFont.pointSize + 1, height: rect.height)
        }
        let glyphs = manager.glyphRange(forCharacterRange: box.marker, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
    }

    private func boxRect(_ box: NoteCheckbox) -> NSRect {
        let marker = markerRect(box)
        let side = min(max(bodyFont.pointSize + 1, 12), marker.height)
        return NSRect(x: marker.minX, y: marker.midY - side / 2, width: side, height: side)
    }

    private func hitRect(_ box: NoteCheckbox) -> NSRect { markerRect(box).union(boxRect(box)).insetBy(dx: -2, dy: -1) }

    override func resetCursorRects() {
        super.resetCursorRects()
        for box in checkboxes { addCursorRect(hitRect(box), cursor: .pointingHand) }
    }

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
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let color = NSColor.labelColor
        LiveMarkdown.draw(decorations, in: self, color: color, font: bodyFont)
        for box in checkboxes {
            let rect = boxRect(box)
            guard rect.width > 0 else { continue }
            let tint = box.checked ? NSColor.controlAccentColor : color.withAlphaComponent(0.7)
            let config = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
            guard let image = NSImage(systemSymbolName: box.checked ? "checkmark.square.fill" : "square",
                                      accessibilityDescription: box.checked ? "Checked" : "Unchecked")?
                .withSymbolConfiguration(config) else { continue }
            image.draw(in: NSRect(x: rect.minX, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    // MARK: Lists

    private static let listItem = try! NSRegularExpression(pattern: #"^(\s*)(- \[[ xX]\]|\[[ xX]\]|\[\]|[-*+>]|\d+\.)\s+"#)

    /// Return inside a list, checklist or quote starts the next item; Return on
    /// an empty item ends the list.
    override func insertNewline(_ sender: Any?) {
        let source = string as NSString
        let selection = selectedRange()
        let lineRange = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = source.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let whole = NSRange(location: 0, length: (line as NSString).length)
        guard selection.location >= lineRange.location + 1,
              let match = Self.listItem.firstMatch(in: line, range: whole),
              selection.location - lineRange.location >= match.range.length else {
            super.insertNewline(sender); return
        }
        if (line as NSString).length == match.range.length {
            insertText("", replacementRange: NSRange(location: lineRange.location, length: match.range.length))
            return
        }
        let indent = (line as NSString).substring(with: match.range(at: 1))
        var marker = (line as NSString).substring(with: match.range(at: 2))
            .replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        if let number = Int(marker.dropLast()), marker.hasSuffix(".") { marker = "\(number + 1)." }
        insertText("\n" + indent + marker + " ", replacementRange: selection)
    }
}
