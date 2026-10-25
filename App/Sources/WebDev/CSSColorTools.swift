import AppKit
import SwiftUI

// MARK: - Shared pieces

/// Hides the launcher, lets the system eyedropper sample the screen, then brings the launcher back.
@MainActor func wdPickColor(_ completion: @escaping @MainActor (WDColor) -> Void) {
    AppDelegate.shared?.suspendLauncher()
    Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        ColorPickerModel.shared.pick { hex in
            if let hex, let color = WDColor(css: hex) { completion(color) }
            AppDelegate.shared?.resumeLauncher()
        }
    }
}

/// A swatch, an editable hex field and an eyedropper bound to one colour.
struct WDColorField: View {
    let title: String
    @Binding var color: WDColor
    var identifier: String
    @State private var text = ""
    @State private var invalid = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.swiftUI).frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75))
            VStack(alignment: .leading, spacing: 2) {
                WDLabel(title)
                TextField("#RRGGBB", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 13, weight: .medium, design: .monospaced)).autocorrectionDisabled()
                    .onChange(of: text) { _, t in
                        if let c = WDColor(css: t) { invalid = false; if c.hex != color.hex { color = c } } else { invalid = !t.isEmpty }
                    }
                    .foregroundStyle(invalid ? WDStyle.danger : Color.primary)
                    .accessibilityIdentifier(identifier + "-hex")
            }
            WDIconButton(symbol: "eyedropper", label: "Pick \(title) From Screen") { wdPickColor { color = $0 } }
        }
        .onAppear { text = color.hex }
        .onChange(of: color) { _, c in if WDColor(css: text)?.hex != c.hex { text = c.hex } }
    }
}

struct WDCopyRow: View {
    let label: String
    let value: String
    @Environment(LauncherNavigation.self) private var navigation
    var body: some View {
        Button { wdCopy(value, navigation, message: "\(label) copied") } label: {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(width: 40, alignment: .leading)
                Text(value).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy \(label)")
        .accessibilityValue(value)
        .accessibilityIdentifier("copy-" + label.lowercased())
    }
}

struct WDSwatchRow: View {
    let colors: [WDColor]
    let pick: (WDColor) -> Void
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(colors.enumerated()), id: \.offset) { _, c in
                Button { pick(c) } label: {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(c.swiftUI).frame(height: 28)
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75))
                }
                .buttonStyle(.plain).help(c.hex).accessibilityLabel(c.hex)
            }
        }
    }
}

// MARK: - Picker

struct WDColorTab: View {
    @Bindable var model: WDCSSModel
    @State private var h = 0.0
    @State private var s = 0.0
    @State private var l = 0.0
    @State private var a = 1.0
    @State private var syncing = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(model.color.swiftUI).frame(height: 84)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75))
                    .accessibilityHidden(true)
                WDColorField(title: "Color", color: Binding(get: { model.color }, set: { model.color = $0 }), identifier: "color-main")
                slider("Hue", $h, 0...360, id: "color-h")
                slider("Saturation", $s, 0...1, id: "color-s")
                slider("Lightness", $l, 0...1, id: "color-l")
                slider("Alpha", $a, 0...1, id: "color-a")
            }
            .frame(width: 250)
            VStack(alignment: .leading, spacing: 5) {
                WDLabel("Copy as")
                WDCopyRow(label: "HEX", value: model.color.hex)
                WDCopyRow(label: "RGB", value: model.color.rgbString)
                WDCopyRow(label: "HSL", value: model.color.hslString)
                WDCopyRow(label: "OKLCH", value: model.color.oklchString)
                WDCopyRow(label: "VAR", value: "--color: \(model.color.hex);")
                WDLabel("Harmonies").padding(.top, 4)
                harmony("Complementary", [180])
                harmony("Analogous", [-30, 30])
                harmony("Triadic", [120, 240])
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear(perform: pull)
        .onChange(of: model.state.color) { _, _ in pull() }
        .onChange(of: h) { push() }
        .onChange(of: s) { push() }
        .onChange(of: l) { push() }
        .onChange(of: a) { push() }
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

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, id: String) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 66, alignment: .leading)
            Slider(value: value, in: range).accessibilityIdentifier(id)
        }
    }

    private func harmony(_ title: String, _ offsets: [Double]) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 90, alignment: .leading)
            WDSwatchRow(colors: [model.color] + model.color.harmony(offsets)) { model.color = $0 }
        }
    }
}

// MARK: - Contrast

struct WDContrastTab: View {
    @Bindable var model: WDCSSModel

