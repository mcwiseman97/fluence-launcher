import SwiftUI
import WebKit

struct WDDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    let symbol: String

    static let all: [WDDevice] = [
        WDDevice(id: "se", name: "Small phone", width: 375, height: 667, symbol: "iphone.gen1"),
        WDDevice(id: "phone", name: "Phone", width: 393, height: 852, symbol: "iphone"),
        WDDevice(id: "tablet", name: "Tablet", width: 768, height: 1024, symbol: "ipad"),
        WDDevice(id: "laptop", name: "Laptop", width: 1280, height: 800, symbol: "laptopcomputer"),
        WDDevice(id: "desktop", name: "Desktop", width: 1440, height: 900, symbol: "desktopcomputer"),
    ]
}

private final class WDFrameDelegate: NSObject, WKNavigationDelegate {
    var onFail: ((String) -> Void)?
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        onFail?(ns.code == NSURLErrorCannotConnectToHost ? "Couldn't connect. Is the dev server running?" : error.localizedDescription)
    }
}

@MainActor
@Observable
final class WDResponsiveModel {
    static let shared = WDResponsiveModel()

    var urlText: String { didSet { WDPrefs.shared.set(urlText, for: "audit.url") } }
    var enabled: Set<String> = ["phone", "tablet", "laptop"]
    var landscape = false
    var dark = false
    var resizeMode = false
    var customWidth = 480.0
    var zoom = 0                 // 0 fits the available height
    var frames: [String: WKWebView] = [:]
    var breakpoints: [Int] = []
    var error: String?
    @ObservationIgnored private let delegate = WDFrameDelegate()

    init() {
        urlText = WDPrefs.shared.string("audit.url") ?? "http://localhost:5173"
        delegate.onFail = { [weak self] message in Task { @MainActor in self?.error = message } }
    }

    var runnerURLs: [String] { WDRunnerModel.shared.runs.values.compactMap { $0.url?.absoluteString } }

