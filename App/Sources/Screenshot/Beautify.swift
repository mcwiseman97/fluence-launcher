import AppKit
import SwiftUI

/// Puts a screenshot on a soft gradient with padding, rounded corners and a shadow, ready to share.
enum BeautifyStyle: String, CaseIterable, Identifiable {
    case dusk, ocean, mint, sunset, graphite, paper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dusk: "Dusk"
        case .ocean: "Ocean"
        case .mint: "Mint"
        case .sunset: "Sunset"
        case .graphite: "Graphite"
        case .paper: "Paper"
        }
    }

    var colors: [NSColor] {
        func c(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        switch self {
        case .dusk: return [c(52, 38, 82), c(140, 74, 104), c(222, 140, 96)]
        case .ocean: return [c(18, 52, 96), c(32, 120, 150), c(110, 196, 190)]
        case .mint: return [c(20, 78, 70), c(60, 150, 120), c(190, 228, 190)]
        case .sunset: return [c(120, 40, 70), c(220, 96, 70), c(250, 190, 100)]
        case .graphite: return [c(28, 30, 34), c(52, 56, 62), c(92, 98, 106)]
        case .paper: return [c(236, 232, 224), c(246, 243, 236), c(255, 253, 248)]
        }
    }

    static var saved: BeautifyStyle { BeautifySettings.saved.style }
}

/// Where the picture sits on its background, in points.
struct BeautifyLayout {
    let canvas: CGSize
    let picture: CGRect
    let radius: CGFloat
    let shadowBlur: CGFloat
    let shadowOffset: CGFloat
}

@MainActor
enum Beautifier {
    static func layout(for size: CGSize, settings: BeautifySettings) -> BeautifyLayout {
        let shorter = min(size.width, size.height)
        let pad = max(shorter * settings.padding, settings.padding > 0.001 ? 24 : 0).rounded()
        var canvas = CGSize(width: size.width + pad * 2, height: size.height + pad * 2)
        // A fixed shape grows the background (never crops the picture).
        if let ratio = settings.aspect.ratio {
            if canvas.width / canvas.height < ratio { canvas.width = canvas.height * ratio } else { canvas.height = canvas.width / ratio }
        }
        // Whole points, so the picture keeps exactly its pixel density.
        canvas = CGSize(width: canvas.width.rounded(.up), height: canvas.height.rounded(.up))
        let picture = CGRect(x: ((canvas.width - size.width) / 2).rounded(), y: ((canvas.height - size.height) / 2).rounded(),
                             width: size.width, height: size.height)
        return BeautifyLayout(canvas: canvas, picture: picture, radius: shorter * settings.corners,
                              shadowBlur: max(pad, 24) * 0.45 * settings.shadow, shadowOffset: max(pad, 24) * 0.14 * settings.shadow)
    }

    /// The background, the shadow and the rounded picture, into a context in canvas points.
    static func draw(_ image: CGImage?, layout: BeautifyLayout, settings: BeautifySettings, in context: CGContext) {
        let canvas = CGRect(origin: .zero, size: layout.canvas)
        let colors = settings.style.colors.map(\.cgColor) as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: nil) {
            context.saveGState()
            context.clip(to: canvas)
            // Top-left to bottom-right, like light from a corner.
            context.drawLinearGradient(gradient, start: CGPoint(x: canvas.minX, y: canvas.maxY), end: CGPoint(x: canvas.maxX, y: canvas.minY), options: [])
            context.restoreGState()
        }
        let shape = CGPath(roundedRect: layout.picture, cornerWidth: layout.radius, cornerHeight: layout.radius, transform: nil)
        if settings.shadow > 0.01 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -layout.shadowOffset), blur: layout.shadowBlur,
                              color: NSColor.black.withAlphaComponent(0.38 + 0.2 * settings.shadow).cgColor)
            context.addPath(shape)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            context.restoreGState()
        }
        guard let image else { return }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: layout.picture)
        context.restoreGState()
    }

    /// The picture centred on its background, at its own pixel density and in its own colours.
    static func render(_ image: NSImage, settings: BeautifySettings = .saved) -> NSImage {
        let layout = layout(for: image.size, settings: settings)
        let cg = image.bestCGImage
        return AnnotationRenderer.bitmap(points: layout.canvas, scale: image.pixelScale, space: AnnotationRenderer.colorSpace(of: image)) { context in
            draw(cg, layout: layout, settings: settings, in: context)
        }
    }

    /// The card's one-tap Beautify uses the last style chosen.
    static func render(_ image: NSImage, style: BeautifyStyle) -> NSImage {
        var settings = BeautifySettings.saved
        settings.style = style
        return render(image, settings: settings)
    }
}

/// An invisible view that anchors the macOS share sheet to a button.
struct ShareAnchor: NSViewRepresentable {
    @Binding var items: [Any]?

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let items, !items.isEmpty else { return }
        DispatchQueue.main.async {
            let picker = NSSharingServicePicker(items: items)
            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            self.items = nil
        }
    }
}
