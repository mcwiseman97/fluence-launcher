import AppKit
import FluenceTools
import Foundation

/// The Jarvis commands the built-in tools declare. Each tool lists the ones it owns in `LauncherTool.jarvis`.
/// A command opens the tool, fills it in and reads back what it found. Anything that changes files (renaming, moving to
/// the Trash, writing optimized images, applying a code fix) is left to the tool's own screen and its confirmation, or
/// asks first here.
extension JarvisToolCommand {

    // MARK: Page Audit

    /// The accessibility items from the last page audit, so "fix number 2" means the one that was read out.
    @MainActor fileprivate static var auditedIssues: [WDA11yIssue] = []

    @MainActor static let pageAudit = JarvisToolCommand(
        name: "page_audit",
        description: "Audit a web page for accessibility, performance and SEO/metadata problems with Page Audit, then read back what to fix. With no address it audits the page in the browser's front tab. Use for “audit this page”, “check this site”, “is this page accessible”, “why is this page slow”.",
        arguments: "url (leave empty for the page in the browser, which uses its full address; only give one the person named), focus (optional: all, accessibility, performance or basics)",
        risk: { args in
            if let raw = args["url"], !raw.isEmpty, JarvisToolKit.webURL(raw) == nil { return .blocked("Only http and https addresses can be audited.") }
            return .safe
        },
        describe: { args in "Audit " + ((args["url"] ?? "").isEmpty ? "the page in the browser" : args["url"]!) },
        untrusted: true, readsPrivate: true,
        run: { args in
            let address = await JarvisToolKit.pageAddress(args)
            guard let url = address.url else { return address.problem ?? "I need a web address to audit." }
            let model = WDAuditModel.shared
            model.urlText = url.absoluteString
            await model.run()
            if case .failed(let message) = model.phase { return "Page Audit couldn't check \(url.absoluteString): \(message)" }
            JarvisToolKit.show("wd-audit")

            let focus = (args["focus"] ?? "all").lowercased()
            let issues = (model.a11y?.issues ?? []).filter { $0.severity != "info" }.sorted { $0.rank < $1.rank }
            let errors = issues.filter { $0.severity == "error" }.count, warnings = issues.count - errors
            let perf = model.performanceFindings().filter { $0.level == .bad || $0.level == .warn }
            let basics = model.basicsFindings().filter { $0.level == .bad || $0.level == .warn }
            auditedIssues = Array(issues.prefix(12))

            let title = model.basics?.title ?? ""
            var heading = "Audited \(url.absoluteString)"
            if !title.isEmpty { heading += " (“\(JarvisToolKit.clip(title, 60))”)" }
            if !address.from.isEmpty { heading += ", \(address.from)" }
            var out = [heading + "."]
            out.append("Accessibility: \(errors) error\(errors == 1 ? "" : "s"), \(warnings) warning\(warnings == 1 ? "" : "s"). Performance: \(perf.count) to fix. Page basics: \(basics.count) to fix.")
            if focus == "all" || focus.hasPrefix("access") || focus == "a11y" {
                if auditedIssues.isEmpty { out.append("\nNo automatic accessibility problems found.") }
                else {
                    out.append("\nAccessibility (each can get a suggested fix: “fix number N”):")
                    for (index, issue) in auditedIssues.enumerated() {
                        out.append("\(index + 1). [\(issue.severity)] \(issue.message) (\(issue.rule)\(issue.wcag.isEmpty ? "" : ", WCAG \(issue.wcag)")) at \(JarvisToolKit.clip(issue.selector, 70)). Fix: \(JarvisToolKit.clip(issue.fix, 160))")
                    }
                    if issues.count > auditedIssues.count { out.append("…and \(issues.count - auditedIssues.count) more in Page Audit.") }
                }
            }
            if focus == "all" || focus.hasPrefix("perf") {
                out.append(perf.isEmpty ? "\nNo performance problems found." : "\nPerformance:")
                for finding in perf.prefix(8) { out.append("- \(finding.title). \(JarvisToolKit.clip(finding.detail, 170))") }
            }
            if focus == "all" || focus.hasPrefix("basic") || focus == "seo" {
                out.append(basics.isEmpty ? "\nPage basics look fine." : "\nPage basics:")
                for finding in basics.prefix(8) { out.append("- \(finding.title). \(JarvisToolKit.clip(finding.detail, 170))") }
            }
            out.append("\nThe full audit is open in Page Audit. Nothing on the site was changed.")
            return JarvisToolKit.clip(out.joined(separator: "\n"), 5000)
        }
    )