    func normalizedURL() -> URL? {
        var text = urlText.wdTrimmed
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let host = text.split(separator: "/").first.map(String.init) ?? ""
            text = ((host.hasPrefix("localhost") || host.hasPrefix("127.")) ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    /// The frames to show: the chosen devices, or one free-width frame.
    var activeIDs: [String] { resizeMode ? ["custom"] : WDDevice.all.filter { enabled.contains($0.id) }.map(\.id) }

    func size(for id: String) -> CGSize {
        if id == "custom" { return CGSize(width: customWidth, height: 800) }
        guard let d = WDDevice.all.first(where: { $0.id == id }) else { return .zero }
        return landscape ? CGSize(width: d.height, height: d.width) : CGSize(width: d.width, height: d.height)
    }

    func load() {
        guard let url = normalizedURL() else { error = "Enter an http or https address, such as localhost:5173."; return }
        error = nil
        for view in frames.values { wdTerminateWebContent(view) }
        frames = [:]
        for id in activeIDs { frames[id] = makeFrame(id: id, url: url) }
        Task { await findBreakpoints() }
    }

    func reload() { load() }

    private func makeFrame(id: String, url: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let s = size(for: id)
        let view = WKWebView(frame: NSRect(origin: .zero, size: s), configuration: config)
        view.navigationDelegate = delegate
        view.appearance = dark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        view.load(URLRequest(url: url, timeoutInterval: 20))
        return view
    }

    /// Adds or removes frames without reloading the others.
    func syncFrames() {
        guard let url = normalizedURL() else { return }
        let wanted = Set(activeIDs)
        for id in frames.keys where !wanted.contains(id) { wdTerminateWebContent(frames[id]); frames[id] = nil }
        for id in wanted where frames[id] == nil { frames[id] = makeFrame(id: id, url: url) }
    }

    func applyAppearance() {
        for view in frames.values { view.appearance = dark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua) }
    }

    func stop() {
        for view in frames.values { wdTerminateWebContent(view) }
        frames = [:]
    }

    /// The widths the page's own media queries switch at (read from same-origin stylesheets).
    func findBreakpoints() async {
        try? await Task.sleep(for: .seconds(2))
        guard let view = frames.values.first else { return }
        let script = #"""
        const found = new Set();
        const px = (n, u) => Math.round(parseFloat(n) * (u === 'px' ? 1 : 16));
        const scan = (rules) => { for (const r of rules) {
          if (r.media && r.media.mediaText) { const t = r.media.mediaText; for (const m of t.matchAll(/(\d*\.?\d+)\s*(px|rem|em)/g)) { if (/width/.test(t)) found.add(px(m[1], m[2])); } }
          if (r.cssRules) { try { scan(r.cssRules); } catch {} }
        } };
        for (const sheet of document.styleSheets) { try { scan(sheet.cssRules); } catch {} }
        return JSON.stringify([...found].filter((n) => n >= 200 && n <= 2400).sort((a, b) => a - b));
        """#
        let json: String? = await withCheckedContinuation { c in
            view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                if case .success(let v) = result { c.resume(returning: v as? String) } else { c.resume(returning: nil) }
            }
        }
        if let data = json?.data(using: .utf8), let list = try? JSONDecoder().decode([Int].self, from: data) { breakpoints = list }
    }
}

struct WDResponsiveScreen: View {
    let dismiss: () -> Void
    @State private var model = WDResponsiveModel.shared

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Responsive Preview", subtitle: "Your page at phone, tablet and desktop sizes at once") {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    WDField(prompt: "localhost:5173 or https://…", text: $model.urlText, mono: true, identifier: "resp-url").onSubmit { model.load() }
                    if !model.runnerURLs.isEmpty {
                        Menu {
                            ForEach(model.runnerURLs, id: \.self) { u in Button(u) { model.urlText = u; model.load() } }
                        } label: { Label("Running", systemImage: "play.rectangle") }
                        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("resp-running")
                    }
                    WDIconButton(symbol: "arrow.clockwise", label: "Reload All") { model.reload() }
                    WDButton(title: "Show", symbol: "play.fill", prominent: true, id: "resp-load") { model.load() }
                }
                HStack(spacing: 8) {
                    WDSegmented(options: [(false, "Devices"), (true, "Resize")], selection: $model.resizeMode, identifier: "resp-mode")
                    if model.resizeMode {
                        Slider(value: $model.customWidth, in: 280...1440, step: 1).frame(maxWidth: 200).accessibilityIdentifier("resp-width")
                        Text("\(Int(model.customWidth)) px").font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 64, alignment: .leading)
                    } else {
                        ForEach(WDDevice.all) { d in
                            Button { toggle(d.id) } label: { Label(d.name, systemImage: d.symbol).labelStyle(.iconOnly) }
                                .buttonStyle(WDChipStyle(prominent: model.enabled.contains(d.id)))
                                .help("\(d.name) \(d.width) × \(d.height)")
                                .accessibilityLabel(d.name)
                                .accessibilityValue(model.enabled.contains(d.id) ? "shown" : "hidden")
                                .accessibilityIdentifier("resp-device-" + d.id)
                        }
                    }
                    Spacer(minLength: 4)
                    Button { model.landscape.toggle(); model.load() } label: { Image(systemName: "rotate.right").font(.system(size: 12, weight: .semibold)) }
                        .buttonStyle(WDChipStyle(prominent: model.landscape)).help("Landscape").accessibilityLabel("Landscape").accessibilityIdentifier("resp-rotate")
                    Button { model.dark.toggle(); model.applyAppearance() } label: { Image(systemName: model.dark ? "moon.fill" : "sun.max").font(.system(size: 12, weight: .semibold)) }
                        .buttonStyle(WDChipStyle(prominent: model.dark)).help("Dark mode (prefers-color-scheme)").accessibilityLabel("Dark mode").accessibilityIdentifier("resp-dark")
                    WDSegmented(options: [(0, "Fit"), (50, "50%"), (100, "100%")], selection: $model.zoom, identifier: "resp-zoom")
                }
                if model.resizeMode && !model.breakpoints.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            Text("Breakpoints in your CSS:").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                            ForEach(model.breakpoints, id: \.self) { bp in
                                Button("\(bp)") { model.customWidth = Double(bp) }.buttonStyle(WDChipStyle()).accessibilityIdentifier("resp-bp-\(bp)")
                            }
                        }
                    }.scrollIndicators(.never)
                }
                if let error = model.error { WDBanner(text: error, tint: WDStyle.danger) }
                frames.frame(maxHeight: .infinity)
            }
        }
        .onAppear { if model.frames.isEmpty { model.load() } }
        .onChange(of: model.enabled) { model.syncFrames() }
        .onChange(of: model.resizeMode) { model.syncFrames(); Task { await model.findBreakpoints() } }
        .onChange(of: model.customWidth) { if model.resizeMode, let v = model.frames["custom"] { v.frame = NSRect(origin: .zero, size: model.size(for: "custom")) } }
        .onDisappear { model.stop() }
    }

    private func toggle(_ id: String) {
        if model.enabled.contains(id) { if model.enabled.count > 1 { model.enabled.remove(id) } } else { model.enabled.insert(id) }
    }

    private var frames: some View {
        GeometryReader { geo in
            let ids = model.activeIDs
            let tallest = ids.map { model.size(for: $0).height }.max() ?? 800
            let labelHeight: CGFloat = 20
            let fit = min(1, max(0.1, (geo.size.height - labelHeight - 8) / tallest))
            let scale: CGFloat = model.zoom == 0 ? fit : CGFloat(model.zoom) / 100
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(ids, id: \.self) { id in
                        let size = model.size(for: id)
                        VStack(alignment: .leading, spacing: 4) {
                            Text((WDDevice.all.first { $0.id == id }?.name ?? "Custom") + " · \(Int(size.width)) × \(Int(size.height))")
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(WDStyle.secondary).frame(height: labelHeight - 4)
                            Group {
                                if let view = model.frames[id] { WDHostedWebView(view: view).frame(width: size.width, height: size.height) } else { Color.clear.frame(width: size.width, height: size.height) }
                            }
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14 / max(scale, 0.3), style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14 / max(scale, 0.3), style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1 / max(scale, 0.3)))
                            .scaleEffect(scale, anchor: .topLeading)
                            .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                            .accessibilityIdentifier("resp-frame-" + id)
                        }
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.automatic)
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}
