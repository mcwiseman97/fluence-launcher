import AppKit
import FluenceAI
import SwiftUI

// MARK: - Findings

struct WDAuditFinding: Identifiable, Hashable {
    let id = UUID()
    var language: String
    var severity: WDSnippetIssue.Severity
    var message: String
    var advice: String
    var startLine: Int
    var endLine: Int
    var reference: String?
}

enum WDCodeAudit {
    static func detect(_ text: String, fileName: String? = nil) -> String {
        if let ext = fileName.map({ ($0 as NSString).pathExtension.lowercased() }) {
            if ["html", "htm"].contains(ext) { return "html" }
            if ext == "css" { return "css" }
            if ["js", "mjs", "cjs", "jsx"].contains(ext) { return "js" }
        }
        let t = text.wdTrimmed
        if t.hasPrefix("<") { return "html" }
        if t.range(of: #"\b(function|const|let|var|=>|import|export|document\.)"#, options: .regularExpression) != nil { return "js" }
        if t.range(of: #"[^{}]+\{[^{}]*:[^{}]*;?[^{}]*\}"#, options: .regularExpression) != nil { return "css" }
        return "js"
    }

    private static func lineStarts(_ text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for u in text.utf16 { offset += 1; if u == 10 { starts.append(offset) } }
        return starts
    }

    private static func line(of offset: Int, _ starts: [Int]) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= offset { lo = mid } else { hi = mid - 1 } }
        return lo + 1
    }

