import SwiftUI

// A browsable catalog of vanilla JavaScript demos. Every demo is plain HTML, CSS and JS with no libraries, runs in the
// toolkit's isolated web view, and can be edited, copied or sent to the JavaScript Lab.

enum WDDemoCategory: String, CaseIterable, Identifiable {
    case practical, fun, dom, async, webAPIs, animation, data, language
    var id: String { rawValue }

    var title: String {
        switch self {
        case .practical: "Practical"
        case .fun: "Fun & Games"
        case .dom: "DOM"
        case .async: "Async"
        case .webAPIs: "Web APIs"
        case .animation: "Animation"
        case .data: "Data"
        case .language: "Language"
        }
    }

    var symbol: String {
        switch self {
        case .practical: "wrench.and.screwdriver"
        case .fun: "gamecontroller"
        case .dom: "rectangle.3.group"
        case .async: "clock.arrow.2.circlepath"
        case .webAPIs: "globe"
        case .animation: "wand.and.stars"
        case .data: "tablecells"
        case .language: "curlybraces"
        }
    }

    var tint: Color {
        switch self {
        case .practical: .blue
        case .fun: .pink
        case .dom: .orange
        case .async: .purple
        case .webAPIs: .teal
        case .animation: .indigo
        case .data: .green
        case .language: .yellow
        }
    }
}

enum WDDemoLevel: Int, CaseIterable, Identifiable {
    case simple, moderate, advanced
    var id: Int { rawValue }
    var title: String { ["Simple", "Moderate", "Advanced"][rawValue] }
    var tint: Color { [Color.green, Color.orange, Color.red][rawValue] }
}

struct WDDemo: Identifiable, Hashable {
    let id: String
    let title: String
    let blurb: String
    let category: WDDemoCategory
    let level: WDDemoLevel
    var tags: [String] = []
    var html = ""
    var css = ""
    /// True when the demo reaches the internet; those run with the network on, everything else with it blocked.
    var network = false
    let js: String

    var hasPage: Bool { !html.isEmpty }

    /// One complete page, for pasting into a file.
    var fullPage: String { WDDemo.page(html: html, css: css, js: js) }

