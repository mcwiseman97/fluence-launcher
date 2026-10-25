import AppKit
import SwiftUI

/// The editor window: the picture in the middle, a solid toolbar above it.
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
        let size = NSSize(width: max(820, shot.image.size.width * fit + 48), height: max(480, shot.image.size.height * fit + 48 + toolbarHeight))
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
        window.minSize = NSSize(width: 420, height: 380)
        window.center()
        windows[shot.id] = window
        window.onceClosed { windows[shot.id] = nil }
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
    @State private var showBeautify = false
    @State private var redacting = false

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
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(document.tool == tool ? Color.white.opacity(0.18) : .clear))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(document.tool == tool ? .white : .white.opacity(0.65))
                    .help("\(tool.title)  (\(String(tool.key).uppercased()))")
                    .accessibilityLabel(tool.title)
                    .accessibilityIdentifier("annotation-tool-" + tool.rawValue)
                }
            }

            HStack(spacing: 6) {
                ForEach(Array(Self.palette.enumerated()), id: \.offset) { _, color in
                    Button { document.setColor(color) } label: {
                        Circle().fill(Color(nsColor: color)).frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.white.opacity(document.color == color ? 0.95 : 0.3), lineWidth: document.color == color ? 2 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.name(of: color))
                }
                // Any colour: a small rainbow dot, with the system colour well laid invisibly over it and clipped to
                // the dot, so the well's own wide pill never shows or catches clicks beside it.
                Circle()
                    .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    .frame(width: 16, height: 16)
                    .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                    .overlay {
                        ColorPicker("Custom colour", selection: Binding(get: { Color(nsColor: document.color) },
                                                                        set: { document.setColor(NSColor($0)) }), supportsOpacity: false)
                            .labelsHidden()
                            .scaleEffect(1.5)
                            .opacity(0.02)
                            .frame(width: 16, height: 16)
                            .clipShape(Circle())
                    }
                    .help("Any colour")
                    .accessibilityLabel("Custom colour")
                    .accessibilityIdentifier("annotation-color-well")
                Slider(value: Binding(get: { Double(document.lineWidth) }, set: { document.setLineWidth(CGFloat($0)) }), in: 2...14) { editing in
                    if !editing { document.finishAdjusting() }
                }
                .frame(width: 80)
                .accessibilityLabel("Line width")
                // What the chosen width looks like.
                Circle().fill(Color(nsColor: document.color))
                    .frame(width: document.lineWidth + 2, height: document.lineWidth + 2)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            .frame(height: 28)

            HStack(spacing: 2) {
                icon("arrow.uturn.backward", "Undo  (⌘Z)", enabled: document.canUndo) { document.undo() }
                icon("arrow.uturn.forward", "Redo  (⇧⌘Z)", enabled: document.canRedo) { document.redo() }
                icon("trash", "Delete selected mark  (⌫)", enabled: document.selected != nil) { document.deleteSelected() }
            }

            HStack(spacing: 8) {
                if let note { Text(note).font(.callout).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                Button { redact() } label: {
                    if redacting { ProgressView().controlSize(.small) } else { Label("Redact", systemImage: "eye.slash") }
                }
                .disabled(redacting)
                .help("Find emails, phone numbers, keys and tokens and cover them, on this Mac")
                .accessibilityIdentifier("annotation-redact")
                Button { showBeautify.toggle() } label: { Label("Beautify", systemImage: "paintbrush.pointed") }
                    .popover(isPresented: $showBeautify, arrowEdge: .bottom) { BeautifyPanel(document: document) }
                    .accessibilityIdentifier("annotation-beautify")
                Button { shareItems = [AnnotationRenderer.render(document)] } label: { Image(systemName: "square.and.arrow.up") }
                    .help("Share")
                    .accessibilityLabel("Share")
                Menu {
                    Button("Float on Screen", systemImage: "rectangle.on.rectangle") { FloatingPin.show(AnnotationRenderer.render(document)) }
                    Button("Send to Phone", systemImage: "iphone.and.arrow.forward") {
                        flash("Sending…")
                        SendToPhoneService.shared.send(AnnotationRenderer.render(document), context: shot.context) { ok in flash(ok ? "Sent to phone" : "Couldn't send") }
                    }
                    Button("Copy Text", systemImage: "text.viewfinder") { copyText() }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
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

    private static func name(of color: NSColor) -> String {
        switch color {
        case .systemRed: "Red"
        case .systemOrange: "Orange"
        case .systemYellow: "Yellow"
        case .systemGreen: "Green"
        case .systemBlue: "Blue"
        case .white: "White"
        default: "Black"
        }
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
            let cropped = document.cropRect.map { $0.width > 4 && $0.height > 4 } ?? false
            if let url = shot.fileURL, ScreenshotService.shared.overwrite(url, with: image) {
                shot.image = image
                if cropped { document.applyCrop() }
                ScreenshotService.copyIfWanted(image)
                flash("Saved")
            } else if let url = ScreenshotService.shared.save(image, context: shot.context) {
                shot.fileURL = url
                shot.image = image
                if cropped { document.applyCrop() }
                ScreenshotService.copyIfWanted(image)
                flash("Saved to \(url.deletingLastPathComponent().lastPathComponent)")
            } else {
                flash("Couldn't save")
            }
        case .close: close()
        }
    }

    /// Covers sensitive text with solid boxes, as one step that Undo takes back.
    private func redact() {
        guard let cg = document.image.bestCGImage else { return }
        redacting = true
        let size = document.image.size
        Task {
            let findings = await Redactor.find(in: cg, size: size)
            redacting = false
            guard !findings.isEmpty else { flash("Nothing sensitive found"); return }
            document.add(findings.map { Annotation(tool: .redact, points: [CGPoint(x: $0.rect.minX, y: $0.rect.minY), CGPoint(x: $0.rect.maxX, y: $0.rect.maxY)],
                                                   color: .black, lineWidth: document.lineWidth) })
            flash("Covered \(findings.count) item\(findings.count == 1 ? "" : "s")")
        }
    }

    private func copyText() {
        flash("Reading…")
        let image = AnnotationRenderer.render(document)
        Task {
            if let text = await TextGrab.recognize(image) { copyToPasteboard(text); flash("Text copied") } else { flash("No text found") }
        }
    }

    private func flash(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if note == text { note = nil } }
    }
}

enum EditorCommand { case undo, redo, copy, save, close }

/// Background, padding, corners, shadow and shape, previewed live on the canvas.
private struct BeautifyPanel: View {
    let document: AnnotationDocument
    @State private var settings: BeautifySettings

    init(document: AnnotationDocument) {
        self.document = document
        _settings = State(initialValue: document.beautify ?? .saved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Background", isOn: Binding(get: { document.beautify != nil }, set: { on in
                document.setBeautify(on ? settings : nil)
                if on { settings.save() }
            }))
            .toggleStyle(.switch)
            .accessibilityIdentifier("beautify-toggle")

            HStack(spacing: 8) {
                ForEach(BeautifyStyle.allCases) { style in
                    Button { update { $0.style = style } } label: {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(LinearGradient(colors: style.colors.map { Color(nsColor: $0) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 30, height: 22)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(.white.opacity(settings.style == style ? 0.95 : 0.2), lineWidth: settings.style == style ? 2 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .help(style.title)
                    .accessibilityLabel(style.title)
                }
            }

            slider("Padding", value: \.padding, range: 0...0.3)
            slider("Corners", value: \.corners, range: 0...0.08)
            slider("Shadow", value: \.shadow, range: 0...1)

            Picker("Shape", selection: Binding(get: { settings.aspect }, set: { value in update { $0.aspect = value } })) {
                ForEach(BeautifySettings.Aspect.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func slider(_ title: String, value: WritableKeyPath<BeautifySettings, CGFloat>, range: ClosedRange<CGFloat>) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { Double(settings[keyPath: value]) }, set: { new in update { $0[keyPath: value] = CGFloat(new) } }),
                   in: Double(range.lowerBound)...Double(range.upperBound))
        }
    }

    /// Any change turns the background on and shows at once.
    private func update(_ change: (inout BeautifySettings) -> Void) {
        change(&settings)
        settings.save()
        document.setBeautify(settings)
    }
}

/// The drawing surface. Points are mapped between the view and the picture's own coordinates.
struct AnnotationCanvas: NSViewRepresentable {
    let document: AnnotationDocument
    let onCommand: (EditorCommand) -> Void

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView()
        view.document = document
        view.onCommand = onCommand
        document.onChange = { [weak view] in
            view?.needsDisplay = true
            view?.window?.invalidateCursorRects(for: view!)
        }
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        view.onCommand = onCommand
        view.needsDisplay = true
        view.window?.invalidateCursorRects(for: view)
    }
}

final class CanvasView: NSView, NSTextFieldDelegate {
    var document: AnnotationDocument!
    var onCommand: ((EditorCommand) -> Void)?
    private var draft: Annotation?
    private var field: NSTextField?
    private var fieldOrigin: CGPoint = .zero
    private var editingText: Annotation?

    private enum Drag { case moving(start: CGPoint, original: Annotation), resizing(handle: Int, original: Annotation) }
    private var drag: Drag?

    /// The picture with its committed marks (and background), drawn at the view's own resolution and reused until
    /// something changes, so dragging only redraws the one mark that moves.
    private var cache: (image: CGImage, key: String)?
    /// While a mark is dragged, the cache without it is kept as is.
    private var frozenCacheKey: String?

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private let margin: CGFloat = 24

    // MARK: Geometry

    private var layout: BeautifyLayout? {
        document.beautify.map { Beautifier.layout(for: document.image.size, settings: $0) }
    }

    /// The whole drawing (background included), in points.
    private var contentSize: CGSize { layout?.canvas ?? document.image.size }
    /// Where the picture sits inside the drawing, in points.
    private var pictureOrigin: CGPoint { layout?.picture.origin ?? .zero }

    private var scale: CGFloat {
        guard document != nil else { return 1 }
        let size = contentSize
        return max(0.01, min((bounds.width - margin * 2) / size.width, (bounds.height - margin * 2) / size.height, 4))
    }

    private var contentFrame: CGRect {
        let size = contentSize, s = scale
        return CGRect(x: ((bounds.width - size.width * s) / 2).rounded(), y: ((bounds.height - size.height * s) / 2).rounded(),
                      width: size.width * s, height: size.height * s)
    }

    private var imageFrame: CGRect {
        let frame = contentFrame, s = scale, origin = pictureOrigin, size = document.image.size
        return CGRect(x: frame.minX + origin.x * s, y: frame.minY + origin.y * s, width: size.width * s, height: size.height * s)
    }

    /// A view point in picture coordinates, kept inside the picture.
    private func toImage(_ p: CGPoint, clamped: Bool = true) -> CGPoint {
        let frame = imageFrame, s = scale
        let size = document.image.size
        let x = (p.x - frame.minX) / s, y = (p.y - frame.minY) / s
        return clamped ? CGPoint(x: min(max(x, 0), size.width), y: min(max(y, 0), size.height)) : CGPoint(x: x, y: y)
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        let frame = imageFrame, s = scale
        return CGPoint(x: frame.minX + p.x * s, y: frame.minY + p.y * s)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard document != nil, let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = contentFrame, s = scale
        let size = document.image.size

        if document.beautify == nil {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -6), blur: 22, color: NSColor.black.withAlphaComponent(0.5).cgColor)
            NSColor.black.setFill()
            frame.fill()
            context.restoreGState()
        }

        if let cached = cachedDrawing() {
            context.saveGState()
            context.interpolationQuality = .high
            context.draw(cached, in: frame)
            context.restoreGState()
        }

        context.saveGState()
        let picture = imageFrame
        context.translateBy(x: picture.minX, y: picture.minY)
        context.scaleBy(x: s, y: s)
        // The mark being dragged, drawn live over the cache that leaves it out.
        if case .some = drag, let selected = document.selected {
            AnnotationRenderer.draw([selected], over: document.image.bestCGImage, size: size, in: context)
        }
        if let draft, draft.tool != .crop { drawDraft(draft, in: context, scale: s) }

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
            context.setLineDash(phase: 0, lengths: [])
        }
        context.restoreGState()

        if let selected = document.selected, field == nil { drawSelection(selected, in: context) }
    }

    /// Effects that are slow to compute (pixelate, blur) show as a marked box while being dragged out.
    private func drawDraft(_ draft: Annotation, in context: CGContext, scale s: CGFloat) {
        switch draft.tool {
        case .pixelate, .blur, .spotlight:
            context.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            context.fill(draft.bounds)
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            context.setLineWidth(1.5 / s)
            context.setLineDash(phase: 0, lengths: [5 / s, 3 / s])
            context.stroke(draft.bounds)
            context.setLineDash(phase: 0, lengths: [])
        default:
            AnnotationRenderer.draw([draft], over: document.image.bestCGImage, size: document.image.size, in: context)
        }
    }

    private func drawSelection(_ mark: Annotation, in context: CGContext) {
        let corners = mark.hitBounds
        let a = toView(CGPoint(x: corners.minX, y: corners.minY)), b = toView(CGPoint(x: corners.maxX, y: corners.maxY))
        let box = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -4, dy: -4)
        context.saveGState()
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 3])
        if !mark.tool.isSegment { context.stroke(box) }
        context.setLineDash(phase: 0, lengths: [])
        for handle in handles(for: mark) {
            let rect = CGRect(x: handle.x - 4.5, y: handle.y - 4.5, width: 9, height: 9)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: rect)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: rect)
        }
        context.restoreGState()
    }

    /// Handle positions in view coordinates: the two ends of a line or arrow, or the corners and sides of a box.
    private func handles(for mark: Annotation) -> [CGPoint] {
        if mark.tool.isSegment, let first = mark.points.first, let last = mark.points.last { return [toView(first), toView(last)] }
        guard mark.tool.isBox else { return [] }
        let r = mark.bounds
        let points = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                      CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        return points.map(toView)
    }

    private func cachedDrawing() -> CGImage? {
        let frame = contentFrame
        let backing = window?.backingScaleFactor ?? 2
        let excluded = drag != nil ? document.selectedID : nil
        let key = "\(document.revision)-\(Int(frame.width))x\(Int(frame.height))-\(backing)-\(excluded?.uuidString ?? "")"
        if let frozenCacheKey, let cache, cache.key == frozenCacheKey { return cache.image }
        if let cache, cache.key == key { return cache.image }
        let source = document.image
        let sourceCG = source.bestCGImage
        let size = source.size
        let marks = document.annotations.filter { $0.id != excluded }
        let layout = self.layout
        let settings = document.beautify
        let pixelScale = scale * backing
        let image = AnnotationRenderer.bitmap(points: contentSize, scale: pixelScale, space: AnnotationRenderer.colorSpace(of: source)) { context in
            if let layout, let settings {
                Beautifier.draw(nil, layout: layout, settings: settings, in: context)
                context.saveGState()
                context.addPath(CGPath(roundedRect: layout.picture, cornerWidth: layout.radius, cornerHeight: layout.radius, transform: nil))
                context.clip()
                context.translateBy(x: layout.picture.minX, y: layout.picture.minY)
            }
            if let sourceCG { context.draw(sourceCG, in: CGRect(origin: .zero, size: size)) }
            AnnotationRenderer.draw(marks, over: sourceCG, size: size, in: context)
            if layout != nil { context.restoreGState() }
        }.bestCGImage
        if let image { cache = (image, key) }
        if drag != nil { frozenCacheKey = key }
        return image
    }

    // MARK: Cursor

    override func resetCursorRects() {
        guard document != nil else { return }
        if document.tool != .select { addCursorRect(imageFrame, cursor: document.tool == .text ? .iBeam : .crosshair) }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard document != nil else { return }
        let location = convert(event.locationInWindow, from: nil)
        commitText()
        let point = toImage(location, clamped: false)
        let slop = 6 / scale

        // A handle of the selected mark, in any tool.
        if let selected = document.selected, let index = handles(for: selected).firstIndex(where: { hypot($0.x - location.x, $0.y - location.y) <= 8 }) {
            drag = .resizing(handle: index, original: selected)
            frozenCacheKey = nil
            return
        }
        let hit = document.annotations.last { $0.contains(point, slop: slop) && $0.tool != .spotlight }
            ?? document.annotations.last { $0.contains(point, slop: slop) }
        // Double-click on text edits it.
        if event.clickCount == 2, let hit, hit.tool == .text {
            beginText(at: hit.points.first ?? point, editing: hit)
            return
        }
        if document.tool == .select || (hit != nil && hit?.id == document.selectedID) {
            document.selectedID = hit?.id
            if let hit {
                drag = .moving(start: point, original: hit)
                frozenCacheKey = nil
                NSCursor.closedHand.push()
            }
            needsDisplay = true
            return
        }
        document.selectedID = nil
        guard imageFrame.insetBy(dx: -4, dy: -4).contains(location) else { return }
        let clamped = toImage(location)
        switch document.tool {
        case .counter:
            document.add(Annotation(tool: .counter, points: [clamped], color: document.color, lineWidth: document.lineWidth))
        case .text:
            if let hit, hit.tool == .text { beginText(at: hit.points.first ?? clamped, editing: hit) } else { beginText(at: clamped) }
        case .pen, .highlighter:
            draft = Annotation(tool: document.tool, points: [clamped], color: document.color, lineWidth: document.lineWidth)
        default:
            draft = Annotation(tool: document.tool, points: [clamped, clamped], color: document.tool == .redact ? .black : document.color, lineWidth: document.lineWidth)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if let drag {
            let point = toImage(location, clamped: false)
            switch drag {
            case .moving(let start, let original):
                document.updateLive(original.moved(by: point.x - start.x, point.y - start.y))
            case .resizing(let handle, let original):
                document.updateLive(resized(original, handle: handle, to: toImage(location), shift: event.modifierFlags.contains(.shift)))
            }
            needsDisplay = true
            return
        }
        guard var current = draft else { return }
        let point = toImage(location)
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

    private func resized(_ mark: Annotation, handle: Int, to point: CGPoint, shift: Bool) -> Annotation {
        var copy = mark
        if mark.tool.isSegment {
            let fixed = handle == 0 ? mark.points.last! : mark.points.first!
            let moved = shift ? constrained(from: fixed, to: point, tool: mark.tool) : point
            copy.points = handle == 0 ? [moved, fixed] : [fixed, moved]
            return copy
        }
        let r = mark.bounds
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case 0: minX = point.x; minY = point.y
        case 1: minY = point.y
        case 2: maxX = point.x; minY = point.y
        case 3: maxX = point.x
        case 4: maxX = point.x; maxY = point.y
        case 5: maxY = point.y
        case 6: minX = point.x; maxY = point.y
        default: minX = point.x
        }
        copy.points = [CGPoint(x: min(minX, maxX), y: min(minY, maxY)), CGPoint(x: max(minX, maxX), y: max(minY, maxY))]
        return copy
    }

    /// Shift keeps lines at 45° steps and boxes square.
    private func constrained(from first: CGPoint, to point: CGPoint, tool: AnnotationTool) -> CGPoint {
        let dx = point.x - first.x, dy = point.y - first.y
        if tool.isBox || tool == .crop {
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: first.x + (dx < 0 ? -side : side), y: first.y + (dy < 0 ? -side : side))
        }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let length = hypot(dx, dy)
        return CGPoint(x: first.x + cos(angle) * length, y: first.y + sin(angle) * length)
    }

    override func mouseUp(with event: NSEvent) {
        if drag != nil {
            if case .moving = drag { NSCursor.pop() }
            drag = nil
            frozenCacheKey = nil
            document.commitLive()
            needsDisplay = true
            return
        }
        guard let finished = draft else { return }
        draft = nil
        let big = finished.bounds.width > 3 || finished.bounds.height > 3
        guard big else { needsDisplay = true; return }
        if finished.tool == .crop {
            document.setCrop(finished.bounds)
        } else {
            document.add(finished)
        }
        needsDisplay = true
    }

    // MARK: Text

    private func beginText(at point: CGPoint, editing: Annotation? = nil) {
        let s = scale, frame = imageFrame
        let mark = editing
        let fontSize = (mark?.fontSize ?? max(16, document.lineWidth * 5)) * s
        let field = NSTextField(frame: CGRect(x: frame.minX + point.x * s, y: frame.minY + point.y * s - fontSize * 0.1,
                                              width: max(240, ((mark?.text ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width + 40),
                                              height: fontSize * 1.3))
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        field.textColor = mark?.color ?? document.color
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Type, then Return"
        field.stringValue = mark?.text ?? ""
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        self.field = field
        fieldOrigin = point
        editingText = mark
        if let mark {
            // Hidden from the drawing while it is being edited.
            var hidden = mark
            hidden.text = ""
            document.updateLive(hidden)
        }
    }

    private func commitText() {
        guard let field else { return }
        let text = field.stringValue
        field.removeFromSuperview()
        self.field = nil
        if var editing = editingText {
            editingText = nil
            editing.text = text
            if text.isEmpty {
                document.updateLive(editing)
                document.commitLive()
                document.selectedID = editing.id
                document.deleteSelected()
            } else {
                document.updateLive(editing)
                document.commitLive()
            }
        } else if !text.isEmpty {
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
            if editingText != nil, let original = editingText {
                // Esc while editing keeps the old words.
                field?.stringValue = original.text
            } else {
                field?.stringValue = ""
            }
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
        guard document != nil else { return }
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch event.keyCode {
        case 53:                                                           // Esc
            if document.selectedID != nil { document.selectedID = nil } else { onCommand?(.close) }
            return
        case 51, 117:                                                      // Delete, Forward Delete
            if document.selectedID != nil { document.deleteSelected(); return }
        case 123, 124, 125, 126:                                           // Arrows nudge the selected mark
            if let selected = document.selected {
                let step = (event.modifierFlags.contains(.shift) ? 10 : 1) / scale
                let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
                let dy: CGFloat = event.keyCode == 125 ? -step : (event.keyCode == 126 ? step : 0)
                document.replace(selected.moved(by: dx, dy))
                return
            }
        default:
            if plain, let character = event.charactersIgnoringModifiers?.lowercased().first,
               let tool = AnnotationTool.allCases.first(where: { $0.key == character }) {
                document.tool = tool
                window?.invalidateCursorRects(for: self)
                return
            }
        }
        super.keyDown(with: event)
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


extension NSWindow {
    /// Runs `handler` the first time this window is about to close, then removes the observer, so closed editors
    /// don't leave registrations (and everything their handlers capture) behind.
    @MainActor func onceClosed(_ handler: @escaping @MainActor () -> Void) {
        final class Token: @unchecked Sendable { var value: NSObjectProtocol? }
        let token = Token()
        token.value = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: self, queue: .main) { _ in
            if let observer = token.value { NotificationCenter.default.removeObserver(observer) }
            token.value = nil
            MainActor.assumeIsolated { handler() }
        }
    }
}