    @MainActor static let pageAuditFix = JarvisToolCommand(
        name: "page_audit_fix",
        description: "After page_audit, ask Page Audit's “Fix this” for a suggested change to one numbered accessibility item. It shows a before/after card for the person to copy; nothing is applied to the site.",
        arguments: "number (the item's number from the last page audit)",
        describe: { args in "Suggest a fix for page audit item \(args["number"] ?? "?")" },
        untrusted: true,
        run: { args in
            let number = Int(args["number"] ?? "") ?? 0
            guard auditedIssues.indices.contains(number - 1) else { return "There is no item \(number). Run a page audit first and pick a number from its list." }
            let issue = auditedIssues[number - 1]
            JarvisToolKit.show("wd-audit")
            await JarvisToolKit.settle(400)
            let service = WDFixService.shared
            service.fixSnippet(language: "html", code: issue.html, finding: issue.message, advice: issue.fix)
            _ = await JarvisToolKit.wait(seconds: 75) { if case .loading = service.phase { false } else { true } }
            switch service.phase {
            case .loading: return "The suggestion is still being written. It will appear in the card in Page Audit."
            case .failed(let message): return "Fix this couldn't suggest a change: \(message)"
            case .ready:
                return "Suggested change for “\(issue.message)”" + (service.note.isEmpty ? "." : ": \(service.note)") + "\n" + JarvisToolKit.clip(service.after.joined(separator: "\n"), 1500)
                    + "\nThe before/after card is open in Page Audit with a Copy button. Nothing was changed on the site; the change goes into your own file."
            }
        }
    )

    // MARK: Code Audit

    @MainActor fileprivate static var auditedFindings: [WDAuditFinding] = []

