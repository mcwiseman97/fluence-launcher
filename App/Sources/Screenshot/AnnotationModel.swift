import AppKit
import Observation

enum AnnotationTool: String, CaseIterable, Identifiable {
    case arrow, rectangle, filledRectangle, ellipse, line, pen, highlighter, text, counter, pixelate, crop

    var id: String { rawValue }

    var title: String {
        switch self {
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
        case .crop: "Crop"
        }
    }

    var symbol: String {
        switch self {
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
        case .crop: "crop"
        }
    }
}

/// One mark on the image, in the image's own pixel coordinates (origin at the bottom-left, like AppKit).
struct Annotation: Identifiable {
    let id = UUID()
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
}

/// The picture being edited and everything drawn on it.
@MainActor
@Observable
final class AnnotationDocument {
    private(set) var image: NSImage
    var annotations: [Annotation] = []
    private var redoStack: [Annotation] = []
    var tool = AnnotationTool.arrow
    var color = NSColor.systemRed
    var lineWidth: CGFloat = 4
    private(set) var counter = 1
    /// A crop chosen but not yet applied is applied on export.
    var cropRect: CGRect?

    @ObservationIgnored let originalSize: CGSize
    @ObservationIgnored var onChange: (() -> Void)?

    init(image: NSImage) {
        self.image = image
        originalSize = image.size
    }

    var canUndo: Bool { !annotations.isEmpty || cropRect != nil }
    var canRedo: Bool { !redoStack.isEmpty }

    func add(_ annotation: Annotation) {
        var item = annotation
        if item.tool == .counter { item.number = counter; counter += 1 }
        annotations.append(item)
        redoStack = []
        onChange?()
    }

    func undo() {
        if let last = annotations.popLast() {
            redoStack.append(last)
            if last.tool == .counter { counter = max(1, counter - 1) }
        } else if cropRect != nil {
            cropRect = nil
        }
        onChange?()
    }

    func redo() {
        guard let item = redoStack.popLast() else { return }
        annotations.append(item)
        if item.tool == .counter { counter += 1 }
        onChange?()
    }

    /// Swaps the picture for a new base (after beautifying): marks were flattened into it, so they are cleared.
    func replaceImage(_ new: NSImage) {
        image = new
        annotations = []
        redoStack = []
        cropRect = nil
        counter = 1
        onChange?()
    }

    func clear() {
        annotations = []
        redoStack = []
        cropRect = nil
        counter = 1
        onChange?()
    }
}

/// Draws the image and its marks. The same drawing serves the canvas and the exported picture.
enum AnnotationRenderer {
    /// The picture with its marks (and crop) at the source's full pixel resolution.
    @MainActor static func render(_ document: AnnotationDocument) -> NSImage {
        let source = document.image
        let size = source.size
        let pixelWidth = source.representations.map(\.pixelsWide).max() ?? 0
        let scale = max(1, pixelWidth > 0 ? CGFloat(pixelWidth) / size.width : 1)
        let marked = bitmap(points: size, scale: scale) { context in
            source.draw(in: CGRect(origin: .zero, size: size))
            draw(document.annotations, over: source, in: context)
        }
        guard let crop = document.cropRect, crop.width > 4, crop.height > 4 else { return marked }
        let clipped = crop.intersection(CGRect(origin: .zero, size: size))
        return bitmap(points: clipped.size, scale: scale) { _ in
            marked.draw(in: CGRect(origin: .zero, size: clipped.size), from: clipped, operation: .copy, fraction: 1)
        }
    }

    /// Draws into a bitmap whose pixel size is `points × scale`, so nothing is lost on a Retina picture.
    @MainActor private static func bitmap(points: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> NSImage {
        let width = max(1, Int((points.width * scale).rounded())), height = max(1, Int((points.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return NSImage(size: points) }
        rep.size = points
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return NSImage(size: points) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        draw(graphics.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: points)
        image.addRepresentation(rep)
        return image
    }

    static func draw(_ annotations: [Annotation], over source: NSImage, in context: CGContext) {
        for annotation in annotations { draw(annotation, over: source, in: context) }
    }

    static func draw(_ a: Annotation, over source: NSImage, in context: CGContext) {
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
                .font: NSFont.systemFont(ofSize: max(16, a.lineWidth * 5), weight: .semibold), .foregroundColor: a.color,
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (a.text as NSString).draw(at: origin, withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        case .pixelate:
            guard rect.width > 2, rect.height > 2, let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            // Crop the region (in image pixels), shrink it, and draw it back up without smoothing.
            let scaleX = CGFloat(cg.width) / source.size.width, scaleY = CGFloat(cg.height) / source.size.height
            let pixelRect = CGRect(x: rect.minX * scaleX, y: (source.size.height - rect.maxY) * scaleY,
                                   width: rect.width * scaleX, height: rect.height * scaleY).integral
            guard let piece = cg.cropping(to: pixelRect) else { return }
            let block = max(6, min(rect.width, rect.height) / 14)
            let smallW = max(1, Int(rect.width / block)), smallH = max(1, Int(rect.height / block))
            guard let small = CGContext(data: nil, width: smallW, height: smallH, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            small.interpolationQuality = .medium
            small.draw(piece, in: CGRect(x: 0, y: 0, width: smallW, height: smallH))
            guard let reduced = small.makeImage() else { return }
            context.interpolationQuality = .none
            context.draw(reduced, in: rect)
        case .crop:
            break
        }
    }
}