    var body: some View {
        let ratio = model.foreground.contrast(with: model.background)
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                WDColorField(title: "Text", color: Binding(get: { model.foreground }, set: { model.foreground = $0 }), identifier: "contrast-fg")
                WDColorField(title: "Background", color: Binding(get: { model.background }, set: { model.background = $0 }), identifier: "contrast-bg")
                HStack {
                    WDButton(title: "Swap", symbol: "arrow.up.arrow.down", id: "contrast-swap") {
                        let f = model.foreground; model.foreground = model.background; model.background = f
                    }
                    WDButton(title: "Use picker color as text", id: "contrast-use") { model.foreground = model.color }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sample heading").font(.system(size: 22, weight: .bold))
                    Text("Body text at 16px. The quick brown fox jumps over the lazy dog.").font(.system(size: 13))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(model.foreground.swiftUI)
                .background(model.background.swiftUI, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75))
            }
            .frame(width: 290)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%.2f", ratio)).font(.system(size: 40, weight: .bold, design: .rounded)).accessibilityIdentifier("contrast-ratio")
                    Text(": 1").font(.system(size: 18, weight: .semibold)).foregroundStyle(WDStyle.secondary)
                }
                check("AA · normal text", 4.5, ratio)
                check("AA · large text (18px bold / 24px)", 3, ratio)
                check("AAA · normal text", 7, ratio)
                check("AAA · large text", 4.5, ratio)
                check("AA · UI parts and icons", 3, ratio)
                if ratio < 4.5, let fix = model.foreground.adjusted(toContrast: 4.5, against: model.background) {
                    suggestion("Closest text color for AA", fix, 4.5)
                }
                if ratio < 7, let fix = model.foreground.adjusted(toContrast: 7, against: model.background) {
                    suggestion("Closest text color for AAA", fix, 7)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func check(_ name: String, _ need: Double, _ ratio: Double) -> some View {
        let pass = ratio >= need
        return HStack(spacing: 8) {
            Image(systemName: pass ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(pass ? WDStyle.good : WDStyle.danger)
            Text(name).font(.system(size: 12))
            Spacer()
            Text(WDColor.trim(need, 1) + ":1").font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name): \(pass ? "passes" : "fails")")
    }

    private func suggestion(_ title: String, _ color: WDColor, _ target: Double) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.swiftUI).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 11.5, weight: .semibold))
                Text("\(color.hex) · \(String(format: "%.2f", color.contrast(with: model.background))):1").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary)
            }
            Spacer()
            WDButton(title: "Apply", id: "contrast-apply-\(Int(target * 10))") { model.foreground = color }
        }
        .padding(8)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: - Palette and export

struct WDPaletteTab: View {
    @Bindable var model: WDCSSModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var format: ExportFormat = .hex
    enum ExportFormat: String { case hex, oklch, hsl, tailwind }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    WDButton(title: "Add \(model.color.hex)", symbol: "plus", prominent: true, id: "palette-add") {
                        model.state.palette.append(WDPaletteEntry(name: nextName(), hex: model.color.hex))
                    }
                    WDButton(title: "Add shade scale", symbol: "square.stack.3d.up", id: "palette-shades") { addShades() }
                    Spacer()
                    WDButton(title: "Clear", tint: WDStyle.danger, id: "palette-clear") { model.state.palette.removeAll() }
                        .disabled(model.state.palette.isEmpty)
                }
                if model.state.palette.isEmpty {
                    WDEmpty(symbol: "swatchpalette", title: "Build a palette", message: "Pick a color in the Color tab, then add it here, or generate an 11-step shade scale. Export the result as CSS variables.")
                } else {
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach($model.state.palette) { $entry in
                                HStack(spacing: 8) {
                                    Button { if let c = WDColor(css: entry.hex) { model.color = c } } label: {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WDColor(css: entry.hex)?.swiftUI ?? .clear).frame(width: 26, height: 26)
                                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.75))
                                    }.buttonStyle(.plain).help("Use as the picker color").accessibilityLabel("Select \(entry.name)")
                                    TextField("name", text: $entry.name).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                                    Text(entry.hex).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                                    Button { model.state.palette.removeAll { $0.id == entry.id } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                        .buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).accessibilityLabel("Remove \(entry.name)")
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    WDLabel("Export")
                    Spacer()
                    WDField(prompt: "prefix", text: $model.state.prefix, mono: true, identifier: "palette-prefix").frame(width: 100)
                }
                WDSegmented(options: [(ExportFormat.hex, "HEX"), (.oklch, "OKLCH"), (.hsl, "HSL"), (.tailwind, "@theme")], selection: $format, identifier: "palette-format")
                WDCodeBlock(text: exportCode, language: .css).accessibilityIdentifier("palette-output")
                HStack(spacing: 6) {
                    WDButton(title: "Add to Playground", symbol: "arrow.right.circle", id: "palette-to-playground") {
                        model.prependToCSS(exportCode); navigation.show("Added the variables to the top of the playground CSS.")
                    }
                    .disabled(model.state.palette.isEmpty || format == .tailwind)
                }
            }
            .frame(width: 300)
        }
    }

    private func nextName() -> String {
        let used = Set(model.state.palette.map(\.name))
        var n = model.state.palette.count + 1
        while used.contains("\(model.state.prefix)-\(n)") { n += 1 }
        return "\(model.state.prefix)-\(n)"
    }

    private func addShades() {
        let base = model.state.prefix == "color" ? "primary" : model.state.prefix
        for shade in model.color.shades() {
            model.state.palette.append(WDPaletteEntry(name: "\(base)-\(shade.name)", hex: shade.color.hex))
        }
    }

    private var exportCode: String {
        let entries = model.state.palette.compactMap { e in WDColor(css: e.hex).map { (e.name, $0) } }
        func slug(_ s: String) -> String {
            let cleaned = s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : "-" }.joined()
            return cleaned.isEmpty ? "color" : cleaned
        }
        func value(_ c: WDColor) -> String {
            switch format { case .hex, .tailwind: c.hex; case .oklch: c.oklchString; case .hsl: c.hslString }
        }
        if entries.isEmpty { return "/* Add colors to see the variables */" }
        if format == .tailwind {
            return "@theme {\n" + entries.map { "  --color-\(slug($0.0)): \(value($0.1));" }.joined(separator: "\n") + "\n}"
        }
        return ":root {\n" + entries.map { "  --\(slug($0.0)): \(value($0.1));" }.joined(separator: "\n") + "\n}"
    }
}
