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
    private let boxAnimator = NoteCheckboxAnimator()
    /// Checkbox glyphs at the start of `todo` lines (UTF-16 location, length, done).
    private var todoMarks: [(location: Int, length: Int, done: Bool)] = []
    /// Chosen under Settings → Quick Notes.
    static let fontSizeKey = "noteFontSize"
    private var fontSize: CGFloat {
        let saved = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        return saved >= 10 ? CGFloat(saved) : 14
    }
    /// Chosen under Settings → Quick Notes → Lettering color; the adaptive accent until set.
    static let letteringKey = "noteLetteringColorHex"
    private var lettering: NSColor { NoteLettering.color() }
    private var letteringObserver: NSObjectProtocol?
    private var lastLettering = NoteLettering.stored()
    private var bodyFont: NSFont { NSFont.systemFont(ofSize: fontSize) }

    // MARK: Styling

    func restyle() {
        guard !hasMarkedText(), let storage = textStorage else { return }
        let ns = string as NSString
        lines = SmartNote.analyze(string)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let base: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]

        todoMarks = []
        storage.beginEditing()
        storage.setAttributes(base, range: NSRange(location: 0, length: ns.length))
        for line in lines where line.range.length > 0 {
            switch line.role {
            case .header:
                storage.addAttributes([.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: lettering], range: line.range)
            case .todo(let done):
                let markerLength = line.text.hasPrefix("[") ? 3 : 1
                guard line.range.length > markerLength else { break }
                todoMarks.append((line.range.location, markerLength, done))
                if done {
                    let body = NSRange(location: line.range.location + markerLength, length: line.range.length - markerLength)
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: NSColor.secondaryLabelColor,
                                           .foregroundColor: NSColor.secondaryLabelColor], range: body)
                }
            case .listItem:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: line.range.location, length: min(2, line.range.length)))
            default: break
            }
        }
        // The ☐ / ☑ text stays in the note; a drawn glass box takes its place.
        for mark in todoMarks where mark.location + mark.length <= storage.length {
            let marker = NSRange(location: mark.location, length: mark.length)
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: marker)
            let width = ns.substring(with: marker).size(withAttributes: [.font: bodyFont]).width
            storage.addAttribute(.kern, value: max(0, fontSize + 7 - width), range: NSRange(location: NSMaxRange(marker) - 1, length: 1))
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let letteringObserver { NotificationCenter.default.removeObserver(letteringObserver) }
            letteringObserver = nil
            return
        }
        guard letteringObserver == nil else { return }
        letteringObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NoteLettering.stored() != self.lastLettering else { return }
                self.lastLettering = NoteLettering.stored()
                self.restyle()
            }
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
        if string.isEmpty {
            let hint = "Start typing. A line that says math, list, to do, sum or average makes the lines below it smart."
            (hint as NSString).draw(in: NSRect(x: textContainerOrigin.x + 5, y: textContainerOrigin.y, width: bounds.width - 30, height: 60),
                                    withAttributes: [.font: bodyFont, .foregroundColor: NSColor.tertiaryLabelColor])
            return
        }
        for (index, placement) in answerPlacements().enumerated() {
            let copied = copiedAnswer == index
            let hovered = hoveredAnswer == index
            if hovered || copied {
                NSColor.labelColor.withAlphaComponent(copied ? 0.16 : 0.09).setFill()
                NSBezierPath(roundedRect: placement.rect.insetBy(dx: -5, dy: -1), xRadius: 5, yRadius: 5).fill()
            }
            let text = copied ? "Copied" : placement.text
            let size = (text as NSString).size(withAttributes: Self.answerAttributes(fontSize, color: lettering))
            // Keep "Copied" right-aligned with the answer it replaces.
            (text as NSString).draw(at: NSPoint(x: placement.rect.maxX - size.width, y: placement.rect.minY),
                                    withAttributes: Self.answerAttributes(fontSize, color: lettering))
        }
    }

    // MARK: Copying the answers

    private struct AnswerPlacement { let rect: NSRect; let text: String }
    private var hoveredAnswer: Int?
    private var copiedAnswer: Int?
    private var copiedReset: DispatchWorkItem?

    private static func answerAttributes(_ size: CGFloat, color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: color]
    }

    /// Where each answer is drawn; an answer with no room beside its text is omitted.
    private func answerPlacements() -> [AnswerPlacement] {
        guard let layout = layoutManager, let container = textContainer, container.size.width > 0, !string.isEmpty else { return [] }
        let attributes = Self.answerAttributes(fontSize, color: lettering)
        var placements: [AnswerPlacement] = []
        for line in lines {
            guard let result = line.result else { continue }
            let glyph = layout.glyphIndexForCharacter(at: min(line.range.location, max(0, (string as NSString).length - 1)))
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let size = (result as NSString).size(withAttributes: attributes)
            let x = bounds.width - textContainerInset.width - size.width - 4
            // Only place when it fits beside the text.
            guard x > textContainerOrigin.x + used.maxX + 16 else { continue }
            let y = textContainerOrigin.y + used.minY + (used.height - size.height) / 2
            placements.append(AnswerPlacement(rect: NSRect(x: x, y: y, width: size.width, height: size.height), text: result))
        }
        return placements
    }

    private func answerIndex(at point: NSPoint, in placements: [AnswerPlacement]) -> Int? {
        placements.firstIndex { $0.rect.insetBy(dx: -6, dy: -2).contains(point) }
    }

    private func copyAnswer(_ index: Int) {
        let placements = answerPlacements()
        guard placements.indices.contains(index) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(placements[index].text, forType: .string)
        copiedAnswer = index
        copiedReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.copiedAnswer = nil; self?.needsDisplay = true }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: reset)
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: "Copied \(placements[index].text)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let placements = answerPlacements()
        let hit = answerIndex(at: convert(event.locationInWindow, from: nil), in: placements)
        if hit != hoveredAnswer { hoveredAnswer = hit; needsDisplay = true }
        if hit != nil { NSCursor.pointingHand.set() } else { NSCursor.iBeam.set() }
        toolTip = hit == nil ? nil : "Click to copy"
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if hoveredAnswer != nil { hoveredAnswer = nil; needsDisplay = true }
        toolTip = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let point = convert(event.locationInWindow, from: nil)
        let placements = answerPlacements()
        guard let hit = answerIndex(at: point, in: placements) else { return menu }
        let result = menu ?? NSMenu()
        let item = NSMenuItem(title: "Copy Result “\(placements[hit].text)”", action: #selector(copyAnswerFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.tag = hit
        result.insertItem(item, at: 0)
        result.insertItem(.separator(), at: 1)
        return result
    }

    @objc private func copyAnswerFromMenu(_ sender: NSMenuItem) { copyAnswer(sender.tag) }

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

    private func todoRect(_ mark: (location: Int, length: Int, done: Bool)) -> NSRect {
        guard let layout = layoutManager, let container = textContainer, mark.location + mark.length <= (string as NSString).length else { return .zero }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: mark.location, length: mark.length), actualCharacterRange: nil)
        let marker = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let side = min(max(fontSize + 1, 12), marker.height)
        return NSRect(x: marker.minX, y: marker.midY - side / 2, width: side, height: side)
    }

    private func drawCheckboxes() {
        for mark in todoMarks {
            let rect = todoRect(mark)
            guard rect.width > 0 else { continue }
            NoteCheckboxArt.draw(in: rect, value: boxAnimator.value(at: mark.location, checked: mark.done), tint: lettering, ink: .labelColor)
        }
        for box in checkboxes {
            let rect = boxRect(box)
            guard rect.width > 0 else { continue }
            NoteCheckboxArt.draw(in: rect, value: boxAnimator.value(at: box.marker.location, checked: box.checked),
                                 tint: lettering, ink: .labelColor)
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

    private func animateTodo(_ edit: SmartNote.Edit) {
        boxAnimator.redraw = { [weak self] in self?.needsDisplay = true }
        boxAnimator.toggled(at: edit.range.location, wasChecked: edit.replacement == SmartNote.unchecked)
    }

    /// ⌘Return checks or unchecks the to-do on the caret's line.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.keyCode == 36,
           window?.firstResponder === self, let edit = SmartNote.toggleTodo(text: string, caret: selectedRange().location) {
            animateTodo(edit)
            apply(edit)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Clicking a checkbox toggles it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = answerIndex(at: point, in: answerPlacements()) {
            window?.makeFirstResponder(self)
            copyAnswer(hit)
            return
        }
        if let box = checkboxes.first(where: { hitRect($0).contains(point) }) {
            window?.makeFirstResponder(self)
            boxAnimator.redraw = { [weak self] in self?.needsDisplay = true }
            boxAnimator.toggled(at: box.marker.location, wasChecked: box.checked)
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
                animateTodo(edit)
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

extension NSColor {
    /// The accent pushed toward the text color (lighter in dark, darker in light appearance)
    /// so accent-colored note text keeps strong contrast over translucent glass and any wallpaper.
    static let noteAccent = NSColor(name: nil) { appearance in
        let base = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let pole: NSColor = dark ? .white : .black
        return base.blended(withFraction: dark ? 0.6 : 0.5, of: pole) ?? base
    }
}

/// The user's lettering color, stored as `#RRGGBB`. Anything unreadable falls back to the adaptive accent.
enum NoteLettering {
    static func stored() -> String? { UserDefaults.standard.string(forKey: SmartTextView.letteringKey) }

    static func color() -> NSColor { parse(stored()) ?? .noteAccent }

    static func parse(_ hex: String?) -> NSColor? {
        guard var text = hex?.trimmingCharacters(in: .whitespaces), text.hasPrefix("#") else { return nil }
        text.removeFirst()
        guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
}
