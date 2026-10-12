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

    static var saved: BeautifyStyle {
        BeautifyStyle(rawValue: UserDefaults.standard.string(forKey: "screenshotBeautifyStyle") ?? "") ?? .dusk
    }
}

@MainActor
enum Beautifier {
    /// The picture centred on the background. Padding is a fraction of the picture's shorter side.
    static func render(_ image: NSImage, style: BeautifyStyle = .saved, padding: CGFloat = 0.12) -> NSImage {
        let size = image.size
        let pad = max(40, min(size.width, size.height) * padding)
        let total = NSSize(width: size.width + pad * 2, height: size.height + pad * 2)
        let pixelWidth = image.representations.map(\.pixelsWide).max() ?? Int(size.width)
        let scale = max(1, CGFloat(pixelWidth) / max(size.width, 1))
        let widthPx = Int((total.width * scale).rounded()), heightPx = Int((total.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: widthPx, pixelsHigh: heightPx, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        rep.size = total
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        let canvas = NSRect(origin: .zero, size: total)
        if let gradient = NSGradient(colors: style.colors) {
            gradient.draw(in: canvas, angle: -45)
        }
        let target = NSRect(x: pad, y: pad, width: size.width, height: size.height)
        let radius = max(10, min(size.width, size.height) * 0.025)
        let shape = NSBezierPath(roundedRect: target, xRadius: radius, yRadius: radius)
        // Soft shadow under the picture.
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
        shadow.shadowBlurRadius = pad * 0.45
        shadow.shadowOffset = NSSize(width: 0, height: -pad * 0.14)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        image.draw(in: target)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: total)
        result.addRepresentation(rep)
        return result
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
