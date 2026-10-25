import SwiftUI

@MainActor
@Observable
final class WDHTMLPadModel {
    static let shared = WDHTMLPadModel()
    private struct Saved: Codable { var text: String; var scripts: Bool }
    private let file = WDJSONFile<Saved>(name: "html-scratchpad.json", fallback: Saved(text: WDHTMLPadModel.starter, scripts: false))
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    static let starter = """
    <!doctype html>
    <html>
    <head>
      <title>Scratchpad</title>
      <style>
        body { font-family: system-ui, sans-serif; padding: 1.5rem; }
      </style>
    </head>
    <body>
      <div class="header">Welcome</div>
      <img src="cat.jpg">
      <form>
        <input type="text" name="email" placeholder="Email">
        <button>Send</button>
      </form>
      <a href="#">click here</a>
    </body>
    </html>
    """

    var text: String { didSet { scheduleSave(); scheduleCheck() } }
    var allowScripts: Bool { didSet { scheduleSave() } }
    var issues: [WDHTMLIssue] = []
    var previous: String?

    init() {
        let s = file.load()
        text = s.text
        allowScripts = s.scripts
        issues = WDHTMLChecker.check(s.text)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [text, allowScripts, file] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            file.save(Saved(text: text, scripts: allowScripts))
        }
    }

    private func scheduleCheck() {
        checkTask?.cancel()
        checkTask = Task { [self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let snapshot = text
            let found = await Task.detached { WDHTMLChecker.check(snapshot) }.value
            if !Task.isCancelled { issues = found }
        }
    }

    /// A full document for the preview; fragments are wrapped so they render sensibly.
    var previewHTML: String {
        let lower = text.lowercased()
        if lower.contains("<html") || lower.contains("<!doctype") || lower.contains("<body") { return text }
        return "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>body{font-family:system-ui,sans-serif;padding:1rem;line-height:1.5}</style></head><body>\(text)</body></html>"
    }

    func replacePage(_ code: String) {
        previous = text
        text = code
    }

    func restore() {
        if let p = previous { text = p; previous = nil }
    }

    func apply(_ fix: WDHTMLIssue.Fix) {
        previous = text
        text = WDHTMLChecker.apply(fix, to: text)
    }
}

struct WDHTMLScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDHTMLPadModel.shared
    @State private var handle = WDEditorHandle()
    @State private var side: Side = .preview
    @State private var filter: Filter = .all
    enum Side: String { case preview, checks }
    enum Filter: String { case all, errors, warnings }

    var body: some View {
        @Bindable var model = model
        WDPage(title: "HTML Scratchpad", subtitle: "Live preview with an accessibility and semantics check") {
            HStack(spacing: 6) {
                Menu {
                    Section("New page") { ForEach(WDBoilerplates.pages) { b in Button(b.name) { model.replacePage(b.code); side = .preview } } }
                } label: { Label("Pages", systemImage: "doc") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("html-pages")
                Menu {
                    Section("Forms") { ForEach(WDBoilerplates.forms) { b in Button(b.name.replacingOccurrences(of: "Form: ", with: "")) { handle.insert(b.code + "\n") } } }
                    Section("Elements") { ForEach(WDBoilerplates.elements) { b in Button(b.name) { handle.insert(b.code + "\n") } } }
                } label: { Label("Insert", systemImage: "plus.square") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("html-insert")
            }
        } content: {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    WDSegmented(options: [(Side.preview, "Preview"), (.checks, "Checks (\(model.issues.count))")], selection: $side, identifier: "html-side")
                    summary
                    Spacer(minLength: 4)
                    if model.previous != nil { WDButton(title: "Undo last change", symbol: "arrow.uturn.backward", id: "html-restore") { model.restore() } }
                    Toggle("Run scripts", isOn: $model.allowScripts).toggleStyle(.checkbox).font(.system(size: 11.5))
                        .accessibilityIdentifier("html-scripts")
                    WDIconButton(symbol: "doc.on.doc", label: "Copy HTML") { wdCopy(model.text, navigation, message: "HTML copied") }
                }
                HStack(spacing: 8) {
                    WDCodeEditor(text: $model.text, language: .html, handle: handle, identifier: "html-editor")
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                        .frame(maxWidth: .infinity)
                    Group {
                        if side == .preview {
                            WDWebView(html: model.previewHTML, allowScripts: model.allowScripts, identifier: "html-preview")
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                        } else { checks }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var summary: some View {
        let e = model.issues.filter { $0.severity == .error }.count
        let w = model.issues.filter { $0.severity == .warning }.count
        return HStack(spacing: 5) {
            if e > 0 { WDBadge(text: wdPlural(e, "error"), tint: WDStyle.danger) }
            if w > 0 { WDBadge(text: wdPlural(w, "warning"), tint: WDStyle.warn) }
            if e == 0 && w == 0 && !model.text.wdTrimmed.isEmpty { WDBadge(text: "no problems found", tint: WDStyle.good) }
        }
    }

    private var shown: [WDHTMLIssue] {
        switch filter {
        case .all: model.issues
        case .errors: model.issues.filter { $0.severity == .error }
        case .warnings: model.issues.filter { $0.severity != .info }
        }
    }

    private var checks: some View {
        VStack(spacing: 6) {
            WDSegmented(options: [(Filter.all, "All"), (.warnings, "Errors & warnings"), (.errors, "Errors")], selection: $filter, identifier: "html-filter")
                .frame(maxWidth: .infinity, alignment: .leading)
            if shown.isEmpty {
                WDEmpty(symbol: "checkmark.seal", title: model.issues.isEmpty ? "Looking good" : "Nothing at this level", message: "Checks cover alt text, headings, labels, links, landmarks, tables and obsolete markup. Color contrast is in CSS Tools.")
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(shown) { issue in
                            Group {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Image(systemName: icon(issue.severity)).foregroundStyle(color(issue.severity)).font(.system(size: 11))
                                        Text(issue.message).font(.system(size: 12, weight: .semibold)).multilineTextAlignment(.leading)
                                        Spacer(minLength: 4)
                                        Text("line \(issue.line)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                                    }
                                    Text(issue.hint).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.leading)
                                    if let fix = issue.fix {
                                        WDButton(title: fix.title, symbol: "wand.and.stars", id: "html-fix") { model.apply(fix) }
                                    } else {
                                        WDButton(title: "Fix this", symbol: "wand.and.stars", id: "html-ai-fix") {
                                            WDFixService.shared.fix(language: "html", text: model.text, startLine: issue.line, endLine: issue.line, finding: issue.message, advice: issue.hint) { new in
                                                var lines = model.text.components(separatedBy: "\n")
                                                guard issue.line >= 1, issue.line <= lines.count else { return }
                                                model.previous = model.text
                                                lines.replaceSubrange((issue.line - 1)..<issue.line, with: new)
                                                model.text = lines.joined(separator: "\n")
                                            }
                                        }
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                                .onTapGesture { handle.reveal(line: issue.line, column: issue.column) }
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel("\(issue.message), line \(issue.line)")
                                .accessibilityIdentifier("html-issue")
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func icon(_ s: WDHTMLIssue.Severity) -> String { s == .error ? "xmark.octagon.fill" : s == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill" }
    private func color(_ s: WDHTMLIssue.Severity) -> Color { s == .error ? WDStyle.danger : s == .warning ? WDStyle.warn : WDStyle.accent }
}
