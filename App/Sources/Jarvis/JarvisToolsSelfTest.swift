import AppKit
import FluenceTools
import Foundation

/// `--jarvis-tools-selftest` runs Jarvis's tool commands against fixtures and prints PASS/FAIL lines, then quits.
/// `FLUENCE_JV_URL` is a page to audit and `FLUENCE_JV_DIR` a scratch folder with `site/` (html, css, js), `rename/`
/// (a few files) and `images/` (a png). Use a test copy with its own bundle id and `FLUENCE_WEBDEV_DIR` /
/// `FLUENCE_WHITEBOARD_DIR` pointing at scratch folders.
@MainActor
enum JarvisToolsSelfTest {
    static func run() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            var failures = 0
            func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + String(detail.prefix(400))))
                if !ok { failures += 1 }
                fflush(stdout)
            }
            @MainActor func call(_ tool: String, _ args: [String: String]) async -> String {
                let (name, normalized) = JarvisTools.normalize(tool, args)
                if case .blocked(let why) = JarvisTools.risk(name, normalized) { return "BLOCKED: " + why }
                let result = await JarvisTools.run(name, normalized)
                if ProcessInfo.processInfo.environment["FLUENCE_JV_VERBOSE"] != nil { print("---- \(name)\n\(result)\n----") }
                return result
            }
            let env = ProcessInfo.processInfo.environment
            let dir = env["FLUENCE_JV_DIR"] ?? "", url = env["FLUENCE_JV_URL"] ?? ""

            // Registry: every declared command is a Jarvis tool, exactly once, with arguments the parser understands.
            let names = JarvisTools.allTools.map(\.name)
            check("tool names are unique", Set(names).count == names.count, "\(Dictionary(grouping: names, by: { $0 }).filter { $1.count > 1 }.keys)")
            let declared = ToolRegistry.tools.flatMap(\.jarvis).map(\.name)
            check("every declared command is listed for Jarvis", declared.allSatisfy(names.contains), "\(declared.filter { !names.contains($0) })")
            for expected in ["page_audit", "page_audit_fix", "code_audit", "code_audit_fix", "responsive_preview", "image_prep", "code_snippet", "mock_api", "git_panel", "web_reference", "smart_rename", "disk_explorer", "convert", "whiteboard", "shortcut_lookup", "open_tool", "list_tools"] {
                check("declares \(expected)", names.contains(expected))
            }
            check("arguments are parsed from the description", JarvisTools.expectedArguments("page_audit") == ["url", "focus"], "\(JarvisTools.expectedArguments("page_audit"))")
            let list = JarvisTools.toolList(for: "audit this page for accessibility", used: [])
            check("“audit this page” offers page_audit to the model", list.contains("- page_audit("))
            check("“rename these files” offers smart_rename", JarvisTools.toolList(for: "batch rename the files in my folder", used: []).contains("- smart_rename("))
            check("“what is using my disk space” offers disk_explorer", JarvisTools.toolList(for: "what is using my disk space", used: []).contains("- disk_explorer("))

            // Safety: nothing destructive runs from Jarvis, and protected places stay protected.
            func isBlocked(_ r: JarvisRisk) -> Bool { if case .blocked = r { true } else { false } }
            func needsYes(_ r: JarvisRisk) -> Bool { if case .confirm = r { true } else { false } }
            check("file:// pages are refused", isBlocked(JarvisTools.risk("page_audit", ["url": "file:///etc/passwd"])))
            check("javascript: pages are refused", isBlocked(JarvisTools.risk("responsive_preview", ["url": "javascript:alert(1)"])))
            check("code audit refuses ~/.ssh", isBlocked(JarvisTools.risk("code_audit", ["path": "~/.ssh"])))
            check("smart rename refuses ~/.ssh", isBlocked(JarvisTools.risk("smart_rename", ["folder": "~/.ssh"])))
            check("image prep refuses ~/.ssh", isBlocked(JarvisTools.risk("image_prep", ["paths": "~/.ssh/id_ed25519"])))
            check("optimizing images asks first", needsYes(JarvisTools.risk("image_prep", ["paths": "~/Pictures/a.png", "optimize": "yes"])))
            check("starting the mock API asks first", needsYes(JarvisTools.risk("mock_api", ["action": "start"])))
            check("mock API status runs without asking", JarvisTools.risk("mock_api", ["action": "status"]) == .safe)
            check("no tool applies a rename or trashes from Disk Explorer", !names.contains("smart_rename_apply") && !names.contains("disk_explorer_delete"))
            check("page_audit results count as outside text", JarvisToolBridge.untrustedNames.contains("page_audit") && JarvisToolBridge.untrustedNames.contains("disk_explorer"))
            check("private mode turns off page reading", JarvisToolBridge.privateBlockedNames.contains("page_audit") && JarvisToolBridge.privateBlockedNames.contains("code_audit"))

            // Opening tools by name.
            check("“page audit” resolves", JarvisToolBridge.resolve("page audit")?.id == "wd-audit")
            check("“the whiteboard tool” resolves", JarvisToolBridge.resolve("the whiteboard tool")?.id == "whiteboard")
            check("“smart rename” resolves", JarvisToolBridge.resolve("smart rename")?.id == "smart-rename")
            check("nonsense does not resolve", JarvisToolBridge.resolve("zzzz qqqq") == nil)
            let tools = await call("list_tools", ["query": "audit"])
            check("list_tools lists audits with their Jarvis commands", tools.contains("Page Audit") && tools.contains("page_audit"), tools)

            // Pure lookups.
            let conversion = await call("convert", ["text": "12 stone in kg"])
            check("convert 12 stone in kg", conversion.lowercased().contains("kg") && conversion.contains("76"), conversion)
            check("convert refuses nonsense", await call("convert", ["text": "purple monkey"]).contains("couldn't read"))
            let lookup = await call("shortcut_lookup", ["query": "notch"])
            check("shortcut_lookup finds the notch", lookup.lowercased().contains("notch"), lookup)
            let web = await call("web_reference", ["query": "flexbox gap"])
            check("web_reference answers", web.count > 40 && !web.contains("nothing for"), web)

            guard !dir.isEmpty else { print("(skipping fixture checks: FLUENCE_JV_DIR is not set)"); print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED"); exit(Int32(failures)) }
            @MainActor func listing(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

            // Code Audit on a project folder, then a fix suggestion that is shown but never applied.
            let siteBefore = try? String(contentsOfFile: dir + "/site/index.html", encoding: .utf8)
            let code = await call("code_audit", ["path": dir + "/site"])
            check("code_audit reads the project", code.contains("Audited") && code.contains("1."), code)
            let missing = await call("code_audit", ["path": "~/zz-nothing-here"])
            check("code_audit handles a missing path", missing.contains("couldn't find"), missing)
            let codeFix = await call("code_audit_fix", ["number": "1"])
            check("code_audit_fix answers (suggestion or why not)", codeFix.count > 20, codeFix)
            WDFixService.shared.close()
            let siteAfter = try? String(contentsOfFile: dir + "/site/index.html", encoding: .utf8)
            check("code_audit left the file untouched", siteBefore == siteAfter)
            check("code_audit_fix rejects a number that isn't there", await call("code_audit_fix", ["number": "99"]).contains("isn't current"))

            // Smart Rename sets up a preview and changes nothing.
            let renameBefore = listing(dir + "/rename")
            let rename = await call("smart_rename", ["folder": dir + "/rename", "pattern": "{n:2}_{name}"])
            check("smart_rename previews new names", rename.contains("→") && rename.contains("Nothing has been renamed"), rename)
            check("smart_rename renamed nothing", listing(dir + "/rename") == renameBefore, "\(listing(dir + "/rename"))")
            check("smart_rename refuses an unknown folder", await call("smart_rename", ["folder": "~/zz-nothing-here"]).contains("isn't a folder"))
            SmartRenameModel.shared.clear()

            // Disk Explorer scans and reports; nothing moves.
            let diskBefore = listing(dir + "/site")
            let disk = await call("disk_explorer", ["where": dir])
            check("disk_explorer reports sizes", disk.contains("uses") && disk.contains("Biggest items"), disk)
            check("disk_explorer changed nothing", listing(dir + "/site") == diskBefore)

            // Image Prep: stage, then (as if approved) optimize into a sibling folder, originals untouched.
            let images = dir + "/images"
            let imagesBefore = listing(images)
            let staged = await call("image_prep", ["paths": images, "formats": "jpeg", "quality": "70"])
            check("image_prep stages images", staged.contains("Added") && staged.contains("jpeg"), staged)
            let optimized = await call("image_prep", ["paths": images, "formats": "jpeg", "optimize": "yes"])
            check("image_prep optimize writes copies", optimized.contains("optimized") && FileManager.default.fileExists(atPath: images + "/optimized"), optimized)
            check("image_prep left the originals alone", imagesBefore.allSatisfy { listing(images).contains($0) })
            WDImageModel.shared.clear()

            // Mock API on this Mac only.
            let started = await call("mock_api", ["action": "start"])
            check("mock_api starts", started.contains("running at http://localhost"), started)
            check("mock_api status", (await call("mock_api", ["action": "status"])).contains("running"))
            check("mock_api stops", (await call("mock_api", ["action": "stop"])).contains("stopped"))

            // Whiteboard (scratch store).
            let board = await call("whiteboard", ["action": "new_board"])
            check("whiteboard new board", board.contains("Started"), board)
            let notes = await call("whiteboard", ["action": "add_notes", "notes": "Ship it|Write tests|Ask Sam"])
            check("whiteboard adds notes", notes.contains("Added 3"), notes)
            check("whiteboard holds the notes", WhiteboardController.shared.board.items.filter { $0.kind == .sticky }.count == 3)

            // Git panel (read only).
            let git = await call("git_panel", [:])
            check("git_panel answers", git.count > 10, git)

            // Live page: audit, read back, preview.
            if !url.isEmpty {
                let audit = await call("page_audit", ["url": url])
                check("page_audit audits a live page", audit.contains("Audited") && audit.contains("Accessibility:"), audit)
                check("page_audit finds the missing alt text", audit.lowercased().contains("alt"), audit)
                check("page_audit lists fixable numbers", audit.contains("1. ["), audit)
                check("page_audit finds the missing title or description", audit.contains("Page basics"), audit)
                let fix = await call("page_audit_fix", ["number": "1"])
                check("page_audit_fix answers (suggestion or why not)", fix.count > 20, fix)
                WDFixService.shared.close()
                check("page_audit rejects a number that isn't there", await call("page_audit_fix", ["number": "99"]).contains("There is no item"))
                let bad = await call("page_audit", ["url": "http://127.0.0.1:9/nothing"])
                check("page_audit explains a page that won't load", bad.contains("couldn't check"), bad)
                let preview = await call("responsive_preview", ["url": url, "dark": "yes"])
                check("responsive_preview shows the sizes", preview.contains("Showing") && preview.contains("dark mode"), preview)
            }

            let opened = await call("open_tool", ["name": "web reference"])
            check("open_tool opens a screen", opened.contains("Opened Web Reference"), opened)
            print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
            fflush(stdout)
            // With FLUENCE_JV_HOLD the last tool's screen stays up for a few seconds, so it can be looked at.
            if let hold = env["FLUENCE_JV_HOLD"], let seconds = Double(hold), !url.isEmpty {
                _ = await call(env["FLUENCE_JV_HOLD_TOOL"] ?? "page_audit", ["url": url])
                try? await Task.sleep(for: .seconds(seconds))
            }
            exit(Int32(failures))
        }
    }
}
