import AppKit
import FluenceTools

/// What the text view draws on top of the styled text: list bullets and the
/// quote rule. These take the place of characters that stay in the note.
struct MarkdownDecoration: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case bullet, quote }
    var kind: Kind
    var range: NSRange
}

/// Live Markdown for notes: `# Title`, `**bold**`, `*italic*`, `` `code` ``,
/// `- items`, `1. items` and `> quotes` render as formatted text and their
/// marks fade away. A mark returns while the caret is in the token it belongs
/// to, so it can be edited. The note's text is never changed; copying gives
/// back the Markdown.
enum LiveMarkdown {
    // MARK: Parsing

    static func parse(_ text: String, skippingLinesAt skip: Set<Int> = []) -> [MarkdownToken] {
        MarkdownScanner.parse(text, skippingLinesAt: skip)
    }

    /// Tokens for a whole note: nothing for code notes, and math or code
    /// sections are left as typed.
    static func tokens(in text: String) -> [MarkdownToken] {
        if ScratchMode.keyword(of: text) == "code" { return [] }
        var skip = Set<Int>()
        for section in ScratchMode.sections(in: text) where section.mode == "math" || section.mode == "code" {
            for line in section.lines { skip.insert(line.range.location) }
        }
        return parse(text, skippingLinesAt: skip)
    }

    // MARK: Styling

    /// Heading size relative to the body text, `#` through `######`.
    static let headingScale: [CGFloat] = [1.6, 1.38, 1.2, 1.08, 1.0, 0.92]

    /// Whether the caret or selection touches `token`, so its marks show.
    static func isRevealed(_ token: MarkdownToken, selection: [NSRange]) -> Bool {
        switch token.kind {
        case .bullet, .ordered:
            // List markers are never hidden; they only change shape.
            return false
        case .fenced:
            return false
        default:
            return selection.contains { $0.location <= NSMaxRange(token.range) && NSMaxRange($0) >= token.range.location }
        }
    }

