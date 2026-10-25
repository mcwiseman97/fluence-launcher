import AppKit
import SwiftUI
import WebKit

struct WDSVGOptions: Codable, Equatable {
    var precision = 2
    var removeSize = true
    var currentColor = false
    var accessibility = 0        // 0 leave, 1 decorative, 2 meaningful
    var title = ""
}

struct WDSVGResult {
    var output = ""
    var warnings: [String] = []
    var error: String?
    var originalBytes = 0
    var outputBytes: Int { output.utf8.count }
}

enum WDSVG {
    static let removedElements: Set<String> = ["script", "foreignobject", "iframe", "object", "embed", "metadata", "sodipodi:namedview", "inkscape:perspective", "inkscape:page"]
    static let numericAttributes: Set<String> = ["d", "points", "viewBox", "transform", "x", "y", "width", "height", "cx", "cy", "r", "rx", "ry", "x1", "y1", "x2", "y2", "stroke-width", "stroke-dasharray", "offset", "font-size", "fx", "fy", "gradientTransform"]
    static let textElements: Set<String> = ["text", "tspan", "style", "title", "desc", "textpath"]

    static func optimize(_ source: String, _ options: WDSVGOptions) -> WDSVGResult {
        var result = WDSVGResult(originalBytes: source.utf8.count)
        let trimmed = source.wdTrimmed
        guard !trimmed.isEmpty else { return result }
        let doc: XMLDocument
        do { doc = try XMLDocument(xmlString: trimmed, options: [.nodePreserveCDATA, .nodeLoadExternalEntitiesNever]) }
        catch { result.error = "This isn't valid SVG/XML: " + error.localizedDescription.replacingOccurrences(of: "\n", with: " "); return result }
        guard let root = doc.rootElement(), root.name?.lowercased() == "svg" else { result.error = "The root element must be <svg>."; return result }

        var removedScript = false, removedExternal = false
        func walk(_ node: XMLNode) {
            guard let children = node.children else { return }
            for child in children {
                switch child.kind {
                case .comment, .processingInstruction: child.detach()
                case .element:
                    guard let el = child as? XMLElement else { continue }
                    let name = (el.name ?? "").lowercased()
                    if Self.removedElements.contains(name) { if ["script", "foreignobject", "iframe", "object", "embed"].contains(name) { removedScript = true }; el.detach(); continue }
                    clean(el, &removedScript, &removedExternal)
                    walk(el)
                case .text:
                    let t = child.stringValue ?? ""
                    if t.wdTrimmed.isEmpty, !Self.textElements.contains((node as? XMLElement)?.name?.lowercased() ?? "") { child.detach() }
                default: break
                }
            }
        }
        func clean(_ el: XMLElement, _ script: inout Bool, _ external: inout Bool) {
            for attr in el.attributes ?? [] {
                let name = attr.name ?? ""
                let lower = name.lowercased()
                var value = attr.stringValue ?? ""
                if lower.hasPrefix("on") && lower.count > 2 { attr.detach(); script = true; continue }
                if lower.hasPrefix("inkscape:") || lower.hasPrefix("sodipodi:") || lower.hasPrefix("xmlns:inkscape") || lower.hasPrefix("xmlns:sodipodi") || lower.hasPrefix("xmlns:dc") || lower.hasPrefix("xmlns:cc") || lower.hasPrefix("xmlns:rdf")
                    || ["xml:space", "version", "enable-background", "data-name", "baseprofile", "xmlns:svg"].contains(lower) { attr.detach(); continue }
                if lower == "href" || lower == "xlink:href" {
                    if value.lowercased().hasPrefix("http") || value.lowercased().hasPrefix("javascript:") { attr.detach(); external = true; continue }
                }
                if numericAttributes.contains(name) || numericAttributes.contains(lower) { value = round(value, options.precision) }
                if lower == "style" { value = round(value, options.precision) }
                value = shortenColors(value)
                if lower == "fill" || lower == "stroke" { if options.currentColor { value = recolor(value) } }
                if lower == "style" && options.currentColor { value = recolor(styleValue: value) }
                if lower == "d" { value = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).wdTrimmed }
                attr.stringValue = value
            }
        }
        doc.dtd = nil
        walk(doc)
        for prefix in ["inkscape", "sodipodi", "dc", "cc", "rdf", "svg"] { root.removeNamespace(forPrefix: prefix) }
        // Root: sizing and accessibility.
        if root.attribute(forName: "viewBox") == nil, let w = numeric(root.attribute(forName: "width")?.stringValue), let h = numeric(root.attribute(forName: "height")?.stringValue) {
            root.addAttribute(XMLNode.attribute(withName: "viewBox", stringValue: "0 0 \(trim(w)) \(trim(h))") as! XMLNode)
            result.warnings.append("Added a viewBox from width and height so it scales.")
        } else if root.attribute(forName: "viewBox") == nil {
            result.warnings.append("No viewBox. The image can't scale; add viewBox=\"0 0 width height\".")
        }
        if options.removeSize, root.attribute(forName: "viewBox") != nil { root.removeAttribute(forName: "width"); root.removeAttribute(forName: "height") }
        if root.attribute(forName: "xmlns") == nil { root.addNamespace(XMLNode.namespace(withName: "", stringValue: "http://www.w3.org/2000/svg") as! XMLNode) }
        if options.accessibility != 0 {
            for t in root.elements(forName: "title") { t.detach() }
            root.removeAttribute(forName: "aria-hidden"); root.removeAttribute(forName: "role")
            if options.accessibility == 1 { root.addAttribute(XMLNode.attribute(withName: "aria-hidden", stringValue: "true") as! XMLNode) }
            else {
                root.addAttribute(XMLNode.attribute(withName: "role", stringValue: "img") as! XMLNode)
                let title = options.title.wdTrimmed.isEmpty ? "Describe this image" : options.title.wdTrimmed
                root.insertChild(XMLElement(name: "title", stringValue: title), at: 0)
                if options.title.wdTrimmed.isEmpty { result.warnings.append("Write a real title in the options so screen readers can describe the image.") }
            }
        } else if root.elements(forName: "title").isEmpty && root.attribute(forName: "aria-hidden") == nil {
            result.warnings.append("No title or aria-hidden. Choose Decorative or Meaningful under Accessibility.")
        }
        if removedScript { result.warnings.append("Removed scripts, event handlers or embedded objects. SVG files can run code; those parts were dropped.") }
        if removedExternal { result.warnings.append("Removed links to external addresses.") }
        var xml = doc.xmlString(options: [.nodeCompactEmptyElement])
        xml = xml.replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>\s*"#, with: "", options: .regularExpression)
        xml = xml.replacingOccurrences(of: #"\s+(?=/?>)"#, with: "", options: .regularExpression)
        if !xml.replacingOccurrences(of: "xmlns:xlink=\"http://www.w3.org/1999/xlink\"", with: "").contains("xlink:") {
            xml = xml.replacingOccurrences(of: #" xmlns:xlink="[^"]*""#, with: "", options: .regularExpression)
        }
        result.output = xml.wdTrimmed
        if result.output.contains("data:image/") { result.warnings.append("Contains an embedded raster image. SVG isn't the right format for photos; use Image Prep instead.") }
        if result.outputBytes > 50_000 { result.warnings.append("\(ByteCountFormatter.string(fromByteCount: Int64(result.outputBytes), countStyle: .file)) is large for an SVG. Simplify the paths in your design tool.") }
        return result
    }

    private static func trim(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }
    private static func numeric(_ s: String?) -> Double? { s.flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "pxPX "))) } }

    static func round(_ s: String, _ places: Int) -> String {
        guard let re = try? NSRegularExpression(pattern: #"-?\d*\.\d+"#) else { return s }
        var out = s
        let f = pow(10.0, Double(places))
        for m in re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).reversed() {
            let text = (s as NSString).substring(with: m.range)
            guard let d = Double(text) else { continue }
            var r = (d * f).rounded() / f
            if r == 0 { r = 0 }
            var str = r == r.rounded() ? String(Int(r)) : String(r)
            if str.hasPrefix("0.") { str.removeFirst() } else if str.hasPrefix("-0.") { str = "-" + str.dropFirst(2) }
            out = (out as NSString).replacingCharacters(in: m.range, with: str)
        }
        return out
    }

    static func shortenColors(_ s: String) -> String {
        var out = s
        if let re = try? NSRegularExpression(pattern: #"rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)"#) {
            for m in re.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length)).reversed() {
                let n = (1...3).map { Int((out as NSString).substring(with: m.range(at: $0))) ?? 0 }
                out = (out as NSString).replacingCharacters(in: m.range, with: String(format: "#%02x%02x%02x", min(n[0], 255), min(n[1], 255), min(n[2], 255)))
            }
        }
        if let re = try? NSRegularExpression(pattern: #"#([0-9a-fA-F])\1([0-9a-fA-F])\2([0-9a-fA-F])\3(?![0-9a-fA-F])"#) {
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: "#$1$2$3")
        }
        return out
    }

    static func recolor(_ value: String) -> String {
        let v = value.wdTrimmed.lowercased()
        if v.isEmpty || v == "none" || v == "currentcolor" || v == "transparent" || v.hasPrefix("url(") || v == "inherit" { return value }
        return "currentColor"
    }

    static func recolor(styleValue: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(fill|stroke)\s*:\s*([^;]+)"#) else { return styleValue }
        var out = styleValue
        for m in re.matches(in: styleValue, range: NSRange(location: 0, length: (styleValue as NSString).length)).reversed() {
            let prop = (styleValue as NSString).substring(with: m.range(at: 1)), val = (styleValue as NSString).substring(with: m.range(at: 2))
            out = (out as NSString).replacingCharacters(in: m.range, with: "\(prop):\(recolor(val))")
        }
        return out
    }

    /// A compact data URI that works inside CSS and HTML without base64 bloat.
    static func dataURI(_ svg: String) -> String {
        var s = svg.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        s = s.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "#", with: "%23").replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            .replacingOccurrences(of: "{", with: "%7B").replacingOccurrences(of: "}", with: "%7D")
        return "data:image/svg+xml," + s
    }
}

