import AppKit
import CoreImage
import Observation

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select, arrow, rectangle, filledRectangle, ellipse, line, pen, highlighter, text, counter, pixelate, blur, redact, spotlight, crop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: "Select"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .filledRectangle: "Filled box"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .text: "Text"
        case .counter: "Counter"
        case .pixelate: "Pixelate"
        case .blur: "Blur"
        case .redact: "Redact (solid black)"
        case .spotlight: "Spotlight"
        case .crop: "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle.fill"
        case .pixelate: "squareshape.split.3x3"
        case .blur: "drop.halffull"
        case .redact: "eye.slash.fill"
        case .spotlight: "light.max"
        case .crop: "crop"
        }
    }

    /// The single key that picks the tool in the editor.
    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rectangle: "r"
        case .filledRectangle: "f"
        case .ellipse: "o"
        case .line: "l"
        case .pen: "p"
        case .highlighter: "h"
        case .text: "t"
        case .counter: "n"
        case .pixelate: "x"
        case .blur: "b"
        case .redact: "k"
        case .spotlight: "s"
        case .crop: "c"
        }
    }

    /// Marks that are a box and can be resized from any corner or side.
    var isBox: Bool { [.rectangle, .filledRectangle, .ellipse, .pixelate, .blur, .redact, .spotlight].contains(self) }
    /// Marks drawn between two points, resized from either end.
    var isSegment: Bool { self == .arrow || self == .line }
}

/// One mark on the image, in the image's own point coordinates (origin at the bottom-left, like AppKit).
struct Annotation: Identifiable, Equatable {
    var id = UUID()
    var tool: AnnotationTool
    var points: [CGPoint]
    var color: NSColor
    var lineWidth: CGFloat
    var text = ""
    var number = 0

    var bounds: CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var fontSize: CGFloat { max(16, lineWidth * 5) }

    /// The area the mark covers on the picture, used for picking it with the pointer.
    var hitBounds: CGRect {
        switch tool {
        case .text:
            guard let origin = points.first else { return .zero }
            let size = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
            return CGRect(origin: origin, size: size)
        case .counter:
            guard let center = points.first else { return .zero }
            let radius = max(14, lineWidth * 3.2)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .highlighter:
            return bounds.insetBy(dx: -max(lineWidth * 2, 8), dy: -max(lineWidth * 2, 8))
        default:
            return bounds.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
    }

    /// True when the point is on the mark (near its line, or inside a filled shape), allowing `slop` points.
    func contains(_ p: CGPoint, slop: CGFloat) -> Bool {
        switch tool {
        case .arrow, .line:
            guard let a = points.first, let b = points.last else { return false }
            return Self.distance(p, toSegment: a, b) <= slop + lineWidth / 2
        case .pen, .highlighter:
            let reach = slop + (tool == .highlighter ? max(lineWidth * 2, 8) : lineWidth / 2)
            return zip(points, points.dropFirst()).contains { Self.distance(p, toSegment: $0, $1) <= reach }
        case .rectangle, .ellipse:
            let outer = bounds.insetBy(dx: -(slop + lineWidth / 2), dy: -(slop + lineWidth / 2))
            let inner = bounds.insetBy(dx: slop + lineWidth / 2, dy: slop + lineWidth / 2)
            return outer.contains(p) && !(inner.width > 0 && inner.height > 0 && inner.contains(p))
        default:
            return hitBounds.insetBy(dx: -slop, dy: -slop).contains(p)
        }
    }

    private static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    func moved(by dx: CGFloat, _ dy: CGFloat) -> Annotation {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return copy
    }

    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.id == rhs.id && lhs.tool == rhs.tool && lhs.points == rhs.points && lhs.color == rhs.color
            && lhs.lineWidth == rhs.lineWidth && lhs.text == rhs.text && lhs.number == rhs.number
    }
}

/// How a picture is set on a background: the gradient, the space around it, its corners and shadow, and the
/// shape of the whole (its own, or a fixed ratio for posting).
struct BeautifySettings: Equatable {
    enum Aspect: String, CaseIterable, Identifiable {
        case auto = "Auto", wide = "16:9", classic = "4:3", square = "1:1", portrait = "4:5"
        var id: String { rawValue }
        var ratio: CGFloat? {
            switch self {
            case .auto: nil
            case .wide: 16.0 / 9
            case .classic: 4.0 / 3
            case .square: 1
            case .portrait: 4.0 / 5
            }
        }
    }

