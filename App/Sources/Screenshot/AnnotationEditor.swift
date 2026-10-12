import AppKit
import SwiftUI

/// The editor window: the picture in the middle, a frosted toolbar above it.
@MainActor
enum AnnotationEditor {
    private static var windows: [UUID: NSWindow] = [:]

    static func open(_ shot: ShotItem) {
        if let existing = windows[shot.id] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let document = AnnotationDocument(image: shot.image)
        let view = AnnotationEditorView(document: document, shot: shot) { windows[shot.id]?.close() }
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let toolbarHeight: CGFloat = 92
        let fit = min(1, (visible.width * 0.8) / shot.image.size.width, (visible.height * 0.8 - toolbarHeight) / shot.image.size.height)
        let size = NSSize(width: max(760, shot.image.size.width * fit + 48), height: max(480, shot.image.size.height * fit + 48 + toolbarHeight))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Edit Screenshot"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        // Transparent window: the toolbar paints itself solid, and the area around the picture is frosted glass.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.minSize = NSSize(width: 380, height: 380)
        window.center()
        windows[shot.id] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { windows[shot.id] = nil }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct AnnotationEditorView: View {
    @State var document: AnnotationDocument
    let shot: ShotItem
    let close: () -> Void
    @State private var note: String?
    @State private var shareItems: [Any]?

    private static let barColor = NSColor(white: 0.145, alpha: 1)
    private static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ZStack {
                FrostedMaterial(cornerRadius: 0)
                AnnotationCanvas(document: document, onCommand: perform)
                    .accessibilityIdentifier("annotation-canvas")
            }
        }
    }

    private var toolbar: some View {
        // Groups stay whole and wrap onto a new line when the window is narrow; the actions sit at the
        // right end of the last line.
        WrapLayout(spacing: 10, lineSpacing: 8) {
            HStack(spacing: 2) {
                ForEach(AnnotationTool.allCases) { tool in
                    Button { document.tool = tool } label: {
                        Image(systemName: tool.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 30, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(document.tool == tool ? Color.white.opacity(0.18) : .clear))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(document.tool == tool ? .white : .white.opacity(0.65))
                    .help(tool.title)
                    .accessibilityLabel(tool.title)
                    .accessibilityIdentifier("annotation-tool-" + tool.rawValue)
                }
            }

            HStack(spacing: 6) {
                ForEach(Array(Self.palette.enumerated()), id: \.offset) { _, color in
                    Button { document.color = color } label: {
                        Circle().fill(Color(nsColor: color)).frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.white.opacity(document.color == color ? 0.95 : 0.3), lineWidth: document.color == color ? 2 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color")
                }
                Slider(value: Binding(get: { Double(document.lineWidth) }, set: { document.lineWidth = CGFloat($0) }), in: 2...14)
                    .frame(width: 80)
                    .accessibilityLabel("Line width")
            }
            .frame(height: 28)

            HStack(spacing: 2) {
                icon("arrow.uturn.backward", "Undo", enabled: document.canUndo) { document.undo() }
                icon("arrow.uturn.forward", "Redo", enabled: document.canRedo) { document.redo() }
            }

            HStack(spacing: 8) {
                if let note { Text(note).font(.callout).foregroundStyle(.white.opacity(0.7)) }
                Menu("Beautify") {
                    ForEach(BeautifyStyle.allCases) { style in
                        Button(style.title) {
                            UserDefaults.standard.set(style.rawValue, forKey: "screenshotBeautifyStyle")
                            beautify(style)
                        }
                    }
                }
                .menuStyle(.button)
                .fixedSize()
                .accessibilityIdentifier("annotation-beautify")
                Button { shareItems = [AnnotationRenderer.render(document)] } label: { Image(systemName: "square.and.arrow.up") }
                    .help("Share")
                    .accessibilityLabel("Share")
                Button("Copy") { perform(.copy) }
                    .accessibilityIdentifier("annotation-copy")
                Button("Save") { perform(.save) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("annotation-save")
            }
            .wrapTrailing()
        }
        .padding(.horizontal, 14)
        .padding(.top, 34)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Solid and the same dark as the title bar, so the two read as one band.
        .background(Color(nsColor: Self.barColor))
        .background { ShareAnchor(items: $shareItems) }
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }

    private func icon(_ symbol: String, _ label: String, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(enabled ? 0.8 : 0.3))
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private func perform(_ command: EditorCommand) {
        switch command {
        case .undo: document.undo()
        case .redo: document.redo()
        case .copy:
            ScreenshotService.copy(AnnotationRenderer.render(document))
            flash("Copied")
        case .save:
            let image = AnnotationRenderer.render(document)
            if let url = shot.fileURL, ScreenshotService.shared.overwrite(url, with: image) {
                shot.image = image
                ScreenshotService.copyIfWanted(image)
                flash("Saved")
            } else if let url = ScreenshotService.shared.save(image) {
                shot.fileURL = url
                shot.image = image
                ScreenshotService.copyIfWanted(image)
                flash("Saved to \(url.deletingLastPathComponent().lastPathComponent)")
            } else {
                flash("Couldn't save")
            }
        case .close: close()
        }
    }

    /// Flattens the marks onto the picture and sets it on a background. The result replaces the picture being edited.
    private func beautify(_ style: BeautifyStyle) {
        let flattened = AnnotationRenderer.render(document)
        document.replaceImage(Beautifier.render(flattened, style: style))
        flash("Beautified as \(style.title)")
    }

    private func flash(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if note == text { note = nil } }
    }
}

enum EditorCommand { case undo, redo, copy, save, close }

/// The drawing surface. Points are mapped between the view and the picture's own coordinates.
struct AnnotationCanvas: NSViewRepresentable {
    let document: AnnotationDocument
    let onCommand: (EditorCommand) -> Void

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.document = document
        view.onCommand = onCommand
        document.onChange = { [weak view] in view?.needsDisplay = true }
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.onCommand = onCommand
        view.needsDisplay = true
    }
}

final class CanvasView: NSView, NSTextFieldDelegate {
    var document: AnnotationDocument!
    var onCommand: ((EditorCommand) -> Void)?
    private var draft: Annotation?
    private var field: NSTextField?
    private var fieldOrigin: CGPoint = .zero

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private let margin: CGFloat = 24

