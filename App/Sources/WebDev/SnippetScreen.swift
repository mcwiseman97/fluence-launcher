import FluenceAI
import SwiftUI

struct WDSavedSnippet: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var prompt: String
    var html: String
    var css: String
    var js: String
    var notes: String
    var date = Date()
}

@MainActor
@Observable
final class WDSnippetModel {
    static let shared = WDSnippetModel()

    var prompt = ""
    var options: WDSnippetHarness.Options { didSet { saveOptions() } }
    var providerID = "gemini"
    var modelName = ""
    var raw = ""
    var parsed = WDSnippetHarness.Parsed()
    var issues: [WDSnippetIssue] = []
    var applied: [String] = []
    var generating = false
    var error: String?
    var saved: [WDSavedSnippet]
    var turns: [ChatTurn] = []
    var lastRequest = ""
    let runner = WDJSRunner()
    @ObservationIgnored private var task: Task<Void, Never>?
    private let savedFile = WDJSONFile<[WDSavedSnippet]>(name: "snippets.json", fallback: [])
    private let optionsFile = WDJSONFile<WDSnippetHarness.Options>(name: "snippet-options.json", fallback: WDSnippetHarness.Options())

    static let anthropicModels = ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-1"]
    static let starters = [
        "A responsive pricing section with three plans, the middle one highlighted",
        "An accessible confirm-delete dialog using the native dialog element",
        "A product list fetched from an API with loading, error and empty states",
        "A sign-up form with live validation messages for email and password",
        "A site header with navigation that becomes a menu on small screens",
        "A dark mode toggle that remembers the choice in localStorage",
        "Accessible tabs with arrow-key navigation",
        "An image gallery grid that opens each photo in a dialog",
        "A cart count badge that updates from localStorage",
    ]

    init() {
        options = optionsFile.load()
        saved = savedFile.load()
        // The provider chosen in AI settings; else the first hosted one that has a key (Gemini first); else Gemini, which asks for a key.
        let ai = AISettings.shared
        if !ai.defaultProviderID.isEmpty { providerID = ai.defaultProviderID }
        else if let keyed = ["gemini", "anthropic", "openai"].compactMap({ ai.provider(id: $0) }).first(where: { ai.hasKey($0) }) { providerID = keyed.id }
        else { providerID = "gemini" }
    }

    private func saveOptions() { optionsFile.save(options) }

    var settings: AISettings { AISettings.shared }
    var provider: ProviderConfig { settings.provider(id: providerID) ?? .gemini }
    var effectiveModel: String { modelName.isEmpty ? (provider.model.isEmpty ? (provider.id == "anthropic" ? "claude-sonnet-5-5" : "") : provider.model) : modelName }
    var usable: Bool { settings.isUsable(provider) }
    var hasResult: Bool { parsed.hasCode }
    var refining: Bool { !turns.isEmpty && hasResult }

    var modelChoices: [String] {
        var list = provider.id == "anthropic" ? Self.anthropicModels : []
        for m in settings.discoveredModels[provider.id] ?? [] where !list.contains(m) { list.append(m) }
        if !provider.model.isEmpty, !list.contains(provider.model) { list.insert(provider.model, at: 0) }
        return list
    }

    func newSnippet() {
        stop()
        turns = []; raw = ""; parsed = .init(); issues = []; applied = []; error = nil; prompt = ""
        runner.stop(); runner.clear()
    }

    func stop() {
        task?.cancel()
        task = nil
        generating = false
    }

