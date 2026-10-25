import AppKit
import FluenceTools
import SwiftUI

// MARK: Calculator and converter

struct ConverterScreen: View {
    let dismiss: () -> Void

    var body: some View {
        ItemListScreen(prompt: "Try 243 - 24%, sqrt(2)*5, tip 20% on 85, 255 to hex, 12 stone in kg, 200 eur in usd", empty: "Type a sum or a conversion",
                       leading: "Units, live currency and time zones") { query in
            var rows: [ToolItem] = []
            let answers = InlineMath.evaluateAll(query, ans: CalculatorHistory.lastValue)
            if !answers.isEmpty {
                for (index, answer) in answers.enumerated() {
                    rows.append(ToolItem(id: "answer\(index)", title: answer.display, subtitle: answer.caption + " · ↩ copies the result",
                                         icon: .symbol(answer.symbol)) { copyToPasteboard(answer.copyText); CalculatorHistory.record(answer); dismiss() })
                }
            } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                rows.append(ToolItem(id: "none", title: "Can't work that out", subtitle: "Try 20% of 150, 243 - 24%, sqrt(2), 255 to hex, 12 stone in kg or 200 eur in usd",
                                     icon: .symbol("questionmark.circle")) {})
            }
            let examples = ["12 * (3 + 4)", "243 - 24%", "20% of 150", "15% off 80", "sqrt(144) + 2^5", "tip 20% on 85 split 3", "255 to hex", "average of 4, 8, 15", "5!", "5 km to mi", "72 f to c", "2 h to min", "100 usd to eur", "12 stone in kg", "3pm EST in Tokyo", "now in London"]
            for example in examples where InlineMath.evaluate(example) != nil && example != query {
                let result = InlineMath.evaluate(example)!
                rows.append(ToolItem(id: "ex:" + example, title: example, subtitle: result.display, icon: .symbol("function")) {
                    copyToPasteboard(result.copyText); dismiss()
                })
            }
            return rows
        }
    }
}

extension LauncherTool {
    @MainActor static let converter = LauncherTool(
        id: "converter", title: "Calculator & Converter", summary: "Sums, units, live currency and time zones",
        symbol: "plusminus.circle", tint: .orange,
        keywords: ["calculator", "calc", "math", "convert", "converter", "unit", "currency", "units", "time zone", "timezone"],
        screen: { dismiss in AnyView(ConverterScreen(dismiss: dismiss)) },
        jarvis: [.convert]
    )
}

// MARK: Developer utilities

struct DevToolsScreen: View {
    let dismiss: () -> Void

    var body: some View {
        ItemListScreen(prompt: "Paste or type text to transform, hash or encode", empty: "Nothing to show",
                       leading: "↩ copies the result") { query in
            func item(_ id: String, _ title: String, _ output: String?, symbol: String = "chevron.left.forwardslash.chevron.right") -> ToolItem? {
                guard let output, !output.isEmpty else { return nil }
                let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? output
                return ToolItem(id: id, title: String(line.prefix(120)), subtitle: title, icon: .symbol(symbol)) {
                    copyToPasteboard(output); dismiss()
                }
            }
            var rows: [ToolItem?] = []
            if query.isEmpty {
                rows += [
                    item("uuid", "New UUID", DevUtils.uuid(), symbol: "number"),
                    item("lorem", "Lorem ipsum, 40 words", DevUtils.lorem(words: 40), symbol: "text.alignleft"),
                    item("now", "Unix time now", String(Int(Date().timeIntervalSince1970)), symbol: "clock"),
                    item("iso", "Date now, ISO 8601", ISO8601DateFormatter().string(from: Date()), symbol: "calendar"),
                ]
            } else {
                if let jwt = DevUtils.jwtDecode(query) {
                    rows.append(item("jwt-payload", "JWT payload", jwt.payload, symbol: "key"))
                    rows.append(item("jwt-header", "JWT header", jwt.header, symbol: "key"))
                    if let expires = jwt.expires {
                        rows.append(item("jwt-exp", expires < Date() ? "JWT expired" : "JWT expires", expires.formatted(date: .abbreviated, time: .standard), symbol: "clock.badge.exclamationmark"))
                    }
                }
                for (label, value) in DevUtils.numberBases(query) ?? [] { rows.append(item("base-" + label, label, value, symbol: "number")) }
                for (label, value) in DevUtils.urlParts(query) ?? [] { rows.append(item("url-" + label, label, value, symbol: "link")) }
                rows += [
                    item("b64e", "Base64 encode", DevUtils.base64Encode(query)),
                    item("b64d", "Base64 decode", DevUtils.base64Decode(query)),
                    item("urle", "URL encode", DevUtils.urlEncode(query)),
                    item("urld", "URL decode", query.contains("%") ? DevUtils.urlDecode(query) : nil),
                    item("jsonf", "JSON, formatted", DevUtils.jsonFormat(query), symbol: "curlybraces"),
                    item("jsonm", "JSON, minified", DevUtils.jsonMinify(query), symbol: "curlybraces"),
                    item("ts", "Timestamp conversion", DevUtils.timestamp(query), symbol: "clock"),
                ]
                rows += DevUtils.HashKind.allCases.map { item("hash-" + $0.rawValue, $0.rawValue + " hash", DevUtils.hash(query, $0), symbol: "number") }
                rows += TextTransform.allCases.map { item("tx-" + $0.rawValue, $0.rawValue, $0.apply(query), symbol: "textformat") }
                rows.append(item("count", "Characters · words · lines",
                                 "\(query.count) characters · \(query.split(whereSeparator: \.isWhitespace).count) words · \(query.split(separator: "\n", omittingEmptySubsequences: false).count) lines",
                                 symbol: "textformat.123"))
            }
            return rows.compactMap { $0 }
        }
    }
}

