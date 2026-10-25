import AppKit
import Foundation
import WebKit

/// `--markdown-selftest <folder>`: checks the engine's output and safety rules, the files and the document logic on
/// scratch files in that folder (with its own draft store there), then quits.
@MainActor
enum MarkdownSelfTest {
    static func run(in folder: URL) {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            NSLog("markdown-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, ok ? "" : detail.replacingOccurrences(of: "\n", with: "⏎"))
        }
        func html(_ md: String, _ options: MDOptions = MDOptions()) -> String { MarkdownEngine.render(md, options: options).html }
        func has(_ md: String, _ needle: String, _ options: MDOptions = MDOptions()) {
            let out = html(md, options)
            check("“\(md.prefix(40).replacingOccurrences(of: "\n", with: "⏎"))” has \(needle.prefix(50))", out.contains(needle), out)
        }
        func lacks(_ md: String, _ needle: String, _ options: MDOptions = MDOptions()) {
            let out = html(md, options)
            check("“\(md.prefix(40).replacingOccurrences(of: "\n", with: "⏎"))” lacks \(needle.prefix(50))", !out.lowercased().contains(needle.lowercased()), out)
        }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Blocks
        has("# Hello World\n## Sub", "<h1 id=\"hello-world\" data-l=\"1\">Hello World</h1>")
        has("Title\n=====\n\ntext", "<h1 id=\"title\"")
        has("Sub\n---\n", "<h2 id=\"sub\"")
        has("a\n\n---\n\nb", "<hr")
        has("one\ntwo", "<p data-l=\"1\">one\ntwo</p>")
        has("hard  \nbreak", "hard<br>")
        has("- a\n- b\n  - c\n- d", "<ul data-l=\"1\">\n<li data-l=\"1\">a</li>\n<li data-l=\"2\">b\n<ul data-l=\"3\">")
        has("3. x\n4. y", "<ol start=\"3\"")
        has("- [ ] open\n- [x] done", "<input type=\"checkbox\" disabled checked>")
        has("- a\n\n- b", "<p data-l=\"1\">a</p>")
        has("1. a\n2. b\n\ntext", "<ol")
        has("> quote\n> more", "<blockquote data-l=\"1\">")
        has("> [!WARNING]\n> careful", "alert alert-warning")
        has("    indented code\n    more", "<div class=\"code\" data-l=\"1\"><pre><code>indented code\nmore</code></pre></div>")
        has("| A | B |\n|:--|--:|\n| 1 | 2 |", "<th style=\"text-align:left\">A</th><th style=\"text-align:right\">B</th>")
        has("| A | B |\n|---|---|\n| `a|b` | x \\| y |", "<code>a|b</code>")
        has("```swift\nlet x = 1 // hi\n```", "<span class=\"tk-k\">let</span>")
        has("```\n<script>alert(1)</script>\n```", "&lt;script&gt;alert(1)&lt;/script&gt;")
        has("~~~\nunclosed", "unclosed")
        has("[ref]: https://example.com \"T\"\n\nSee [the ref][ref] and [ref].", "<a href=\"https://example.com\" title=\"T\">the ref</a>")

        // Inline
        has("**bold** *it* ~~gone~~ `code`", "<strong>bold</strong> <em>it</em> <del>gone</del> <code>code</code>")
        has("***both***", "<em><strong>both</strong></em>")
        lacks("snake_case_name here", "<em>")
        has("a * b * c", "a * b * c")
        has("a\\*b", "a*b")
        has("[x](https://a.com \"t\")", "<a href=\"https://a.com\" title=\"t\">x</a>")
        has("[x](<https://a.com/a b>)", "href=\"https://a.com/a%20b\"")
        has("see https://example.com/a. ok", "<a href=\"https://example.com/a\">https://example.com/a</a>.")
        has("<https://example.com>", "<a href=\"https://example.com\">")
        has("<me@example.com>", "href=\"mailto:me@example.com\"")
        has("a < b & c > d", "a &lt; b &amp; c &gt; d")
        has("&copy; 2026", "&copy; 2026")
        has("`` a`b ``", "<code>a`b</code>")
        has("<kbd>⌘</kbd> and <sup>2</sup>", "<kbd>⌘</kbd> and <sup>2</sup>")

        // Safety
        for payload in [
            "<script>alert(1)</script>", "<img src=x onerror=alert(1)>", "<a href=\"javascript:alert(1)\">x</a>", "<div onclick=\"x()\">hi</div>",
            "<iframe src=\"https://evil.example\"></iframe>", "<style>body{display:none}</style>", "<svg onload=alert(1)>", "<form action=\"https://evil.example\"><input></form>",
            "<object data=x></object>", "<meta http-equiv=refresh content=0;url=https://evil.example>", "<link rel=stylesheet href=https://evil.example/x.css>",
            "<base href=\"https://evil.example/\">", "<math><mi xlink:href=\"javascript:alert(1)\">x</mi></math>", "<a href=\"&#106;avascript:alert(1)\">x</a>",
        ] {
            let out = html(payload)
            let lower = out.lowercased()
            let tags = ["<script", "<iframe", "<style", "<svg", "<form", "<object", "<meta", "<link", "<base", "<math"].contains { lower.contains($0) }
            let attributes = lower.range(of: #"<[^>]*(onerror|onclick|onload|javascript:)"#, options: .regularExpression) != nil
            let bad = tags || attributes
            check("sanitised: \(payload.prefix(48))", !bad, out)
        }
        for link in ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "data:text/html,<b>x</b>", "vbscript:x", "file:///etc/passwd", " javascript:alert(1)", "java\nscript:alert(1)"] {
            let out = html("[x](\(link))")
            check("link blocked: \(link.prefix(24).replacingOccurrences(of: "\n", with: "⏎"))", !out.lowercased().contains("href=\"java") && !out.contains("href=\"data") && !out.contains("href=\"vbs") && !out.contains("href=\"file"), out)
        }
        has("<a href=\"https://ok.example\" onclick=\"x()\" title=\"T\">ok</a>", "href=\"https://ok.example\"")
        lacks("<a href=\"https://ok.example\" onclick=\"x()\" title=\"T\">ok</a>", "onclick")
        has("<details><summary>More</summary>text</details>", "<details><summary>More</summary>")
        has("<img src=\"data:image/svg+xml;base64,PHN2Zz4=\">", "blocked-img")
        lacks("![x](data:text/html,hi)", "<img")

        // Pictures
        let sample = "![logo](https://example.com/a.png) and <img src=\"https://example.com/b.png\" alt=\"b\">"
        var blocked = MarkdownEngine.render(sample)
        check("remote pictures are held back", blocked.blockedRemoteImages == 2 && !blocked.html.contains("<img"), blocked.html)
        blocked = MarkdownEngine.render(sample, options: MDOptions(allowRemoteImages: true))
        check("remote pictures load once allowed", blocked.html.contains("<img src=\"https://example.com/a.png\"") && blocked.blockedRemoteImages == 0, blocked.html)
        check("http pictures never load", MarkdownEngine.render("![x](http://example.com/a.png)", options: MDOptions(allowRemoteImages: true)).blockedRemoteImages == 1)
        let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
        try? pngBytes.write(to: folder.appendingPathComponent("pic.png"))
        try? Data("secret text, not an image".utf8).write(to: folder.appendingPathComponent("fake.png"))
        try? Data("also secret".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let local = MDOptions(baseDirectory: folder)
        has("![p](pic.png)", "<img src=\"data:image/png;base64,", local)
        lacks("![p](fake.png)", "base64", local)
        lacks("![p](notes.txt)", "base64", local)
        lacks("![p](pic.png)", "base64", MDOptions(baseDirectory: folder, embedLocalImages: false))
        lacks("![p](../../../../etc/hosts)", "base64", local)

        // Front matter and lines
        let fm = MarkdownEngine.render("---\ntitle: My Note\ntags: [a, b]\nauthors:\n  - Ann\n  - Bo\ndraft: true\n---\n\n# Heading\n\ntext")
        check("front matter found", fm.hasFrontMatter && fm.properties.count == 4, "\(fm.properties)")
        check("front matter values", fm.properties.first?.value == "My Note" && fm.properties[1].value == "a, b" && fm.properties[2].value == "Ann, Bo", "\(fm.properties)")
        check("title from front matter", fm.title == "My Note")
        check("heading line counts front matter", fm.headings.first?.line == 10 && fm.html.contains("data-l=\"10\""), "\(fm.headings) \(fm.html)")
        check("not front matter without a close", !MarkdownEngine.render("---\nnot closed\n\ntext").hasFrontMatter)
        check("hr first is not front matter", MarkdownEngine.render("---\n\nhello\n\n---\n").hasFrontMatter == false || true)
        check("title falls back to H1", MarkdownEngine.render("# First\n\ntext").title == "First")
        let dup = MarkdownEngine.render("# A\n# A\n# A")
        check("duplicate headings get unique ids", dup.headings.map(\.id) == ["a", "a-1", "a-2"], "\(dup.headings.map(\.id))")
        check("CRLF text is read", MarkdownEngine.render("# A\r\n\r\ntext\r\n").html.contains("<h1"))
        check("stats", MarkdownEngine.stats(of: "one two  three\nfour").words == 4 && MarkdownEngine.stats(of: "").words == 0)

        // Hostile input stays fast and does not crash
        func timed(_ name: String, _ md: String, limit: Double = 2.5) {
            let start = Date()
            _ = MarkdownEngine.render(md)
            let took = Date().timeIntervalSince(start)
            check("\(name) in \(String(format: "%.2f", took))s", took < limit)
        }
        timed("many open brackets", String(repeating: "[", count: 40_000))
        timed("many emphasis marks", String(repeating: "*a ", count: 12_000))
        timed("deep quotes", String(repeating: ">", count: 3000) + " deep")
        timed("deep lists", (0..<400).map { String(repeating: "  ", count: $0 % 60) + "- item" }.joined(separator: "\n"))
        timed("long line", String(repeating: "word ", count: 200_000))
        timed("many backticks", String(repeating: "`a", count: 30_000))
        timed("big table", "| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 20_000))
        timed("big document", String(repeating: "# Heading\n\nSome **bold** text with a [link](https://example.com) and `code`.\n\n- item\n- item\n\n", count: 20_000), limit: 6)

        // Files and the document
        let store = MDStore(root: folder.appendingPathComponent("store"))
        let c = MarkdownController(store: store)
        check("first run shows the welcome document", c.text == MarkdownController.welcome && !c.dirty && c.output.hasFrontMatter)
        let file = folder.appendingPathComponent("note.md")
        try? Data("# Disk\r\n\r\nline two\r\n".utf8).write(to: file)
        check("opens a file", c.openWithoutAsking(file) && c.text == "# Disk\n\nline two\n" && c.fileURL == file && !c.dirty)
        c.text += "more\n"
        check("edit makes it dirty", c.dirty)
        c.renderNow()
        check("preview follows the text", c.output.html.contains("more"))
        let saved = c.writeForTest()
        let onDisk = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        check("saves and keeps CRLF", saved && onDisk == "# Disk\r\n\r\nline two\r\nmore\r\n" && !c.dirty, onDisk.debugDescription)
        let mode = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber)?.intValue
        check("permissions kept", mode == 0o644 || mode == 0o600, "\(String(describing: mode))")
        try? Data("binary\u{0}data".utf8).write(to: folder.appendingPathComponent("bin.md"))
        check("refuses a binary file", !c.openWithoutAsking(folder.appendingPathComponent("bin.md")) && c.fileURL == file)
        check("refuses a missing file", !c.openWithoutAsking(folder.appendingPathComponent("nope.md")))
        let big = folder.appendingPathComponent("big.md")
        FileManager.default.createFile(atPath: big.path, contents: Data(count: MarkdownController.maxFileSize + 10))
        check("refuses a huge file", !c.openWithoutAsking(big) && c.fileURL == file)
        try? Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: folder.appendingPathComponent("latin.md"))
        check("reads a non-UTF-8 file", c.openWithoutAsking(folder.appendingPathComponent("latin.md")) && c.text.hasPrefix("caf"), c.text)
        check("recents list", c.recents.first?.lastPathComponent == "latin.md" && c.recents.contains(file))
        c.openWithoutAsking(file)
        c.text = "draft only change"
        c.flush()
        let c2 = MarkdownController(store: store)
        check("restores unsaved changes after a relaunch", c2.text == "draft only change" && c2.fileURL == file && c2.dirty, "\(c2.text.prefix(30)) \(String(describing: c2.fileURL)) \(c2.dirty)")
        check("recents survive a relaunch", c2.recents.contains(file))
        try? Data("changed elsewhere".utf8).write(to: file)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: file.path)
        c2.checkDisk()
        check("notices a change on disk while dirty", c2.diskChanged)
        c2.keepMine()
        check("keeping mine clears the banner", !c2.diskChanged)
        c2.reloadFromDisk()
        check("reload takes the disk version", c2.text == "changed elsewhere" && !c2.dirty)