    func generate() {
        let request = prompt.wdTrimmed
        guard !request.isEmpty, !generating else { return }
        guard usable else { error = AIError.missingKey(provider: provider.name).localizedDescription; return }
        error = nil
        let message = WDSnippetHarness.userMessage(request, options, refining: refining)
        let outgoing = ConversationTrimmer.trim(turns + [ChatTurn(role: .user, content: message)], maxCharacters: 40_000, maxMessages: 8)
        lastRequest = request
        generating = true
        raw = ""
        let provider = self.provider
        var model = effectiveModel
        let needsDiscovery = provider.isLocal && provider.model.isEmpty && modelName.isEmpty
        task = Task { [weak self] in
            guard let self else { return }
            let client = settings.client(for: provider)
            do {
                if needsDiscovery {
                    // Local servers have no fixed model name: use the first one they report.
                    model = try await client.listModels().first ?? ""
                    if model.isEmpty { throw AIError.stream("No models are installed on \(provider.name). Pull one first (for Ollama: ollama pull llama3.2).") }
                }
                for try await piece in client.stream(turns: outgoing, system: WDSnippetHarness.systemPrompt, model: model) {
                    raw += piece
                    parsed = WDSnippetHarness.parse(raw)
                }
                guard !Task.isCancelled else { generating = false; return }
                if raw.wdTrimmed.isEmpty { throw AIError.stream("The model sent an empty reply.") }
                finish(request: request, message: message)
            } catch {
                self.error = error.localizedDescription
                generating = false
            }
        }
    }

    /// Applies the safe fixes, runs the checks and remembers the exchange so the next request refines it.
    private func finish(request: String, message: String) {
        var result = WDSnippetHarness.parse(raw)
        guard result.hasCode else {
            error = "The reply didn't contain any code blocks. Try rephrasing the request."
            generating = false
            return
        }
        let fixed = WDSnippetLint.autoFix(html: result.html, css: result.css, js: result.js)
        result.html = fixed.html; result.css = fixed.css; result.js = fixed.js
        applied = fixed.applied
        parsed = result
        runChecks()
        // Keep the corrected code in the conversation, so a follow-up starts from what the user sees.
        var memory = result.summary + "\n"
        if !result.html.isEmpty { memory += "```html\n\(result.html)\n```\n" }
        if !result.css.isEmpty { memory += "```css\n\(result.css)\n```\n" }
        if !result.js.isEmpty { memory += "```js\n\(result.js)\n```\n" }
        if !result.notes.isEmpty { memory += "## Notes\n\(result.notes)" }
        turns.append(ChatTurn(role: .user, content: message))
        turns.append(ChatTurn(role: .assistant, content: memory))
        prompt = ""
        generating = false
        runner.stop(); runner.clear()
    }

    func runChecks() { issues = WDSnippetLint.run(html: parsed.html, css: parsed.css, js: parsed.js) }

    var problems: [WDSnippetIssue] { issues.filter { $0.severity != .info } }

    /// A follow-up asking the model to resolve what the checks found.
    func askToFix() {
        let list = problems.map { "- [\($0.language)] \($0.message): \($0.advice)" }.joined(separator: "\n")
        prompt = "Fix these problems found by the standards check, and change nothing else:\n" + list
        generate()
    }

    func save() {
        guard hasResult else { return }
        let title = String((lastRequest.isEmpty ? parsed.summary : lastRequest).prefix(70))
        saved.insert(WDSavedSnippet(title: title, prompt: lastRequest, html: parsed.html, css: parsed.css, js: parsed.js, notes: parsed.notes), at: 0)
        if saved.count > 100 { saved.removeLast() }
        savedFile.save(saved)
    }

    func open(_ s: WDSavedSnippet) {
        stop()
        parsed = WDSnippetHarness.Parsed(summary: s.title, html: s.html, css: s.css, js: s.js, notes: s.notes)
        turns = []; applied = []; error = nil; lastRequest = s.prompt
        runChecks()
    }

    func delete(_ s: WDSavedSnippet) {
        saved.removeAll { $0.id == s.id }
        savedFile.save(saved)
    }

    var fullPage: String { WDSnippetHarness.page(html: parsed.html, css: parsed.css, js: parsed.js) }

    func runPreview(network: Bool) {
        runner.clear()
        let script = parsed.js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let body = parsed.html + (parsed.js.isEmpty ? "" : "\n<script type=\"module\">\n\(script)\n</script>")
        Task { await runner.run(js: "", html: body, css: parsed.css, network: network) }
    }
}

// MARK: - Screen

enum WDSnippetTab: String { case code, preview, checks, notes }