    var style: BeautifyStyle = .dusk
    /// Space around the picture, as a fraction of its shorter side.
    var padding: CGFloat = 0.12
    /// Corner rounding, as a fraction of its shorter side.
    var corners: CGFloat = 0.025
    /// Shadow strength, 0–1.
    var shadow: CGFloat = 0.6
    var aspect: Aspect = .auto

    private static let key = "screenshotBeautify"

    static var saved: BeautifySettings {
        var settings = BeautifySettings()
        let stored = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        settings.style = BeautifyStyle(rawValue: stored["style"] as? String ?? UserDefaults.standard.string(forKey: "screenshotBeautifyStyle") ?? "") ?? .dusk
        settings.padding = stored["padding"] as? CGFloat ?? 0.12
        settings.corners = stored["corners"] as? CGFloat ?? 0.025
        settings.shadow = stored["shadow"] as? CGFloat ?? 0.6
        settings.aspect = Aspect(rawValue: stored["aspect"] as? String ?? "") ?? .auto
        return settings
    }

    func save() {
        UserDefaults.standard.set(["style": style.rawValue, "padding": padding, "corners": corners, "shadow": shadow, "aspect": aspect.rawValue], forKey: Self.key)
    }
}

/// The picture being edited and everything drawn on it, with undo.
@MainActor
@Observable
final class AnnotationDocument {
    private(set) var image: NSImage
    private(set) var annotations: [Annotation] = []
    var tool = AnnotationTool.arrow {
        didSet { if tool != .select { selectedID = nil } }
    }
    private(set) var color = NSColor.systemRed
    private(set) var lineWidth: CGFloat = 4
    private(set) var counter = 1
    /// A crop chosen but not yet applied is applied on export.
    private(set) var cropRect: CGRect?
    /// When set, the picture is shown and exported on a background.
    private(set) var beautify: BeautifySettings?
    var selectedID: UUID? { didSet { onChange?() } }
    /// Bumped on every change to what is drawn, so cached drawings know to refresh.
    @ObservationIgnored private(set) var revision = 0

    private struct Snapshot {
        var annotations: [Annotation]
        var cropRect: CGRect?
        var counter: Int
        var beautify: BeautifySettings?
        var image: NSImage
    }
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []

    @ObservationIgnored let originalSize: CGSize
    @ObservationIgnored var onChange: (() -> Void)?

    init(image: NSImage) {
        self.image = image
        originalSize = image.size
    }

    var canUndo: Bool { !undoStack.isEmpty || liveStart != nil }
    var canRedo: Bool { !redoStack.isEmpty }
    var selected: Annotation? { annotations.first { $0.id == selectedID } }

    private var snapshot: Snapshot { Snapshot(annotations: annotations, cropRect: cropRect, counter: counter, beautify: beautify, image: image) }

    private func restore(_ snapshot: Snapshot) {
        annotations = snapshot.annotations
        cropRect = snapshot.cropRect
        counter = snapshot.counter
        beautify = snapshot.beautify
        image = snapshot.image
        if let selectedID, !annotations.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        changed()
    }

    /// Every edit goes through here, so it can be undone as one step.
    private func edit(_ change: () -> Void) {
        commitLive()
        undoStack.append(snapshot)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        change()
        changed()
    }

    private func changed() {
        revision += 1
        onChange?()
    }

    func add(_ annotation: Annotation) {
        edit {
            var item = annotation
            if item.tool == .counter { item.number = counter; counter += 1 }
            annotations.append(item)
        }
    }

    func add(_ items: [Annotation]) {
        guard !items.isEmpty else { return }
        edit { annotations.append(contentsOf: items) }
    }

