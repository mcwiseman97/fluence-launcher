import AppKit
import SwiftUI

struct WDJSExample { let name: String; let js: String; let html: String; let css: String }

enum WDJSExamples {
    static let all: [WDJSExample] = [
        WDJSExample(name: "Array methods", js: """
        const items = [
          { name: "Tent", price: 120, packed: true },
          { name: "Stove", price: 45, packed: false },
          { name: "Lantern", price: 22, packed: true },
        ];

        const packed = items.filter((item) => item.packed);
        const total = items.reduce((sum, item) => sum + item.price, 0);

        console.log("packed:", packed.map((i) => i.name));
        console.log("total:", total);
        console.table(items);
        items.toSorted((a, b) => a.price - b.price)
        """, html: "", css: ""),
        WDJSExample(name: "DOM and events", js: """
        const list = document.querySelector("#list");
        const button = document.querySelector("#add");
        let count = 0;

        button.addEventListener("click", () => {
          const li = document.createElement("li");
          li.textContent = `Item ${++count}`;
          list.append(li);
          console.log("added", li);
        });

        button.click();   // click it from code; or press the button in Preview
        """, html: "<button id=\"add\" type=\"button\">Add item</button>\n<ul id=\"list\"></ul>", css: "button { padding: 0.5rem 1rem; }"),
        WDJSExample(name: "fetch JSON (async/await)", js: """
        const response = await fetch("https://jsonplaceholder.typicode.com/todos/1");
        if (!response.ok) throw new Error(`HTTP ${response.status}`);
        const todo = await response.json();
        console.log(todo);
        console.log("title:", todo.title);
        """, html: "", css: ""),
        WDJSExample(name: "Promises and timers", js: """
        const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

        console.log("start");
        wait(300).then(() => console.log("after 300 ms"));
        Promise.all([wait(100).then(() => "a"), wait(200).then(() => "b")])
          .then((values) => console.log("all:", values));
        queueMicrotask(() => console.log("microtask runs before timers"));
        console.log("end of script");
        """, html: "", css: ""),
        WDJSExample(name: "Form validation", js: """
        const form = document.querySelector("form");
        const email = form.elements.email;

        email.value = "not-an-email";
        console.log("valid?", email.checkValidity());
        console.log("message:", email.validationMessage);

        email.value = "me@example.com";
        console.log("valid now?", email.checkValidity());
        console.log(Object.fromEntries(new FormData(form)));
        """, html: "<form>\n  <label>Email <input name=\"email\" type=\"email\" required></label>\n</form>", css: "label { display: grid; gap: 0.25rem; }"),
        WDJSExample(name: "Classes and localStorage", js: """
        class Cart {
          #items = [];
          add(name, price) { this.#items.push({ name, price }); return this; }
          get total() { return this.#items.reduce((s, i) => s + i.price, 0); }
          toJSON() { return this.#items; }
        }

        const cart = new Cart().add("Tent", 120).add("Lantern", 22);
        localStorage.setItem("cart", JSON.stringify(cart));
        console.log("saved:", localStorage.getItem("cart"));
        console.log("total:", cart.total);
        """, html: "", css: ""),
    ]
}

enum WDJSLabTab: String { case console, regex, json }

@MainActor
@Observable
final class WDJSLabModel {
    static let shared = WDJSLabModel()
    struct Saved: Codable {
        var js = WDJSExamples.all[0].js
        var html = ""
        var css = ""
        var pattern = #"(?<user>[\w.+-]+)@(?<domain>[\w-]+\.[\w.]+)"#
        var flags = "g"
        var text = "Write to ada@example.com or grace@navy.mil.\nNot this: @nope, nobody@."
        var replacement = "$<user> at $<domain>"
        var useReplace = false
        var json = "{\n  \"name\": \"Sleep Outside\",\n  \"tags\": [\"tents\", \"packs\"],\n  \"price\": 129.99,\n  \"inStock\": true,\n  \"dims\": null\n}"
        var network = true
        var live = false
    }
    private let file = WDJSONFile<Saved>(name: "js-lab.json", fallback: Saved())
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    var s: Saved { didSet { saveTask?.cancel(); saveTask = Task { [s, file] in try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { file.save(s) } } } }
    let runner = WDJSRunner()
    init() { s = file.load() }
}

struct WDJSLabScreen: View {
    let dismiss: () -> Void
    var initialTab: WDJSLabTab = .console
    @State private var tab: WDJSLabTab
    @State private var model = WDJSLabModel.shared

