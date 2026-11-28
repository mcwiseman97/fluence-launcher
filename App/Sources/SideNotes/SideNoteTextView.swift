import AppKit
import FluenceTools
import QuickLookThumbnailing
import SwiftUI

extension NSAttributedString.Key {
    /// Where a click on these words goes. Not `.link`, which would hand the styling to AppKit.
    static let sideLink = NSAttributedString.Key("fluence.sidenotes.link")
}

/// How the editor is drawn.
struct SideEditorStyle: Equatable {
    var config: SideNotesConfig
    var theme: SideTheme
    var highlight: String = ""

    static func == (a: SideEditorStyle, b: SideEditorStyle) -> Bool {
        a.theme == b.theme && a.highlight == b.highlight && a.config.font == b.config.font
            && a.config.fontSize == b.config.fontSize && a.config.lineSpacing == b.config.lineSpacing
    }
}

/// The editor for one note: the text stays plain Markdown, and is drawn as formatted text. Marks come back on the line
/// (or span) the caret is in; to-dos, pictures, file links, separators and color codes are drawn as what they are.
final class SideNoteTextView: NSTextView, NSTextViewDelegate {
    var assets: SideNotesDisk?
    var style = SideEditorStyle(config: SideNotesConfig(), theme: .resolve(SideNotesConfig())) {
        didSet { if style != oldValue { restyle() } }
    }
    var onChange: ((String) -> Void)?
    var onFocus: (() -> Void)?
    /// Switched off for pictures of a note (export), which show no caret-line marks and no placeholder.
    var forExport = false

    private var lines: [SideMarkdown.Line] = []
    private var spans: [SideMarkdown.Span] = []
    private var revealed: Set<Int> = []
    private var revealedSpans: Set<Int> = []
    private var styling = false
    private var images: [String: NSImage] = [:]
    private var thumbnails: [String: NSImage] = [:]
    private var selectedImageLine: Int?
    private var toolbar: NSView?
    private let animator = NoteCheckboxAnimator()
    private var lastWidth: CGFloat = 0
    /// Each note undoes its own typing; the window's shared undo would reach into other notes.
    private let history = UndoManager()