    /// `siblingText` is the other files of a folder (HTML and JS), used to spot CSS classes nothing refers to.
    static func audit(_ text: String, language: String, siblingText: String = "") -> [WDAuditFinding] {
        guard !text.wdTrimmed.isEmpty else { return [] }
        let ns = text as NSString
        let starts = lineStarts(text)
        var out: [WDAuditFinding] = []
        func add(_ sev: WDSnippetIssue.Severity, _ msg: String, _ advice: String, _ start: Int, _ end: Int? = nil, ref: String? = nil) {
            let f = WDAuditFinding(language: language, severity: sev, message: msg, advice: advice, startLine: start, endLine: max(start, end ?? start), reference: ref)
            if !out.contains(where: { $0.message == f.message && $0.startLine == f.startLine }) { out.append(f) }
        }
        // Shared standards rules, with every match located.
        for rule in WDSnippetLint.rules where rule.language == language || rule.language == "all" {
            guard let re = try? NSRegularExpression(pattern: rule.pattern, options: rule.options) else { continue }
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(40) {
                add(rule.severity, rule.message, rule.advice, line(of: m.range.location, starts), line(of: max(m.range.location, NSMaxRange(m.range) - 1), starts), ref: rule.reference)
            }
        }
        func regex(_ pattern: String, _ opts: NSRegularExpression.Options = [], _ body: (NSTextCheckingResult) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return }
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(60) { body(m) }
        }
        switch language {
        case "html":
            for i in WDHTMLChecker.check(text) {
                add(WDSnippetIssue.Severity(rawValue: i.severity.rawValue) ?? .info, i.message, i.hint, i.line, i.line)
            }
            // Inline <script> and <style> blocks are audited as JS and CSS, at their real line numbers.
            regex(#"<(script|style)(?![^>]*\ssrc=)[^>]*>([\s\S]*?)</\1>"#, [.caseInsensitive]) { m in
                let kind = ns.substring(with: m.range(at: 1)).lowercased() == "script" ? "js" : "css"
                let body = ns.substring(with: m.range(at: 2))
                let base = line(of: m.range(at: 2).location, starts) - 1
                for f in audit(body, language: kind) where !["html"].contains(f.language) {
                    add(f.severity, f.message, f.advice, f.startLine + base, f.endLine + base, ref: f.reference)
                }
            }
        case "css":
            var seen: [String: Int] = [:]
            regex(#"([^{}@][^{}]*)\{([^{}]*)\}"#) { m in
                let selector = ns.substring(with: m.range(at: 1)).split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ;"))
                let body = ns.substring(with: m.range(at: 2))
                let startOffset = m.range(at: 1).location + (ns.substring(with: m.range(at: 1)).prefix { $0.isWhitespace || $0 == ";" }.count)
                let l1 = line(of: startOffset, starts), l2 = line(of: NSMaxRange(m.range) - 1, starts)
                if selector.isEmpty || selector.hasPrefix("from") || selector.hasPrefix("to") || selector.hasSuffix("%") { return }
                if body.wdTrimmed.isEmpty { add(.info, "Empty rule “\(selector)”", "Remove it, or add the declarations it was meant to have.", l1, l2) }
                if let first = seen[selector] { add(.warning, "Duplicate selector “\(selector)” (first on line \(first))", "Merge the two rules so the final styles are easy to follow.", l1, l2) } else { seen[selector] = l1 }
                if selector.contains("#") && !selector.hasPrefix("@") { add(.info, "ID selector in “\(selector)”", "IDs are hard to override. Prefer a class.", l1, l1) }
                let parts = selector.split(whereSeparator: { $0 == " " || $0 == ">" || $0 == "+" || $0 == "~" }).count
                if parts > 4 { add(.info, "Selector is \(parts) levels deep", "Deep selectors are brittle and slow to override. Give the target a class.", l1, l1) }
                var props: [String: Int] = [:]
                for decl in body.split(separator: ";") {
                    let name = decl.split(separator: ":", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                    if name.isEmpty || name.hasPrefix("--") { continue }
                    props[name, default: 0] += 1
                    if props[name] == 2 { add(.info, "“\(name)” is set twice in “\(selector)”", "The later value wins. Remove the one you don't want.", l1, l2) }
                }
            }
            if !siblingText.isEmpty {
                var reported = Set<String>()
                regex(#"\.([A-Za-z_][\w-]*)"#) { m in
                    let cls = ns.substring(with: m.range(at: 1))
                    let ln = line(of: m.range.location, starts)
                    // Skip decimals like 0.5 and classes already reported.
                    if m.range.location > 0, (ns.character(at: m.range.location - 1) as unichar) >= 48, (ns.character(at: m.range.location - 1) as unichar) <= 57 { return }
                    if reported.contains(cls) || siblingText.contains(cls) { return }
                    reported.insert(cls)
                    add(.info, "Class “.\(cls)” isn't used by the HTML or JS", "It may be dead code. Remove it if nothing needs it.", ln, ln)
                }
            }
        case "js":
            regex(#"[^=!<>+\-*/%&|^]\s(==|!=)\s[^=]"#) { m in
                let ln = line(of: m.range.location + 1, starts)
                add(.warning, "Loose equality (\((ns.substring(with: m.range) as String).contains("!=") ? "!=" : "=="))", "Use === or !== so values of different types are never treated as equal.", ln, ln)
            }
            regex(#"catch\s*(\([^)]*\))?\s*\{\s*\}"#) { m in add(.warning, "Empty catch block", "Errors disappear silently. Log them or show a message.", line(of: m.range.location, starts), line(of: NSMaxRange(m.range) - 1, starts)) }
            regex(#"(?i)(api[_-]?key|secret|token|password)\s*[:=]\s*['"][A-Za-z0-9_\-+/=]{16,}['"]"#) { m in
                let ln = line(of: m.range.location, starts)
                add(.error, "Possible secret in the code", "Keys in front-end code are public. Read it from import.meta.env.VITE_… and keep real secrets on a server.", ln, ln)
            }
            regex(#"\bconsole\.(log|debug)\("#) { m in let ln = line(of: m.range.location, starts); add(.info, "Leftover console.log", "Remove debugging output before you submit.", ln, ln) }
            regex(#"\.then\([^)]*\)\s*\.then\("#) { _ in }
            regex(#"for\s*\(\s*(?:var|let|const)\s+\w+\s+in\s+\w*(?:s|list|items|array)\b"#) { m in let ln = line(of: m.range.location, starts); add(.info, "for…in over what looks like an array", "for…in walks property names. Use for…of for arrays.", ln, ln) }
        default: break
        }
        return out.sorted { ($0.severity.rawValue, $0.startLine) < ($1.severity.rawValue, $1.startLine) }
    }

    static func range(_ f: WDAuditFinding, in text: String) -> NSRange? {
        let lines = text.components(separatedBy: "\n")
        guard f.startLine >= 1, f.startLine <= lines.count else { return nil }
        var loc = 0
        for i in 0..<(f.startLine - 1) { loc += (lines[i] as NSString).length + 1 }
        var len = 0
        for i in (f.startLine - 1)..<min(f.endLine, lines.count) { len += (lines[i] as NSString).length + 1 }
        return NSRange(location: loc, length: max(0, min(len - 1, (text as NSString).length - loc)))
    }
}

// MARK: - AI fix of one spot

struct WDFixRequest: Identifiable {
    let id = UUID()
    var language: String
    var finding: String
    var advice: String
    var startLine: Int
    var endLine: Int
    var before: [String]
    var context: (before: [String], after: [String])
    /// Writes the replacement into its source; nil when the code can only be copied.
    var apply: (([String]) -> Void)?
}

@MainActor
@Observable
final class WDFixService {
    static let shared = WDFixService()
    enum Phase { case loading, ready, failed(String) }
    var request: WDFixRequest?
    var phase: Phase = .loading
    var after: [String] = []
    var note = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    static let contract = """
    You fix ONE spot in a student's code. Reply with one short sentence saying what you changed, then exactly one fenced code block (use the same language tag) containing the replacement for ONLY the lines marked TARGET. Keep the indentation. Do not repeat the context lines. Do not change anything that the finding does not require. If the fix needs a change elsewhere (for example a matching id in the CSS), say so in the sentence. If the TARGET lines are correct as they are, return them unchanged and say why.
    """

    func fix(language: String, text: String, startLine: Int, endLine: Int, finding: String, advice: String, apply: (([String]) -> Void)?) {
        let lines = text.components(separatedBy: "\n")
        let s = max(1, min(startLine, lines.count)), e = max(s, min(endLine, lines.count))
        let target = Array(lines[(s - 1)..<e])
        let ctx = (Array(lines[max(0, s - 4)..<(s - 1)]), Array(lines[e..<min(lines.count, e + 3)]))
        begin(WDFixRequest(language: language, finding: finding, advice: advice, startLine: s, endLine: e, before: target, context: ctx, apply: apply))
    }

    /// For findings that have no file lines (a live page's element): the markup stands in as the target.
    func fixSnippet(language: String, code: String, finding: String, advice: String) {
        begin(WDFixRequest(language: language, finding: finding, advice: advice, startLine: 1, endLine: 1, before: code.components(separatedBy: "\n"), context: ([], []), apply: nil))
    }

    private func begin(_ r: WDFixRequest) {
        task?.cancel()
        request = r; phase = .loading; after = []; note = ""
        let snippets = WDSnippetModel.shared
        guard snippets.usable else { phase = .failed(AIError.missingKey(provider: snippets.provider.name).localizedDescription + " Add it in Snippet Generator or Settings → Ask AI."); return }
        let system = (WDSnippetHarness.systemPrompt.components(separatedBy: "OUTPUT CONTRACT").first ?? "") + "\n" + Self.contract
        var message = "LANGUAGE: \(r.language)\nFINDING: \(r.finding)\nADVICE: \(r.advice)\n\n"
        if !r.context.before.isEmpty { message += "CONTEXT BEFORE (do not change):\n" + r.context.before.joined(separator: "\n") + "\n\n" }
        message += "TARGET (lines \(r.startLine)-\(r.endLine)):\n" + r.before.joined(separator: "\n") + "\n"
        if !r.context.after.isEmpty { message += "\nCONTEXT AFTER (do not change):\n" + r.context.after.joined(separator: "\n") + "\n" }
        let provider = snippets.provider
        var model = snippets.effectiveModel
        let discover = provider.isLocal && model.isEmpty
        let id = r.id
        task = Task { [weak self] in
            guard let self else { return }
            let client = snippets.settings.client(for: provider)
            var raw = ""
            do {
                if discover { model = try await client.listModels().first ?? ""; if model.isEmpty { throw AIError.noModel } }
                for try await piece in client.stream(turns: [ChatTurn(role: .user, content: message)], system: system, model: model) { raw += piece }
                guard !Task.isCancelled, self.request?.id == id else { return }
                let parsed = Self.parse(raw)
                guard let code = parsed.code else { self.phase = .failed("The reply had no code block. Try again."); return }
                self.after = code; self.note = parsed.note
                self.phase = code.count > r.before.count * 4 + 20 ? .failed("The suggested change is much larger than the spot it should fix, so it was not offered. Try again.") : .ready
            } catch {
                if self.request?.id == id { self.phase = .failed(error.localizedDescription) }
            }
        }
    }

    nonisolated static func parse(_ raw: String) -> (code: [String]?, note: String) {
        var note: [String] = [], code: [String] = []
        var inside = false, done = false
        for line in raw.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { if inside { inside = false; done = true } else if !done { inside = true }; continue }
            if inside { code.append(line) } else if !done { note.append(line) }
        }
        if inside { return (nil, "") }   // cut off mid-block: don't trust it
        return (done ? code : nil, note.joined(separator: " ").wdTrimmed)
    }

    func close() { task?.cancel(); request = nil }
}

/// The before/after card, drawn over the screen (a system sheet would take focus from the launcher panel).
struct WDFixOverlay: View {
    @Bindable var service: WDFixService
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        if let r = service.request {
            ZStack {
                Color.black.opacity(0.35).onTapGesture { service.close() }
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Fix this spot").font(.system(size: 14, weight: .bold)); Spacer(); WDBadge(text: "lines \(r.startLine)–\(r.endLine)") }
                    Text(r.finding).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                    switch service.phase {
                    case .loading: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking \(WDSnippetModel.shared.provider.name)…").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }.frame(maxWidth: .infinity, minHeight: 80)
                    case .failed(let m): Text(m).font(.system(size: 12)).foregroundStyle(WDStyle.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityIdentifier("fix-error")
                    case .ready:
                        if !service.note.isEmpty { Text(service.note).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true) }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(r.before.enumerated()), id: \.offset) { _, l in diffLine("− " + l, WDStyle.danger) }
                                ForEach(Array(service.after.enumerated()), id: \.offset) { _, l in diffLine("+ " + l, WDStyle.good) }
                            }
                        }
                        .frame(maxHeight: 150).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).accessibilityIdentifier("fix-diff")
                    }
                    HStack(spacing: 6) {
                        if case .ready = service.phase {
                            if let apply = r.apply { WDButton(title: "Apply", symbol: "checkmark", prominent: true, id: "fix-apply") { apply(service.after); service.close(); navigation.show("Applied to lines \(r.startLine)–\(r.endLine).") } }
                            WDButton(title: "Copy", symbol: "doc.on.doc", id: "fix-copy") { wdCopy(service.after.joined(separator: "\n"), navigation, message: "Fix copied") }
                        }
                        WDButton(title: "Cancel", id: "fix-cancel") { service.close() }
                        Spacer()
                    }
                }
                .padding(14).frame(width: 520).themedCard(radius: 18)
            }
        }
    }

    private func diffLine(_ text: String, _ tint: Color) -> some View {
        Text(text.isEmpty ? " " : text).font(.system(size: 11, design: .monospaced)).foregroundStyle(tint).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading).background(tint.opacity(0.1))
    }
}