// MARK: - Model and screen

@MainActor
@Observable
final class WDSVGModel {
    static let shared = WDSVGModel()
    private struct Saved: Codable { var input: String; var options: WDSVGOptions }
    private let file = WDJSONFile<Saved>(name: "svg-tools.json", fallback: Saved(input: WDSVGModel.sample, options: WDSVGOptions()))
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    static let sample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!-- Generator: Sketch -->
    <svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" width="48px" height="48px" viewBox="0 0 24 24" version="1.1">
      <metadata>editor junk</metadata>
      <g id="icon" inkscape:label="Layer 1" fill="rgb(17, 24, 39)">
        <path d="M12.000000 2.500000 L21.500000 20.250000 L2.500000 20.250000 Z" fill="#ffffff" stroke="rgb(17,24,39)" stroke-width="1.500000"/>
        <circle cx="12.0000" cy="15.5000" r="1.2500" fill="#111111"/>
      </g>
    </svg>
    """

    var input: String { didSet { scheduleSave() } }
    var options: WDSVGOptions { didSet { scheduleSave() } }
    var showOriginal = false
    var background = 0       // 0 light, 1 dark, 2 checker
    var snapshotMessage: String?

    init() {
        let s = file.load()
        input = s.input
        options = s.options
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [input, options, file] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { file.save(Saved(input: input, options: options)) }
        }
    }

    var result: WDSVGResult { WDSVG.optimize(input, options) }
}

struct WDSVGScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDSVGModel.shared
    @State private var right: Right = .preview
    enum Right: String { case preview, code, use }

    var body: some View {
        @Bindable var model = model
        let result = model.result
        WDPage(title: "SVG Tools", subtitle: "Clean up, preview and reuse SVG icons and illustrations") {
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 6) {
                    HStack {
                        WDLabel("SVG source")
                        Spacer()
                        WDButton(title: "Paste", symbol: "doc.on.clipboard", id: "svg-paste") { if let s = NSPasteboard.general.string(forType: .string) { model.input = s } }
                        WDButton(title: "Open file…", id: "svg-open") { openFile() }
                    }
                    WDCodeEditor(text: $model.input, language: .html, identifier: "svg-input", fontSize: 11)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                    options
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        WDSegmented(options: [(Right.preview, "Preview"), (.code, "Optimized"), (.use, "Use it")], selection: $right, identifier: "svg-tab")
                        Spacer()
                        if result.error == nil, result.originalBytes > 0 {
                            let saved = max(0, 100 - result.outputBytes * 100 / max(result.originalBytes, 1))
                            WDBadge(text: "\(ByteCountFormatter.string(fromByteCount: Int64(result.originalBytes), countStyle: .file)) → \(ByteCountFormatter.string(fromByteCount: Int64(result.outputBytes), countStyle: .file)) (−\(saved)%)", tint: WDStyle.good).accessibilityIdentifier("svg-savings")
                        }
                    }
                    if let error = result.error { WDBanner(text: error, tint: WDStyle.danger).accessibilityIdentifier("svg-error"); Spacer() }
                    else {
                        switch right {
                        case .preview: preview(result)
                        case .code: WDCodeBlock(text: result.output, language: .html).accessibilityIdentifier("svg-output")
                        case .use: usage(result)
                        }
                        if !result.warnings.isEmpty && right != .use {
                            ScrollView { VStack(alignment: .leading, spacing: 3) { ForEach(result.warnings, id: \.self) { w in WDBanner(text: w, tint: WDStyle.warn) } } }.frame(maxHeight: 72)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func openFile() {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.svg]
            if panel.runModal() == .OK, let url = panel.url, let text = try? String(contentsOf: url, encoding: .utf8) { model.input = text }
            AppDelegate.shared?.resumeLauncher()
        }
    }

    private var options: some View {
        @Bindable var model = model
        return HStack(spacing: 6) {
            Menu {
                Toggle("Drop width and height", isOn: $model.options.removeSize)
                Toggle("Use currentColor (recolorable icon)", isOn: $model.options.currentColor)
                Menu("Decimal places: \(model.options.precision)") { ForEach(0...5, id: \.self) { n in Button("\(n)") { model.options.precision = n } } }
                Menu("Accessibility") {
                    Button("Leave as is") { model.options.accessibility = 0 }
                    Button("Decorative (aria-hidden)") { model.options.accessibility = 1 }
                    Button("Meaningful (role=img + title)") { model.options.accessibility = 2 }
                }
            } label: { Label("Options", systemImage: "slider.horizontal.3") }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("svg-options")
            Text(["Accessibility: unchanged", "Decorative", "Meaningful"][model.options.accessibility]).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
            if model.options.accessibility == 2 { WDField(prompt: "Title, e.g. Warning", text: $model.options.title, identifier: "svg-title") }
            Spacer(minLength: 0)
        }
    }

    private func preview(_ result: WDSVGResult) -> some View {
        @Bindable var model = model
        let svg = model.showOriginal ? model.input : result.output
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                WDSegmented(options: [(0, "Light"), (1, "Dark"), (2, "Checker")], selection: $model.background, identifier: "svg-bg")
                Toggle("Original", isOn: $model.showOriginal).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize()
                Spacer()
            }
            WDWebView(html: previewPage(svg, background: model.background), allowScripts: false, identifier: "svg-preview")
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        }
    }

    /// Rendered through <img>, which never runs scripts, at several sizes.
    private func previewPage(_ svg: String, background: Int) -> String {
        let uri = WDSVG.dataURI(svg).replacingOccurrences(of: "'", with: "%27")
        let bg = background == 1 ? "#111827" : background == 2 ? "repeating-conic-gradient(#d4d4d8 0% 25%, #fff 0% 50%) 50% / 16px 16px" : "#ffffff"
        let fg = background == 1 ? "#f9fafb" : "#111827"
        return "<!doctype html><meta charset=utf-8><body style=\"margin:0;background:\(bg);color:\(fg);display:flex;flex-wrap:wrap;align-items:flex-end;gap:18px;padding:18px;font:11px system-ui\">" +
            [16, 24, 32, 64, 128].map { "<figure style=\"margin:0;text-align:center\"><img src=\"\(uri)\" style=\"width:\($0)px;height:auto;display:block\"><figcaption style=\"margin-top:4px;opacity:.6\">\($0)px</figcaption></figure>" }.joined() + "</body>"
    }

    private func usage(_ result: WDSVGResult) -> some View {
        let uri = WDSVG.dataURI(result.output)
        let items: [(String, String, WDLanguage)] = [
            ("Inline in HTML", result.output, .html),
            ("<img> with a data URI", "<img src=\"\(uri)\" alt=\"\" width=\"24\" height=\"24\">", .html),
            ("CSS background", "background-image: url(\"\(uri)\");", .css),
            ("Recolorable icon (CSS mask)", ".icon {\n  width: 1.5rem; aspect-ratio: 1;\n  background-color: currentColor;\n  mask: url(\"\(uri)\") center / contain no-repeat;\n}", .css),
        ]
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items, id: \.0) { title, code, lang in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WDStyle.secondary)
                        WDCodeBlock(text: code, language: lang, maxHeight: 90)
                    }
                }
                WDButton(title: "Export PNG (256 px)…", symbol: "square.and.arrow.down", id: "svg-png") { exportPNG(result.output) }
                if let m = model.snapshotMessage { Text(m).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
            }
        }
        .scrollIndicators(.never)
    }

    private func exportPNG(_ svg: String) {
        let uri = WDSVG.dataURI(svg).replacingOccurrences(of: "'", with: "%27")
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 256, height: 256), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.loadHTMLString("<!doctype html><body style='margin:0;background:transparent'><img src=\"\(uri)\" style='width:256px;height:256px'></body>", baseURL: nil)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            let snap = WKSnapshotConfiguration(); snap.rect = CGRect(x: 0, y: 0, width: 256, height: 256)
            let image = try? await view.takeSnapshot(configuration: snap)
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else { model.snapshotMessage = "Couldn't render the image."; return }
            AppDelegate.shared?.suspendLauncher()
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]; panel.nameFieldStringValue = "icon.png"
            if panel.runModal() == .OK, let url = panel.url { try? png.write(to: url, options: .atomic); model.snapshotMessage = "Saved \(url.lastPathComponent)." }
            AppDelegate.shared?.resumeLauncher()
        }
    }
}