    /// Hides marks and applies fonts and colors. The storage must already carry
    /// the base attributes. Returns what the view has to draw itself.
    @discardableResult
    static func style(_ storage: NSTextStorage, tokens: [MarkdownToken], font: NSFont, color: NSColor,
                      selection: [NSRange], lineSpacing: CGFloat = 0,
                      headingFont: ((CGFloat, NSFont.Weight) -> NSFont)? = nil) -> [MarkdownDecoration] {
        var decorations: [MarkdownDecoration] = []
        func paragraphStyle() -> NSMutableParagraphStyle {
            let style = NSMutableParagraphStyle(); style.lineSpacing = lineSpacing; return style
        }
        let length = storage.length
        let mono = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
        let codeFill = color.withAlphaComponent(0.1)
        func inBounds(_ range: NSRange) -> Bool { range.location >= 0 && NSMaxRange(range) <= length }
        func hide(_ range: NSRange) {
            guard range.length > 0, inBounds(range) else { return }
            // A near-zero font collapses the mark's width; clear text hides it.
            storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear], range: range)
        }
        func dim(_ range: NSRange) {
            guard range.length > 0, inBounds(range) else { return }
            storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.35), range: range)
        }
        func restyleFont(_ range: NSRange, _ transform: (NSFont) -> NSFont) {
            guard range.length > 0, inBounds(range) else { return }
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                storage.addAttribute(.font, value: transform((value as? NSFont) ?? font), range: run)
            }
        }
        // Block tokens first, so inline traits compose with the heading font.
        for token in tokens where inBounds(token.range) {
            let revealed = isRevealed(token, selection: selection)
            switch token.kind {
            case .heading(let level):
                let size = (font.pointSize * headingScale[min(max(level, 1), 6) - 1]).rounded()
                let weight: NSFont.Weight = level <= 2 ? .bold : .semibold
                storage.addAttribute(.font, value: headingFont?(size, weight) ?? NSFont.systemFont(ofSize: size, weight: weight), range: token.range)
                if level == 6 { storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.7), range: token.content) }
                if level <= 3, token.range.location > 0 {
                    let paragraph = paragraphStyle()
                    paragraph.paragraphSpacingBefore = (size * 0.35).rounded()
                    storage.addAttribute(.paragraphStyle, value: paragraph, range: token.range)
                }
                for marker in token.markers {
                    if revealed { dim(marker) } else { hide(marker) }
                }
            case .quote:
                let paragraph = paragraphStyle()
                paragraph.firstLineHeadIndent = 14
                paragraph.headIndent = 14
                storage.addAttribute(.paragraphStyle, value: paragraph, range: token.range)
                storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.72), range: token.content)
                for marker in token.markers {
                    if revealed { dim(marker) } else { hide(marker) }
                }
                decorations.append(MarkdownDecoration(kind: .quote, range: token.range))
            case .bullet, .ordered:
                let source = storage.string as NSString
                let headLength = token.content.location - token.range.location
                let head = source.substring(with: NSRange(location: token.range.location, length: headLength))
                    .replacingOccurrences(of: "\t", with: "    ")
                let width = (head as NSString).size(withAttributes: [.font: font]).width
                let paragraph = paragraphStyle()
                paragraph.firstLineHeadIndent = 0
                paragraph.headIndent = ceil(width)
                storage.addAttribute(.paragraphStyle, value: paragraph, range: token.range)
                if token.kind == .bullet {
                    // The dash stays in the note; a round bullet is drawn over it.
                    storage.addAttribute(.foregroundColor, value: NSColor.clear, range: token.markers[0])
                    decorations.append(MarkdownDecoration(kind: .bullet, range: token.markers[0]))
                } else {
                    storage.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.5), range: token.markers[0])
                }
            case .fence:
                dim(token.range)
                restyleFont(token.range) { _ in mono }
            case .fenced:
                storage.addAttributes([.font: mono, .backgroundColor: codeFill], range: token.range)
            default: break
            }
        }
        for token in tokens where inBounds(token.range) {
            let revealed = isRevealed(token, selection: selection)
            switch token.kind {
            case .bold:
                restyleFont(token.content) { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
            case .italic:
                restyleFont(token.content) { NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask) }
            case .strike:
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                       .foregroundColor: color.withAlphaComponent(0.55)], range: token.content)
            case .code:
                storage.addAttributes([.font: mono, .backgroundColor: codeFill], range: token.content)
            default: continue
            }
            for marker in token.markers {
                if revealed { dim(marker) } else { hide(marker) }
            }
        }
        return decorations
    }

    /// The character offsets of tokens that currently show their marks. The
    /// view restyles only when this changes.
    static func revealedSignature(_ tokens: [MarkdownToken], selection: [NSRange]) -> [Int] {
        tokens.enumerated().compactMap { isRevealed($1, selection: selection) ? $0 : nil }
    }

    // MARK: Drawing

    static func draw(_ decorations: [MarkdownDecoration], in view: NSTextView, color: NSColor, font: NSFont, accent: NSColor = .controlAccentColor) {
        guard !decorations.isEmpty, let manager = view.layoutManager, let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        let length = (view.string as NSString).length
        for decoration in decorations where NSMaxRange(decoration.range) <= length {
            let glyphs = manager.glyphRange(forCharacterRange: decoration.range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            switch decoration.kind {
            case .bullet:
                let rect = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
                let dot = max(4, (font.pointSize * 0.3).rounded())
                let used = manager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                color.withAlphaComponent(0.6).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.midX - dot / 2, y: used.midY + origin.y - dot / 2 + 0.5, width: dot, height: dot)).fill()
            case .quote:
                var top = CGFloat.greatestFiniteMagnitude, bottom = -CGFloat.greatestFiniteMagnitude
                manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    top = min(top, rect.minY); bottom = max(bottom, rect.maxY)
                }
                guard bottom > top else { continue }
                accent.withAlphaComponent(0.7).setFill()
                NSBezierPath(roundedRect: NSRect(x: origin.x + 1, y: top + origin.y + 1, width: 3, height: bottom - top - 2),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }
}