// MARK: - Model and screen

@MainActor
@Observable
final class WDCodeAuditModel {
    static let shared = WDCodeAuditModel()
    struct FileEntry: Identifiable, Hashable { var url: URL; var name: String; var count: Int; var id: String { url.path } }

    var text = "<!doctype html>\n<html>\n<head><title>Demo</title></head>\n<body>\n  <div class=\"header\" onclick=\"go()\">Welcome</div>\n  <img src=\"cat.jpg\">\n  <script>\n    var n = 0;\n    if (n == 1) { document.write('hi'); }\n  </script>\n</body>\n</html>"
    var language = "html"
    var findings: [WDAuditFinding] = []
    var selected: UUID?
    var fileURL: URL?
    var folder: URL?
    var files: [FileEntry] = []
    var undo: [String] = []
    var dirty = false
    var message: String?
    init() { if let p = ProcessInfo.processInfo.environment["FLUENCE_WEBDEV_AUDITFILE"] { open(URL(filePath: p)) } }
    @ObservationIgnored private var siblings = ""
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    func recheck() {
        checkTask?.cancel()
        let t = text, lang = language, sib = siblings
        checkTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            let found = await Task.detached { WDCodeAudit.audit(t, language: lang, siblingText: sib) }.value
            if !Task.isCancelled { findings = found; if selected != nil, !found.contains(where: { $0.id == selected }) { selected = nil } }
        }
    }

    func setText(_ t: String, file: URL? = nil) {
        text = t; fileURL = file; dirty = false; undo = []
        language = WDCodeAudit.detect(t, fileName: file?.lastPathComponent)
        recheck()
    }

    func replace(lines range: ClosedRange<Int>, with new: [String]) {
        var lines = text.components(separatedBy: "\n")
        guard range.lowerBound >= 1, range.upperBound <= lines.count else { return }
        undo.append(text)
        lines.replaceSubrange((range.lowerBound - 1)..<range.upperBound, with: new)
        text = lines.joined(separator: "\n"); dirty = true
        recheck()
    }

    func undoLast() { if let last = undo.popLast() { text = last; dirty = !undo.isEmpty; recheck() } }

    func chooseFile() { choose(folder: false) }
    func chooseFolder() { choose(folder: true) }

    private func choose(folder isFolder: Bool) {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = isFolder; panel.canChooseFiles = !isFolder; panel.allowsMultipleSelection = false
            if !isFolder { panel.allowedContentTypes = [.html, .javaScript, .css, .plainText] }
            if panel.runModal() == .OK, let url = panel.url { if isFolder { await loadFolder(url) } else { open(url) } }
            AppDelegate.shared?.resumeLauncher()
        }
    }

    func open(_ url: URL) {
        guard let t = try? String(contentsOf: url, encoding: .utf8), t.utf8.count < 2_000_000 else { message = "Couldn't read \(url.lastPathComponent) as text."; return }
        setText(t, file: url)
    }

    func loadFolder(_ url: URL) async {
        folder = url
        let result = await Task.detached { () -> ([FileEntry], String) in
            var entries: [FileEntry] = [], sib = ""
            let skip: Set<String> = ["node_modules", "dist", "build", ".git", "coverage"]
            var texts: [(URL, String)] = []
            func walk(_ dir: URL, _ depth: Int) {
                guard depth < 6, texts.count < 200, let kids = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return }
                for f in kids.sorted(by: { $0.path < $1.path }) {
                    if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { if !skip.contains(f.lastPathComponent) { walk(f, depth + 1) }; continue }
                    guard ["html", "htm", "css", "js", "mjs"].contains(f.pathExtension.lowercased()), let t = try? String(contentsOf: f, encoding: .utf8), t.utf8.count < 500_000, texts.count < 200 else { continue }
                    texts.append((f, t))
                    if f.pathExtension.lowercased() != "css" { sib += t + "\n" }
                }
            }
            walk(url, 0)
            for (f, t) in texts { entries.append(FileEntry(url: f, name: f.path.replacingOccurrences(of: url.path + "/", with: ""), count: WDCodeAudit.audit(t, language: WDCodeAudit.detect(t, fileName: f.lastPathComponent), siblingText: sib).filter { $0.severity != .info }.count)) }
            return (entries.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }, sib)
        }.value
        files = result.0; siblings = result.1
        if let first = files.first { open(first.url) } else { message = "No HTML, CSS or JS files found in that folder." }
    }

    /// Writes the buffer back to its file, after copying the old file to the backups folder.
    func save() {
        guard let url = fileURL else { return }
        let dir = WD.file("backups"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
        let backup = dir.appending(path: "\(stamp)-\(url.lastPathComponent)")
        do {
            try FileManager.default.copyItem(at: url, to: backup)
            try text.write(to: url, atomically: true, encoding: .utf8)
            dirty = false; message = "Saved. The previous version is in Fluence's backups folder."
        } catch { message = "Couldn't save: \(error.localizedDescription)" }
    }
}