    private var scale: CGFloat {
        guard document != nil else { return 1 }
        let size = document.image.size
        return min((bounds.width - margin * 2) / size.width, (bounds.height - margin * 2) / size.height, 4)
    }

    private var imageFrame: CGRect {
        let size = document.image.size
        let s = scale
        return CGRect(x: (bounds.width - size.width * s) / 2, y: (bounds.height - size.height * s) / 2,
                      width: size.width * s, height: size.height * s)
    }

    private func toImage(_ p: CGPoint) -> CGPoint {
        let frame = imageFrame, s = scale
        let size = document.image.size
        return CGPoint(x: min(max((p.x - frame.minX) / s, 0), size.width), y: min(max((p.y - frame.minY) / s, 0), size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard document != nil, let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = imageFrame, s = scale
        let size = document.image.size

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6), blur: 22, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        NSColor.black.setFill()
        frame.fill()
        context.restoreGState()

        context.saveGState()
        context.translateBy(x: frame.minX, y: frame.minY)
        context.scaleBy(x: s, y: s)
        document.image.draw(in: CGRect(origin: .zero, size: size))
        AnnotationRenderer.draw(document.annotations, over: document.image, in: context)
        if let draft, draft.tool != .crop { AnnotationRenderer.draw(draft, over: document.image, in: context) }

        let crop = (draft?.tool == .crop ? draft?.bounds : nil) ?? document.cropRect
        if let crop, crop.width > 1 {
            context.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(crop)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1.5 / s)
            context.setLineDash(phase: 0, lengths: [6 / s, 4 / s])
            context.stroke(crop)
        }
        context.restoreGState()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard document != nil, imageFrame.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) else { return }
        commitText()
        let point = toImage(convert(event.locationInWindow, from: nil))
        switch document.tool {
        case .counter:
            document.add(Annotation(tool: .counter, points: [point], color: document.color, lineWidth: document.lineWidth))
        case .text:
            beginText(at: point)
        case .pen, .highlighter:
            draft = Annotation(tool: document.tool, points: [point], color: document.color, lineWidth: document.lineWidth)
        default:
            draft = Annotation(tool: document.tool, points: [point, point], color: document.color, lineWidth: document.lineWidth)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = draft else { return }
        let point = toImage(convert(event.locationInWindow, from: nil))
        if current.tool == .pen || current.tool == .highlighter {
            current.points.append(point)
        } else if event.modifierFlags.contains(.shift), let first = current.points.first {
            current.points[current.points.count - 1] = constrained(from: first, to: point, tool: current.tool)
        } else {
            current.points[current.points.count - 1] = point
        }
        draft = current
        needsDisplay = true
    }