struct WDSnippetScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDSnippetModel.shared
    @State private var index = WDRefIndex.shared
    @State private var tab: WDSnippetTab = .code
    @State private var network = true
    @State private var showSaved = false
    @State private var keyDraft = ""
    @State private var keyError: String?

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Snippet Generator", subtitle: "Describe it in plain words, get standards-checked HTML, CSS and JS") {
            HStack(spacing: 6) {
                providerMenu
                optionsMenu
                WDIconButton(symbol: "clock.arrow.circlepath", label: "Saved Snippets") { showSaved.toggle() }
                    .popover(isPresented: $showSaved) { savedList }
                WDIconButton(symbol: "square.and.pencil", label: "New Snippet") { model.newSnippet() }
            }
        } content: {
            HStack(alignment: .top, spacing: 10) {
                promptPane.frame(width: 240)
                resultPane.frame(maxWidth: .infinity)
            }
        }
        .task { await index.load() }
    }

    // MARK: Header controls

    private var providerMenu: some View {
        Menu {
            ForEach(model.settings.providers.filter { model.settings.isUsable($0) || $0.id == "gemini" }) { p in
                Menu(p.name) {
                    let models = p.id == model.providerID ? model.modelChoices : (p.id == "anthropic" ? WDSnippetModel.anthropicModels : (model.settings.discoveredModels[p.id] ?? [p.model].filter { !$0.isEmpty }))
                    ForEach(models, id: \.self) { m in Button(m) { model.providerID = p.id; model.modelName = m } }
                    if p.id != "anthropic" { Button("Refresh model list") { Task { await model.settings.discoverModels(for: p) } } }
                }
            }
        } label: {
            Label(model.provider.name.replacingOccurrences(of: " (local)", with: "").replacingOccurrences(of: "Google ", with: "") + " · " + (model.effectiveModel.isEmpty ? "auto" : model.effectiveModel), systemImage: "cpu").lineLimit(1).truncationMode(.middle).frame(maxWidth: 210)
        }
        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("snip-model")
    }

    private var optionsMenu: some View {
        @Bindable var model = model
        return Menu {
            Toggle("Vite project (ES modules)", isOn: $model.options.vite)
            Toggle("Baseline widely available only", isOn: $model.options.widelyOnly)
            Toggle("Light and dark mode", isOn: $model.options.darkMode)
            Toggle("Responsive layout", isOn: $model.options.responsive)
            Toggle("Add code comments", isOn: $model.options.comments)
        } label: { Label("Rules", systemImage: "checklist") }
        .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("snip-rules")
    }

    // MARK: Prompt

    private var promptPane: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                WDLabel(model.refining ? "Change it" : "What do you need?")
                Spacer()
                Menu {
                    ForEach(WDSnippetModel.starters, id: \.self) { s in Button(s) { model.prompt = s } }
                } label: { Text("Ideas") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("snip-ideas")
            }
            TextEditor(text: $model.prompt)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                .overlay(alignment: .topLeading) {
                    if model.prompt.isEmpty {
                        Text(model.refining ? "e.g. make the cards horizontal on wide screens" : "e.g. a responsive card grid for camping gear with an Add to cart button")
                            .font(.system(size: 13)).foregroundStyle(WDStyle.tertiary).padding(12).allowsHitTesting(false)
                    }
                }
                .frame(maxHeight: .infinity)
                .accessibilityIdentifier("snip-prompt")
            if let error = model.error {
                Text(error).font(.system(size: 11.5)).foregroundStyle(WDStyle.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityIdentifier("snip-error")
            }
            HStack(spacing: 6) {
                if model.generating {
                    WDButton(title: "Stop", symbol: "stop.fill", tint: WDStyle.danger, id: "snip-stop") { model.stop() }
                    ProgressView().controlSize(.small)
                } else {
                    WDButton(title: model.refining ? "Update" : "Generate", symbol: "sparkles", prominent: true, id: "snip-generate") { model.generate() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(model.prompt.wdTrimmed.isEmpty)
                }
                Spacer()
            }
            Text("Code comes from \(model.provider.name). Your request is sent there; nothing else is.").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary)
        }
    }

    // MARK: Results

    @ViewBuilder private var resultPane: some View {
        if !model.usable && !model.hasResult {
            keyCard
        } else if !model.hasResult && !model.generating {
            WDEmpty(symbol: "sparkles", title: "Describe what you want",
                    message: "Claude is held to modern, accessible, standards-based HTML, CSS and JavaScript, and every answer is checked against the Web Reference rules before you see it.")
        } else if !model.hasResult {
            VStack(spacing: 8) { ProgressView().controlSize(.small); Text("Writing the snippet…").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    WDSegmented(options: [(WDSnippetTab.code, "Code"), (.preview, "Sandbox"), (.checks, model.problems.isEmpty ? "Checks ✓" : "Checks (\(model.problems.count))"), (.notes, "Notes")], selection: $tab, identifier: "snip-tab")
                    Spacer(minLength: 4)
                    if !model.generating { WDIconButton(symbol: "star", label: "Save Snippet") { model.save(); navigation.show("Saved to your snippets.") } }
                }
                if !model.parsed.summary.isEmpty { Text(model.parsed.summary).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                switch tab {
                case .code: codeTab
                case .preview: previewTab
                case .checks: checksTab
                case .notes: notesTab
                }
            }
        }
    }

    private var keyCard: some View {
        WDCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Add your \(model.provider.name) API key", systemImage: "key.fill").font(.system(size: 14, weight: .semibold))
                Text("It is saved in the macOS Keychain, not in any file or preference, and is sent only to \(model.provider.name) with your requests.")
                    .font(.system(size: 12)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                SecureField("Paste API key", text: $keyDraft).textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 7).background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityIdentifier("snip-key")
                if let keyError { Text(keyError).font(.system(size: 11.5)).foregroundStyle(WDStyle.danger) }
                HStack(spacing: 8) {
                    WDButton(title: "Save key", symbol: "lock.fill", prominent: true, id: "snip-save-key") { saveKey() }.disabled(keyDraft.wdTrimmed.isEmpty)
                    WDButton(title: "Other providers…", id: "snip-providers") {
                        SettingsNavigator.shared.request = "tool-ask-ai"
                        AppDelegate.shared?.openSettingsHandler?()
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func saveKey() {
        do {
            try model.settings.setKey(keyDraft, for: model.provider)
            keyDraft = ""; keyError = nil; model.error = nil
        } catch { keyError = error.localizedDescription }
    }

    private var codeTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                block("HTML", model.parsed.html, .html)
                block("CSS", model.parsed.css, .css)
                block("JavaScript", model.parsed.js, .js)
                HStack(spacing: 8) {
                    WDButton(title: "Copy all as one page", symbol: "doc.on.doc", id: "snip-copy-page") { wdCopy(model.fullPage, navigation, message: "Page copied") }
                    Menu {
                        if !model.parsed.js.isEmpty || !model.parsed.html.isEmpty {
                            Button("HTML Scratchpad") {
                                WDHTMLPadModel.shared.replacePage(model.fullPage)
                                WDHTMLPadModel.shared.allowScripts = true
                                navigation.path.append(.tool("wd-html"))
                            }
                        }
                        if !model.parsed.css.isEmpty {
                            Button("CSS Playground") {
                                WDCSSModel.shared.state.html = model.parsed.html
                                WDCSSModel.shared.state.css = model.parsed.css
                                WDPrefs.shared.set("playground", for: "css.tab")
                                navigation.path.append(.tool("wd-css"))
                            }
                        }
                    } label: { Label("Open in…", systemImage: "arrow.up.forward.app") }
                    .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("snip-open")
                    Spacer(minLength: 0)
                }
            }
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private func block(_ title: String, _ code: String, _ language: WDLanguage) -> some View {
        if !code.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WDStyle.secondary)
                WDCodeBlock(text: code, language: language).accessibilityIdentifier("snip-code-" + title.lowercased())
            }
        }
    }

    private var previewTab: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                WDButton(title: model.runner.running ? "Running…" : "Run", symbol: "play.fill", prominent: true, id: "snip-run") { model.runPreview(network: network) }
                Toggle("Network", isOn: $network).toggleStyle(.checkbox).font(.system(size: 11.5)).fixedSize().help("Let the snippet's fetch calls reach the internet")
                Spacer()
                Text("Runs in an isolated web view, as a module script.").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
            }
            Group {
                if let view = model.runner.webView { WDHostedWebView(view: view) } else { WDEmpty(symbol: "play.rectangle", title: "Try it here", message: "Press Run to see the HTML, CSS and JavaScript working together.") }
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .accessibilityIdentifier("snip-preview")
            if !model.runner.entries.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(model.runner.entries) { e in
                            Text(e.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(e.level == .error ? WDStyle.danger : e.level == .warn ? WDStyle.warn : Color.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(6)
                }
                .frame(maxHeight: 70)
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .onAppear { if model.runner.webView == nil { model.runPreview(network: network) } }
        .onDisappear { model.runner.stop() }
    }

    private var checksTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if model.problems.isEmpty { WDBadge(text: "Passes the standards check", tint: WDStyle.good) } else { WDBadge(text: wdPlural(model.problems.count, "problem"), tint: WDStyle.warn) }
                    Spacer()
                    if !model.problems.isEmpty && !model.generating {
                        WDButton(title: "Ask Claude to fix these", symbol: "wand.and.stars", id: "snip-ask-fix") { model.askToFix() }
                    }
                }
                if !model.applied.isEmpty {
                    WDBanner(text: "Fixed automatically: " + model.applied.joined(separator: "; ") + ".", tint: WDStyle.good)
                }
                ForEach(model.issues) { issue in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : issue.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                .foregroundStyle(issue.severity == .error ? WDStyle.danger : issue.severity == .warning ? WDStyle.warn : WDStyle.accent).font(.system(size: 11))
                            Text(issue.message).font(.system(size: 12, weight: .semibold))
                            WDBadge(text: issue.language.uppercased())
                            Spacer(minLength: 0)
                        }
                        Text(issue.advice).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                        if let ref = issue.reference, index.byID[ref] != nil {
                            WDButton(title: "See the modern way", symbol: "text.book.closed", id: "snip-see-modern") {
                                index.pendingSelection = ref
                                navigation.path.append(.tool("wd-ref"))
                            }
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityIdentifier("snip-issue")
                }
                let support = WDSnippetLint.support(html: model.parsed.html, css: model.parsed.css, js: model.parsed.js, index: index)
                if !support.isEmpty {
                    WDLabel("Browser support of what this uses").padding(.top, 4)
                    ForEach(support) { s in
                        HStack(spacing: 8) {
                            Text(s.label).font(.system(size: 12))
                            Spacer()
                            if let b = s.item?.baseline {
                                WDBadge(text: b.label, tint: b == .widely ? WDStyle.good : b == .newly ? WDStyle.accent : WDStyle.warn)
                                if let chrome = s.item?.support.first(where: { $0.browser == "Safari" }) { Text("Safari \(chrome.version)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.tertiary) }
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("snip-checks")
    }

    private var notesTab: some View {
        ScrollView {
            Group {
                if model.parsed.notes.isEmpty {
                    Text(model.generating ? "Notes arrive after the code." : "No notes for this snippet.").foregroundStyle(WDStyle.secondary)
                } else if let attributed = try? AttributedString(markdown: model.parsed.notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                    Text(attributed).textSelection(.enabled)
                } else {
                    Text(model.parsed.notes).textSelection(.enabled)
                }
            }
            .font(.system(size: 12.5)).frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var savedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Saved snippets").font(.headline)
            if model.saved.isEmpty { Text("Press the star on a result to keep it here.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(model.saved) { s in
                        HStack(spacing: 8) {
                            Button { model.open(s); showSaved = false; tab = .code } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).font(.system(size: 12, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(s.date.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                            Button { model.delete(s) } label: { Image(systemName: "trash").font(.system(size: 11)) }.buttonStyle(.plain).foregroundStyle(WDStyle.danger).accessibilityLabel("Delete")
                        }
                        .padding(7).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }.frame(maxHeight: 260)
        }
        .padding(14).frame(width: 320)
    }
}
