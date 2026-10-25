import SwiftUI
import WebKit

// MARK: - Results

struct WDA11yIssue: Decodable, Identifiable, Hashable {
    var id = UUID()
    var severity: String
    var rule: String
    var message: String
    var wcag: String
    var fix: String
    var selector: String
    var html: String
    enum CodingKeys: String, CodingKey { case severity, rule, message, wcag, fix, selector, html }
    var rank: Int { severity == "error" ? 0 : severity == "warning" ? 1 : 2 }
}

struct WDTabStop: Decodable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var tag: String
    var selector: String
    enum CodingKeys: String, CodingKey { case name, tag, selector }
}

struct WDA11yReport: Decodable { var issues: [WDA11yIssue]; var tabOrder: [WDTabStop] }

struct WDPerfReport: Decodable {
    struct Timing: Decodable { var dcl: Double; var load: Double; var ttfb: Double; var fcp: Double; var lcp: Double; var cls: Double; var longTaskTime: Double }
    struct Kind: Decodable { var count: Int; var bytes: Int }
    struct Resource: Decodable, Identifiable { var name: String; var type: String; var size: Int; var duration: Int; var kind: String?; var id: String { name } }
    struct Image: Decodable, Identifiable { var src: String; var natural: [Int]; var shown: [Int]; var lazy: Bool; var below: Bool; var hasSize: Bool; var id: String { src } }
    struct Script: Decodable, Identifiable {
        var src: String; var async: Bool; var deferred: Bool; var module: Bool; var head: Bool
        var id: String { src }
        enum CodingKeys: String, CodingKey { case src, async, deferred = "defer", module, head }
    }
    struct Dom: Decodable { var nodes: Int; var depth: Int }
    var timing: Timing
    var docSize: Int
    var byKind: [String: Kind]
    var resources: [Resource]
    var requests: Int
    var images: [Image]
    var scripts: [Script]
    var dom: Dom
    var sheets: Int
    var inlineStyle: Int

    var totalBytes: Int { docSize + byKind.values.reduce(0) { $0 + $1.bytes } }
}

struct WDFinding: Identifiable {
    enum Level { case good, warn, bad, info }
    let id = UUID()
    var level: Level
    var title: String
    var detail: String
}

struct WDBasics: Decodable {
    struct OG: Decodable { var title: String; var description: String; var image: String; var url: String }
    struct Links: Decodable { var total: Int; var external: Int; var noRel: Int }
    var title: String; var description: String; var lang: String; var canonical: String; var viewport: String; var robots: String
    var themeColor: String; var charset: Bool; var og: OG; var twitterCard: String; var icon: Bool; var manifest: Bool
    var h1: [String]; var words: Int; var links: Links; var mixedContent: Int; var https: Bool
}

// MARK: - Loading

private final class WDAuditNavigator: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<String?, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error.localizedDescription) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        finish(ns.code == NSURLErrorCannotConnectToHost ? "Couldn't connect. Is the dev server running at that address?" : ns.code == NSURLErrorAppTransportSecurityRequiresSecureConnection ? "macOS blocks plain http:// to public sites. Use https://." : error.localizedDescription)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.navigationType == .linkActivated || navigationAction.navigationType == .formSubmitted ? .cancel : .allow
    }
    private func finish(_ error: String?) { continuation?.resume(returning: error); continuation = nil }
}

@MainActor
@Observable
final class WDAuditModel {
    static let shared = WDAuditModel()

    enum Phase: Equatable { case idle, loading, auditing, done, failed(String) }

    var urlText: String { didSet { WDPrefs.shared.set(urlText, for: "audit.url") } }
    var width: Int = 0           // 0 fits the pane
    var phase: Phase = .idle
    var a11y: WDA11yReport?
    var perf: WDPerfReport?
    var basics: WDBasics?
    var webView: WKWebView?
    var finalURL: URL?
    @ObservationIgnored private let navigator = WDAuditNavigator()
    @ObservationIgnored private var generation = 0

    init() { urlText = WDPrefs.shared.string("audit.url") ?? "http://localhost:5173" }

    /// Addresses of dev servers the Project Runner has started, newest first.
    var runnerURLs: [String] {
        WDRunnerModel.shared.runs.values.compactMap { $0.url?.absoluteString }
    }

    var isLocal: Bool { ["localhost", "127.0.0.1", "[::1]"].contains(finalURL?.host ?? "") }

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