    /// Shift keeps lines at 45° steps and boxes square.
    private func constrained(from first: CGPoint, to point: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = point.x - first.x, dy = point.y - first.y
        switch tool {
        case .rectangle, .filledRectangle, .ellipse, .pixelate, .crop:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: first.x + (dx < 0 ? -side : side), y: first.y + (dy < 0 ? -side : side))
        default:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(dx, dy)
            return CGPoint(x: first.x + cos(angle) * length, y: first.y + sin(angle) * length)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = draft else { return }
        draft = nil
        let big = finished.bounds.width > 3 || finished.bounds.height > 3
        guard big else { needsDisplay = true; return }
        if finished.tool == .crop {
            document.cropRect = finished.bounds
            document.onChange?()
        } else {
            document.add(finished)
        }
        needsDisplay = true
    }

    // MARK: Text

    private func beginText(at point: CGPoint) {
        let s = scale, frame = imageFrame
        let fontSize = max(16, document.lineWidth * 5) * s
        let field = NSTextField(frame: CGRect(x: frame.minX + point.x * s, y: frame.minY + point.y * s - fontSize * 0.6,
                                              width: 240, height: fontSize * 1.3))
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        field.textColor = document.color
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Type, then Return"
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        self.field = field
        fieldOrigin = point
    }

    private func commitText() {
        guard let field else { return }
        let text = field.stringValue
        field.removeFromSuperview()
        self.field = nil
        if !text.isEmpty {
            // The label's own baseline sits a little under the click point.
            var annotation = Annotation(tool: .text, points: [fieldOrigin], color: document.color, lineWidth: document.lineWidth)
            annotation.text = text
            document.add(annotation)
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(insertNewline(_:)) { commitText(); return true }
        if selector == #selector(cancelOperation(_:)) {
            field?.stringValue = ""
            commitText()
            return true
        }
        return false
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if field != nil { return false }
        switch key {
        case "z": onCommand?(event.modifierFlags.contains(.shift) ? .redo : .undo); return true
        case "c": onCommand?(.copy); return true
        case "s": onCommand?(.save); return true
        case "w": onCommand?(.close); return true
        default: return false
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCommand?(.close) } else { super.keyDown(with: event) }
    }
}

private struct TrailingKey: LayoutValueKey { static let defaultValue = false }

private extension View {
    /// In a `WrapLayout`, pushes this item to the right end of its line.
    func wrapTrailing() -> some View { layoutValue(key: TrailingKey.self, value: true) }
}

/// Lays items out left to right and starts a new line when one doesn't fit.
private struct WrapLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private struct Line { var items: [(index: Int, size: CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var result = [Line()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = result[result.count - 1].items.isEmpty ? size.width : size.width + spacing
            if result[result.count - 1].width + needed > width, !result[result.count - 1].items.isEmpty {
                result.append(Line())
            }
            let gap = result[result.count - 1].items.isEmpty ? 0 : spacing
            result[result.count - 1].items.append((index, size))
            result[result.count - 1].width += gap + size.width
            result[result.count - 1].height = max(result[result.count - 1].height, size.height)
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let all = lines(subviews, width: width)
        let height = all.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, all.count - 1))
        return CGSize(width: proposal.width ?? (all.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for item in line.items {
                let trailing = subviews[item.index][TrailingKey.self]
                let originX = trailing ? max(x, bounds.maxX - item.size.width) : x
                subviews[item.index].place(at: CGPoint(x: originX, y: y + (line.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
                x = originX + item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }
}
