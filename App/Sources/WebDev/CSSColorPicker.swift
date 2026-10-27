import SwiftUI

// MARK: - Hexagonal palette

/// A honeycomb of colours: hue runs around the centre, and each ring out from white adds saturation.
struct WDHexWheel: View {
    let selected: WDColor
    let pick: (WDColor) -> Void
    var commit: () -> Void = {}
    private static let rings = 5

    private struct Cell { let center: CGPoint; let color: WDColor }

    private static func cells(size: CGFloat, origin: CGPoint) -> [Cell] {
        let n = rings
        var out: [Cell] = []
        for q in -n...n {
            for r in -n...n where abs(q + r) <= n {
                let x = size * 3.0.squareRoot() * (Double(q) + Double(r) / 2)
                let y = size * 1.5 * Double(r)
                let ring = max(abs(q), abs(r), abs(q + r))
                let color: WDColor
                if ring == 0 { color = WDColor(hex6: 0xFFFFFF) } else {
                    var hue = atan2(y, x) * 180 / .pi
                    if hue < 0 { hue += 360 }
                    let t = Double(ring) / Double(n)
                    color = WDColor(h: hue, s: 1, l: 1 - 0.5 * t)
                }
                out.append(Cell(center: CGPoint(x: origin.x + x, y: origin.y + y), color: color))
            }
        }
        return out
    }

    private static func hexagon(_ c: CGPoint, _ size: CGFloat) -> Path {
        var p = Path()
        for i in 0..<6 {
            let a = (60.0 * Double(i) - 30) * .pi / 180
            let pt = CGPoint(x: c.x + size * cos(a), y: c.y + size * sin(a))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath()
        return p
    }

    private func distance(_ a: WDColor, _ b: WDColor) -> Double { hypot(hypot(a.r - b.r, a.g - b.g), a.b - b.b) }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width / (3.0.squareRoot() * Double(2 * Self.rings + 1)), geo.size.height / (Double(2 * Self.rings) * 1.5 + 2))
            let origin = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let cells = Self.cells(size: size, origin: origin)
            let current = cells.min { distance($0.color, selected) < distance($1.color, selected) }
            Canvas { ctx, _ in
                for cell in cells {
                    ctx.fill(Self.hexagon(cell.center, size - 0.5), with: .color(cell.color.swiftUI))
                }
                if let current, distance(current.color, selected) < 0.2 {
                    let path = Self.hexagon(current.center, size - 0.5)
                    ctx.stroke(path, with: .color(.white), lineWidth: 2.2)
                    ctx.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 0.8)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if let hit = cells.min(by: { hypot($0.center.x - value.location.x, $0.center.y - value.location.y) < hypot($1.center.x - value.location.x, $1.center.y - value.location.y) }),
                   hypot(hit.center.x - value.location.x, hit.center.y - value.location.y) <= size * 1.1 {
                    pick(hit.color)
                }
            }.onEnded { _ in commit() })
        }
        .aspectRatio(1.04, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Color palette")
        .accessibilityIdentifier("color-wheel")
    }
}

// MARK: - Color tab