    func run() async {
        guard let url = normalizedURL() else { phase = .failed("Enter an http or https address, such as localhost:5173."); return }
        generation += 1
        let mine = generation
        wdTerminateWebContent(webView)
        a11y = nil; perf = nil; basics = nil
        phase = .loading
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: WDAuditScripts.observers, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: config)
        view.navigationDelegate = navigator
        webView = view
        let error: String? = await withCheckedContinuation { c in
            navigator.continuation = c
            view.load(URLRequest(url: url, timeoutInterval: 20))
            Task { try? await Task.sleep(for: .seconds(25)); navigator.continuation?.resume(returning: "The page took too long to load."); navigator.continuation = nil }
        }
        guard generation == mine else { return }
        if let error { phase = .failed(error); return }
        finalURL = view.url
        phase = .auditing
        try? await Task.sleep(for: .seconds(2.5))      // let late content, fonts and layout shifts settle
        guard generation == mine else { return }
        a11y = await decode(WDA11yReport.self, WDAuditScripts.accessibility, in: view)
        perf = await decode(WDPerfReport.self, WDAuditScripts.performance, in: view)
        basics = await decode(WDBasics.self, WDAuditScripts.basics, in: view)
        guard generation == mine else { return }
        phase = a11y == nil && perf == nil ? .failed("The audit couldn't run on this page.") : .done
    }

    private func decode<T: Decodable>(_ type: T.Type, _ script: String, in view: WKWebView) async -> T? {
        let json: String? = await withCheckedContinuation { c in
            view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                if case .success(let v) = result { c.resume(returning: v as? String) } else { c.resume(returning: nil) }
            }
        }
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    func highlight(_ selector: String?) {
        let js = "window.__flHighlight && window.__flHighlight(\(selector.map { WDJSON.escape($0) } ?? "null"))"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    func stop() {
        generation += 1
        wdTerminateWebContent(webView)
        webView = nil
    }

    // MARK: Findings

    func performanceFindings() -> [WDFinding] {
        guard let p = perf else { return [] }
        var out: [WDFinding] = []
        func kb(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
        if isLocal { out.append(WDFinding(level: .info, title: "This is a dev server", detail: "Vite serves unminified modules on demand, so sizes and request counts look worse than production. Run npm run build then npm run preview for realistic numbers.")) }
        let total = p.totalBytes
        if total > 3_000_000 { out.append(WDFinding(level: .bad, title: "Page weight is \(kb(total))", detail: "Aim for under 1.5 MB. Images are usually the biggest saving.")) }
        else if total > 1_500_000 { out.append(WDFinding(level: .warn, title: "Page weight is \(kb(total))", detail: "Getting heavy. Compress images and check script size.")) }
        if let js = p.byKind["js"], js.bytes > 350_000 { out.append(WDFinding(level: .warn, title: "\(kb(js.bytes)) of JavaScript", detail: "Large scripts delay interactivity. Split by route, import what you use, and build for production.")) }
        if let css = p.byKind["css"], css.bytes > 150_000 { out.append(WDFinding(level: .warn, title: "\(kb(css.bytes)) of CSS", detail: "Remove unused rules, and avoid loading a whole framework for a few classes.")) }
        if p.requests > 80 { out.append(WDFinding(level: .warn, title: "\(p.requests) requests", detail: "Bundle small files and lazy-load what is offscreen.")) }
        let blocking = p.scripts.filter { $0.head && !$0.async && !$0.deferred && !$0.module }
        if !blocking.isEmpty { out.append(WDFinding(level: .bad, title: "\(blocking.count) render-blocking script\(blocking.count == 1 ? "" : "s") in <head>", detail: "Add defer (or type=\"module\") to: " + blocking.prefix(3).map { ($0.src as NSString).lastPathComponent }.joined(separator: ", "))) }
        if p.sheets > 4 { out.append(WDFinding(level: .warn, title: "\(p.sheets) stylesheets", detail: "Each one blocks rendering. Combine them in your build.")) }
        if p.dom.nodes > 3000 { out.append(WDFinding(level: .bad, title: "\(p.dom.nodes) DOM elements", detail: "Very large pages are slow to style and scroll. Render long lists in pages.")) }
        else if p.dom.nodes > 1500 { out.append(WDFinding(level: .warn, title: "\(p.dom.nodes) DOM elements", detail: "Larger than Lighthouse recommends (1,500).")) }
        if p.dom.depth > 32 { out.append(WDFinding(level: .warn, title: "DOM is \(p.dom.depth) levels deep", detail: "Flatten wrappers that exist only for styling.")) }
        let big = p.images.filter { $0.shown[0] > 0 && $0.natural[0] > $0.shown[0] * 2 && $0.natural[0] > 600 }
        if !big.isEmpty { out.append(WDFinding(level: .warn, title: "\(big.count) image\(big.count == 1 ? " is" : "s are") much larger than shown", detail: "Resize to about twice the displayed width, or use srcset: " + (big[0].src as NSString).lastPathComponent)) }
        let unsized = p.images.filter { !$0.hasSize && $0.shown[0] > 0 }
        if !unsized.isEmpty { out.append(WDFinding(level: .warn, title: "\(unsized.count) image\(unsized.count == 1 ? "" : "s") without width and height", detail: "Missing dimensions cause layout shift while images load.")) }
        let eager = p.images.filter { $0.below && !$0.lazy }
        if !eager.isEmpty { out.append(WDFinding(level: .warn, title: "\(eager.count) offscreen image\(eager.count == 1 ? "" : "s") not lazy-loaded", detail: "Add loading=\"lazy\" to images below the fold.")) }
        let legacy = p.resources.filter { $0.kind == "img" && $0.size > 100_000 && ($0.name.lowercased().contains(".jpg") || $0.name.lowercased().contains(".jpeg") || $0.name.lowercased().contains(".png") || $0.name.lowercased().contains(".gif")) }
        if !legacy.isEmpty { out.append(WDFinding(level: .warn, title: "\(legacy.count) large JPEG/PNG/GIF image\(legacy.count == 1 ? "" : "s")", detail: "Convert to WebP or AVIF with Image Prep. Heaviest: \((legacy[0].name as NSString).lastPathComponent) (\(kb(legacy[0].size))).")) }
        if p.timing.longTaskTime > 300 { out.append(WDFinding(level: .warn, title: "\(Int(p.timing.longTaskTime)) ms of long main-thread tasks", detail: "Heavy scripts block input while they run.")) }
        if out.filter({ $0.level != .info }).isEmpty { out.append(WDFinding(level: .good, title: "No performance problems found", detail: "Loading, weight and structure all look healthy.")) }
        return out
    }

    func basicsFindings() -> [WDFinding] {
        guard let b = basics else { return [] }
        var out: [WDFinding] = []
        func add(_ ok: Bool, _ bad: WDFinding.Level, _ title: String, _ detail: String) { out.append(WDFinding(level: ok ? .good : bad, title: title, detail: detail)) }
        add(!b.title.isEmpty && b.title.count <= 60, .warn, b.title.isEmpty ? "No title" : "Title: \(b.title.count) characters", b.title.isEmpty ? "Add a <title>." : b.title.count > 60 ? "Search results cut titles at about 60 characters." : b.title)
        add(!b.description.isEmpty && (50...160).contains(b.description.count), .warn, b.description.isEmpty ? "No meta description" : "Description: \(b.description.count) characters", b.description.isEmpty ? "Add <meta name=\"description\"> of 50 to 160 characters." : (50...160).contains(b.description.count) ? b.description : "Aim for 50 to 160 characters.")
        add(b.h1.count == 1, .warn, b.h1.count == 1 ? "One h1: “\(b.h1[0])”" : b.h1.isEmpty ? "No h1" : "\(b.h1.count) h1 elements", "Use exactly one h1 that names the page.")
        add(!b.lang.isEmpty, .bad, b.lang.isEmpty ? "No lang attribute" : "Language: \(b.lang)", "Set lang on <html>.")
        add(!b.viewport.isEmpty, .bad, b.viewport.isEmpty ? "No viewport meta" : "Viewport set", "Needed for mobile layouts.")
        add(b.charset, .warn, b.charset ? "Character encoding declared" : "No <meta charset>", "Add <meta charset=\"utf-8\"> first in <head>.")
        add(b.icon, .info, b.icon ? "Favicon present" : "No favicon", "Add <link rel=\"icon\" href=\"/favicon.svg\">.")
        add(!b.og.title.isEmpty && !b.og.image.isEmpty, .info, (!b.og.title.isEmpty && !b.og.image.isEmpty) ? "Social sharing tags present" : "Missing Open Graph title or image", "og:title, og:description and og:image control how links look when shared.")
        add(!b.canonical.isEmpty, .info, b.canonical.isEmpty ? "No canonical link" : "Canonical set", "Useful when the same page has several URLs.")
        add(b.https, .warn, b.https ? "Served securely" : "Not served over https", "Use https in production.")
        add(b.mixedContent == 0, .bad, b.mixedContent == 0 ? "No mixed content" : "\(b.mixedContent) http resources on an https page", "Browsers block or warn about these.")
        add(b.links.noRel == 0, .info, b.links.noRel == 0 ? "External links are safe" : "\(b.links.noRel) target=\"_blank\" links without rel", "Add rel=\"noopener noreferrer\".")
        if b.words < 100 { out.append(WDFinding(level: .info, title: "\(b.words) words of text", detail: "Very little content for search engines to read.")) }
        return out
    }
}

// MARK: - Screen

enum WDAuditTab: String { case access, perf, basics }

struct WDAuditScreen: View {
    let dismiss: () -> Void
    @State private var tab: WDAuditTab
    @State private var model = WDAuditModel.shared
    @State private var selected: UUID?
    @Environment(LauncherNavigation.self) private var navigation

    init(dismiss: @escaping () -> Void, initialTab: WDAuditTab = .access) {
        self.dismiss = dismiss
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Page Audit", subtitle: "Accessibility, performance and basics for a live page") {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    WDField(prompt: "localhost:5173 or https://…", text: $model.urlText, mono: true, identifier: "audit-url").onSubmit { run() }
                    if !model.runnerURLs.isEmpty {
                        Menu {
                            ForEach(model.runnerURLs, id: \.self) { u in Button(u) { model.urlText = u; run() } }
                        } label: { Label("Running", systemImage: "play.rectangle") }
                        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("audit-running")
                    }
                    WDButton(title: busy ? "Auditing…" : "Run audit", symbol: "stethoscope", prominent: true, id: "audit-run") { run() }.disabled(busy)
                }
                HStack(spacing: 8) {
                    WDSegmented(options: [(WDAuditTab.access, "Accessibility" + (model.a11y.map { " (\($0.issues.filter { $0.severity != "info" }.count))" } ?? "")), (.perf, "Performance"), (.basics, "Basics")], selection: $tab, identifier: "audit-tab")
                    Spacer()
                    WDSegmented(options: [(0, "Fit"), (375, "375"), (768, "768"), (1280, "1280")], selection: $model.width, identifier: "audit-width")
                }
                HStack(alignment: .top, spacing: 8) {
                    results.frame(width: 330)
                    page
                }
                .frame(maxHeight: .infinity)
            }
        }
        .onAppear { if model.webView == nil, model.phase == .idle { run() } }
    }

    private var busy: Bool { model.phase == .loading || model.phase == .auditing }
    private func run() { selected = nil; Task { await model.run() } }

    // MARK: Page

    private var page: some View {
        GeometryReader { geo in
            Group {
                if let view = model.webView {
                    WDHostedWebView(view: view).frame(width: model.width == 0 ? geo.size.width : min(CGFloat(model.width), geo.size.width))
                } else {
                    WDEmpty(symbol: "safari", title: "Audit a page", message: "Start a dev server in Project Runner, then press Run audit. Any http or https address works.")
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .overlay { if busy { VStack(spacing: 6) { ProgressView().controlSize(.small); Text(model.phase == .loading ? "Loading the page…" : "Measuring…").font(.system(size: 11.5)) }.padding(12).themedCard(radius: 14) } }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("audit-page")
    }

    // MARK: Results

    @ViewBuilder private var results: some View {
        if case .failed(let message) = model.phase {
            WDEmpty(symbol: "exclamationmark.triangle", title: "Couldn't audit that page", message: message)
        } else if busy {
            VStack { ProgressView().controlSize(.small) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.phase == .idle {
            WDEmpty(symbol: "stethoscope", title: "Nothing audited yet", message: "Press Run audit.")
        } else {
            switch tab {
            case .access: accessList
            case .perf: perfView
            case .basics: findingsList(model.basicsFindings())
            }
        }
    }

    private var accessList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let report = model.a11y {
                    let issues = report.issues.sorted { $0.rank < $1.rank }
                    let errors = issues.filter { $0.severity == "error" }.count, warnings = issues.filter { $0.severity == "warning" }.count
                    HStack(spacing: 5) {
                        if errors > 0 { WDBadge(text: wdPlural(errors, "error"), tint: WDStyle.danger) }
                        if warnings > 0 { WDBadge(text: wdPlural(warnings, "warning"), tint: WDStyle.warn) }
                        if errors + warnings == 0 { WDBadge(text: "No automatic problems found", tint: WDStyle.good) }
                    }
                    ForEach(issues) { issue in
                        let isSelected = selected == issue.id
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: issue.severity == "error" ? "xmark.octagon.fill" : issue.severity == "warning" ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                    .foregroundStyle(issue.severity == "error" ? WDStyle.danger : issue.severity == "warning" ? WDStyle.warn : WDStyle.accent).font(.system(size: 11))
                                Text(issue.message).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                if !issue.wcag.isEmpty { WDBadge(text: "WCAG " + issue.wcag) }
                            }
                            if !issue.fix.isEmpty { Text(issue.fix).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true) }
                            if !issue.selector.isEmpty { Text(issue.selector).font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary).lineLimit(2) }
                            if isSelected && !issue.html.isEmpty {
                                WDButton(title: "Fix this", symbol: "wand.and.stars", id: "audit-fix") {
                                    WDFixService.shared.fixSnippet(language: "html", code: issue.html, finding: issue.message, advice: issue.fix)
                                }
                            }
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(isSelected ? WDStyle.accent.opacity(0.18) : WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { selected = issue.id; model.highlight(issue.selector) }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("audit-issue")
                    }
                    if !report.tabOrder.isEmpty {
                        WDLabel("Keyboard order (\(report.tabOrder.count))").padding(.top, 4)
                        ForEach(Array(report.tabOrder.enumerated()), id: \.element.id) { i, stop in
                            HStack(spacing: 6) {
                                Text("\(i + 1)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(WDStyle.tertiary).frame(width: 22, alignment: .trailing)
                                Text(stop.name).font(.system(size: 11.5)).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(stop.tag).font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { model.highlight(stop.selector) }
                        }
                    }
                } else {
                    Text("The accessibility checks couldn't run.").foregroundStyle(WDStyle.secondary)
                }
            }
            .padding(.trailing, 2)
        }
        .scrollIndicators(.never)
    }

    private var perfView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let p = model.perf {
                    let grid = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
                    LazyVGrid(columns: grid, spacing: 6) {
                        metric("First paint", p.timing.fcp, "ms", good: 1800, poor: 3000)
                        metric("Largest paint", p.timing.lcp, "ms", good: 2500, poor: 4000)
                        metric("Layout shift", p.timing.cls, "", good: 0.1, poor: 0.25)
                        metric("Server reply", p.timing.ttfb, "ms", good: 800, poor: 1800)
                        metric("Loaded", p.timing.load, "ms", good: 3000, poor: 6000)
                        VStack(spacing: 2) {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(p.totalBytes), countStyle: .file)).font(.system(size: 14, weight: .bold, design: .rounded))
                            Text("\(p.requests) requests").font(.system(size: 10)).foregroundStyle(WDStyle.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    findingRows(model.performanceFindings())
                    if !p.resources.isEmpty {
                        WDLabel("Heaviest files").padding(.top, 4)
                        ForEach(p.resources.prefix(8)) { r in
                            HStack(spacing: 6) {
                                Text((r.name as NSString).lastPathComponent.isEmpty ? r.name : (r.name as NSString).lastPathComponent).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                            }
                        }
                    }
                } else { Text("The performance checks couldn't run.").foregroundStyle(WDStyle.secondary) }
            }
        }
        .scrollIndicators(.never)
    }

    private func metric(_ title: String, _ value: Double, _ unit: String, good: Double, poor: Double) -> some View {
        let tint: Color = value <= 0 ? WDStyle.tertiary : value <= good ? WDStyle.good : value <= poor ? WDStyle.warn : WDStyle.danger
        let text = value <= 0 ? "—" : (unit == "ms" ? (value >= 1000 ? String(format: "%.1f s", value / 1000) : "\(Int(value)) ms") : String(format: "%.3f", value))
        return VStack(spacing: 2) {
            Text(text).font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(tint)
            Text(title).font(.system(size: 10)).foregroundStyle(WDStyle.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func findingsList(_ items: [WDFinding]) -> some View {
        ScrollView { VStack(alignment: .leading, spacing: 6) { findingRows(items) } }.scrollIndicators(.never)
    }

    @ViewBuilder private func findingRows(_ items: [WDFinding]) -> some View {
        ForEach(items) { f in
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: f.level == .good ? "checkmark.circle.fill" : f.level == .info ? "info.circle.fill" : f.level == .warn ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(f.level == .good ? WDStyle.good : f.level == .info ? WDStyle.accent : f.level == .warn ? WDStyle.warn : WDStyle.danger).font(.system(size: 12)).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.title).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(f.detail).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityIdentifier("audit-finding")
        }
    }
}