    init(dismiss: @escaping () -> Void, initialTab: WDJSLabTab = .console) {
        self.dismiss = dismiss
        self.initialTab = initialTab
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        WDPage(title: "JavaScript Lab", subtitle: "Console with a live DOM, regex tester and JSON formatter") {
            VStack(spacing: 8) {
                WDSegmented(options: [(WDJSLabTab.console, "Console"), (.regex, "Regex"), (.json, "JSON")], selection: $tab, identifier: "js-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    switch tab {
                    case .console: WDConsolePane(model: model)
                    case .regex: WDRegexPane(model: model)
                    case .json: WDJSONPane(model: model)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

// MARK: - Console

struct WDConsolePane: View {
    @Bindable var model: WDJSLabModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var source: Source = .js
    @State private var output: Output = .console
    @State private var handle = WDEditorHandle()
    @State private var liveTask: Task<Void, Never>?
    enum Source: String { case js, html, css }
    enum Output: String { case console, preview }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDButton(title: model.runner.running ? "Running…" : "Run", symbol: "play.fill", prominent: true, id: "js-run") { run() }
                    .keyboardShortcut(.return, modifiers: .command)
                WDSegmented(options: [(Source.js, "JS"), (.html, "HTML"), (.css, "CSS")], selection: $source, identifier: "js-source")
                Menu {
                    ForEach(WDJSExamples.all, id: \.name) { ex in
                        Button(ex.name) { model.s.js = ex.js; model.s.html = ex.html; model.s.css = ex.css; source = .js; run() }
                    }
                } label: { Label("Examples", systemImage: "square.stack") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("js-examples")
                Spacer(minLength: 4)
                Toggle("Live", isOn: $model.s.live).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize().help("Run again shortly after you stop typing").accessibilityIdentifier("js-live")
                Toggle("Network", isOn: $model.s.network).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize().help("Let scripts use fetch to reach the internet").accessibilityIdentifier("js-network")
            }
            HStack(spacing: 8) {
                editor.frame(maxWidth: .infinity)
                VStack(spacing: 6) {
                    HStack {
                        WDSegmented(options: [(Output.console, "Console"), (.preview, "DOM preview")], selection: $output, identifier: "js-output")
                        Spacer()
                        if output == .console {
                            WDIconButton(symbol: "doc.on.doc", label: "Copy Output") { wdCopy(model.runner.entries.map(\.text).joined(separator: "\n"), navigation, message: "Output copied") }
                            WDIconButton(symbol: "trash", label: "Clear Output") { model.runner.clear() }
                        }
                    }
                    if output == .console { consoleView } else { previewView }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .onChange(of: model.s.js) { scheduleLive() }
        .onChange(of: model.s.html) { scheduleLive() }
        .onChange(of: model.s.css) { scheduleLive() }
        .onAppear { if model.runner.entries.isEmpty && model.runner.webView == nil { run() } }
        .onDisappear { liveTask?.cancel(); model.runner.stop() }
    }

    private func run() {
        liveTask?.cancel()
        Task { await model.runner.run(js: model.s.js, html: model.s.html, css: model.s.css, network: model.s.network) }
    }

    private func scheduleLive() {
        guard model.s.live else { return }
        liveTask?.cancel()
        liveTask = Task { try? await Task.sleep(for: .milliseconds(700)); if !Task.isCancelled { run() } }
    }

    private var editor: some View {
        Group {
            switch source {
            case .js: WDCodeEditor(text: $model.s.js, language: .js, handle: handle, identifier: "js-editor")
            case .html: WDCodeEditor(text: $model.s.html, language: .html, handle: handle, identifier: "js-html-editor")
            case .css: WDCodeEditor(text: $model.s.css, language: .css, handle: handle, identifier: "js-css-editor")
            }
        }
        .id(source)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var consoleView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.runner.entries.isEmpty {
                        Text(model.runner.running ? "Running…" : "console.log output appears here. Press Run (⌘↩).").font(.system(size: 11.5)).foregroundStyle(WDStyle.tertiary).padding(10)
                    }
                    ForEach(model.runner.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(prefix(entry.level)).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color(entry.level)).frame(width: 12)
                            Text(entry.text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(color(entry.level)).textSelection(.enabled)
                            Spacer(minLength: 0)
                            if let line = entry.line, line > 0 {
                                Button("line \(line)") { source = .js; handle.reveal(line: line) }.buttonStyle(.plain).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.accent)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(background(entry.level))
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: model.runner.entries.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityIdentifier("js-console")
    }

    private var previewView: some View {
        Group {
            if let view = model.runner.webView { WDHostedWebView(view: view) } else { WDEmpty(symbol: "safari", title: "Nothing rendered yet", message: "Press Run to load your HTML, CSS and script.") }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func prefix(_ l: WDConsoleEntry.Level) -> String {
        switch l { case .error: "✕"; case .warn: "▲"; case .result: "←"; case .info: "ℹ"; default: "›" }
    }
    private func color(_ l: WDConsoleEntry.Level) -> Color {
        switch l { case .error: WDStyle.danger; case .warn: WDStyle.warn; case .result: WDStyle.accent; case .info: WDStyle.accent; case .debug: WDStyle.secondary; default: .primary }
    }
    private func background(_ l: WDConsoleEntry.Level) -> Color {
        switch l { case .error: WDStyle.danger.opacity(0.1); case .warn: WDStyle.warn.opacity(0.1); default: .clear }
    }
}

/// Shows a web view that something else owns.
struct WDHostedWebView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.addSubview(view)
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        return container
    }
    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            container.addSubview(view)
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
        }
    }
}

// MARK: - Regex

struct WDRegexPane: View {
    @Bindable var model: WDJSLabModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var outcome = WDRegexOutcome()
    @State private var evalTask: Task<Void, Never>?
    @State private var showCheatsheet = false

    static let patterns: [(String, String, String)] = [
        ("Email address", #"[\w.+-]+@[\w-]+\.[\w.-]+"#, "g"),
        ("Web URL", #"https?:\/\/[^\s/$.?#].[^\s]*"#, "gi"),
        ("US phone number", #"\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}"#, "g"),
        ("Hex color", #"#(?:[0-9a-f]{3}){1,2}\b"#, "gi"),
        ("ISO date (YYYY-MM-DD)", #"\b\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])\b"#, "g"),
        ("Password: 8+ with a letter and a digit", #"^(?=.*[A-Za-z])(?=.*\d).{8,}$"#, "m"),
        ("HTML tag", #"<\/?([a-z][a-z0-9-]*)\b[^>]*>"#, "gi"),
        ("Words", #"\b[\w']+\b"#, "g"),
    ]
    static let allFlags: [(String, String)] = [("g", "global: all matches"), ("i", "ignore case"), ("m", "multiline: ^ and $ match each line"), ("s", "dotAll: . matches newlines"), ("u", "unicode"), ("y", "sticky")]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("/").font(.system(size: 15, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                WDField(prompt: "pattern", text: $model.s.pattern, mono: true, identifier: "regex-pattern")
                Text("/").font(.system(size: 15, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                ForEach(Self.allFlags, id: \.0) { flag, help in
                    Button(flag) { toggle(flag) }
                        .buttonStyle(WDChipStyle(prominent: model.s.flags.contains(flag)))
                        .help(help).accessibilityIdentifier("regex-flag-" + flag).accessibilityValue(model.s.flags.contains(flag) ? "on" : "off")
                }
                Menu {
                    ForEach(Self.patterns, id: \.0) { p in Button(p.0) { model.s.pattern = p.1; model.s.flags = p.2 } }
                } label: { Label("Patterns", systemImage: "text.magnifyingglass") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("regex-patterns")
                WDIconButton(symbol: "questionmark.circle", label: "Cheat Sheet") { showCheatsheet.toggle() }
                    .popover(isPresented: $showCheatsheet) { cheatsheet }
            }
            if let error = outcome.error {
                WDBanner(text: error, tint: WDStyle.danger).accessibilityIdentifier("regex-error")
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 6) {
                    HStack {
                        WDLabel("Test text")
                        Spacer()
                        Text(summary).font(.system(size: 11)).foregroundStyle(outcome.matches.isEmpty ? WDStyle.secondary : WDStyle.good).accessibilityIdentifier("regex-summary")
                    }
                    WDCodeEditor(text: $model.s.text, language: .plain, identifier: "regex-text", highlights: outcome.matches.map { NSRange(location: $0.index, length: $0.end - $0.index) })
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 6) {
                    HStack {
                        WDLabel("Matches")
                        Spacer()
                        Toggle("Replace", isOn: $model.s.useReplace).toggleStyle(.checkbox).font(.system(size: 11.5)).accessibilityIdentifier("regex-replace-toggle")
                    }
                    if model.s.useReplace {
                        WDField(prompt: "Replacement, e.g. $1 or $<name>", text: $model.s.replacement, mono: true, identifier: "regex-replacement")
                        if let replaced = outcome.replaced { WDCodeBlock(text: replaced, maxHeight: 70).accessibilityIdentifier("regex-replaced") }
                    }
                    matchList
                    HStack(spacing: 6) {
                        WDButton(title: "Copy /regex/", symbol: "doc.on.doc", id: "regex-copy") { wdCopy(literal, navigation, message: "Regex copied") }
                        WDButton(title: "Copy matchAll code", id: "regex-copy-code") { wdCopy(code, navigation, message: "Code copied") }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .onChange(of: model.s.pattern) { evaluate() }
        .onChange(of: model.s.flags) { evaluate() }
        .onChange(of: model.s.text) { evaluate() }
        .onChange(of: model.s.replacement) { evaluate() }
        .onChange(of: model.s.useReplace) { evaluate() }
        .onAppear { evaluate() }
    }

    private var summary: String {
        if outcome.error != nil { return "" }
        return wdPlural(outcome.matches.count, "match").replacingOccurrences(of: "matchs", with: "matches") + (outcome.truncated ? " (first 1000)" : "")
    }

    private var matchList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if outcome.matches.isEmpty && outcome.error == nil {
                    Text("No matches.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(8)
                }
                ForEach(outcome.matches.prefix(200)) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("#\(m.id + 1)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                            Text(m.text.isEmpty ? "(empty match)" : m.text).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).lineLimit(2).textSelection(.enabled)
                            Spacer()
                            Text("\(m.index)–\(m.end)").font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                        }
                        ForEach(Array(m.named.enumerated()), id: \.offset) { _, g in
                            Text("\(g.0): \(g.1 ?? "undefined")").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.accent)
                        }
                        if m.named.isEmpty {
                            ForEach(Array(m.groups.enumerated()), id: \.offset) { i, g in
                                Text("$\(i + 1): \(g ?? "undefined")").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.accent)
                            }
                        }
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
    }

    private var literal: String { "/" + model.s.pattern.replacingOccurrences(of: "/", with: "\\/") + "/" + model.s.flags }
    private var code: String {
        "const regex = \(literal.contains("g") || true ? literal : literal);\nconst text = `…`;\n\n" + (model.s.flags.contains("g")
            ? "for (const match of text.matchAll(regex)) {\n  console.log(match[0], match.index, match.groups);\n}\n"
            : "const match = text.match(regex);\nconsole.log(match?.[0], match?.groups);\n")
    }

    private func toggle(_ flag: String) {
        if model.s.flags.contains(flag) { model.s.flags = model.s.flags.replacingOccurrences(of: flag, with: "") } else { model.s.flags += flag }
        model.s.flags = String(model.s.flags.sorted { Self.allFlags.map(\.0).firstIndex(of: String($0)) ?? 0 < Self.allFlags.map(\.0).firstIndex(of: String($1)) ?? 0 })
    }

    private func evaluate() {
        evalTask?.cancel()
        evalTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if model.s.pattern.isEmpty { outcome = WDRegexOutcome(); return }
            let result = await WDRegexEngine.shared.evaluate(pattern: model.s.pattern, flags: model.s.flags, text: model.s.text, replacement: model.s.useReplace ? model.s.replacement : nil)
            if !Task.isCancelled { outcome = result }
        }
    }

    private var cheatsheet: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("JavaScript regex cheat sheet").font(.headline)
            ForEach([("\\d \\w \\s", "digit, word character, whitespace (capital = the opposite)"), ("[abc] [^abc] [a-z]", "one of, none of, a range"), (". ^ $", "any character, start, end"),
                     ("* + ? {2,4}", "0+, 1+, optional, between 2 and 4"), ("*? +?", "lazy: as few as possible"), ("(a|b)", "capture group, alternatives"),
                     ("(?<name>…)", "named group; use $<name> to replace"), ("(?:…)", "group without capturing"), ("(?=…) (?!…)", "lookahead: must / must not follow"),
                     ("(?<=…) (?<!…)", "lookbehind: must / must not precede"), ("\\b", "word boundary"), ("\\1  \\k<name>", "reuse an earlier group")], id: \.0) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.0).font(.system(size: 11.5, weight: .semibold, design: .monospaced)).frame(width: 130, alignment: .leading)
                    Text(row.1).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                }
            }
        }
        .padding(14).frame(width: 440)
    }
}

// MARK: - JSON

struct WDJSONPane: View {
    @Bindable var model: WDJSLabModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var handle = WDEditorHandle()
    @State private var view: ViewMode = .formatted
    @State private var indent = "  "
    @State private var sortKeys = false
    enum ViewMode: String { case formatted, tree }

    private var parsed: Result<WDJSONValue, WDJSONError> { WDJSON.parse(model.s.json) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                WDButton(title: "Format", symbol: "text.alignleft", prominent: true, id: "json-format") { apply { WDJSON.print($0, indent: indent, sortKeys: sortKeys) } }
                WDButton(title: "Minify", symbol: "arrow.down.right.and.arrow.up.left", id: "json-minify") { apply { WDJSON.print($0, indent: nil, sortKeys: sortKeys) } }
                WDButton(title: "Fix common mistakes", symbol: "wand.and.stars", id: "json-repair") { model.s.json = WDJSON.repair(model.s.json) }
                Toggle("Sort keys", isOn: $sortKeys).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize().accessibilityIdentifier("json-sort")
                WDSegmented(options: [("  ", "2"), ("    ", "4"), ("\t", "Tab")], selection: $indent, identifier: "json-indent")
                Spacer(minLength: 4)
                WDButton(title: "Paste", symbol: "doc.on.clipboard", id: "json-paste") { if let s = NSPasteboard.general.string(forType: .string) { model.s.json = s } }
                WDButton(title: "Copy", symbol: "doc.on.doc", id: "json-copy") {
                    if case .success(let v) = parsed { wdCopy(WDJSON.print(v, indent: indent, sortKeys: sortKeys), navigation, message: "Formatted JSON copied") } else { wdCopy(model.s.json, navigation) }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                WDCodeEditor(text: $model.s.json, language: .json, handle: handle, identifier: "json-input")
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                    .frame(maxWidth: .infinity)
                VStack(spacing: 6) {
                    switch parsed {
                    case .success(let value):
                        HStack(spacing: 6) {
                            WDBadge(text: "Valid JSON", tint: WDStyle.good).accessibilityIdentifier("json-status")
                            Text(stats(value)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            Spacer()
                            WDSegmented(options: [(ViewMode.formatted, "Formatted"), (.tree, "Tree")], selection: $view, identifier: "json-view")
                        }
                        if view == .tree { WDJSONTree(value: value) } else { WDCodeBlock(text: WDJSON.print(value, indent: indent, sortKeys: sortKeys), language: .json) }
                    case .failure(let error):
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                WDBadge(text: "Invalid JSON", tint: WDStyle.danger).accessibilityIdentifier("json-status")
                                Text("line \(error.line), column \(error.column)").font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                            }
                            Text(error.message).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("json-error")
                            HStack(spacing: 6) {
                                WDButton(title: "Go to the error", symbol: "arrow.right.to.line", id: "json-goto") { handle.reveal(line: error.line, column: error.column) }
                                WDButton(title: "Try to fix it", symbol: "wand.and.stars", prominent: true, id: "json-repair2") { model.s.json = WDJSON.repair(model.s.json) }
                            }
                            Text("The fixer handles comments, trailing commas, single quotes and unquoted keys. Check the result before using it.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
                            Spacer()
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(WDStyle.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func apply(_ transform: (WDJSONValue) -> String) {
        if case .success(let v) = parsed { model.s.json = transform(v) }
    }

    private func stats(_ v: WDJSONValue) -> String {
        func walk(_ v: WDJSONValue, _ depth: Int) -> (nodes: Int, depth: Int) {
            switch v {
            case .object(let o): return o.reduce((1, depth)) { let r = walk($1.value, depth + 1); return ($0.0 + r.nodes, max($0.1, r.depth)) }
            case .array(let a): return a.reduce((1, depth)) { let r = walk($1, depth + 1); return ($0.0 + r.nodes, max($0.1, r.depth)) }
            default: return (1, depth)
            }
        }
        let w = walk(v, 1)
        return "\(v.typeName) · \(wdPlural(w.nodes, "value")) · depth \(w.depth) · \(ByteCountFormatter.string(fromByteCount: Int64(model.s.json.utf8.count), countStyle: .file))"
    }
}