    func replace(_ annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }), annotations[index] != annotation else { return }
        edit { annotations[index] = annotation }
    }

    /// Moves or reshapes a mark live while dragging; `commit` records the whole drag as one undo step.
    @ObservationIgnored private var liveStart: Snapshot?
    func updateLive(_ annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        if liveStart == nil { liveStart = snapshot }
        annotations[index] = annotation
        changed()
    }

    func commitLive() {
        guard let start = liveStart else { return }
        liveStart = nil
        undoStack.append(start)
        redoStack = []
    }

    func deleteSelected() {
        guard let selectedID else { return }
        edit { annotations.removeAll { $0.id == selectedID } }
        self.selectedID = nil
    }

    func setColor(_ color: NSColor) {
        self.color = color
        if var mark = selected, mark.tool != .redact { mark.color = color; replace(mark) }
    }

    func setLineWidth(_ width: CGFloat) {
        lineWidth = width
        if var mark = selected { mark.lineWidth = width; replaceQuietly(mark) }
    }

    /// For slider drags: many tiny changes share one undo step.
    private func replaceQuietly(_ annotation: Annotation) { updateLive(annotation) }
    func finishAdjusting() { commitLive() }

    func setCrop(_ rect: CGRect?) { edit { cropRect = rect } }

    /// Turning the background on or off is one undo step; adjusting it while it is on is one step per gesture.
    func setBeautify(_ settings: BeautifySettings?) {
        guard settings != beautify else { return }
        if settings == nil || beautify == nil {
            edit { beautify = settings }
        } else {
            if liveStart == nil { liveStart = snapshot }
            beautify = settings
            changed()
        }
    }

    func undo() {
        commitLive()
        guard let last = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(next)
    }

    /// Swaps the picture for a new base: marks were flattened into it, so they are cleared. Undo brings them back.
    func replaceImage(_ new: NSImage) {
        edit {
            image = new
            annotations = []
            cropRect = nil
            beautify = nil
            counter = 1
        }
        selectedID = nil
    }

    /// Makes a chosen crop the picture itself, with the marks flattened into it, so the canvas shows only what was
    /// kept. One undo step takes it back. Does nothing when no crop is set.
    func applyCrop() {
        guard let crop = cropRect, crop.width > 4, crop.height > 4 else { return }
        let cropped = AnnotationRenderer.renderMarked(self)
        edit {
            image = cropped
            annotations = []
            cropRect = nil
            counter = 1
        }
        selectedID = nil
    }

    func clear() {
        edit {
            annotations = []
            cropRect = nil
            counter = 1
        }
        selectedID = nil
    }
}

/// Draws the image and its marks. The same drawing serves the canvas and the exported picture.
@MainActor
enum AnnotationRenderer {
    /// The picture with its marks, crop and background at the source's full pixel resolution, in its own colours.
    static func render(_ document: AnnotationDocument) -> NSImage {
        let marked = renderMarked(document)
        guard let beautify = document.beautify else { return marked }
        return Beautifier.render(marked, settings: beautify)
    }

    /// The picture with its marks and crop, without the background.
    static func renderMarked(_ document: AnnotationDocument) -> NSImage {
        let source = document.image
        let size = source.size
        let scale = source.pixelScale
        let space = colorSpace(of: source)
        let sourceCG = source.bestCGImage
        var marked = bitmap(points: size, scale: scale, space: space) { context in
            if let sourceCG { context.draw(sourceCG, in: CGRect(origin: .zero, size: size)) }
            draw(document.annotations, over: sourceCG, size: size, in: context)
        }
        if let crop = document.cropRect, crop.width > 4, crop.height > 4 {
            let clipped = crop.intersection(CGRect(origin: .zero, size: size))
            let pixels = CGRect(x: (clipped.minX * scale).rounded(), y: ((size.height - clipped.maxY) * scale).rounded(),
                                width: (clipped.width * scale).rounded(), height: (clipped.height * scale).rounded())
            if let cg = marked.bestCGImage?.cropping(to: pixels) { marked = NSImage(cgImage: cg, scale: scale) }
        }
        return marked
    }