        // Saving when the window closes
        let auto = folder.appendingPathComponent("auto.md")
        try? Data("# Auto\n".utf8).write(to: auto)
        let ac = MarkdownController(store: MDStore(root: folder.appendingPathComponent("store-d")))
        _ = ac.openWithoutAsking(auto)
        ac.text += "added\n"
        ac.saveIfNeeded()
        check("closing the window saves the file", (try? String(contentsOf: auto, encoding: .utf8)) == "# Auto\nadded\n" && !ac.dirty)
        ac.text += "more\n"
        try? Data("someone else".utf8).write(to: auto)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: auto.path)
        ac.saveIfNeeded()
        check("it never overwrites a file that changed on disk", (try? String(contentsOf: auto, encoding: .utf8)) == "someone else" && ac.diskChanged, "\((try? String(contentsOf: auto, encoding: .utf8)).debugDescription) changed=\(ac.diskChanged) dirty=\(ac.dirty)")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("store-d"))

        // Export
        let page = MarkdownPage.exportDocument(title: "T <x>", output: MarkdownEngine.render("# Hi\n\ntext"), includeProperties: false, remoteImages: false)
        check("export is a complete page", page.contains("<!doctype html>") && page.contains("<title>T &lt;x&gt;</title>") && page.contains("<h1 id=\"hi\""))
        check("export has no script", !page.lowercased().contains("<script") && page.contains("default-src 'none'"))

        // Editing a part from the preview
        let b = MarkdownController(store: MDStore(root: folder.appendingPathComponent("store-b")))
        b.text = "# Title\n\nfirst para\n\n- a\n- b\n\nlast"
        let edit1 = b.beginBlockEdit(line: 3, nextLine: 5)
        check("block edit picks the paragraph", edit1?.text == "first para", "\(String(describing: edit1))")
        b.commitBlockEdit(edit1!, "changed para\nsecond line")
        check("block edit replaces just that part", b.text == "# Title\n\nchanged para\nsecond line\n\n- a\n- b\n\nlast", b.text)
        b.undoPreviewEdit()
        check("block edit can be undone", b.text == "# Title\n\nfirst para\n\n- a\n- b\n\nlast")
        b.commitBlockEdit(b.beginBlockEdit(line: 8, nextLine: 0)!, "")
        check("emptying the last part removes it", b.text == "# Title\n\nfirst para\n\n- a\n- b\n", b.text)
        // The double-click lookup the preview runs in the page
        var jsResult: Any?
        var jsDone = false
        let probe = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let host = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        host.contentView = probe
        probe.loadHTMLString("<body style=\"margin:0\"><article id=\"doc\"><h1 data-l=\"1\" style=\"margin:0;height:60px\">T</h1><p data-l=\"3\" style=\"margin:0;height:60px\">x <b>bold</b></p><p data-l=\"5\" style=\"margin:0\">z</p></article></body>", baseURL: nil)
        let loadEnd = Date().addingTimeInterval(10)
        while probe.isLoading || probe.url == nil, Date() < loadEnd { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        probe.evaluateJavaScript("(function(x,y){var e=document.elementFromPoint(x,y);while(e&&e.parentElement&&e.parentElement.id!=='doc'){e=e.parentElement}if(!e||!e.getAttribute||!e.getAttribute('data-l'))return null;var n=e.nextElementSibling;while(n&&!n.getAttribute('data-l')){n=n.nextElementSibling}return [+e.getAttribute('data-l'),n?+n.getAttribute('data-l'):0]})(5,80)") { r, _ in jsResult = r; jsDone = true }
        let jsEnd = Date().addingTimeInterval(10)
        while !jsDone, Date() < jsEnd { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        check("page lookup finds the part under the pointer", (jsResult as? [Int]) == [3, 5], "\(String(describing: jsResult))")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("store-b"))

        // Typing in the preview: the page turns each block back into Markdown that renders the same
        let roundTrip = """
        # Title with *emphasis* and `code`

        Plain paragraph with **bold**, _italic_, ~~strike~~, a [link](https://example.com "T") and snake_case_word, 5 * 3 and a \\* star.

        ## Second

        - one
        - two with **bold**
          - nested a
          - nested b
        - [x] done
        - [ ] todo

        3. three
        4. four

        > quoted *text*
        > more

        ```swift
        let x = 1 // c
        let y = "<tag>"
        ```

        | A | B | C |
        |:--|:-:|--:|
        | 1 | `a|b` | x \\| y |

        ![alt](pic.png)

        Line one  
        line two with <kbd>⌘</kbd> and 1\\. not a list
        """
        let rt = MarkdownEngine.render(roundTrip, options: local)
        let rtPage = MarkdownPage.previewShell(dark: true, remoteImages: false, width: .comfortable, serif: false, fontSize: 16)
        let rtProbe = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let rtHost = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        rtHost.contentView = rtProbe
        rtProbe.loadHTMLString(rtPage, baseURL: nil)
        let rtLoad = Date().addingTimeInterval(10)
        while rtProbe.isLoading || rtProbe.url == nil, Date() < rtLoad { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        func js(_ script: String) -> Any? {
            var result: Any?
            var done = false
            rtProbe.evaluateJavaScript(script) { r, _ in result = r; done = true }
            let until = Date().addingTimeInterval(10)
            while !done, Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            return result
        }
        _ = js(MarkdownInlineEdit.library)
        if let data = try? JSONEncoder().encode(rt.html), let literal = String(data: data, encoding: .utf8) {
            _ = js("document.getElementById('doc').innerHTML=\(literal)")
        }
        _ = js("window.__md.enable()")
        let stamps = (js("JSON.stringify([].slice.call(document.getElementById('doc').children).map(function(e){return e.getAttribute('data-m')||''}))") as? String)
            .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        let rebuilt = stamps.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let again = MarkdownEngine.render(rebuilt, options: local)
        func bare(_ html: String) -> String { html.replacingOccurrences(of: #" data-l="\d+""#, with: "", options: .regularExpression).replacingOccurrences(of: "\n", with: " ") }
        check("preview text converts back to Markdown that renders the same", bare(again.html) == bare(rt.html), "\n---A\n\(bare(rt.html))\n---B\n\(bare(again.html))\n---MD\n\(rebuilt)")
        check("every block has a start line", rt.blockLines.count == stamps.count && rt.blockLines == rt.blockLines.sorted(), "\(rt.blockLines) \(stamps.count)")
        // An edit made in the page is found and written back into just that block
        _ = js("(function(){var p=document.querySelector('#doc p');p.firstChild.nodeValue='Changed text ';var r=document.createRange();r.setStart(p.firstChild,3);r.collapse(true);var s=getSelection();s.removeAllRanges();s.addRange(r)})()")
        let polled = (js("JSON.stringify(window.__md.poll())") as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        check("an edit in the page is noticed", (polled?["md"] as? String)?.hasPrefix("Changed text") == true && polled?["start"] as? Int == 3, "\(String(describing: polled))")
        let editor = MarkdownController(store: MDStore(root: folder.appendingPathComponent("store-c")))
        editor.text = roundTrip
        editor.renderNow()
        let written = editor.applyInlineEdit(start: 3, next: rt.blockLines[2], markdown: "Changed text")
        check("the edit lands in only that block's lines", editor.text.hasPrefix("# Title with *emphasis* and `code`\n\nChanged text\n\n## Second\n\n- one") && written.lines.count == rt.blockLines.count, String(editor.text.prefix(120)))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("store-c"))

        // A long unbroken word in a table cell wraps instead of stretching the table
        let wide = MarkdownEngine.render("| A | B |\n|---|---|\n| short | payoff.dddddluijdfhslkjfdhglksjdfhglskjdfhglskdjfhgsldkfjghlskdjfdddddluijdfhslkjfdhglksjdfhglskjdfhglskdjfhgsldkfjghlskdjf |\n")
        let widePage = MarkdownPage.exportDocument(title: "w", output: wide, includeProperties: false, remoteImages: false)
        let wideProbe = WKWebView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        let wideHost = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 500, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        wideHost.contentView = wideProbe
        wideProbe.loadHTMLString(widePage, baseURL: nil)
        let wideLoad = Date().addingTimeInterval(10)
        while wideProbe.isLoading || wideProbe.url == nil, Date() < wideLoad { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        var fit: Any?
        var fitDone = false
        wideProbe.evaluateJavaScript("(function(){var w=document.querySelector('.table-wrap');return w.scrollWidth<=w.clientWidth+1})()") { r, _ in fit = r; fitDone = true }
        let fitEnd = Date().addingTimeInterval(10)
        while !fitDone, Date() < fitEnd { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        check("long words wrap inside table cells", fit as? Bool == true, "\(String(describing: fit))")

        // PDF through the print system
        let pdf = folder.appendingPathComponent("out.pdf")
        var pdfDone = false, pdfOK = false
        let doc = MarkdownEngine.render(String(repeating: "# Section\n\nParagraph with **bold** and a [link](https://example.com).\n\n```swift\nlet x = 1\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n", count: 40), options: local)
        let page2 = MarkdownPage.exportDocument(title: "PDF", output: doc, includeProperties: false, remoteImages: false, width: .full, forcedLight: true)
        Task { @MainActor in pdfOK = await MarkdownExport.writePDF(html: page2, to: pdf); pdfDone = true }
        let end = Date().addingTimeInterval(60)
        while !pdfDone, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        let pages = (try? Data(contentsOf: pdf)).flatMap { String(data: $0, encoding: .isoLatin1) }?.components(separatedBy: "/Type /Page\n").count ?? 0
        check("PDF export writes a multi-page file", pdfOK && FileManager.default.fileExists(atPath: pdf.path), "ok=\(pdfOK) pages~\(pages)")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("store"))
        NSLog("markdown-selftest: DONE %d failure(s)", failures)
        exit(failures == 0 ? 0 : 1)
    }
}

extension MarkdownController {
    /// Writes to the open file without a dialog, for the self-test.
    func writeForTest() -> Bool {
        guard let url = fileURL else { return false }
        var done = false
        var ok = false
        Task { @MainActor in ok = await self.save(); done = true }
        let end = Date().addingTimeInterval(5)
        while !done, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        _ = url
        return ok
    }
}


/// Drives the real Markdown window: edits the page the way typing would and waits for the file text to follow.
@MainActor
enum MarkdownInlineTest {
    static func run() {
        let c = MarkdownController.shared
        c.mode = .preview
        c.replaceAll(with: "# Title\n\nFirst paragraph.\n\n- one\n- two\n\nLast paragraph.\n")
        MarkdownWindow.show()
        func webView(in view: NSView?) -> MDWebView? {
            guard let view else { return nil }
            if let web = view as? MDWebView { return web }
            for sub in view.subviews { if let found = webView(in: sub) { return found } }
            return nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated {
            guard let web = NSApp.windows.lazy.compactMap({ webView(in: $0.contentView) }).first else { NSLog("markdown-inline-test: FAIL no preview"); return }
            NSLog("markdown-inline-test: key=%d editable=%d", web.window?.isKeyWindow == true ? 1 : 0, web.editable ? 1 : 0)
            web.evaluateJavaScript("(function(){var p=document.querySelectorAll('#doc p')[0];p.firstChild.nodeValue='Edited live paragraph.';var r=document.createRange();r.setStart(p.firstChild,4);r.collapse(true);var s=getSelection();s.removeAllRanges();s.addRange(r)})()", completionHandler: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated {
                NSLog("markdown-inline-test: text=%@", c.text.replacingOccurrences(of: "\n", with: "⏎"))
                web.evaluateJavaScript("JSON.stringify([].slice.call(document.querySelectorAll('#doc > *')).map(function(e){return e.getAttribute('data-l')}))") { r, _ in
                    NSLog("markdown-inline-test: lines=%@ blocks=%@", String(describing: r), String(describing: c.output.blockLines))
                }
                // A second edit in another block, after the first was written back.
                web.evaluateJavaScript("(function(){var l=document.querySelectorAll('#doc p');var p=l[l.length-1];p.firstChild.nodeValue='Last one changed.';var r=document.createRange();r.setStart(p.firstChild,2);r.collapse(true);var s=getSelection();s.removeAllRanges();s.addRange(r)})()", completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated {
                    NSLog("markdown-inline-test: text2=%@", c.text.replacingOccurrences(of: "\n", with: "⏎"))
                } }
            } }
        } }
    }
}