    static func page(html: String, css: String, js: String) -> String {
        let safeJS = js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let safeCSS = css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Demo</title>\(css.isEmpty ? "" : "\n  <style>\n\(safeCSS)\n  </style>")
        </head>
        <body>
        \(html.isEmpty ? "" : html + "\n")\(js.isEmpty ? "" : "<script type=\"module\">\n\(safeJS)\n</script>\n")</body>
        </html>
        """
    }
}

enum WDDemoCatalog {
    static let all: [WDDemo] = practical + fun + dom + asynchronous + webAPIs + animation + data + language

    static func demo(id: String) -> WDDemo? { all.first { $0.id == id } }
}

/// What the user changed in a demo's code this session (never written to disk).
struct WDDemoDraft: Equatable {
    var js: String
    var html: String
    var css: String
}

@MainActor
@Observable
final class WDDemoModel {
    static let shared = WDDemoModel()

    struct Saved: Codable {
        var favorites: [String] = []
        var last: String?
        var category: String?
        var level: Int?
    }

    var query = ""
    var category: WDDemoCategory? { didSet { persist() } }
    var level: WDDemoLevel? { didSet { persist() } }
    var favoritesOnly = false
    var selectedID: String? { didSet { persist() } }
    var favorites: Set<String>
    var drafts: [String: WDDemoDraft] = [:]
    var allowNetwork = true

    private let file = WDJSONFile<Saved>(name: "js-examples.json", fallback: Saved())

    init() {
        let saved = file.load()
        favorites = Set(saved.favorites)
        selectedID = saved.last.flatMap { WDDemoCatalog.demo(id: $0) != nil ? $0 : nil }
        category = saved.category.flatMap(WDDemoCategory.init(rawValue:))
        level = saved.level.flatMap(WDDemoLevel.init(rawValue:))
    }

    private func persist() {
        file.save(Saved(favorites: favorites.sorted(), last: selectedID, category: category?.rawValue, level: level?.rawValue))
    }

    var selected: WDDemo? { selectedID.flatMap { WDDemoCatalog.demo(id: $0) } }

    var filtered: [WDDemo] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return WDDemoCatalog.all.filter { demo in
            if let category, demo.category != category { return false }
            if let level, demo.level != level { return false }
            if favoritesOnly, !favorites.contains(demo.id) { return false }
            guard !words.isEmpty else { return true }
            let haystack = (demo.title + " " + demo.blurb + " " + demo.tags.joined(separator: " ") + " " + demo.category.title + " " + demo.level.title).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    func toggleFavorite(_ demo: WDDemo) {
        if favorites.contains(demo.id) { favorites.remove(demo.id) } else { favorites.insert(demo.id) }
        persist()
    }

    // MARK: Code being viewed

    func draft(for demo: WDDemo) -> WDDemoDraft { drafts[demo.id] ?? WDDemoDraft(js: demo.js, html: demo.html, css: demo.css) }

    func isEdited(_ demo: WDDemo) -> Bool { drafts[demo.id].map { $0 != WDDemoDraft(js: demo.js, html: demo.html, css: demo.css) } ?? false }

    func setDraft(_ draft: WDDemoDraft, for demo: WDDemo) {
        if draft == WDDemoDraft(js: demo.js, html: demo.html, css: demo.css) { drafts[demo.id] = nil } else { drafts[demo.id] = draft }
    }

    func reset(_ demo: WDDemo) { drafts[demo.id] = nil }

    // MARK: Running

    /// What actually runs. A demo with no page of its own gets an output panel that mirrors console.log onto the page,
    /// so every demo is shown working on an HTML page, not only in the console.
    static func runnable(_ code: WDDemoDraft) -> (js: String, html: String, css: String) {
        guard code.html.wdTrimmed.isEmpty else { return (code.js + "\n;void 0;", code.html, code.css) }
        let shim = #"""
        (() => { const out = document.getElementById("fl-out"); if (!out) return;
          for (const level of ["log", "info", "warn", "error"]) { const orig = console[level];
            console[level] = (...args) => { orig(...args); const row = document.createElement("div"); row.className = "fl-" + level;
              row.textContent = args.map((a) => typeof a === "string" ? a : window.__fmt(a)).join(" "); out.append(row); }; } })();
        """#
        let html = #"<p class="fl-note">Console output, shown live on the page</p><div id="fl-out"></div>"#
        let css = ".fl-note { margin: 0 0 .5rem; font: 600 .72rem system-ui; letter-spacing: .04em; text-transform: uppercase; color: #6b7280; } #fl-out { font: 12.5px/1.5 ui-monospace, monospace; white-space: pre-wrap; word-break: break-word; } #fl-out div { padding: 2px 0; border-bottom: 1px solid #f1f5f9; } .fl-warn { color: #b45309; } .fl-error { color: #b91c1c; }" + code.css
        return (shim + "\n" + code.js + "\n;void 0;", html, css)
    }

    /// Runs a demo on the given runner. Each screen owns its runner, so closing one never stops another.
    func run(_ demo: WDDemo, on runner: WDJSRunner) {
        let page = Self.runnable(draft(for: demo))
        let wantsNetwork = demo.network && allowNetwork
        Task { await runner.run(js: page.js, html: page.html, css: page.css, network: wantsNetwork) }
    }

    func sendToLab(_ demo: WDDemo) {
        let code = draft(for: demo)
        WDJSLabModel.shared.s.js = code.js
        WDJSLabModel.shared.s.html = code.html
        WDJSLabModel.shared.s.css = code.css
        WDJSLabModel.shared.s.network = demo.network
    }
}
