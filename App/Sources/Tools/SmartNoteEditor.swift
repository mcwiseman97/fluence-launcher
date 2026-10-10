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
        storage.endEditing()
        typingAttributes = base
        needsDisplay = true
    }

    // MARK: Drawing the answers

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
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
        if selection.length == 0, let edit = SmartNote.returnEdit(text: string, caret: selection.location) { apply(edit) } else { super.insertNewline(sender) }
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