    static func colorSpace(of image: NSImage) -> CGColorSpace {
        if let space = image.bestCGImage?.colorSpace, space.model == .rgb, space.supportsOutput { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Draws into a bitmap whose pixel size is `points × scale`, so nothing is lost on a Retina picture.
    static func bitmap(points: CGSize, scale: CGFloat, space: CGColorSpace, draw: (CGContext) -> Void) -> NSImage {
        let width = max(1, Int((points.width * scale).rounded())), height = max(1, Int((points.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage(size: points) }
        context.scaleBy(x: scale, y: scale)
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return NSImage(size: points) }
        return NSImage(cgImage: image, size: points)
    }

    static func draw(_ annotations: [Annotation], over source: CGImage?, size: CGSize, in context: CGContext) {
        for annotation in annotations where annotation.tool != .spotlight { draw(annotation, over: source, size: size, in: context) }
        // Spotlights dim everything outside all of them together, after the other marks.
        let lights = annotations.filter { $0.tool == .spotlight && $0.bounds.width > 2 && $0.bounds.height > 2 }
        if !lights.isEmpty {
            context.saveGState()
            let path = CGMutablePath()
            path.addRect(CGRect(origin: .zero, size: size))
            for light in lights { path.addRoundedRect(in: light.bounds, cornerWidth: 6, cornerHeight: 6) }
            context.addPath(path)
            context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            context.fillPath(using: .evenOdd)
            context.restoreGState()
        }
    }

    static func draw(_ a: Annotation, over source: CGImage?, size: CGSize, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(a.color.cgColor)
        context.setFillColor(a.color.cgColor)
        context.setLineWidth(a.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let rect = a.bounds

        switch a.tool {
        case .rectangle:
            context.stroke(rect)
        case .filledRectangle:
            context.setFillColor(a.color.withAlphaComponent(0.85).cgColor)
            context.fill(rect)
        case .redact:
            // Solid and fully opaque: nothing of what is underneath can be recovered.
            context.setFillColor(NSColor.black.cgColor)
            context.fill(rect)
        case .ellipse:
            context.strokeEllipse(in: rect)
        case .line:
            guard let first = a.points.first, let last = a.points.last else { return }
            context.move(to: first); context.addLine(to: last); context.strokePath()
        case .arrow:
            guard let from = a.points.first, let to = a.points.last, hypot(to.x - from.x, to.y - from.y) > 2 else { return }
            let angle = atan2(to.y - from.y, to.x - from.x)
            let head = max(14, a.lineWidth * 4)
            context.move(to: from)
            context.addLine(to: CGPoint(x: to.x - cos(angle) * head * 0.6, y: to.y - sin(angle) * head * 0.6))
            context.strokePath()
            context.move(to: to)
            context.addLine(to: CGPoint(x: to.x - cos(angle - 0.45) * head, y: to.y - sin(angle - 0.45) * head))
            context.addLine(to: CGPoint(x: to.x - cos(angle + 0.45) * head, y: to.y - sin(angle + 0.45) * head))
            context.closePath()
            context.fillPath()
        case .pen:
            guard let first = a.points.first else { return }
            context.move(to: first)
            for p in a.points.dropFirst() { context.addLine(to: p) }
            context.strokePath()
        case .highlighter:
            context.setStrokeColor(a.color.withAlphaComponent(0.35).cgColor)
            context.setLineWidth(max(a.lineWidth * 4, 16))
            context.setLineCap(.butt)
            guard let first = a.points.first else { return }
            context.move(to: first)
            for p in a.points.dropFirst() { context.addLine(to: p) }
            context.strokePath()
        case .counter:
            guard let center = a.points.first else { return }
            let radius = max(14, a.lineWidth * 3.2)
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fillEllipse(in: circle)
            let label = "\(a.number)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: radius * 1.1, weight: .bold), .foregroundColor: NSColor.white,
            ]
            let size = label.size(withAttributes: attributes)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            label.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2), withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        case .text:
            guard let origin = a.points.first, !a.text.isEmpty else { return }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: a.fontSize, weight: .semibold), .foregroundColor: a.color,
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (a.text as NSString).draw(at: origin, withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        case .pixelate, .blur:
            guard rect.width > 2, rect.height > 2, let source, let piece = RegionEffects.image(for: a, source: source, size: size) else { return }
            context.interpolationQuality = a.tool == .pixelate ? .none : .high
            context.draw(piece, in: rect)
        case .spotlight, .crop, .select:
            break
        }
    }
}

/// Pixelated and blurred regions, made once per mark and position and reused on every redraw.
@MainActor
enum RegionEffects {
    private static var cache: [String: CGImage] = [:]
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func image(for a: Annotation, source: CGImage, size: CGSize) -> CGImage? {
        let rect = a.bounds
        let key = "\(ObjectIdentifier(source).hashValue)-\(a.tool.rawValue)-\(rect.integral)"
        if let hit = cache[key] { return hit }
        let scaleX = CGFloat(source.width) / size.width, scaleY = CGFloat(source.height) / size.height
        let pixelRect = CGRect(x: rect.minX * scaleX, y: (size.height - rect.maxY) * scaleY, width: rect.width * scaleX, height: rect.height * scaleY).integral
        guard let piece = source.cropping(to: pixelRect) else { return nil }
        let result: CGImage?
        if a.tool == .pixelate {
            // Shrink the region and draw it back up without smoothing.
            let block = max(6, min(rect.width, rect.height) / 14)
            let smallW = max(1, Int(rect.width / block)), smallH = max(1, Int(rect.height / block))
            let small = CGContext(data: nil, width: smallW, height: smallH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: piece.colorSpace ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            small?.interpolationQuality = .medium
            small?.draw(piece, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
            result = small?.makeImage()
        } else {
            // A strong Gaussian blur, with the edges clamped so the box doesn't fade at its sides.
            let input = CIImage(cgImage: piece)
            let radius = max(8, min(pixelRect.width, pixelRect.height) / 8)
            let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: Double(radius)).cropped(to: input.extent)
            result = context.createCGImage(blurred, from: input.extent)
        }
        if cache.count > 200 { cache.removeAll() }
        if let result { cache[key] = result }
        return result
    }
}