    @MainActor static let codeAudit = JarvisToolCommand(
        name: "code_audit",
        description: "Audit an HTML, CSS or JavaScript file, or a whole project folder, with Code Audit and read back the findings: deprecated patterns, accessibility, CSS and JS problems. Use for “audit my code”, “check this project for problems”.",
        arguments: "path (a file or a folder)",
        risk: { args in
            let path = JarvisToolKit.expandedPath(args["path"] ?? "")
            if let reason = JarvisToolKit.protectedReason(path) { return .blocked(reason) }
            return .safe
        },
        describe: { args in "Audit the code in \(args["path"] ?? "")" },
        untrusted: true, readsPrivate: true,
        run: { args in
            let path = JarvisToolKit.expandedPath(args["path"] ?? "")
            var isDirectory: ObjCBool = false
            guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return "I couldn't find \(args["path"] ?? "that")." }
            let model = WDCodeAuditModel.shared
            if model.dirty { return "Code Audit has changes that aren't saved yet. Save or undo them there first so they aren't lost, then ask again." }
            model.message = nil
            let url = URL(fileURLWithPath: path)
            if isDirectory.boolValue { await model.loadFolder(url) } else { model.open(url) }
            if let message = model.message, model.fileURL == nil { return message }
            JarvisToolKit.show("wd-codeaudit")
            await JarvisToolKit.settle(1000)
            auditedFindings = Array(model.findings.filter { $0.severity != .info }.prefix(15))
            let all = model.findings
            let errors = all.filter { $0.severity == .error }.count, warnings = all.filter { $0.severity == .warning }.count
            var out: [String] = []
            if isDirectory.boolValue {
                let flagged = model.files.filter { $0.count > 0 }
                out.append("Audited \(model.files.count) files in \(url.lastPathComponent); \(flagged.count) have findings.")
                for file in flagged.prefix(8) { out.append("- \(file.name): \(file.count)") }
                out.append("\nOpened the worst one, \(model.fileURL?.lastPathComponent ?? "")" + ":")
            } else {
                out.append("Audited \(url.lastPathComponent).")
            }
            out.append("\(errors) error\(errors == 1 ? "" : "s"), \(warnings) warning\(warnings == 1 ? "" : "s"), \(all.count - errors - warnings) suggestion\(all.count - errors - warnings == 1 ? "" : "s").")
            for (index, finding) in auditedFindings.enumerated() {
                let lines = finding.startLine == finding.endLine ? "line \(finding.startLine)" : "lines \(finding.startLine)–\(finding.endLine)"
                out.append("\(index + 1). [\(finding.severity == .error ? "error" : "warning")] \(finding.message) (\(lines)). \(JarvisToolKit.clip(finding.advice, 150))")
            }
            if auditedFindings.isEmpty { out.append("Nothing to fix.") }
            else { out.append("\nSay “fix number N” to see a suggested change for one. It appears as a before/after card in Code Audit and only changes the file if you press Apply, then Save.") }
            return JarvisToolKit.clip(out.joined(separator: "\n"), 5000)
        }
    )

    @MainActor static let codeAuditFix = JarvisToolCommand(
        name: "code_audit_fix",
        description: "After code_audit, ask Code Audit's “Fix this” for a suggested change to one numbered finding. The change is shown for the person to Apply; Jarvis never applies it or saves the file.",
        arguments: "number (the finding's number from the last code audit)",
        describe: { args in "Suggest a fix for code audit finding \(args["number"] ?? "?")" },
        untrusted: true,
        run: { args in
            let number = Int(args["number"] ?? "") ?? 0
            let model = WDCodeAuditModel.shared
            guard auditedFindings.indices.contains(number - 1), model.findings.contains(where: { $0.id == auditedFindings[number - 1].id }) else {
                return "That finding isn't current any more. Run the code audit again and pick a number from the new list."
            }
            let f = auditedFindings[number - 1]
            JarvisToolKit.show("wd-codeaudit")
            await JarvisToolKit.settle(400)
            let service = WDFixService.shared
            service.fix(language: f.language, text: model.text, startLine: f.startLine, endLine: f.endLine, finding: f.message, advice: f.advice) { new in
                model.replace(lines: f.startLine...f.endLine, with: new)
            }
            _ = await JarvisToolKit.wait(seconds: 75) { if case .loading = service.phase { false } else { true } }
            switch service.phase {
            case .loading: return "The suggestion is still being written. It will appear in the card in Code Audit."
            case .failed(let message): return "Fix this couldn't suggest a change: \(message)"
            case .ready:
                return "Suggested change for “\(f.message)”" + (service.note.isEmpty ? "." : ": \(service.note)") + "\n" + JarvisToolKit.clip(service.after.joined(separator: "\n"), 1500)
                    + "\nThe card is open in Code Audit. Nothing is changed until you press Apply there."
            }
        }
    )

    // MARK: Responsive Preview

    @MainActor static let responsivePreview = JarvisToolCommand(
        name: "responsive_preview",
        description: "Show a web page at phone, tablet and laptop sizes side by side with Responsive Preview. With no address it uses the browser's front tab.",
        arguments: "url (optional, defaults to the browser's current tab), dark (optional: yes for dark mode), landscape (optional: yes)",
        risk: { args in
            if let raw = args["url"], !raw.isEmpty, JarvisToolKit.webURL(raw) == nil { return .blocked("Only http and https addresses can be previewed.") }
            return .safe
        },
        describe: { args in "Preview " + ((args["url"] ?? "").isEmpty ? "the page in the browser" : args["url"]!) + " at several sizes" },
        untrusted: true, readsPrivate: true,
        run: { args in
            let address = await JarvisToolKit.pageAddress(args)
            guard let url = address.url else { return address.problem ?? "I need a web address to preview." }
            let model = WDResponsiveModel.shared
            model.urlText = url.absoluteString
            if args["dark"] != nil { model.dark = JarvisToolKit.yes(args["dark"]) }
            if args["landscape"] != nil { model.landscape = JarvisToolKit.yes(args["landscape"]) }
            model.load()
            model.applyAppearance()
            JarvisToolKit.show("wd-responsive")
            await JarvisToolKit.settle(2500)
            if let error = model.error { return "Responsive Preview couldn't load \(url.absoluteString): \(error)" }
            let sizes = WDDevice.all.filter { model.activeIDs.contains($0.id) }.map { "\($0.name) \($0.width)" }
            var out = "Showing \(url.absoluteString)"
            if !address.from.isEmpty { out += " from \(address.from)" }
            out += " at " + (sizes.isEmpty ? "your chosen size" : sizes.joined(separator: ", "))
            if model.dark { out += ", in dark mode" }
            out += "."
            if !model.breakpoints.isEmpty { out += " Breakpoints in its CSS: " + model.breakpoints.map { "\($0)px" }.joined(separator: ", ") + "." }
            return out
        }
    )

    // MARK: Image Prep

    @MainActor static let imagePrep = JarvisToolCommand(
        name: "image_prep",
        description: "Put images (or a folder of them) into Image Prep to resize, compress and convert them to AVIF, WebP or JPEG for the web. By default it only opens them there; with optimize=yes it writes the optimized copies next to the originals, which asks first. Originals are never changed.",
        arguments: "paths (files or folders, separated by |), formats (optional, any of avif, webp, jpeg, png, separated by commas), quality (optional, 1-100), max_width (optional, pixels), optimize (optional: yes to write the copies now)",
        risk: { args in
            let paths = (args["paths"] ?? args["path"] ?? "").split(separator: "|").map { JarvisToolKit.expandedPath(String($0)) }
            for path in paths { if let reason = JarvisToolKit.protectedReason(path) { return .blocked(reason) } }
            if JarvisToolKit.yes(args["optimize"]) {
                return .confirm("It writes optimized copies into an “optimized” folder next to the original images. The originals are not changed.")
            }
            return .safe
        },
        describe: { args in
            JarvisToolKit.yes(args["optimize"]) ? "Optimize images for the web: \(JarvisToolKit.clip(args["paths"] ?? args["path"] ?? "", 80))" : "Open images in Image Prep: \(JarvisToolKit.clip(args["paths"] ?? args["path"] ?? "", 80))"
        },
        readsPrivate: true,
        run: { args in
            let paths = (args["paths"] ?? args["path"] ?? "").split(separator: "|").map { JarvisToolKit.expandedPath(String($0)) }.filter { !$0.isEmpty }
            guard !paths.isEmpty else { return "Which images? Give me file or folder paths." }
            let missing = paths.filter { !FileManager.default.fileExists(atPath: $0) }
            guard missing.isEmpty else { return "I couldn't find: " + missing.prefix(3).joined(separator: ", ") }
            let model = WDImageModel.shared
            let before = model.items.count
            model.add(paths.map { URL(fileURLWithPath: $0) })
            let added = model.items.count - before
            guard added > 0 || before > 0 else { return "Those aren't images Image Prep can read (JPEG, PNG, HEIC, TIFF and similar)." }
            if let list = args["formats"] {
                let wanted = Set(list.lowercased().split { !$0.isLetter }.map(String.init).map { $0 == "jpg" ? "jpeg" : $0 }.filter { ["avif", "webp", "jpeg", "png"].contains($0) })
                if !wanted.isEmpty { model.formats = wanted }
            }
            if let q = Double(args["quality"] ?? ""), (1...100).contains(q) { model.quality = q }
            if let w = Int(args["max_width"] ?? ""), (16...12000).contains(w) { model.maxWidth = w }
            JarvisToolKit.show("wd-images")
            guard JarvisToolKit.yes(args["optimize"]) else {
                return "Added \(added) image\(added == 1 ? "" : "s") to Image Prep (\(model.items.count) in total) set to \(model.formats.sorted().joined(separator: ", ")) at quality \(Int(model.quality)). Press Optimize there, or ask me to optimize them."
            }
            await model.optimize()
            let written = model.outputs.values.flatMap { $0 }
            let saved = model.items.reduce(0) { total, item in
                let out = (model.outputs[item.id] ?? []).map(\.bytes).min() ?? item.bytes
                return total + max(0, item.bytes - out)
            }
            let folder = model.items.first.map { model.folder(for: $0).path } ?? ""
            return (model.message ?? "Done.") + " \(written.count) file\(written.count == 1 ? "" : "s") in \(folder.replacingOccurrences(of: NSHomeDirectory(), with: "~")), about \(JarvisToolKit.bytes(Int64(saved))) smaller than the originals."
        }
    )

    // MARK: Snippet Generator

    @MainActor static let codeSnippet = JarvisToolCommand(
        name: "code_snippet",
        description: "Ask the Snippet Generator (Web Dev Toolkit) for standards-checked HTML, CSS and JavaScript from a plain-language request, for example “a responsive card grid” or “a debounce function”. If a snippet is already open it refines it. The code stays in the tool to preview, copy or save.",
        arguments: "request",
        describe: { args in "Generate a web snippet: \(JarvisToolKit.clip(args["request"] ?? args["prompt"] ?? "", 90))" },
        run: { args in
            let request = (args["request"] ?? args["prompt"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.isEmpty else { return "What should the snippet do?" }
            let model = WDSnippetModel.shared
            guard model.usable else { return "Snippet Generator has no AI provider ready. Add a key in Settings → Ask AI." }
            guard !model.generating else { return "Snippet Generator is still working on the last request." }
            JarvisToolKit.show("wd-snippets")
            await JarvisToolKit.settle(500)
            let refining = model.refining
            model.prompt = request
            model.generate()
            _ = await JarvisToolKit.wait(seconds: 150) { !model.generating }
            if model.generating { return "It's still generating. The result will appear in Snippet Generator." }
            if let error = model.error, !model.hasResult { return "Snippet Generator couldn't do it: \(error)" }
            let parsed = model.parsed
            func count(_ text: String) -> Int { text.isEmpty ? 0 : text.components(separatedBy: "\n").count }
            var out = (refining ? "Refined the snippet. " : "") + (parsed.summary.isEmpty ? "Generated a snippet." : JarvisToolKit.clip(parsed.summary, 240))
            out += " HTML \(count(parsed.html)) lines, CSS \(count(parsed.css)) lines, JS \(count(parsed.js)) lines."
            if !model.applied.isEmpty { out += " Auto-fixed: " + model.applied.prefix(3).joined(separator: "; ") + "." }
            let problems = model.problems
            out += problems.isEmpty ? " The standards check found no problems." : " The standards check flagged \(problems.count): " + problems.prefix(3).map(\.message).joined(separator: "; ") + "."
            return out + " It's open in Snippet Generator to preview, copy or save."
        }
    )

    // MARK: Mock API

    @MainActor static let mockAPI = JarvisToolCommand(
        name: "mock_api",
        description: "Check, start or stop the Mock API (a fake local backend for building fetch code). Starting it opens a port on this Mac only, so it asks first.",
        arguments: "action (status, start or stop)",
        risk: { args in
            (args["action"] ?? "status").lowercased() == "start"
                ? .confirm("It starts a fake API on this Mac only (localhost), on the port set in Mock API.")
                : .safe
        },
        describe: { args in "Mock API: \(args["action"] ?? "status")" },
        run: { args in
            let server = WDMockServer.shared
            switch (args["action"] ?? "status").lowercased() {
            case "start":
                if server.running { return "Mock API is already running at \(server.baseURL)." }
                server.start()
                _ = await JarvisToolKit.wait(seconds: 4) { server.status != .stopped }
                if case .failed(let message) = server.status { return "Mock API couldn't start: \(message)" }
            case "stop":
                server.stop()
                return "Mock API stopped."
            case "status": break
            default: return "Say start, stop or status."
            }
            guard server.running else { return "Mock API is stopped." }
            let routes = server.state.routes.filter(\.enabled).map { "\($0.method) \($0.path)" }
            let resources = server.state.resources.map(\.name)
            return "Mock API is running at \(server.baseURL). Routes: \(routes.isEmpty ? "none" : routes.joined(separator: ", ")). Resources: \(resources.isEmpty ? "none" : resources.joined(separator: ", "))."
        }
    )

    // MARK: Git

    @MainActor static let gitPanel = JarvisToolCommand(
        name: "git_panel",
        description: "Open the Git panel on a repository from the Web Dev workspace and read its status: branch, ahead/behind and changed files. Committing and pushing stay in the panel.",
        arguments: "repo (optional name, defaults to the current one)",
        describe: { args in "Check Git status" + ((args["repo"] ?? "").isEmpty ? "" : " for \(args["repo"]!)") },
        readsPrivate: true,
        run: { args in
            let model = WDGitModel.shared
            await model.reload()
            guard !model.repos.isEmpty else { return "No repositories were found in the Web Dev workspace folders." }
            let wanted = (args["repo"] ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            if !wanted.isEmpty {
                guard let repo = model.repos.first(where: { $0.name.lowercased() == wanted }) ?? model.repos.first(where: { $0.name.lowercased().contains(wanted) }) else {
                    return "No repository matches “\(wanted)”. I can see: " + model.repos.prefix(12).map(\.name).joined(separator: ", ")
                }
                model.selectedID = repo.id
                await model.refreshSelected()
            }
            JarvisToolKit.show("wd-git")
            guard let repo = model.selected, let snap = model.snapshot else { return "I couldn't read that repository's status." }
            var out = ["\(repo.name) on \(snap.branch ?? (snap.detached ? "a detached head" : "no branch"))" + (snap.upstream.map { " (tracking \($0))" } ?? "") + "."]
            if snap.ahead > 0 || snap.behind > 0 { out.append("\(snap.ahead) commit\(snap.ahead == 1 ? "" : "s") to push, \(snap.behind) to pull.") }
            if snap.changes.isEmpty { out.append("Working tree is clean.") }
            else {
                out.append("\(snap.changes.count) changed file\(snap.changes.count == 1 ? "" : "s") (\(snap.stagedCount) staged):")
                for change in snap.changes.prefix(15) { out.append("- \(change.letter) \(change.path)") }
                if snap.changes.count > 15 { out.append("…and \(snap.changes.count - 15) more.") }
            }
            return out.joined(separator: "\n")
        }
    )

    // MARK: Web Reference

    @MainActor static let webReference = JarvisToolCommand(
        name: "web_reference",
        description: "Look up an HTML, CSS or JavaScript feature in Web Reference: what it does, browser support (Baseline) and any modern replacement for an outdated pattern.",
        arguments: "query",
        describe: { args in "Look up “\(args["query"] ?? "")” in Web Reference" },
        run: { args in
            let query = (args["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return "What should I look up?" }
            let index = WDRefIndex.shared
            if !index.loaded { await index.load() }
            let found = index.search(query, filter: .all, limit: 5)
            guard !found.isEmpty else { return "Web Reference has nothing for “\(query)”." }
            index.pendingSelection = found[0].id
            JarvisToolKit.show("wd-ref")
            return found.prefix(4).map { item in
                var line = "\(item.title) (\(item.kind.label)\(item.baseline.map { ", " + $0.label } ?? "")): \(JarvisToolKit.clip(item.summary, 220))"
                if let outdated = item.outdated, !outdated.isEmpty { line += " Outdated pattern: \(JarvisToolKit.clip(outdated, 100))." }
                if let modern = item.modern, !modern.isEmpty { line += " Modern way: \(JarvisToolKit.clip(modern, 160))." }
                if let deprecated = item.deprecated, !deprecated.isEmpty { line += " Deprecated: \(JarvisToolKit.clip(deprecated, 120))." }
                return line
            }.joined(separator: "\n")
        }
    )

    // MARK: Smart Rename

    @MainActor static let smartRename = JarvisToolCommand(
        name: "smart_rename",
        description: "Set up a batch rename in Smart Rename: put the files of a folder (or specific files) in it, optionally with a name pattern (tokens like {date:yyyy-MM-dd}, {n:3}, {name}) or a find/replace, and read back the preview of old and new names. It NEVER renames anything: the person reviews the table and applies it themselves in Smart Rename.",
        arguments: "folder (optional: a folder whose files to rename), paths (optional: files separated by |), pattern (optional), find (optional), replace (optional)",
        risk: { args in
            let list = [args["folder"] ?? ""] + (args["paths"] ?? "").split(separator: "|").map(String.init)
            for path in list where !path.isEmpty { if let reason = JarvisToolKit.protectedReason(JarvisToolKit.expandedPath(path)) { return .blocked(reason) } }
            return .safe
        },
        describe: { args in "Set up Smart Rename for \(JarvisToolKit.clip(args["folder"] ?? args["paths"] ?? "some files", 80)) (nothing is renamed)" },
        readsPrivate: true,
        run: { args in
            var urls: [URL] = []
            let folder = JarvisToolKit.expandedPath(args["folder"] ?? "")
            var isDirectory: ObjCBool = false
            if !folder.isEmpty {
                guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else { return "\(args["folder"] ?? "That") isn't a folder I can find." }
            }
            for path in (args["paths"] ?? "").split(separator: "|").map({ JarvisToolKit.expandedPath(String($0)) }) where !path.isEmpty {
                guard FileManager.default.fileExists(atPath: path) else { return "I couldn't find \(path)." }
                urls.append(URL(fileURLWithPath: path))
            }
            guard !folder.isEmpty || !urls.isEmpty else { return "Which folder or files should I set up?" }
            let model = SmartRenameModel.shared
            JarvisToolKit.show("smart-rename")
            // The screen drops an old batch or takes Finder's selection when it appears, so the files go in after that.
            await JarvisToolKit.settle(1100)
            model.clear()
            if !folder.isEmpty { model.addContents(of: URL(fileURLWithPath: folder)) }
            if !urls.isEmpty { model.add(urls) }
            guard !model.files.isEmpty else { return model.banner?.text ?? "There were no files to add." }
            var settings = model.settings
            if let pattern = args["pattern"], !pattern.isEmpty { settings.pattern = String(pattern.prefix(RenameSettings.maxPatternLength)) }
            if let find = args["find"], !find.isEmpty { settings.find = find; settings.replace = args["replace"] ?? "" }
            model.settings = settings
            _ = await JarvisToolKit.wait(seconds: 20) { !model.planning && !model.rows.isEmpty }
            let rows = model.rows
            var out = ["\(model.files.count) file\(model.files.count == 1 ? "" : "s") are in Smart Rename with the pattern “\(model.settings.pattern)”. \(model.readyCount) would be renamed, \(model.unchangedCount) stay as they are, \(model.skippedCount + model.conflictCount) are held back."]
            if let problem = model.problem { out.append("The pattern has a problem: \(problem).") }
            for row in rows.prefix(8) where row.status.willRename { out.append("- \(row.oldName) → \(row.newName)") }
            out.append("Nothing has been renamed. Review the table in Smart Rename and apply it there; Undo there puts a whole batch back.")
            return JarvisToolKit.clip(out.joined(separator: "\n"), 3500)
        }
    )

    // MARK: Disk Explorer

    @MainActor static let diskExplorer = JarvisToolCommand(
        name: "disk_explorer",
        description: "Scan a folder or drive with Disk Explorer and read back what is using the space (the biggest items). Scanning only reads. Moving or trashing anything stays in Disk Explorer behind its own confirmation; Jarvis never deletes or moves from here.",
        arguments: "where (optional: home, downloads, documents, desktop, movies, library, applications, the startup disk, or a folder path; defaults to home)",
        describe: { args in "Scan \((args["where"] ?? "").isEmpty ? "the home folder" : args["where"]!) in Disk Explorer" },
        untrusted: true, readsPrivate: true,
        run: { args in
            let model = DiskExplorerModel.shared
            model.refreshTargets()
            let spoken = (args["where"] ?? args["path"] ?? "home").lowercased().trimmingCharacters(in: .whitespaces)
            var target: DiskTarget?
            let names: [String: String] = ["home": "Home Folder", "home folder": "Home Folder", "downloads": "Downloads", "documents": "Documents", "desktop": "Desktop", "movies": "Movies", "library": "Library", "applications": "Applications", "apps": "Applications"]
            if let title = names[spoken] { target = model.targets.first { $0.title == title } }
            else if ["startup disk", "disk", "the startup disk", "whole disk", "everything", "mac", "macintosh hd"].contains(spoken) { target = model.targets.first { $0.isVolume && $0.displayPath == "/" } }
            else if let drive = model.targets.first(where: { $0.title.lowercased() == spoken }) { target = drive }
            else {
                let path = JarvisToolKit.expandedPath(args["where"] ?? args["path"] ?? "")
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return "I couldn't find a folder or drive called “\(args["where"] ?? "")”." }
                target = DiskTarget(title: (path as NSString).lastPathComponent, symbol: "folder", scanPath: path, displayPath: path)
            }
            guard let target else { return "I couldn't find that location to scan." }
            JarvisToolKit.show("disk-explorer")
            await JarvisToolKit.settle(700)
            model.scan(target)
            let finished = await JarvisToolKit.wait(seconds: 240) { model.phase == .ready }
            guard finished, let root = model.root else { return "Still scanning \(target.title). Disk Explorer will show the map when it's done." }
            let biggest = root.children.filter { !$0.isAggregate }.sorted { $0.size > $1.size }.prefix(10)
            var out = ["\(target.title) uses \(JarvisToolKit.bytes(root.size)) in \(root.itemCount) items."]
            if let capacity = model.capacity { out.append("The disk has \(JarvisToolKit.bytes(capacity.free)) free of \(JarvisToolKit.bytes(capacity.total)).") }
            out.append("Biggest items:")
            for node in biggest { out.append("- \(node.name)\(node.isDirectory ? "/" : ""): \(JarvisToolKit.bytes(node.size))") }
            out.append("The map is open in Disk Explorer. To free space, move or trash items there; it shows exactly what will happen before it does anything.")
            return JarvisToolKit.clip(out.joined(separator: "\n"), 3000)
        }
    )

    // MARK: Calculator & Converter

    @MainActor static let convert = JarvisToolCommand(
        name: "convert",
        description: "Work out a sum, a unit conversion, a live currency conversion, a percentage or a time-zone conversion written in plain words, with the same engine as the Calculator & Converter: “12 stone in kg”, “200 eur in usd”, “3pm EST in Tokyo, London”, “15% of 80”.",
        arguments: "text",
        describe: { args in "Convert: \(JarvisToolKit.clip(args["text"] ?? "", 80))" },
        run: { args in
            let text = (args["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return "What should I convert?" }
            let results = InlineMath.evaluateAll(text)
            guard !results.isEmpty else { return "I couldn't read “\(text)” as a sum or a conversion." }
            return results.prefix(6).map { "\($0.display)" + ($0.caption.isEmpty ? "" : " (\($0.caption))") }.joined(separator: "\n")
        }
    )

    // MARK: Whiteboard

    @MainActor static let whiteboard = JarvisToolCommand(
        name: "whiteboard",
        description: "Open the Whiteboard, start a new board, or add sticky notes to the open board (for brainstorming or capturing ideas). Adding notes can be undone in the Whiteboard with Undo.",
        arguments: "action (open, new_board or add_notes), notes (for add_notes: the text of each note, separated by |)",
        describe: { args in
            switch (args["action"] ?? "open").lowercased() {
            case "new_board": "Start a new Whiteboard board"
            case "add_notes": "Add sticky notes to the Whiteboard"
            default: "Open the Whiteboard"
            }
        },
        run: { args in
            let controller = WhiteboardController.shared
            let action = (args["action"] ?? "open").lowercased()
            JarvisToolKit.show("whiteboard")
            await JarvisToolKit.settle(900)
            switch action {
            case "open": return "Opened the Whiteboard on “\(controller.board.name)” (\(controller.board.items.count) items)."
            case "new_board":
                controller.newBoard()
                return "Started a new board, “\(controller.board.name)”."
            case "add_notes":
                let notes = (args["notes"] ?? args["text"] ?? "").split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(12)
                guard !notes.isEmpty else { return "What should the notes say?" }
                let size = WBKind.sticky.defaultSize
                let centre = controller.world(controller.viewCenter)
                var added = 0
                for (index, text) in notes.enumerated() {
                    let column = index % 3, row = index / 3
                    let origin = CGPoint(x: centre.x - size.width * 1.6 + Double(column) * (size.width + 24), y: centre.y - size.height * 0.6 + Double(row) * (size.height + 24))
                    if controller.addItem(.sticky, rect: CGRect(origin: origin, size: size), text: text) != nil { added += 1 }
                }
                return added == 0 ? "The board is full, so I couldn't add notes." : "Added \(added) sticky note\(added == 1 ? "" : "s") to “\(controller.board.name)”."
            default: return "Say open, new_board or add_notes."
            }
        }
    )

    // MARK: Markdown

    @MainActor static let markdown = JarvisToolCommand(
        name: "markdown",
        description: "Work in the Markdown editor: open it (optionally on a .md file), start a new document, read the open document, add text to the end of it, replace its text, or save it. Use for “write this up in markdown”, “add a section to my README”, “what does my markdown say”.",
        arguments: "action (open, new, read, append, replace or save), path (for open: a .md file), text (for new, append and replace: the Markdown to write)",
        risk: { args in
            switch (args["action"] ?? "open").lowercased() {
            case "replace": return .confirm("Replace everything in the Markdown editor with new text. It can be undone there with Undo.")
            case "save": return .confirm("Save the Markdown document to its file.")
            case "open":
                if let raw = args["path"], !raw.isEmpty, let reason = JarvisToolKit.protectedReason(JarvisToolKit.expandedPath(raw)) { return .blocked(reason) }
                return .safe
            default: return .safe
            }
        },
        describe: { args in
            switch (args["action"] ?? "open").lowercased() {
            case "new": "Start a new Markdown document"
            case "read": "Read the open Markdown document"
            case "append": "Add text to the Markdown document"
            case "replace": "Replace the Markdown document's text"
            case "save": "Save the Markdown document"
            default: (args["path"] ?? "").isEmpty ? "Open the Markdown editor" : "Open \(JarvisToolKit.clip(args["path"] ?? "", 60)) in the Markdown editor"
            }
        },
        untrusted: true, readsPrivate: true,
        run: { args in
            let controller = MarkdownController.shared
            let action = (args["action"] ?? "open").lowercased()
            let text = args["text"] ?? ""
            JarvisToolKit.show("markdown")
            await JarvisToolKit.settle(900)
            switch action {
            case "open":
                let raw = (args["path"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty {
                    let path = JarvisToolKit.expandedPath(raw)
                    guard FileManager.default.fileExists(atPath: path) else { return "There is no file at \(path)." }
                    guard await controller.open(URL(fileURLWithPath: path)) else { return "The file wasn't opened (it may be too large, not text, or you kept the current document)." }
                }
                return "Opened the Markdown editor on “\(controller.displayName)” (\(controller.output.stats.words) words)."
            case "new":
                guard await controller.newDocument() else { return "The current document has unsaved changes and you kept it." }
                if !text.isEmpty { controller.replaceAll(with: text) }
                return text.isEmpty ? "Started a new Markdown document." : "Started a new Markdown document with your text."
            case "read":
                let body = controller.text
                if body.isEmpty { return "“\(controller.displayName)” is empty." }
                return "“\(controller.displayName)” (\(controller.output.stats.words) words):\n" + JarvisToolKit.clip(body, 8000)
            case "append":
                guard !text.isEmpty else { return "What should I add?" }
                controller.append(text)
                return "Added the text to “\(controller.displayName)”. Undo in the editor takes it back."
            case "replace":
                guard !text.isEmpty else { return "What should the document say?" }
                controller.replaceAll(with: text)
                return "Replaced the text of “\(controller.displayName)”. Undo in the editor takes it back."
            case "save":
                guard controller.hasFile else { return "This document has no file yet. Press ⌘S in the editor to choose where to save it." }
                return await controller.save() ? "Saved “\(controller.displayName)”." : "It wasn't saved."
            default: return "Say open, new, read, append, replace or save."
            }
        }
    )

    // MARK: Cheatsheet

    @MainActor static let shortcutLookup = JarvisToolCommand(
        name: "shortcut_lookup",
        description: "Look up which keys, gestures or triggers do something in Fluence, from the live Cheatsheet (so it reflects the person's own shortcuts), or open the Cheatsheet window. Use for “what's the shortcut for the notch”, “how do I snap a window left”.",
        arguments: "query (optional), show (optional: yes to open the Cheatsheet window)",
        describe: { args in "Look up shortcuts" + ((args["query"] ?? "").isEmpty ? "" : " for “\(args["query"]!)”") },
        run: { args in
            let wanted = (args["query"] ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 }
            if JarvisToolKit.yes(args["show"]) { CheatsheetController.shared.show() }
            guard !wanted.isEmpty else { return JarvisToolKit.yes(args["show"]) ? "Opened the Cheatsheet." : "What should I look up?" }
            @MainActor func keys(_ entry: CheatEntry) -> String {
                var parts: [String] = []
                if let id = entry.shortcutID, let shortcut = ShortcutStore.shared.shortcut(for: id) { parts.append(shortcut.display) }
                parts += entry.fixedKeys.map { $0.joined() }
                parts += entry.gestures.map(\.text)
                return parts.isEmpty ? (entry.hasKeys ? "no shortcut set yet" : "no shortcut") : parts.joined(separator: "; ")
            }
            let matches = CheatsheetCatalog.entries().filter { entry in
                let haystack = ([entry.title, entry.detail] + entry.searchTerms).joined(separator: " ").lowercased()
                return wanted.allSatisfy { haystack.contains($0) }
            }
            guard !matches.isEmpty else { return "Nothing in the Cheatsheet matches “\(args["query"] ?? "")”." + (JarvisToolKit.yes(args["show"]) ? " I opened it for you." : "") }
            return matches.prefix(10).map { "\($0.title) (\($0.section.title)\($0.isOn ? "" : ", switched off")): \(keys($0))" }.joined(separator: "\n")
        }
    )
}