extension LauncherTool {
    @MainActor static let devTools = LauncherTool(
        id: "dev-tools", title: "Developer Tools", summary: "UUIDs, hashes, Base64, URL and JSON tools, case conversion and timestamps",
        symbol: "hammer", tint: .indigo,
        keywords: ["developer", "dev", "uuid", "hash", "md5", "sha", "base64", "json", "url encode", "timestamp", "lorem", "snake case", "camel case", "text tools"],
        screen: { dismiss in AnyView(DevToolsScreen(dismiss: dismiss)) }
    )
}

// MARK: Color picker

@MainActor
final class ColorPickerModel {
    static let shared = ColorPickerModel()
    private let sampler = NSColorSampler()
    private let key = "recentColors"

    var recents: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    func remember(_ hex: String) {
        var list = recents.filter { $0 != hex }
        list.insert(hex, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: key)
    }

    func pick(_ completion: @escaping @MainActor (String?) -> Void) {
        sampler.show { color in
            Task { @MainActor in
                guard let rgb = color?.usingColorSpace(.sRGB) else { return completion(nil) }
                let hex = ColorFormats.hex(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent)
                self.remember(hex)
                completion(hex)
            }
        }
    }
}

struct ColorScreen: View {
    let dismiss: () -> Void
    @State private var current: String?
    @State private var startedAutomatically = false
    @AppStorage(ColorOptions.autoPickKey) private var autoPick = true
    private let model = ColorPickerModel.shared

    /// Puts the launcher away deliberately, lets the system eyedropper take the screen, then brings the
    /// launcher back showing the color's formats.
    private func startPicking() {
        AppDelegate.shared?.suspendLauncher()
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            model.pick { picked in
                if let picked { current = picked }
                AppDelegate.shared?.resumeLauncher()
            }
        }
    }

    var body: some View {
        ItemListScreen(prompt: "Pick a color, or type a hex code like #FF8800", empty: "No colors yet", leading: "Formats copy on ↩") { query in
            var rows: [ToolItem] = [
                ToolItem(id: "pick", title: "Pick Color from Screen", subtitle: "Click anywhere on screen to sample a pixel",
                         icon: .symbol("eyedropper")) { startPicking() }
            ]
            let source = ColorFormats.parseHex(query).map { ColorFormats.hex(r: $0.r, g: $0.g, b: $0.b) } ?? current
            if let hex = source, let c = ColorFormats.parseHex(hex) {
                for (id, label, text) in [("hex", "HEX", hex), ("rgb", "RGB", ColorFormats.rgb(r: c.r, g: c.g, b: c.b)), ("hsl", "HSL", ColorFormats.hsl(r: c.r, g: c.g, b: c.b))] {
                    rows.append(ToolItem(id: "fmt-" + id, title: text, subtitle: label + " · ↩ copies", icon: .symbol("circle.fill")) {
                        copyToPasteboard(text); model.remember(hex); dismiss()
                    })
                }
            }
            if let hex = source, let palettes = ColorPalettes.palettes(forHex: hex) {
                for palette in palettes {
                    rows.append(ToolItem(id: "palette-" + palette.name, title: palette.name, subtitle: palette.detail,
                                         icon: .symbol("swatchpalette"), swatches: palette.hexes) {
                        copyToPasteboard(palette.hexes.joined(separator: ", ")); dismiss()
                    })
                }
            }
            for hex in model.recents where hex != source {
                rows.append(ToolItem(id: "recent-" + hex, title: hex, subtitle: "Recent", icon: .symbol("clock.arrow.circlepath")) { current = hex })
            }
            return rows
        }
        // Opening Color Picker goes straight to the eyedropper; the formats show once a color is picked.
        .onAppear {
            guard autoPick, !startedAutomatically, current == nil else { return }
            startedAutomatically = true
            startPicking()
        }
    }
}

enum ColorOptions {
    static let autoPickKey = "colorAutoPick"
}

struct ColorPickerOptions: View {
    @AppStorage(ColorOptions.autoPickKey) private var autoPick = true

    var body: some View {
        Section {
            Toggle("Start the eyedropper as soon as Color Picker opens", isOn: $autoPick)
                .accessibilityIdentifier("color-auto-pick")
        } header: { Text("Picking") } footer: {
            Text("When on, opening Color Picker shows the screen eyedropper straight away. Click a color and its HEX, RGB, HSL and palettes appear. Press Escape to skip the eyedropper and pick later.")
        }
    }
}

extension LauncherTool {
    @MainActor static let colorPicker = LauncherTool(
        id: "color-picker", title: "Color Picker", summary: "Sample any pixel and copy it as HEX, RGB or HSL",
        symbol: "eyedropper", tint: .pink, keywords: ["color", "colour", "eyedropper", "hex", "rgb", "hsl", "pick color", "sampler"],
        screen: { dismiss in AnyView(ColorScreen(dismiss: dismiss)) },
        options: { AnyView(ColorPickerOptions()) }
    )
}