struct WDCodeAuditScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDCodeAuditModel.shared
    @State private var fix = WDFixService.shared
    @State private var index = WDRefIndex.shared
    @State private var handle = WDEditorHandle()

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Code Audit", subtitle: model.fileURL?.lastPathComponent ?? "Paste code or open a file or folder") {
            HStack(spacing: 6) {
                WDButton(title: "File…", symbol: "doc", id: "ca-file") { model.chooseFile() }
                WDButton(title: "Folder…", symbol: "folder", id: "ca-folder") { model.chooseFolder() }
                WDButton(title: "Paste", symbol: "doc.on.clipboard", id: "ca-paste") { if let s = NSPasteboard.general.string(forType: .string) { model.setText(s) } }
            }
        } content: {
            ZStack {
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 6) {
                        if !model.files.isEmpty { fileList }
                        findingsList
                    }
                    .frame(width: 300)
                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            WDSegmented(options: [("html", "HTML"), ("css", "CSS"), ("js", "JS")], selection: $model.language, identifier: "ca-lang")
                            Spacer(minLength: 0)
                            if !model.undo.isEmpty { WDButton(title: "Undo", symbol: "arrow.uturn.backward", id: "ca-undo") { model.undoLast() } }
                            if model.fileURL != nil && model.dirty { WDButton(title: "Save file", symbol: "square.and.arrow.down", prominent: true, id: "ca-save") { model.save() } }
                        }
                        WDCodeEditor(text: $model.text, language: lang, handle: handle, identifier: "ca-editor", fontSize: 11.5, highlights: highlight)
                            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                        if let m = model.message { Text(m).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task { await index.load(); model.recheck() }
        .onChange(of: model.text) { model.recheck() }
        .onChange(of: model.language) { model.recheck() }
    }

    private var lang: WDLanguage { model.language == "css" ? .css : model.language == "js" ? .js : .html }
    private var highlight: [NSRange] { model.findings.first { $0.id == model.selected }.flatMap { WDCodeAudit.range($0, in: model.text) }.map { [$0] } ?? [] }

    private var fileList: some View {
        ScrollView {
            VStack(spacing: 1) {
                ForEach(model.files) { f in
                    Button { model.open(f.url) } label: {
                        HStack(spacing: 5) {
                            Text(f.name).font(.system(size: 11)).lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 0)
                            if f.count > 0 { WDBadge(text: "\(f.count)", tint: WDStyle.warn) }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(model.fileURL == f.url ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("ca-file-" + f.name)
                }
            }
        }
        .frame(maxHeight: 96).scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var findingsList: some View {
        ScrollView {
            VStack(spacing: 4) {
                let errors = model.findings.filter { $0.severity == .error }.count, warns = model.findings.filter { $0.severity == .warning }.count
                HStack(spacing: 5) {
                    if errors > 0 { WDBadge(text: wdPlural(errors, "error"), tint: WDStyle.danger) }
                    if warns > 0 { WDBadge(text: wdPlural(warns, "warning"), tint: WDStyle.warn) }
                    if errors + warns == 0 { WDBadge(text: model.findings.isEmpty ? "No findings" : "Only suggestions", tint: WDStyle.good) }
                    Spacer()
                }
                ForEach(model.findings) { f in
                    let sel = model.selected == f.id
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: f.severity == .error ? "xmark.octagon.fill" : f.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                                .foregroundStyle(f.severity == .error ? WDStyle.danger : f.severity == .warning ? WDStyle.warn : WDStyle.accent).font(.system(size: 10))
                            Text(f.message).font(.system(size: 11.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text(f.startLine == f.endLine ? "L\(f.startLine)" : "L\(f.startLine)–\(f.endLine)").font(.system(size: 10, design: .monospaced)).foregroundStyle(WDStyle.tertiary)
                        }
                        if sel {
                            Text(f.advice).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                WDButton(title: "Fix this", symbol: "wand.and.stars", prominent: true, id: "ca-fix") {
                                    fix.fix(language: f.language, text: model.text, startLine: f.startLine, endLine: f.endLine, finding: f.message, advice: f.advice) { new in model.replace(lines: f.startLine...f.endLine, with: new) }
                                }
                                if let ref = f.reference, index.byID[ref] != nil { WDButton(title: "Modern way", symbol: "text.book.closed", id: "ca-ref") { index.pendingSelection = ref; navigation.path.append(.tool("wd-ref")) } }
                            }
                        }
                    }
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(sel ? WDStyle.accent.opacity(0.16) : WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { model.selected = f.id; handle.reveal(line: f.startLine) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(f.message)
                    .accessibilityAction { model.selected = f.id; handle.reveal(line: f.startLine) }
                    .accessibilityIdentifier("ca-finding-L\(f.startLine)-" + String(f.message.prefix(18)))
                }
            }
        }
        .scrollIndicators(.never)
    }
}