    static func make() -> SideNoteTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 2
        layout.addTextContainer(container)
        let view = SideNoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 20), textContainer: container)
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.registerForDraggedTypes([.fileURL, .png, .tiff, .URL, .string])
        view.setAccessibilityLabel("Note text")
        view.setAccessibilityIdentifier("sidenote-editor")
        view.delegate = view
        return view
    }

    func undoManager(for view: NSTextView) -> UndoManager? { history }

    /// No spelling dots under the hidden source of a picture or file.
    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        let object = lines.contains { line in
            switch line.kind {
            case .image, .file, .code, .codeFence: NSIntersectionRange(line.range, charRange).length > 0
            default: false
            }
        }
        super.setSpellingState(object ? 0 : value, range: charRange)
    }

    private var isEditing: Bool { !forExport && window?.firstResponder === self }
    private var baseFont: NSFont { SideTheme.font(style.config) }
    private var boxSide: CGFloat { (baseFont.pointSize + 1.5).rounded() }

    // MARK: Text in and out

    /// Replaces the words with what is stored, when something else changed them.
    func load(_ text: String) {
        guard string != text, !hasMarkedText() else { return }
        let caret = min(selectedRange().location, (text as NSString).length)
        history.removeAllActions()
        string = text
        setSelectedRange(NSRange(location: caret, length: 0))
        restyle()
    }

    override func didChangeText() {
        super.didChangeText()
        hideToolbar()
        selectedImageLine = nil
        restyle()
        onChange?(string)
        invalidateIntrinsicContentSize()
    }

    func apply(_ edit: SideMarkdown.Edit?) {
        guard let edit, shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        setSelectedRange(edit.selection)
        didChangeText()
    }

    // MARK: Styling

    private func lineIndex(at location: Int) -> Int { lines.lastIndex { $0.range.location <= location } ?? 0 }

    private func linesWithCaret() -> Set<Int> {
        guard isEditing else { return [] }
        let selection = selectedRange()
        return Set(lineIndex(at: selection.location)...lineIndex(at: NSMaxRange(selection)))
    }

    private func spansWithCaret() -> Set<Int> {
        guard isEditing else { return [] }
        let selection = selectedRange()
        return Set(spans.indices.filter { i in
            let range = spans[i].range
            return selection.location <= NSMaxRange(range) && NSMaxRange(selection) >= range.location
        })
    }

    func restyle() {
        guard !hasMarkedText(), !styling, let storage = textStorage else { return }
        styling = true
        defer { styling = false }
        let ns = string as NSString
        lines = SideMarkdown.lines(string)
        spans = SideMarkdown.spans(string, lines: lines)
        revealed = linesWithCaret()
        revealedSpans = spansWithCaret()

        let theme = style.theme
        let font = baseFont
        let spacing = CGFloat(style.config.lineSpacing)
        func paragraph(_ configure: (NSMutableParagraphStyle) -> Void = { _ in }) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = spacing
            configure(p)
            return p
        }
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme.text, .paragraphStyle: paragraph()]
        let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear]
        let mono = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
        let width = max(textContainer?.size.width ?? bounds.width, 60)

        storage.beginEditing()
        storage.setAttributes(base, range: NSRange(location: 0, length: ns.length))
        for (index, line) in lines.enumerated() {
            guard line.range.length > 0 else { continue }
            // The paragraph includes the newline, so its style applies to the whole line.
            let paragraphRange = ns.paragraphRange(for: line.range)
            let shows = revealed.contains(index)
            let level = CGFloat(line.indent / 2)
            func hide(_ range: NSRange) { storage.addAttributes(hidden, range: range) }
            func indent(first: CGFloat, rest: CGFloat) {
                storage.addAttribute(.paragraphStyle, value: paragraph { $0.firstLineHeadIndent = first; $0.headIndent = rest }, range: paragraphRange)
            }
            let leading = NSRange(location: line.range.location, length: line.indent + line.marker)
            switch line.kind {
            case .heading(let depth):
                let size = font.pointSize * [1.45, 1.27, 1.12, 1.05, 1.0, 1.0][min(depth, 6) - 1]
                storage.addAttribute(.font, value: SideTheme.font(style.config, size: size, bold: true), range: line.range)
                if shows { storage.addAttribute(.foregroundColor, value: theme.secondary, range: line.markerRange) } else { hide(leading) }
            case .task(let done):
                hide(leading)
                let x = level * 16 + boxSide + 7
                indent(first: x, rest: x)
                if done, line.content.length > 0 {
                    storage.addAttributes([.foregroundColor: theme.secondary, .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                           .strikethroughColor: theme.secondary], range: line.content)
                }
            case .bullet:
                hide(leading)
                let x = level * 16 + 15
                indent(first: x, rest: x)
            case .numbered:
                let prefix = ns.substring(with: NSRange(location: line.range.location, length: line.indent + line.marker))
                indent(first: 0, rest: (prefix as NSString).size(withAttributes: [.font: font]).width)
                storage.addAttribute(.foregroundColor, value: theme.secondary, range: line.markerRange)
            case .quote:
                hide(leading)
                indent(first: 12, rest: 12)
                storage.addAttribute(.foregroundColor, value: theme.secondary, range: line.content)
            case .separator:
                if shows { storage.addAttribute(.foregroundColor, value: theme.secondary, range: line.range) }
                else { storage.addAttribute(.foregroundColor, value: NSColor.clear, range: line.range) }
            case .codeFence:
                storage.addAttributes([.font: mono, .foregroundColor: shows ? theme.secondary : .clear], range: line.range)
                indent(first: 7, rest: 7)
            case .code:
                storage.addAttribute(.font, value: mono, range: line.range)
                indent(first: 7, rest: 7)
            case .image(_, let path):
                hide(line.range)
                let height = imageSize(path, width: width).height + 8
                storage.addAttribute(.paragraphStyle, value: paragraph { $0.minimumLineHeight = height; $0.maximumLineHeight = height }, range: paragraphRange)
            case .file:
                hide(line.range)
                storage.addAttribute(.paragraphStyle, value: paragraph { $0.minimumLineHeight = 34; $0.maximumLineHeight = 34 }, range: paragraphRange)
            case .text:
                break
            }
        }

        for (index, span) in spans.enumerated() {
            let shows = revealedSpans.contains(index)
            switch span.kind {
            case .bold: addTrait(.boldFontMask, span.content, storage)
            case .italic: addTrait(.italicFontMask, span.content, storage)
            case .strike: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            case .underline: storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            case .highlight: storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.32), range: span.content)
            case .code: storage.addAttributes([.font: mono, .backgroundColor: theme.text.withAlphaComponent(0.09)], range: span.content)
            case .link(let target):
                storage.addAttributes([.foregroundColor: theme.accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .sideLink: target], range: span.content)
            case .color:
                // Room after the code for its swatch.
                storage.addAttribute(.kern, value: boxSide + 6, range: NSRange(location: NSMaxRange(span.range) - 1, length: 1))
            }
            if case .color = span.kind { continue }
            for mark in span.marks {
                if shows { storage.addAttribute(.foregroundColor, value: theme.secondary, range: mark) } else { storage.addAttributes(hidden, range: mark) }
            }
        }

        if !style.highlight.isEmpty {
            for word in style.highlight.split(whereSeparator: \.isWhitespace) {
                var from = NSRange(location: 0, length: ns.length)
                while from.length > 0 {
                    let found = ns.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive], range: from)
                    guard found.location != NSNotFound else { break }
                    storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.45), range: found)
                    from = NSRange(location: NSMaxRange(found), length: ns.length - NSMaxRange(found))
                }
            }
        }
        storage.endEditing()
        typingAttributes = base
        insertionPointColor = theme.accent
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func addTrait(_ trait: NSFontTraitMask, _ range: NSRange, _ storage: NSTextStorage) {
        storage.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let font = value as? NSFont else { return }
            var converted = NSFontManager.shared.convert(font, toHaveTrait: trait)
            // System fonts with a design (rounded) have no italic face; slant them instead.
            if trait == .italicFontMask, !NSFontManager.shared.traits(of: converted).contains(.italicFontMask) {
                storage.addAttribute(.obliqueness, value: 0.18, range: part)
                converted = font
            }
            storage.addAttribute(.font, value: converted, range: part)
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !stillSelecting, !styling, !lines.isEmpty else { return }
        if selectedRange().length == 0 { hideToolbar() }
        if linesWithCaret() != revealed || spansWithCaret() != revealedSpans { restyle() }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocus?()
            DispatchQueue.main.async { [weak self] in self?.restyle() }
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            hideToolbar()
            selectedImageLine = nil
            DispatchQueue.main.async { [weak self] in self?.restyle() }
        }
        return ok
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Pictures are sized to the width, so a new width needs new line heights.
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            if lines.contains(where: { if case .image = $0.kind { return true }; return false }) { restyle() }
        }
    }

    /// The height the whole note needs at `width`.
    func height(for width: CGFloat) -> CGFloat {
        if abs(frame.width - width) > 0.5 { setFrameSize(NSSize(width: width, height: frame.height)) }
        guard let layoutManager, let textContainer else { return 20 }
        textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        var height = layoutManager.usedRect(for: textContainer).height
        if layoutManager.extraLineFragmentRect.height > 0 { height = max(height, layoutManager.extraLineFragmentRect.maxY) }
        return ceil(max(height, baseFont.pointSize * 1.45) + textContainerInset.height * 2)
    }

    // MARK: Geometry

    private func rect(of range: NSRange) -> NSRect {
        guard let layoutManager, let textContainer, NSMaxRange(range) <= (string as NSString).length else { return .zero }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// The first visual line of a source line.
    private func fragment(of line: SideMarkdown.Line) -> NSRect {
        guard let layoutManager else { return .zero }
        let length = (string as NSString).length
        if line.range.location >= length {
            return layoutManager.extraLineFragmentRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: line.range.location)
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    private func checkboxRect(_ line: SideMarkdown.Line) -> NSRect {
        let row = fragment(of: line)
        let textHeight = baseFont.ascender - baseFont.descender
        return NSRect(x: textContainerOrigin.x + 2 + CGFloat(line.indent / 2) * 16, y: row.minY + max(0, (textHeight - boxSide) / 2) + 0.5,
                      width: boxSide, height: boxSide)
    }

    private func imageSize(_ path: String, width: CGFloat) -> NSSize {
        guard let image = image(path), image.size.width > 0 else { return NSSize(width: width - 8, height: 40) }
        let available = max(width - 8, 40)
        var size = image.size
        let scale = min(1, available / size.width, 360 / size.height)
        size = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        return size
    }

    /// Pictures are read once, scaled down to what a panel can show.
    private func image(_ path: String) -> NSImage? {
        if let cached = images[path] { return cached }
        guard let url = assets?.assetURL(path), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 1400] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        images[path] = image
        return image
    }

    private func imageRect(_ line: SideMarkdown.Line, _ path: String) -> NSRect {
        let row = fragment(of: line)
        let size = imageSize(path, width: textContainer?.size.width ?? bounds.width)
        return NSRect(x: textContainerOrigin.x + 2, y: row.minY + 4, width: size.width, height: size.height)
    }

    private func chipRect(_ line: SideMarkdown.Line, name: String) -> NSRect {
        let row = fragment(of: line)
        let wide = (name as NSString).size(withAttributes: [.font: baseFont]).width + 44
        return NSRect(x: textContainerOrigin.x + 2, y: row.minY + 3, width: min(wide, bounds.width - 4), height: 28)
    }

    private func swatchRect(_ span: SideMarkdown.Span) -> NSRect {
        let last = rect(of: NSRange(location: NSMaxRange(span.range) - 1, length: 1))
        let side = boxSide - 2
        // The kern widens the last glyph; the swatch sits in that added room.
        return NSRect(x: last.maxX - side - 3, y: last.minY + 1, width: side, height: side)
    }

    // MARK: Drawing

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        let ink = style.theme.text
        var block: NSRect?
        func fill() {
            guard let area = block else { return }
            ink.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: NSRect(x: textContainerOrigin.x, y: area.minY, width: bounds.width - textContainerOrigin.x, height: area.height),
                         xRadius: 7, yRadius: 7).fill()
            block = nil
        }
        for line in lines {
            switch line.kind {
            case .code, .codeFence:
                var row = line.range.length > 0 ? rect(of: line.range) : fragment(of: line)
                row = row.union(fragment(of: line))
                block = block.map { $0.union(row) } ?? row
            default:
                fill()
            }
        }
        fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let theme = style.theme
        for (index, line) in lines.enumerated() {
            switch line.kind {
            case .task(let done):
                NoteCheckboxArt.draw(in: checkboxRect(line), value: animator.value(at: line.range.location, checked: done), tint: theme.accent, ink: theme.text)
            case .bullet:
                let row = fragment(of: line)
                let dot = NSRect(x: textContainerOrigin.x + 5 + CGFloat(line.indent / 2) * 16,
                                 y: row.minY + (baseFont.ascender - baseFont.descender) / 2 - 1.5, width: 4.5, height: 4.5)
                theme.secondary.setFill()
                NSBezierPath(ovalIn: dot).fill()
            case .quote:
                let area = rect(of: line.range)
                theme.accent.withAlphaComponent(0.7).setFill()
                NSBezierPath(roundedRect: NSRect(x: textContainerOrigin.x + 3, y: area.minY, width: 2.5, height: area.height), xRadius: 1.25, yRadius: 1.25).fill()
            case .separator where !revealed.contains(index):
                let row = fragment(of: line)
                theme.text.withAlphaComponent(0.2).setFill()
                NSRect(x: textContainerOrigin.x + 2, y: row.minY + (baseFont.ascender - baseFont.descender) / 2, width: bounds.width - 6, height: 1).fill()
            case .image(let alt, let path):
                drawImage(line, alt: alt, path: path, selected: selectedImageLine == index)
            case .file(let name, let path):
                drawChip(line, name: name, path: path)
            default:
                break
            }
        }
        for span in spans {
            guard case .color(let hex) = span.kind, let color = NSColor(sideHex: hex) else { continue }
            let area = swatchRect(span)
            let path = NSBezierPath(roundedRect: area, xRadius: 4, yRadius: 4)
            color.setFill()
            path.fill()
            theme.text.withAlphaComponent(0.25).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        if string.isEmpty, !forExport {
            ("Write something. Markdown works, and so does dropping files." as NSString)
                .draw(in: NSRect(x: textContainerOrigin.x + 2, y: textContainerOrigin.y, width: bounds.width - 4, height: bounds.height),
                      withAttributes: [.font: baseFont, .foregroundColor: theme.text.withAlphaComponent(0.35),
                                       .paragraphStyle: { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail; return p }()])
        }
    }

    private func drawImage(_ line: SideMarkdown.Line, alt: String, path: String, selected: Bool) {
        let area = imageRect(line, path)
        let shape = NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8)
        if let image = image(path) {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            image.draw(in: area, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        } else {
            style.theme.text.withAlphaComponent(0.07).setFill()
            shape.fill()
            ("Missing picture: \(alt)" as NSString).draw(at: NSPoint(x: area.minX + 10, y: area.minY + 11),
                                                          withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: style.theme.secondary])
        }
        if selected {
            style.theme.accent.setStroke()
            shape.lineWidth = 3
            shape.stroke()
        }
    }

    private func drawChip(_ line: SideMarkdown.Line, name: String, path: String) {
        let area = chipRect(line, name: name)
        let shape = NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8)
        style.theme.text.withAlphaComponent(0.08).setFill()
        shape.fill()
        let url = URL(string: path)
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let icon = url.map { icon(for: $0) } ?? NSImage(systemSymbolName: "questionmark.folder", accessibilityDescription: nil)!
        icon.draw(in: NSRect(x: area.minX + 7, y: area.minY + 4, width: 20, height: 20), from: .zero, operation: .sourceOver,
                  fraction: exists ? 1 : 0.4, respectFlipped: true, hints: nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        (name as NSString).draw(in: NSRect(x: area.minX + 33, y: area.minY + (area.height - baseFont.pointSize * 1.3) / 2,
                                           width: area.width - 40, height: baseFont.pointSize * 1.4),
                                withAttributes: [.font: baseFont, .foregroundColor: exists ? style.theme.text : style.theme.secondary, .paragraphStyle: paragraph])
    }

    /// The file's own icon, then its Quick Look thumbnail when one arrives.
    private func icon(for url: URL) -> NSImage {
        if let cached = thumbnails[url.path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        thumbnails[url.path] = icon
        guard !forExport, FileManager.default.fileExists(atPath: url.path) else { return icon }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 40, height: 40), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.cgImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.thumbnails[url.path] = NSImage(cgImage: image, size: NSSize(width: 20, height: 20))
                    self?.needsDisplay = true
                }
            }
        }
        return icon
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var caret = rect
        // Beside a picture or file the line is tall; the caret stays text-sized.
        let normal = baseFont.pointSize * 1.45
        if caret.height > normal * 1.8 {
            caret.origin.y += caret.height - normal - 4
            caret.size.height = normal
        }
        super.drawInsertionPoint(in: caret, color: color, turnedOn: flag)
    }

    // MARK: Mouse

    private enum Target {
        case checkbox(SideMarkdown.Line)
        case image(Int, String)
        case file(String)
        case swatch(String)
        case link(String)
    }

    private func target(at point: NSPoint) -> Target? {
        for (index, line) in lines.enumerated() {
            switch line.kind {
            case .task where checkboxRect(line).insetBy(dx: -4, dy: -3).contains(point): return .checkbox(line)
            case .image(_, let path) where imageRect(line, path).contains(point): return .image(index, path)
            case .file(let name, let path) where chipRect(line, name: name).contains(point): return .file(path)
            default: break
            }
        }
        for span in spans {
            if case .color(let hex) = span.kind, swatchRect(span).insetBy(dx: -2, dy: -2).contains(point) { return .swatch(hex) }
        }
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(inContainer) else { return nil }
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        if character < storage.length, let link = storage.attribute(.sideLink, at: character, effectiveRange: nil) as? String { return .link(link) }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = event.modifierFlags.contains(.option) ? nil : target(at: point)
        if case .image = hit {} else if selectedImageLine != nil { selectedImageLine = nil; hideToolbar(); needsDisplay = true }
        switch hit {
        case .checkbox(let line):
            guard case .task(let done) = line.kind else { return }
            animator.redraw = { [weak self] in self?.needsDisplay = true }
            animator.toggled(at: line.range.location, wasChecked: done)
            apply(SideMarkdown.toggleTask(in: string, at: line.range.location, selection: selectedRange()))
        case .image(let index, let path):
            window?.makeFirstResponder(self)
            if event.clickCount > 1 { open(path); return }
            let end = NSMaxRange(lines[index].range)
            setSelectedRange(NSRange(location: end, length: 0))
            selectedImageLine = index
            needsDisplay = true
            showImageToolbar(lines[index], path)
        case .file(let path):
            open(path)
        case .swatch(let hex):
            copy(hex)
            SideNotesUI.shared.flash("Copied \(hex)")
        case .link(let link):
            open(link)
        case nil:
            super.mouseDown(with: event)
            // `super` returns when the drag ends.
            if selectedRange().length > 0 { showFormatToolbar() }
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for line in lines {
            switch line.kind {
            case .task: addCursorRect(checkboxRect(line).insetBy(dx: -4, dy: -3), cursor: .pointingHand)
            case .image(_, let path): addCursorRect(imageRect(line, path), cursor: .pointingHand)
            case .file(let name, _): addCursorRect(chipRect(line, name: name), cursor: .pointingHand)
            default: break
            }
        }
        for span in spans { if case .color = span.kind { addCursorRect(swatchRect(span), cursor: .pointingHand) } }
    }

    /// Web and mail links open; files open too, except things that would run, which are only shown in Finder.
    func open(_ link: String) {
        if let url = assets?.assetURL(link) { Self.openSafely(url); return }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return }
        switch scheme {
        case "file": Self.openSafely(url)
        case "http", "https", "mailto", "tel", "facetime", "facetime-audio", "sms", "maps":
            NSWorkspace.shared.open(url)
        case "fluence":
            FluenceActions.handle(url)
        default:
            NSSound.beep()
            SideNotesUI.shared.flash("Side Notes doesn't open \(scheme): links")
        }
    }

    private static let runnable: Set<String> = ["app", "command", "tool", "sh", "zsh", "bash", "py", "rb", "pl", "scpt", "applescript",
                                                "workflow", "terminal", "pkg", "mpkg", "dmg", "jar", "action", "osax", "prefpane", "mobileconfig",
                                                "inetloc", "webloc", "fileloc", "shortcut"]

    static func openSafely(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            SideNotesUI.shared.flash("That file isn't there any more")
            return
        }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let resolved = url.resolvingSymlinksInPath()
        let executable = !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: resolved.path)
        if runnable.contains(resolved.pathExtension.lowercased()) || runnable.contains(url.pathExtension.lowercased()) || executable {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            SideNotesUI.shared.flash("Shown in Finder: Side Notes doesn't run things")
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Menus and floating toolbars

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = super.menu(for: event) ?? NSMenu()
        var extras: [NSMenuItem] = []
        func item(_ title: String, _ action: @escaping () -> Void) {
            let entry = SideMenuItem(title: title, handler: action)
            extras.append(entry)
        }
        switch target(at: point) {
        case .image(_, let path):
            if let url = assets?.assetURL(path) {
                item("Copy Picture") { [weak self] in self?.copyImage(url) }
                item("Save Picture As…") { [weak self] in self?.saveImage(url) }
                item("Open Picture") { Self.openSafely(url) }
                item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        case .file(let path):
            if let url = URL(string: path) {
                item("Open") { Self.openSafely(url) }
                item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                item("Copy Path") { [weak self] in self?.copy(url.path) }
            }
        case .link(let link):
            item("Open Link") { [weak self] in self?.open(link) }
            item("Copy Link") { [weak self] in self?.copy(link) }
        case .swatch(let hex):
            item("Copy \(hex)") { [weak self] in self?.copy(hex) }
        default:
            break
        }
        for (offset, entry) in extras.enumerated() { menu.insertItem(entry, at: offset) }
        if !extras.isEmpty { menu.insertItem(.separator(), at: extras.count) }
        return menu
    }

    private func copyImage(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        SideNotesUI.shared.flash("Picture copied")
    }

    private func saveImage(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Picture." + url.pathExtension
        SideNotesController.shared.runModal {
            guard panel.runModal() == .OK, let target = panel.url else { return }
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                SideNotesUI.shared.flash("Couldn't save the picture")
            }
        }
    }

    private func showImageToolbar(_ line: SideMarkdown.Line, _ path: String) {
        guard let url = assets?.assetURL(path) else { return }
        let area = imageRect(line, path)
        show(toolbar: [
            .init(symbol: "doc.on.doc", help: "Copy picture") { [weak self] in self?.copyImage(url); self?.hideToolbar() },
            .init(symbol: "square.and.arrow.down", help: "Save picture") { [weak self] in self?.hideToolbar(); self?.saveImage(url) },
            .init(symbol: "arrow.up.forward.app", help: "Open picture") { Self.openSafely(url) },
            .init(symbol: "trash", help: "Remove from note") { [weak self] in
                guard let self else { return }
                let ns = string as NSString
                self.apply(SideMarkdown.Edit(range: ns.paragraphRange(for: line.range), replacement: "", selection: NSRange(location: line.range.location, length: 0)))
            },
        ], above: area)
    }

    private func showFormatToolbar() {
        let selection = selectedRange()
        guard selection.length > 0 else { return }
        show(toolbar: [
            .init(symbol: "bold", help: "Bold (⌘B)") { [weak self] in self?.run(.bold) },
            .init(symbol: "italic", help: "Italic (⌘I)") { [weak self] in self?.run(.italic) },
            .init(symbol: "strikethrough", help: "Strikethrough (⇧⌘X)") { [weak self] in self?.run(.strike) },
            .init(symbol: "highlighter", help: "Highlight (⇧⌘H)") { [weak self] in self?.run(.highlight) },
            .init(symbol: "chevron.left.forwardslash.chevron.right", help: "Code (⌘E)") { [weak self] in self?.run(.code) },
            .init(symbol: "link", help: "Link (⌘K)") { [weak self] in self?.run(.link) },
            .init(symbol: "checklist", help: "To-do (⇧⌘L)") { [weak self] in self?.run(.task) },
            .init(symbol: "eraser", help: "Clear formatting (⌃⌥⌫)") { [weak self] in self?.run(.clearFormatting) },
        ], above: rect(of: selection))
    }

    private func show(toolbar buttons: [SideToolbar.Button], above area: NSRect) {
        hideToolbar()
        guard let content = window?.contentView else { return }
        let host = NSHostingView(rootView: SideToolbar(buttons: buttons))
        let size = host.fittingSize
        let target = convert(area, to: content)
        // `content` is not flipped: "above" is a larger y.
        let flipped = content.isFlipped
        var x = target.midX - size.width / 2
        x = min(max(x, 6), content.bounds.width - size.width - 6)
        var y = flipped ? target.minY - size.height - 4 : target.maxY + 4
        if flipped ? y < 6 : y + size.height > content.bounds.height - 6 { y = flipped ? target.maxY + 4 : target.minY - size.height - 4 }
        host.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        content.addSubview(host)
        toolbar = host
    }

    func hideToolbar() {
        toolbar?.removeFromSuperview()
        toolbar = nil
    }

    override func scrollWheel(with event: NSEvent) {
        hideToolbar()
        super.scrollWheel(with: event)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { hideToolbar() }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: Commands

    enum Command {
        case bold, italic, underline, strike, highlight, code, link, task, bullet, numbered, quote, heading(Int), plain
        case toggleDone, clearCompleted, clearFormatting, indent, outdent, moveUp, moveDown, separator
    }

    func run(_ command: Command) {
        let text = string, selection = selectedRange()
        switch command {
        case .bold: apply(SideMarkdown.wrap("**", in: text, selection: selection))
        case .italic: apply(SideMarkdown.wrap("*", in: text, selection: selection))
        case .underline: apply(SideMarkdown.wrap("<u>", closing: "</u>", in: text, selection: selection))
        case .strike: apply(SideMarkdown.wrap("~~", in: text, selection: selection))
        case .highlight: apply(SideMarkdown.wrap("==", in: text, selection: selection))
        case .code: apply(SideMarkdown.wrap("`", in: text, selection: selection))
        case .link: insertLink()
        case .task: apply(SideMarkdown.set(.task, in: text, selection: selection))
        case .bullet: apply(SideMarkdown.set(.bullet, in: text, selection: selection))
        case .numbered: apply(SideMarkdown.set(.numbered, in: text, selection: selection))
        case .quote: apply(SideMarkdown.set(.quote, in: text, selection: selection))
        case .heading(let depth): apply(SideMarkdown.set(.heading(depth), in: text, selection: selection))
        case .plain: apply(SideMarkdown.set(.plain, in: text, selection: selection))
        case .toggleDone: apply(SideMarkdown.toggleTask(in: text, at: selection.location, selection: selection))
        case .clearCompleted: apply(SideMarkdown.clearCompleted(text))
        case .clearFormatting: apply(SideMarkdown.clearFormatting(in: text, selection: selection))
        case .indent: apply(SideMarkdown.indent(in: text, selection: selection, outward: false))
        case .outdent: apply(SideMarkdown.indent(in: text, selection: selection, outward: true))
        case .moveUp: apply(SideMarkdown.moveLines(in: text, selection: selection, down: false))
        case .moveDown: apply(SideMarkdown.moveLines(in: text, selection: selection, down: true))
        case .separator: apply(SideMarkdown.insertSeparator(in: text, selection: selection))
        }
        if selectedRange().length > 0 { showFormatToolbar() }
    }

    /// Links the selection to the address on the clipboard, or leaves `url` selected to type over.
    private func insertLink() {
        let selection = selectedRange()
        let words = (string as NSString).substring(with: selection)
        let pasted = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = Self.isAddress(pasted) ? pasted : "url"
        let replacement = "[\(words.isEmpty ? "link" : words)](\(address))"
        let after = address == "url"
            ? NSRange(location: selection.location + (replacement as NSString).length - 4, length: 3)
            : NSRange(location: selection.location + (replacement as NSString).length, length: 0)
        apply(SideMarkdown.Edit(range: selection, replacement: replacement, selection: after))
    }

    private static func isAddress(_ text: String) -> Bool {
        !text.contains(where: \.isWhitespace) && ["http://", "https://", "mailto:", "fluence://", "file://"].contains { text.lowercased().hasPrefix($0) }
    }

    // MARK: Keys

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        if let edit = SideMarkdown.returnEdit(in: string, selection: selection) { apply(edit) } else { super.insertNewline(sender) }
    }

    override func deleteBackward(_ sender: Any?) {
        if let edit = SideMarkdown.backspaceEdit(in: string, selection: selectedRange()) { apply(edit) } else { super.deleteBackward(sender) }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // Typing beside a picture or file starts a new line, so the object isn't turned back into its source.
        let selection = selectedRange()
        if selection.length == 0, let typed = insertString as? String, !typed.hasPrefix("\n"), !lines.isEmpty {
            let line = lines[lineIndex(at: selection.location)]
            switch line.kind {
            case .image, .file:
                if selection.location == NSMaxRange(line.range) { super.insertText("\n" + typed, replacementRange: replacementRange); return }
                if selection.location == line.range.location {
                    super.insertText(typed + "\n", replacementRange: replacementRange)
                    return
                }
            default: break
            }
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    private var onListLine: Bool {
        guard !lines.isEmpty else { return false }
        switch lines[lineIndex(at: selectedRange().location)].kind {
        case .task, .bullet, .numbered: return true
        default: return false
        }
    }

    override func insertTab(_ sender: Any?) {
        if onListLine || selectedRange().length > 0 { run(.indent) } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) { run(.outdent) }

    override func cancelOperation(_ sender: Any?) {
        if toolbar != nil { hideToolbar(); selectedImageLine = nil; needsDisplay = true }
        else { window?.cancelOperation(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self, let command = command(for: event) else { return super.performKeyEquivalent(with: event) }
        run(command)
        return true
    }

    /// Combinations without ⌘ (⌃⌥⌫) arrive as ordinary key presses.
    override func keyDown(with event: NSEvent) {
        if let command = command(for: event) { run(command) } else { super.keyDown(with: event) }
    }

    private func command(for event: NSEvent) -> Command? {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command) || flags.contains(.control) else { return nil }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, event.keyCode, key) {
        case ([.command], 36, _): return .toggleDone
        case ([.command], _, "b"): return .bold
        case ([.command], _, "i"): return .italic
        case ([.command], _, "u"): return .underline
        case ([.command], _, "e"): return .code
        case ([.command], _, "k"): return .link
        case ([.command], 30, _): return .indent        // ⌘]
        case ([.command], 33, _): return .outdent       // ⌘[
        case ([.command, .shift], _, "x"): return .strike
        case ([.command, .shift], _, "h"): return .highlight
        case ([.command, .shift], _, "l"): return .task
        case ([.command, .shift], 27, _): return .separator   // ⇧⌘-
        case ([.command, .shift, .option], 17, _): return .clearCompleted   // ⇧⌥⌘T
        case ([.control, .option], 51, _): return .clearFormatting          // ⌃⌥⌫
        case ([.control, .command], 126, _): return .moveUp
        case ([.control, .command], 125, _): return .moveDown
        case ([.command, .option], 18, _): return .heading(1)
        case ([.command, .option], 19, _): return .heading(2)
        case ([.command, .option], 20, _): return .heading(3)
        case ([.command, .option], 29, _): return .plain
        default: return nil
        }
    }

    // MARK: Paste and drop

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.fileURL, .png, .tiff, .string] }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        let selection = selectedRange()
        if selection.length > 0, let text = board.string(forType: .string), Self.isAddress(text) {
            let words = (string as NSString).substring(with: selection)
            if !words.contains("\n") {
                let replacement = "[\(words)](\(text))"
                apply(SideMarkdown.Edit(range: selection, replacement: replacement, selection: NSRange(location: selection.location + (replacement as NSString).length, length: 0)))
                return
            }
        }
        if !insertObjects(from: board, at: selection) { pasteAsPlainText(sender) }
    }

    /// Files and pictures go in as lines of their own. False when the pasteboard holds only text.
    private func insertObjects(from board: NSPasteboard, at range: NSRange) -> Bool {
        let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let store = SideNotesStore.shared
        var added: [String] = urls.map { store.markdown(for: $0) }
        if added.isEmpty, board.availableType(from: [.string]) == nil, let line = store.imageLine(from: board) { added = [line] }
        guard !added.isEmpty else { return false }
        let ns = string as NSString
        var block = added.joined(separator: "\n")
        if range.location > 0, ns.character(at: range.location - 1) != 10 { block = "\n" + block }
        if NSMaxRange(range) >= ns.length || ns.character(at: NSMaxRange(range)) != 10 { block += "\n" }
        apply(SideMarkdown.Edit(range: range, replacement: block, selection: NSRange(location: range.location + (block as NSString).length, length: 0)))
        return true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let hasFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let hasPicture = board.availableType(from: [.string]) == nil && board.availableType(from: [.png, .tiff]) != nil
        guard hasFiles || hasPicture else { return super.performDragOperation(sender) }
        let point = convert(sender.draggingLocation, from: nil)
        let at = characterIndexForInsertion(at: point)
        let line = (string as NSString).lineRange(for: NSRange(location: min(at, (string as NSString).length), length: 0))
        window?.makeFirstResponder(self)
        return insertObjects(from: board, at: NSRange(location: line.location, length: 0))
    }
}

