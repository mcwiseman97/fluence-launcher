import AppKit

/// The rounded glass checkbox drawn over `[]` / `- [ ]` / `[x]` markers in the
/// note editors. Only the drawing lives here; the note text keeps its markers.
enum NoteCheckboxArt {
    /// `value` is 0 (empty) … 1 (checked); it animates between the two.
    static func draw(in rect: NSRect, value: CGFloat, tint: NSColor, ink: NSColor) {
        guard let cg = NSGraphicsContext.current?.cgContext, rect.width > 2 else { return }
        let side = min(rect.width, rect.height)
        let box = NSRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side).insetBy(dx: 0.5, dy: 0.5)
        let radius = box.width * 0.32
        let path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let fill = max(0, min(1, value))
        // A small press-in then spring-out while the tick lands.
        let pop = 1 + 0.08 * sin(fill * .pi)

        cg.saveGState()
        cg.translateBy(x: box.midX, y: box.midY)
        cg.scaleBy(x: pop, y: pop)
        cg.translateBy(x: -box.midX, y: -box.midY)

        // Glass body: a faint ink wash that the accent fills over.
        cg.addPath(path)
        cg.setFillColor(ink.withAlphaComponent(0.08).cgColor)
        cg.fillPath()
        if fill > 0 {
            cg.saveGState()
            cg.addPath(path); cg.clip()
            cg.setAlpha(fill)
            let top = tint.blended(withFraction: 0.28, of: .white) ?? tint
            let colors = [top.cgColor, tint.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.minY), end: CGPoint(x: box.midX, y: box.maxY), options: [])
            }
            cg.restoreGState()
        }
        // Specular sheen across the top half.
        cg.saveGState()
        cg.addPath(path); cg.clip()
        let sheen = [NSColor.white.withAlphaComponent(0.34).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sheen, locations: [0, 1]) {
            cg.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.minY), end: CGPoint(x: box.midX, y: box.midY), options: [])
        }
        cg.restoreGState()
        // Rim: ink when empty, deeper accent when filled.
        cg.addPath(path)
        cg.setLineWidth(1.1)
        let rim = ink.withAlphaComponent(0.5).blended(withFraction: fill, of: tint.shadow(withLevel: 0.2) ?? tint) ?? tint
        cg.setStrokeColor(rim.cgColor)
        cg.strokePath()

        // The tick draws itself from its first stroke to its last.
        let tick = max(0, min(1, (fill - 0.25) / 0.75))
        if tick > 0 {
            let points = [CGPoint(x: box.minX + box.width * 0.27, y: box.minY + box.height * 0.53),
                          CGPoint(x: box.minX + box.width * 0.43, y: box.minY + box.height * 0.70),
                          CGPoint(x: box.minX + box.width * 0.74, y: box.minY + box.height * 0.32)]
            let first = hypot(points[1].x - points[0].x, points[1].y - points[0].y)
            let second = hypot(points[2].x - points[1].x, points[2].y - points[1].y)
            var remaining = tick * (first + second)
            cg.beginPath()
            cg.move(to: points[0])
            let a = min(remaining, first); remaining -= a
            cg.addLine(to: CGPoint(x: points[0].x + (points[1].x - points[0].x) * a / first,
                                   y: points[0].y + (points[1].y - points[0].y) * a / first))
            if remaining > 0 {
                cg.addLine(to: CGPoint(x: points[1].x + (points[2].x - points[1].x) * remaining / second,
                                       y: points[1].y + (points[2].y - points[1].y) * remaining / second))
            }
            cg.setLineWidth(max(1.6, box.width * 0.13))
            cg.setLineCap(.round); cg.setLineJoin(.round)
            cg.setStrokeColor(NSColor.white.cgColor)
            cg.strokePath()
        }
        cg.restoreGState()
    }
}

/// Tracks recent toggles so a view can animate each box and redraw until done.
@MainActor
final class NoteCheckboxAnimator {
    private var starts: [Int: (date: Date, from: CGFloat)] = [:]
    private var timer: Timer?
    private let duration: TimeInterval = 0.28
    var redraw: () -> Void = {}

    /// Call just before the text edit that flips the box at `location`.
    func toggled(at location: Int, wasChecked: Bool) {
        starts[location] = (Date(), wasChecked ? 1 : 0)
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
    }

    func value(at location: Int, checked: Bool) -> CGFloat {
        let target: CGFloat = checked ? 1 : 0
        guard let start = starts[location] else { return target }
        let t = min(1, Date().timeIntervalSince(start.date) / duration)
        let eased = 1 - pow(1 - t, 3)
        return start.from + (target - start.from) * CGFloat(eased)
    }

    private func step() {
        let now = Date()
        starts = starts.filter { now.timeIntervalSince($0.value.date) < duration }
        redraw()
        if starts.isEmpty { timer?.invalidate(); timer = nil }
    }
}
