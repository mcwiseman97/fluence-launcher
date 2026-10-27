import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let wdDemos = LauncherTool(
        id: "wd-demos", title: "JS Examples",
        summary: "A catalog of runnable vanilla JavaScript demos, from simple to advanced: practical helpers, games, DOM, async, web APIs and animation. Run, edit and copy any of them",
        symbol: "curlybraces.square", tint: .yellow,
        keywords: ["javascript", "js", "examples", "demos", "vanilla js", "snippets", "code examples", "learn javascript", "games", "dom", "async", "animation", "practice", "recipes", "cookbook"],
        hasSettingsPage: false,
        screen: { dismiss in AnyView(WDDemosScreen(dismiss: dismiss)) }
    )
}

/// The catalog in a window of its own: the list on the left, the code and a live result on the right.
@MainActor
enum WDDemoWindow {
    private static let window = ToolWindow(
        title: "JS Examples", size: NSSize(width: 1180, height: 760), minSize: NSSize(width: 820, height: 480),
        autosaveName: "FluenceJSExamplesWindow"
    ) { close in AnyView(WDDemosScreen(dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

private enum WDDemoOutput: String { case result, console }

struct WDDemosScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var model = WDDemoModel.shared
    @State private var runner = WDJSRunner()
    /// In the launcher the list and a demo take turns; in a window they sit side by side.
    @State private var showDetail = false
    @State private var output: WDDemoOutput = .console
    @State private var source: WDDemoSource = .js

    var body: some View {
        WDPage(title: "JS Examples", subtitle: subtitle) {
            HStack(spacing: 6) {
                if !windowed && showDetail {
                    WDButton(title: "All demos", symbol: "chevron.left", id: "jsx-back") { leaveDetail() }
                }
                if !windowed { OpenInWindowButton(title: "Open JS Examples", identifier: "jsx-open-window") { WDDemoWindow.show() } }
            }
        } content: {
            if windowed {
                HStack(alignment: .top, spacing: 12) {
                    browser.frame(width: 300)
                    detailOrPlaceholder.frame(maxWidth: .infinity)
                }
            } else if showDetail, model.selected != nil {
                detailOrPlaceholder
            } else {
                browser
            }
        }
        .environment(\.wdBackAction, !windowed && showDetail ? { leaveDetail() } : nil)
        .onAppear {
            // The window opens on the last demo viewed; the launcher opens on the list.
            if windowed, let demo = model.selected { start(demo) }
        }
        .onDisappear { runner.stop(); runner.clear() }
    }

    private var subtitle: String {
        if windowed || !showDetail { return "\(WDDemoCatalog.all.count) runnable vanilla JavaScript demos, from simple to advanced" }
        return model.selected?.title ?? ""
    }

    // MARK: Choosing

    private func choose(_ demo: WDDemo) {
        model.selectedID = demo.id
        showDetail = true
        start(demo)
    }

    private func start(_ demo: WDDemo) {
        source = .js
        output = .result
        runner.clear()
        model.run(demo, on: runner)
    }

    private func leaveDetail() {
        showDetail = false
        runner.stop(); runner.clear()
    }

    // MARK: Browser

    private var browser: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                WDField(prompt: "Search demos: debounce, canvas, fetch…", text: $model.query, identifier: "jsx-search")
                WDIconButton(symbol: model.favoritesOnly ? "star.fill" : "star", label: model.favoritesOnly ? "Show All" : "Show Starred", tint: model.favoritesOnly ? .yellow : nil) {
                    model.favoritesOnly.toggle()
                }
            }
            categoryChips
            HStack(spacing: 8) {
                WDSegmented(options: [(Optional<WDDemoLevel>.none, "Any level")] + WDDemoLevel.allCases.map { (Optional($0), $0.title) },
                            selection: $model.level, identifier: "jsx-level")
                Spacer(minLength: 0)
                Text(wdPlural(model.filtered.count, "demo")).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
            }
            list
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                chip(title: "All", symbol: "square.grid.2x2", tint: WDStyle.accent, selected: model.category == nil) { model.category = nil }
                ForEach(WDDemoCategory.allCases) { category in
                    chip(title: category.title, symbol: category.symbol, tint: category.tint, selected: model.category == category) {
                        model.category = model.category == category ? nil : category
                    }
                }
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chip(title: String, symbol: String, tint: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                Text(title).lineLimit(1).fixedSize()
            }
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : tint)
            .background(Capsule().fill(selected ? tint : tint.opacity(0.13)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("jsx-cat-" + title.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "&", with: "and"))
    }

    @ViewBuilder private var list: some View {
        let demos = model.filtered
        if demos.isEmpty {
            WDEmpty(symbol: model.favoritesOnly ? "star" : "magnifyingglass", title: model.favoritesOnly ? "No starred demos" : "No demos match",
                    message: model.favoritesOnly ? "Press the star on a demo to keep it here." : "Try a shorter search, or choose All categories and Any level.")
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(demos) { demo in row(demo) }
                }
                .padding(.bottom, 2)
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ demo: WDDemo) -> some View {
        let selected = windowed && model.selectedID == demo.id
        return Button { choose(demo) } label: {
            HStack(spacing: 9) {
                Image(systemName: demo.category.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(demo.category.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(demo.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        if model.favorites.contains(demo.id) { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow) }
                    }
                    Text(demo.blurb).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                WDBadge(text: demo.level.title, tint: demo.level.tint)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? WDStyle.accent.opacity(0.16) : WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? WDStyle.accent.opacity(0.6) : WDStyle.cardStroke, lineWidth: selected ? 1.2 : 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(demo.title), \(demo.level.title), \(demo.category.title)")
        .accessibilityIdentifier("jsx-row-" + demo.id)
    }

    // MARK: Detail

    @ViewBuilder private var detailOrPlaceholder: some View {
        if let demo = model.selected {
            detail(demo).id(demo.id)
        } else {
            WDEmpty(symbol: "curlybraces.square", title: "Pick a demo",
                    message: "Each one is plain HTML, CSS and JavaScript with no libraries. Run it, change the code and run again, then copy what you need.")
        }
    }

    private func detail(_ demo: WDDemo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(demo.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                    WDBadge(text: demo.category.title, tint: demo.category.tint)
                    WDBadge(text: demo.level.title, tint: demo.level.tint)
                    if demo.network { WDBadge(text: "Needs internet", tint: .blue) }
                    if model.isEdited(demo) { WDBadge(text: "Edited", tint: WDStyle.warn) }
                    Spacer(minLength: 0)
                }
                Text(demo.blurb).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
            }
            controls(demo)
            HStack(alignment: .top, spacing: 8) {
                codePane(demo).frame(maxWidth: .infinity)
                outputPane(demo).frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func controls(_ demo: WDDemo) -> some View {
        @Bindable var model = model
        let draft = model.draft(for: demo)
        return HStack(spacing: 6) {
            WDButton(title: runner.running ? "Running…" : "Run", symbol: "play.fill", prominent: true, id: "jsx-run") {
                output = .result
                runner.clear()
                model.run(demo, on: runner)
            }
            .keyboardShortcut(.return, modifiers: .command)
            WDButton(title: "Copy code", symbol: "doc.on.doc", id: "jsx-copy") { wdCopy(draft.js, navigation, message: "JavaScript copied") }
            Menu {
                Button("Copy JavaScript") { wdCopy(draft.js, navigation, message: "JavaScript copied") }
                if !draft.html.isEmpty { Button("Copy HTML") { wdCopy(draft.html, navigation, message: "HTML copied") } }
                if !draft.css.isEmpty { Button("Copy CSS") { wdCopy(draft.css, navigation, message: "CSS copied") } }
                Divider()
                Button("Copy as one HTML page") { wdCopy(WDDemo.page(html: draft.html, css: draft.css, js: draft.js), navigation, message: "Page copied") }
            } label: { Text("Copy as…") }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("jsx-copy-as")
            WDIconButton(symbol: model.favorites.contains(demo.id) ? "star.fill" : "star", label: model.favorites.contains(demo.id) ? "Unstar" : "Star", tint: model.favorites.contains(demo.id) ? .yellow : nil) {
                model.toggleFavorite(demo)
            }
            Spacer(minLength: 4)
            if demo.network {
                Toggle("Internet", isOn: $model.allowNetwork).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize()
                    .help("Let this demo's fetch calls reach the internet. Every other demo runs with the network blocked.")
                    .accessibilityIdentifier("jsx-network")
            }
            if model.isEdited(demo) {
                WDButton(title: "Reset", symbol: "arrow.uturn.backward", id: "jsx-reset") { model.reset(demo); start(demo) }
            }
            Menu {
                Button("Open in JavaScript Lab") { openInLab(demo) }
                if runner.webView != nil { Button("Stop the page") { runner.stop() } }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("jsx-more")
        }
    }

    private func openInLab(_ demo: WDDemo) {
        model.sendToLab(demo)
        if windowed { AppDelegate.shared?.openTool("wd-js") } else { navigation.path.append(.tool("wd-js")) }
    }

    // MARK: Code

    private func codePane(_ demo: WDDemo) -> some View {
        let sources: [WDDemoSource] = [.js] + (demo.html.isEmpty ? [] : [.html]) + (demo.css.isEmpty ? [] : [.css])
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if sources.count > 1 {
                    WDSegmented(options: sources.map { ($0, $0.title) }, selection: $source, identifier: "jsx-source")
                } else {
                    WDLabel("JavaScript")
                }
                Spacer(minLength: 0)
                Text("Edit freely, then press Run (⌘↩)").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
            }
            WDCodeEditor(text: binding(demo, source), language: source.language, identifier: "jsx-editor-" + source.rawValue)
                .id(demo.id + source.rawValue)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        }
    }

    private func binding(_ demo: WDDemo, _ source: WDDemoSource) -> Binding<String> {
        Binding(
            get: { model.draft(for: demo)[keyPath: source.keyPath] },
            set: { value in
                var draft = model.draft(for: demo)
                draft[keyPath: source.keyPath] = value
                model.setDraft(draft, for: demo)
            }
        )
    }

    // MARK: Result

    private func outputPane(_ demo: WDDemo) -> some View {
        VStack(spacing: 6) {
            HStack {
                WDSegmented(options: [(WDDemoOutput.result, "Result"), (.console, "Console\(runner.entries.isEmpty ? "" : " (\(runner.entries.count))")")], selection: $output, identifier: "jsx-output")
                Spacer(minLength: 0)
                if output == .console, !runner.entries.isEmpty {
                    WDIconButton(symbol: "doc.on.doc", label: "Copy Output") { wdCopy(runner.entries.map(\.text).joined(separator: "\n"), navigation, message: "Output copied") }
                    WDIconButton(symbol: "trash", label: "Clear Output") { runner.clear() }
                }
            }
            if output == .result { resultView(demo) } else { consoleView }
        }
    }

    @ViewBuilder private func resultView(_ demo: WDDemo) -> some View {
        Group {
            if let view = runner.webView {
                WDHostedWebView(view: view)
            } else {
                WDEmpty(symbol: "play.rectangle", title: "Nothing running", message: "Press Run to load the page.")
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("jsx-result")
    }

    private var consoleView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if runner.entries.isEmpty {
                        Text(runner.running ? "Running…" : "console.log output appears here.").font(.system(size: 11.5)).foregroundStyle(WDStyle.tertiary).padding(10)
                    }
                    ForEach(runner.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(prefix(entry.level)).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color(entry.level)).frame(width: 12)
                            Text(entry.text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(color(entry.level)).textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(entry.level == .error ? WDStyle.danger.opacity(0.1) : entry.level == .warn ? WDStyle.warn.opacity(0.1) : .clear)
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: runner.entries.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("jsx-console")
    }

    private func prefix(_ level: WDConsoleEntry.Level) -> String {
        switch level { case .error: "✕"; case .warn: "▲"; case .result: "←"; case .info: "ℹ"; default: "›" }
    }

    private func color(_ level: WDConsoleEntry.Level) -> Color {
        switch level { case .error: WDStyle.danger; case .warn: WDStyle.warn; case .result, .info: WDStyle.accent; case .debug: WDStyle.secondary; default: .primary }
    }
}

enum WDDemoSource: String {
    case js, html, css
    var title: String { switch self { case .js: "JS"; case .html: "HTML"; case .css: "CSS" } }
    var language: WDLanguage { switch self { case .js: .js; case .html: .html; case .css: .css } }
    var keyPath: WritableKeyPath<WDDemoDraft, String> { switch self { case .js: \.js; case .html: \.html; case .css: \.css } }
}
