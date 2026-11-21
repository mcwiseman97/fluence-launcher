import AppKit

/// Everything the drawing needs, copied out of the live objects so the image can be drawn on any thread.
struct VitalsSpec: Sendable, Equatable {
    var ring: VitalsMetric
    var ringValue: Double
    var shape: VitalsShape
    var ringStyle: VitalsRingStyle
    var center: VitalsCenter
    var bar: VitalsMetric
    var barValue: Double
    var barFill: VitalsBarFill
    var size: Double
    var thickness: Double
    var roundness: Double
    var tracks: Bool
    var colorMode: VitalsColorMode
    var ringColor: NSColorBox
    var barColor: NSColorBox
    var foreground: NSColorBox
    var text: String?
    /// The percentage drawn over the top edge of the rounded frame.
    var badge: String?
    // Center glyph state
    var bluetoothOn: Bool
    var bluetoothConnected: Int
    var wifiOn: Bool
    var charging: Bool
    var volume: Double
}

/// NSColor is not Sendable; the value is immutable, so boxing it is safe.
struct NSColorBox: @unchecked Sendable, Equatable {
    let color: NSColor
    init(_ color: NSColor) { self.color = color }
}

/// Draws the menu bar indicator: a ring around a center icon, an optional bar beside it and optional text.
/// The settings page draws the same image as its preview.
enum VitalsRenderer {
    @MainActor
    static func spec(settings s: VitalsSettings, model: VitalsModel, foreground: NSColor, moment: String?) -> VitalsSpec {
        let ringValue = model.value(s.ring)
        var text = moment
        var badge: String?
        if s.showPercentage, let ringValue {
            let number = "\(Int((ringValue * 100).rounded()))"
            if s.shape == .arc { badge = number } else if text == nil { text = number + "%" }
        }
        let status = s.colorMode == .status
        let custom = s.colorMode == .custom
        return VitalsSpec(
            ring: s.ring, ringValue: ringValue ?? 0, shape: s.shape, ringStyle: s.ringStyle, center: s.center, bar: s.bar,
            barValue: model.value(s.bar) ?? 0, barFill: s.barFill, size: s.iconSize, thickness: s.thickness,
            roundness: s.roundness, tracks: s.showTracks, colorMode: s.colorMode,
            ringColor: NSColorBox(status ? statusColor(s.ring, model) : custom ? (NSColor(vitalsHex: s.ringColorHex) ?? .systemGreen) : .black),
            barColor: NSColorBox(status ? statusColor(s.bar, model) : custom ? (NSColor(vitalsHex: s.barColorHex) ?? .systemBlue) : .black),
            foreground: NSColorBox(foreground), text: text, badge: badge,
            bluetoothOn: model.bluetoothOn, bluetoothConnected: model.bluetoothConnectedCount, wifiOn: model.wifiOn,
            charging: model.battery.charging || model.battery.pluggedIn, volume: model.volume ?? 0)
    }