/// A menu item that runs a closure.
final class SideMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, image: NSImage? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        self.image = image
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

/// The small bar over a selection or a picture.
struct SideToolbar: View {
    struct Button: Identifiable {
        var symbol: String
        var help: String
        var action: () -> Void
        var id: String { symbol }
        init(symbol: String, help: String, action: @escaping () -> Void) {
            self.symbol = symbol; self.help = help; self.action = action
        }
    }
    let buttons: [Button]

    var body: some View {
        HStack(spacing: 1) {
            ForEach(buttons) { button in
                SwiftUI.Button(action: button.action) {
                    Image(systemName: button.symbol).font(.system(size: 12, weight: .medium)).frame(width: 28, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(button.help)
                .accessibilityLabel(button.help)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .glassEffect(.regular, in: Capsule())
        .fixedSize()
        .padding(2)
    }
}

/// The editor inside SwiftUI, as tall as its words.
struct SideNoteEditor: NSViewRepresentable {
    let noteID: UUID
    let text: String
    let style: SideEditorStyle
    let assets: SideNotesDisk
    let focusToken: Int

    final class Coordinator { var lastToken = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SideNoteTextView {
        let view = SideNoteTextView.make()
        view.assets = assets
        view.style = style
        view.string = text
        view.restyle()
        configure(view)
        SideNotesUI.shared.register(view, for: noteID)
        return view
    }

    private func configure(_ view: SideNoteTextView) {
        let id = noteID
        view.onChange = { SideNotesStore.shared.setText(id, $0) }
        view.onFocus = { SideNotesUI.shared.focused = id }
    }

    func updateNSView(_ view: SideNoteTextView, context: Context) {
        view.assets = assets
        view.style = style
        view.load(text)
        configure(view)
        if focusToken != context.coordinator.lastToken {
            context.coordinator.lastToken = focusToken
            if focusToken > 0 {
                DispatchQueue.main.async {
                    // Used once, so scrolling the card away and back doesn't take the keyboard again.
                    SideNotesUI.shared.focusRequest = nil
                    view.window?.makeFirstResponder(view)
                    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
                    view.scrollToVisible(view.bounds)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SideNoteTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        guard width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}