struct WDColorTab: View {
    @Bindable var model: WDCSSModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var h = 0.0
    @State private var s = 0.0
    @State private var l = 0.0
    @State private var a = 1.0
    @State private var syncing = false
    @State private var useAlpha = false
    @State private var text = ""
    @State private var invalid = false
    @FocusState private var typing: Bool
    @State private var recent: [String] = (WDPrefs.shared.string("color.recent") ?? "").split(separator: ",").map(String.init)

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            leftColumn.frame(width: 200)
            ScrollView { middleColumn.frame(maxWidth: .infinity, alignment: .leading) }
                .scrollIndicators(.never)
            shadesColumn.frame(width: 138)
        }
        .onAppear { pull(); useAlpha = model.color.a < 0.999; text = model.color.hex }
        .onChange(of: model.state.color) { _, _ in pull(); if !typing { text = model.color.hex; invalid = false } }
        .onChange(of: h) { push() }
        .onChange(of: s) { push() }
        .onChange(of: l) { push() }
        .onChange(of: a) { push() }
    }

    // MARK: Columns

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 9) {
            WDHexWheel(selected: model.color, pick: { c in model.color = WDColor(r: c.r, g: c.g, b: c.b, a: useAlpha ? model.color.a : 1) }, commit: remember)
            let grays = (0...8).map { WDColor(hex6: UInt32(round(Double($0) * 255 / 8)) * 0x010101) }
            WDSwatchRow(colors: grays) { c in model.color = WDColor(r: c.r, g: c.g, b: c.b, a: useAlpha ? model.color.a : 1); remember() }
            WDLabel("Any color value")
            HStack(spacing: 6) {
                TextField("name, #hex, rgb(), hsl()", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).autocorrectionDisabled()
                    .focused($typing)
                    .onSubmit(apply)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(invalid ? WDStyle.danger : WDStyle.cardStroke, lineWidth: 0.75))
                    .foregroundStyle(invalid ? WDStyle.danger : Color.primary)
                    .accessibilityIdentifier("color-main-hex")
                WDButton(title: "OK", prominent: true, id: "color-ok", action: apply)
            }
            HStack(spacing: 6) {
                WDIconButton(symbol: "eyedropper", label: "Pick Color From Screen") { wdPickColor { model.color = $0; useAlpha = $0.a < 0.999; remember() } }
                Text("Pick from screen").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
            }
            if !recent.isEmpty {
                WDLabel("Recent").padding(.top, 2)
                WDSwatchRow(colors: recent.compactMap { WDColor(css: $0) }) { model.color = $0; useAlpha = $0.a < 0.999 }
            }
        }
    }

    private var middleColumn: some View {
        let c = model.color
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(c.swiftUI).frame(width: 64, height: 64)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Button { wdCopy(c.hex, navigation, message: "HEX copied") } label: {
                        Text(c.hex).font(.system(size: 26, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Copy HEX").accessibilityValue(c.hex).accessibilityIdentifier("copy-hex")
                    readout("RGB", c.rgbString)
                    readout("HSL", c.hslString)
                }
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    contrastChip("Black text", .black, c)
                    contrastChip("White text", .white, c)
                }
                .frame(width: 168)
            }
            WDLabel("RGB")
            channel("R", Binding(get: { c.r * 255 }, set: { setRGB(r: $0 / 255) }), 0...255, id: "color-r", tint: .red) { String(Int(c.r * 255 + 0.5)) } hexValue: { String(format: "%02X", Int(c.r * 255 + 0.5)) }
            channel("G", Binding(get: { c.g * 255 }, set: { setRGB(g: $0 / 255) }), 0...255, id: "color-g", tint: .green) { String(Int(c.g * 255 + 0.5)) } hexValue: { String(format: "%02X", Int(c.g * 255 + 0.5)) }
            channel("B", Binding(get: { c.b * 255 }, set: { setRGB(b: $0 / 255) }), 0...255, id: "color-b", tint: .blue) { String(Int(c.b * 255 + 0.5)) } hexValue: { String(format: "%02X", Int(c.b * 255 + 0.5)) }
            Toggle(isOn: $useAlpha) { Text("Alpha").font(.system(size: 11.5, weight: .medium)) }
                .toggleStyle(.checkbox).accessibilityIdentifier("color-alpha-toggle")
                .onChange(of: useAlpha) { _, on in if !on { a = 1 } else if a > 0.999 { a = 0.8 } }
            if useAlpha {
                channel("A", $a, 0...1, id: "color-a", tint: nil) { WDColor.trim(a, 2) } hexValue: { String(format: "%02X", Int(a * 255 + 0.5)) }
            }
            WDLabel("HSL")
            channel("H", $h, 0...360, id: "color-h", tint: nil) { WDColor.trim(h) + "°" } hexValue: { nil }
            channel("S", $s, 0...1, id: "color-s", tint: nil) { WDColor.trim(s * 100) + "%" } hexValue: { nil }
            channel("L", $l, 0...1, id: "color-l", tint: nil) { WDColor.trim(l * 100) + "%" } hexValue: { nil }
            WDLabel("Copy as").padding(.top, 2)
            WDCopyRow(label: "OKLCH", value: c.oklchString)
            WDCopyRow(label: "VAR", value: "--color: \(c.hex);")
            WDLabel("Harmonies").padding(.top, 2)
            harmony("Complementary", [180])
            harmony("Analogous", [-30, 30])
            harmony("Triadic", [120, 240])
        }
    }

    private var shadesColumn: some View {
        let hsl = model.color.hsl
        let steps = Array(stride(from: 100, through: 0, by: -5))
        let nearest = steps.min { abs(Double($0) / 100 - hsl.l) < abs(Double($1) / 100 - hsl.l) } ?? 50
        return GeometryReader { geo in
            let rowHeight = min(max((geo.size.height - 18 - 3 * Double(steps.count)) / Double(steps.count), 16), 30)
            VStack(alignment: .leading, spacing: 3) {
                WDLabel("Shades")
                ForEach(steps, id: \.self) { pct in
                    shadeRow(pct, hsl: hsl, active: pct == nearest, height: rowHeight)
                }
            }
        }
    }

    private func shadeRow(_ pct: Int, hsl: (h: Double, s: Double, l: Double), active: Bool, height: Double) -> some View {
        let shade = WDColor(h: hsl.h, s: hsl.s, l: Double(pct) / 100)
        let blackText = shade.contrast(with: WDColor(hex6: 0)) > shade.contrast(with: WDColor(hex6: 0xFFFFFF))
        return HStack(spacing: 5) {
            Button { model.color = WDColor(r: shade.r, g: shade.g, b: shade.b, a: model.color.a); remember() } label: {
                HStack(spacing: 6) {
                    Text("\(pct)%").font(.system(size: 10.5, weight: active ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(blackText ? Color.black : Color.white)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 7).frame(height: height)
                .background(shade.swiftUI, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(active ? WDStyle.accent : Color.primary.opacity(0.15), lineWidth: active ? 2 : 0.75))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Shade \(pct) percent").accessibilityValue(shade.hex)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("shade-\(pct)")
            Button { wdCopy(shade.hex, navigation, message: "\(shade.hex) copied") } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(WDStyle.secondary).frame(width: 18, height: height)
            }
            .buttonStyle(.plain).help("Copy \(shade.hex)").accessibilityLabel("Copy shade \(pct) percent")
            .accessibilityIdentifier("shade-copy-\(pct)")
        }
    }

    // MARK: Pieces

    private func readout(_ label: String, _ value: String) -> some View {
        Button { wdCopy(value, navigation, message: "\(label) copied") } label: {
            Text(value).font(.system(size: 14, design: .monospaced)).foregroundStyle(WDStyle.secondary).lineLimit(1).minimumScaleFactor(0.6)
        }
        .buttonStyle(.plain).accessibilityLabel("Copy \(label)").accessibilityValue(value)
    }

    private func contrastChip(_ title: String, _ ink: Color, _ background: WDColor) -> some View {
        let base = WDColor(hex6: ink == .black ? 0x000000 : 0xFFFFFF)
        let flat = WDColor(r: background.r, g: background.g, b: background.b)
        let ratio = base.contrast(with: flat)
        let good = ratio >= 4.5
        return HStack(spacing: 6) {
            Text("Aa").font(.system(size: 14, weight: .bold)).foregroundStyle(ink)
                .frame(width: 34, height: 26).background(background.swiftUI, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.75))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
                Text(String(format: "%.2f : 1", ratio)).font(.system(size: 12, weight: .semibold, design: .monospaced))
            }
            Image(systemName: good ? "hand.thumbsup.fill" : "hand.thumbsdown.fill").foregroundStyle(good ? WDStyle.good : WDStyle.danger)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) contrast \(String(format: "%.2f", ratio)) to 1, \(good ? "good" : "poor")")
        .accessibilityIdentifier("contrast-" + (ink == .black ? "black" : "white"))
    }

    private func channel(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, id: String, tint: Color?, _ dec: () -> String, hexValue: () -> String?) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(WDStyle.secondary).frame(width: 12, alignment: .leading)
            Slider(value: value, in: range).tint(tint).accessibilityIdentifier(id)
            Text(dec()).font(.system(size: 11, design: .monospaced)).frame(width: 40, alignment: .trailing)
            if let hex = hexValue() { Text(hex).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.tertiary).frame(width: 22, alignment: .trailing) }
        }
    }

    private func harmony(_ title: String, _ offsets: [Double]) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 90, alignment: .leading)
            WDSwatchRow(colors: [model.color] + model.color.harmony(offsets)) { model.color = $0 }
        }
    }

    // MARK: State

    private func apply() {
        if let c = WDColor(css: text) { invalid = false; model.color = c; useAlpha = c.a < 0.999; remember() } else { invalid = !text.isEmpty }
    }

    /// Keeps the last few colors the user committed to (a click, OK, a shade or the eyedropper), newest first.
    private func remember() {
        let hex = model.color.hex
        recent.removeAll { $0 == hex }
        recent.insert(hex, at: 0)
        recent = Array(recent.prefix(8))
        WDPrefs.shared.set(recent.joined(separator: ","), for: "color.recent")
    }

    private func setRGB(r: Double? = nil, g: Double? = nil, b: Double? = nil) {
        let c = model.color
        model.color = WDColor(r: r ?? c.r, g: g ?? c.g, b: b ?? c.b, a: c.a)
    }

    private func pull() {
        let c = model.color
        guard WDColor(h: h, s: s, l: l, a: a).hex != c.hex else { return }
        syncing = true
        let v = c.hsl
        if v.s > 0.001 || s == 0 { h = v.h }
        s = v.s; l = v.l; a = c.a
        DispatchQueue.main.async { syncing = false }
    }

    private func push() {
        guard !syncing else { return }
        let c = WDColor(h: h, s: s, l: l, a: a)
        if c.hex != model.state.color { model.color = c }
    }
}