    /// The image for the menu bar button. A template (the system tints it) when colors follow the menu bar.
    static func image(_ spec: VitalsSpec) -> NSImage {
        let size = CGFloat(spec.size)
        let headroom: CGFloat = spec.badge == nil ? 0 : 4
        let height: CGFloat = max(size, 16) + headroom
        let thickness = CGFloat(spec.thickness)
        let rounded = spec.shape == .arc
        let barWidth: CGFloat = (spec.bar == .none || rounded) ? 0 : max(5, thickness * 2.2)
        let gap: CGFloat = 4
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let textWidth = spec.text.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) } ?? 0
        var width = size + 2
        if barWidth > 0 { width += gap + barWidth }
        if textWidth > 0 { width += gap + textWidth }
        let template = spec.colorMode == .menuBar
        let ink: NSColor = template ? .black : spec.foreground.color

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ringRect = CGRect(x: 1, y: (height - headroom - size) / 2, width: size, height: size)
            let center = CGPoint(x: ringRect.midX, y: ringRect.midY)
            let track = ink.withAlphaComponent(0.34)
            if rounded {
                drawArcMark(context, center: center, radius: size / 2 - thickness / 2, thickness: thickness, spec: spec,
                            ringColor: template ? ink : spec.ringColor.color, barColor: template ? ink : spec.barColor.color, track: track)
            } else if spec.ring != .none {
                drawRing(context, center: center, radius: size / 2 - thickness / 2, thickness: thickness, value: spec.ringValue,
                         style: spec.ringStyle, round: spec.roundness, tracks: spec.tracks, color: template ? ink : spec.ringColor.color, track: track)
            }
            if rounded, let badge = spec.badge {
                let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 6.5, weight: .heavy)
                let label = badge as NSString
                let textSize = label.size(withAttributes: [.font: badgeFont])
                let top = ringRect.maxY - thickness / 2
                context.saveGState()
                context.setBlendMode(.clear)
                context.fill(CGRect(x: ringRect.midX - textSize.width / 2 - 1.5, y: top - 3, width: textSize.width + 2, height: 6))
                context.restoreGState()
                label.draw(at: CGPoint(x: ringRect.midX - textSize.width / 2, y: top - textSize.height / 2 + 0.5),
                           withAttributes: [.font: badgeFont, .foregroundColor: ink])
            }
            let glyphBox = spec.ring == .none ? size * 0.78 : size * 0.54
            drawCenter(spec, in: CGRect(x: center.x - glyphBox / 2, y: center.y - glyphBox / 2, width: glyphBox, height: glyphBox), ink: ink)
            var x = ringRect.maxX
            if barWidth > 0 {
                x += gap
                let barRect = CGRect(x: x, y: (height - headroom - size * 0.96) / 2, width: barWidth, height: size * 0.96)
                drawBar(context, rect: barRect, value: spec.barValue, fill: spec.barFill, round: spec.roundness,
                        tracks: spec.tracks, color: template ? ink : spec.barColor.color, track: track)
                x = barRect.maxX
            }
            if let text = spec.text {
                x += gap
                (text as NSString).draw(at: CGPoint(x: x, y: (height - font.boundingRectForFont.height) / 2 - font.descender * 0.2),
                                        withAttributes: [.font: font, .foregroundColor: ink])
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    // MARK: Colors

    @MainActor
    static func statusColor(_ metric: VitalsMetric, _ model: VitalsModel) -> NSColor {
        let value = model.value(metric) ?? 0
        switch metric {
        case .battery:
            if model.battery.charging || model.battery.pluggedIn { return .systemGreen }
            return value <= 0.15 ? .systemRed : value <= 0.3 ? .systemOrange : .systemGreen
        case .cpu, .memory, .disk:
            return value >= 0.9 ? .systemRed : value >= 0.75 ? .systemOrange : .systemGreen
        case .wifi: return value < 0.3 ? .systemOrange : .systemBlue
        case .volume: return .systemPink
        case .brightness: return .systemYellow
        case .none: return .systemGray
        }
    }

    // MARK: Parts

    /// The open-arc mark: the ring slot is a 270° arc open at the bottom, filling clockwise from its lower-left end;
    /// the bar slot is a few short dashes curved along the gap at the bottom.
    private static func drawArcMark(_ cg: CGContext, center: CGPoint, radius: CGFloat, thickness: CGFloat, spec: VitalsSpec,
                                    ringColor: NSColor, barColor: NSColor, track: NSColor) {
        cg.saveGState()
        defer { cg.restoreGState() }
        // Angles are clock degrees: 0 at 12 o'clock, growing clockwise.
        func stroke(_ a: Double, _ b: Double, _ color: NSColor, cap: CGLineCap) {
            guard b > a else { return }
            cg.setStrokeColor(color.cgColor)
            cg.setLineCap(cap)
            cg.setLineWidth(thickness)
            cg.addArc(center: center, radius: radius, startAngle: (90 - a) * .pi / 180, endAngle: (90 - b) * .pi / 180, clockwise: true)
            cg.strokePath()
        }
        let capRound = spec.roundness > 0.5
        // Start and end are pulled in by a cap's radius so round caps don't overshoot the ends.
        let inset = capRound ? Double(thickness / 2 / radius) * 180 / .pi : 0
        let start = 225.0, sweep = 270.0
        if spec.ring != .none {
            let value = min(max(spec.ringValue, 0), 1)
            if spec.tracks { stroke(start + inset, start + sweep - inset, track, cap: capRound ? .round : .butt) }
            let end = start + sweep * value
            switch spec.ringStyle {
            case .solid:
                if value > 0 { stroke(start + inset, max(start + inset + 0.5, end - inset), ringColor, cap: capRound ? .round : .butt) }
            case .gradient:
                let steps = 27
                for i in 0..<steps where Double(i) / Double(steps) < value {
                    let a = start + sweep * Double(i) / Double(steps)
                    let b = min(start + sweep * Double(i + 1) / Double(steps) + 0.8, end)
                    stroke(a, b, ringColor.withAlphaComponent(0.3 + 0.7 * CGFloat(i + 1) / CGFloat(steps)), cap: .butt)
                }
            case .segmented:
                let count = 9
                let seg = sweep / Double(count), gap = 6.0
                for i in 0..<count {
                    let on = (Double(i) + 0.5) / Double(count) <= value + 0.001
                    stroke(start + Double(i) * seg + gap / 2, start + Double(i + 1) * seg - gap / 2, on ? ringColor : (spec.tracks ? track : .clear), cap: .butt)
                }
            }
        }
        if spec.bar != .none {
            // Three dashes, left to right, along the bottom gap (clock angles 215° down to 145°).
            let count = 3
            let from = 212.0, to = 148.0
            let step = (from - to) / Double(count)
            let gap = 7.0
            let value = min(max(spec.barValue, 0), 1)
            for i in 0..<count {
                let a = from - Double(i + 1) * step + gap / 2, b = from - Double(i) * step - gap / 2
                let lit: Double
                switch spec.barFill {
                case .snap: lit = value > 0 && Double(i) < ceil(value * Double(count) - 0.0001) ? 1 : 0
                case .grow: lit = min(max(value * Double(count) - Double(i), 0), 1)
                case .fade: lit = value >= (Double(i)) / Double(count) ? 0.3 + 0.7 * value : 0
                }
                if spec.tracks || lit > 0 { stroke(a, b, track, cap: capRound ? .round : .butt) }
                if lit > 0 {
                    if spec.barFill == .grow && lit < 1 { stroke(b - (b - a) * lit, b, barColor, cap: capRound ? .round : .butt) }
                    else { stroke(a, b, barColor.withAlphaComponent(spec.barFill == .fade ? CGFloat(lit) : 1), cap: capRound ? .round : .butt) }
                }
            }
        }
    }

    private static func drawRing(_ cg: CGContext, center: CGPoint, radius: CGFloat, thickness: CGFloat, value: Double, style: VitalsRingStyle,
                                 round: Double, tracks: Bool, color: NSColor, track: NSColor) {
        let value = min(max(value, 0), 1)
        let cap: CGLineCap = round > 0.5 ? .round : .butt
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setLineWidth(thickness)
        func arc(from a: CGFloat, to b: CGFloat) {
            // Angles run clockwise from 12 o'clock; Core Graphics measures counter-clockwise from 3 o'clock.
            cg.addArc(center: center, radius: radius, startAngle: .pi / 2 - a * 2 * .pi, endAngle: .pi / 2 - b * 2 * .pi, clockwise: true)
        }
        switch style {
        case .solid:
            if tracks { cg.setStrokeColor(track.cgColor); cg.setLineCap(.butt); arc(from: 0, to: 0.9999); cg.strokePath() }
            guard value > 0 else { return }
            cg.setStrokeColor(color.cgColor); cg.setLineCap(cap)
            arc(from: 0, to: value); cg.strokePath()
        case .gradient:
            if tracks { cg.setStrokeColor(track.cgColor); cg.setLineCap(.butt); arc(from: 0, to: 0.9999); cg.strokePath() }
            guard value > 0 else { return }
            let steps = max(2, Int(36 * value))
            cg.setLineCap(.butt)
            for i in 0..<steps {
                let a = value * Double(i) / Double(steps), b = value * Double(i + 1) / Double(steps) + 0.004
                cg.setStrokeColor(color.withAlphaComponent(0.3 + 0.7 * Double(i + 1) / Double(steps)).cgColor)
                arc(from: a, to: min(b, value)); cg.strokePath()
            }
            if cap == .round {
                cg.setFillColor(color.cgColor)
                let end = CGFloat(value) * 2 * .pi
                cg.fillEllipse(in: CGRect(x: center.x + radius * sin(end) - thickness / 2, y: center.y + radius * cos(end) - thickness / 2, width: thickness, height: thickness))
            }
        case .segmented:
            let count = 12
            let span = 1.0 / Double(count)
            cg.setLineCap(round > 0.5 ? .round : .butt)
            let inset = round > 0.5 ? (thickness / (2 * radius)) / (2 * .pi) : 0
            for i in 0..<count {
                let a = Double(i) * span + 0.012 + inset, b = Double(i + 1) * span - 0.012 - inset
                guard b > a else { continue }
                let on = (Double(i) + 0.5) * span <= value + 0.0001
                if !on && !tracks { continue }
                cg.setStrokeColor((on ? color : track).cgColor)
                arc(from: a, to: b); cg.strokePath()
            }
        }
    }

    private static func drawBar(_ cg: CGContext, rect: CGRect, value: Double, fill: VitalsBarFill, round: Double, tracks: Bool, color: NSColor, track: NSColor, horizontal: Bool = false) {
        let value = min(max(value, 0), 1)
        let radius = round * min(rect.width, rect.height) / 2
        cg.saveGState()
        defer { cg.restoreGState() }
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if tracks { cg.addPath(shape); cg.setFillColor(track.cgColor); cg.fillPath() }
        cg.addPath(shape); cg.clip()
        switch fill {
        case .fade:
            cg.setFillColor(color.withAlphaComponent(0.2 + 0.8 * value).cgColor)
            cg.fill(rect)
        case .grow:
            cg.setFillColor(color.cgColor)
            cg.fill(horizontal ? CGRect(x: rect.minX, y: rect.minY, width: rect.width * value, height: rect.height)
                    : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * value))
        case .snap:
            let steps = 4
            let lit = value <= 0 ? 0 : min(steps, Int(ceil(value * Double(steps) - 0.0001)))
            let gap: CGFloat = 1
            let h = (rect.height - gap * CGFloat(steps - 1)) / CGFloat(steps)
            let w = (rect.width - gap * CGFloat(steps - 1)) / CGFloat(steps)
            for i in 0..<steps {
                let cell = horizontal ? CGRect(x: rect.minX + CGFloat(i) * (w + gap), y: rect.minY, width: w, height: rect.height)
                    : CGRect(x: rect.minX, y: rect.minY + CGFloat(i) * (h + gap), width: rect.width, height: h)
                cg.setFillColor((i < lit ? color : (tracks ? track : .clear)).cgColor)
                cg.addPath(CGPath(roundedRect: cell, cornerWidth: radius / 2, cornerHeight: radius / 2, transform: nil)); cg.fillPath()
            }
        }
    }

    private static func drawCenter(_ spec: VitalsSpec, in box: CGRect, ink: NSColor) {
        switch spec.center {
        case .none: return
        case .bluetooth:
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            let alpha: CGFloat = !spec.bluetoothOn ? 0.4 : spec.bluetoothConnected > 0 ? 1 : 0.8
            cg.setStrokeColor(ink.withAlphaComponent(alpha).cgColor)
            cg.setLineWidth(max(1.1, box.width * 0.11))
            cg.setLineJoin(.round); cg.setLineCap(.round)
            let w = box.width * 0.62, h = box.height
            let origin = CGPoint(x: box.midX - w / 2, y: box.minY)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * w, y: origin.y + y * h) }
            cg.move(to: p(0.0, 0.3)); cg.addLine(to: p(1, 0.72)); cg.addLine(to: p(0.5, 1)); cg.addLine(to: p(0.5, 0))
            cg.addLine(to: p(1, 0.28)); cg.addLine(to: p(0, 0.7))
            cg.strokePath()
            if !spec.bluetoothOn {
                cg.setLineWidth(max(1, box.width * 0.1))
                cg.move(to: CGPoint(x: box.minX, y: box.maxY)); cg.addLine(to: CGPoint(x: box.maxX, y: box.minY)); cg.strokePath()
            }
        default:
            let name: String
            switch spec.center {
            case .wifi: name = spec.wifiOn ? "wifi" : "wifi.slash"
            case .battery: name = spec.charging ? "bolt.fill" : "battery.50percent"
            case .volume:
                let v = spec.volume
                name = v <= 0 ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
            case .brightness: name = "sun.max.fill"
            default: name = "sparkle"
            }
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: box.height, weight: .semibold)) else { return }
            let aspect = symbol.size.width / max(symbol.size.height, 1)
            var drawn = box
            if aspect > 1 { drawn.size.height = box.width / aspect; drawn.origin.y += (box.height - drawn.height) / 2 }
            else { drawn.size.width = box.height * aspect; drawn.origin.x += (box.width - drawn.width) / 2 }
            symbol.draw(in: drawn)
            ink.set()
            drawn.fill(using: .sourceAtop)
        }
    }
}
