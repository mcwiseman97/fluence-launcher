import CoreGraphics
import Foundation
import ImageIO

/// `--webdev-selftest` checks the toolkit's pure logic and prints PASS/FAIL lines.
@MainActor
enum WDSelfTest {
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
            if !ok { failures += 1 }
            fflush(stdout)
        }

        // Git helpers
        check("github slug (https)", WDGit.githubSlug("https://github.com/byui-cse/wdd330.git") == "byui-cse/wdd330")
        check("github slug (ssh)", WDGit.githubSlug("git@github.com:me/site.git") == "me/site")
        check("github slug (token url drops token)", WDGit.githubSlug("https://ghp_secret@github.com/me/site") == "me/site")
        check("github slug (other host)", WDGit.githubSlug("https://gitlab.com/me/site.git") == nil)
        check("risky .env", WDGit.risky(".env") != nil && WDGit.risky("sub/.env.local") != nil)
        check("safe .env.example", WDGit.risky(".env.example") == nil)
        check("risky node_modules", WDGit.risky("node_modules/x/index.js") != nil)
        let log = WDGitModel.parseNumstatLog("@@abc\u{1f}2026-10-20\u{1f}Me\u{1f}Fix cart\n3\t1\tsrc/cart.js\n-\t-\timg.png\n@@def\u{1f}2026-10-19\u{1f}Me\u{1f}Init\n5\t0\tindex.html")
        check("numstat log", log.count == 2 && log[0].added == 3 && log[0].removed == 1 && log[0].files == 2 && log[1].added == 5, "\(log)")

        // Git graph
        func gc(_ h: String, _ parents: [String]) -> WDGraphCommit { WDGraphCommit(hash: h, parents: parents, refs: [], author: "a", date: .now, subject: h) }
        let linear = WDGraph.layout([gc("ccccccc", ["bbbbbbb"]), gc("bbbbbbb", ["aaaaaaa"]), gc("aaaaaaa", [])])
        check("graph linear stays in lane 0", linear.allSatisfy { $0.col == 0 } && !linear[0].hasTop && linear[0].hasBottom && linear[1].hasTop && linear[2].hasTop && !linear[2].hasBottom)
        // merge M (parents A, B) over two branches that fork from base
        let fork = WDGraph.layout([gc("mmmmmmm", ["aaaaaaa", "bbbbbbb"]), gc("aaaaaaa", ["ddddddd"]), gc("bbbbbbb", ["ddddddd"]), gc("ddddddd", [])])
        check("graph merge opens a second lane", fork[0].branches == [1] && fork[1].col == 0 && fork[2].col == 1 && fork[1].passing == [1], "\(fork.map { ($0.col, $0.branches, $0.merges) })")
        check("graph lanes rejoin at the fork point", fork[3].col == 0 && fork[3].merges == [1] && fork[3].laneCount == 2)
        check("graph parses decorations", WDGraph.parseRefs("HEAD -> main, origin/main, origin/HEAD, tag: v1.0, feature/x") == [
            WDRef(name: "main", kind: .head), WDRef(name: "origin/main", kind: .remote), WDRef(name: "v1.0", kind: .tag), WDRef(name: "feature/x", kind: .remote)])
        let parsedLog = WDGraph.parse("aaaaaaaa1111\u{1f}bbbbbbbb2222 cccccccc3333\u{1f}HEAD -> main\u{1f}Me\u{1f}1760000000\u{1f}Merge x")
        check("graph log parse", parsedLog.count == 1 && parsedLog[0].parents.count == 2 && parsedLog[0].refs.first?.kind == .head && parsedLog[0].subject == "Merge x")
        let tr = WDGitParse.track("ahead 2, behind 1")
        check("branch track parse", tr.ahead == 2 && tr.behind == 1 && !tr.gone && WDGitParse.track("gone").gone)
        let bl = WDGitParse.branches("refs/heads/main\u{1f}main\u{1f}*\u{1f}origin/main\u{1f}ahead 1\u{1f}1760000000\u{1f}Fix\nrefs/remotes/origin/HEAD\u{1f}origin/HEAD\u{1f} \u{1f}\u{1f}\u{1f}1760000000\u{1f}x\nrefs/remotes/origin/dev\u{1f}origin/dev\u{1f} \u{1f}\u{1f}\u{1f}1760000000\u{1f}Dev", merged: ["refs/remotes/origin/dev"])
        check("branch list parse", bl.count == 2 && bl[0].isCurrent && bl[0].ahead == 1 && bl[1].isRemote && bl[1].merged && bl[1].shortName == "dev", "\(bl)")
        check("numstat files (binary has no counts)", WDGitParse.numstat("3\t1\ta.js\n-\t-\timg.png").map { [$0.added ?? -1, $0.removed ?? -1] } == [[3, 1], [-1, -1]])
        check("branch name validation", WDGitParse.validBranchName("feature/x") && !WDGitParse.validBranchName("-rf") && !WDGitParse.validBranchName("a b"))

        // Runner helpers
        check("port from flags", WDNodeProject.port(inFlags: "vite --port 3001") == 3001 && WDNodeProject.port(inFlags: "vite -p=4000") == 4000 && WDNodeProject.port(inFlags: "vite") == nil)
        check("vite url detect", WDRunnerModel.detectURL("  ➜  Local:   http://localhost:5174/")?.1 == 5174)
        check("ansi stripped", WDRunnerModel.clean("\u{1B}[32mready\u{1B}[0m in 200ms\r") == "ready in 200ms")
        let outdated = WDOutdated.parse(#"{"vite":{"current":"5.0.0","wanted":"5.4.1","latest":"7.1.0","type":"devDependencies"},"bad name!":{"latest":"1.0.0"}}"#)
        check("outdated parse", outdated.count == 1 && outdated[0].bump == .major && outdated[0].isDev)
        check("package name validation", WDOutdated.validName("@scope/pkg-1") && !WDOutdated.validName("a; rm -rf /") && !WDOutdated.validName("../x"))
        let env = WDEnvReport.parse("# c\nexport API_KEY=\"abcdef123456\"\nEMPTY=\nSHORT=abc\nVITE_X=hello world # note\nbad line")
        check("env keys", env.map(\.key) == ["API_KEY", "EMPTY", "SHORT", "VITE_X"], "\(env.map(\.key))")
        check("env never shows full value", env[0].masked == "ab" + String(repeating: "•", count: 10) && !env[0].masked.contains("cdef") && env[2].masked == "•••" && env[1].empty)

        // Colour maths
        check("contrast black/white = 21", abs(WDColor(css: "#000")!.contrast(with: WDColor(css: "#fff")!) - 21) < 0.01)
        check("contrast #777 on white ≈ 4.48", abs(WDColor(css: "#777777")!.contrast(with: WDColor(css: "#ffffff")!) - 4.48) < 0.02)
        check("hex/hsl round trip", WDColor(h: 243, s: 0.75, l: 0.59).hex == WDColor(css: "hsl(243 75% 59%)")!.hex)
        let c = WDColor(css: "#4F46E5")!
        let lch = c.oklch
        check("oklch round trip", WDColor(l: lch.l, c: lch.c, h: lch.h).hex == c.hex, WDColor(l: lch.l, c: lch.c, h: lch.h).hex)
        check("oklch string", c.oklchString.hasPrefix("oklch(51"), c.oklchString)
        check("short hex + alpha parse", WDColor(css: "#f0a")?.hex == "#FF00AA" && WDColor(css: "#11223380")?.a ?? 0 > 0.49)
        let fixed = WDColor(css: "#999999")!.adjusted(toContrast: 4.5, against: WDColor(css: "#ffffff")!)
        check("adjust to AA", (fixed?.contrast(with: WDColor(css: "#ffffff")!) ?? 0) >= 4.5)
        check("shade scale has 11 steps", c.shades().count == 11 && c.shades().first!.color.luminance > c.shades().last!.color.luminance)
        check("bezier endpoints", abs(WDEasing().value(at: 0)) < 1e-9 && abs(WDEasing().value(at: 1) - 1) < 1e-9)
        check("linear bezier is linear", abs(WDEasing(x1: 0, y1: 0, x2: 1, y2: 1).value(at: 0.3) - 0.3) < 1e-6)
        check("spring ends at 1", abs(WDSpring().value(at: 1) - 1) < 1e-9 && WDSpring().css.hasPrefix("linear(0"))

        // JSON
        if case .success(let v) = WDJSON.parse("{\"a\": [1, 2.50, true, null], \"b\": \"x\\u00e9\\n\"}") {
            check("json round trip keeps numbers", WDJSON.print(v, indent: nil) == "{\"a\":[1,2.50,true,null],\"b\":\"xé\\n\"}", WDJSON.print(v, indent: nil))
        } else { check("json parse", false) }
        if case .failure(let e) = WDJSON.parse("{\n  \"a\": 1,\n}") { check("json trailing comma location", e.line == 3 && e.message.contains("Trailing comma"), e.description) } else { check("json trailing comma", false) }
        if case .failure(let e) = WDJSON.parse("{'a': 1}") { check("json single quote", e.message.contains("double quotes"), e.message) } else { check("json single quote", false) }
        if case .failure(let e) = WDJSON.parse("[1, 2") { check("json unterminated", e.message.contains("never closed"), e.message) } else { check("json unterminated", false) }
        check("json repair", { if case .success = WDJSON.parse(WDJSON.repair("{ name: 'x', list: [1,2,], // c\n}")) { return true } else { return false } }())

        // HTML checker
        let issues = WDHTMLChecker.check("<html><body><img src=a.png><h1>T</h1><h3>x</h3><a href=\"#\">click here</a><input name=q><button></button></body></html>")
        let messages = issues.map(\.message)
        check("html: missing lang", messages.contains { $0.contains("no lang") })
        check("html: img alt", messages.contains { $0.contains("no alt") })
        check("html: heading skip", messages.contains { $0.contains("skips from h1 to h3") })
        check("html: unlabeled input", messages.contains { $0.contains("no label") })
        check("html: empty button", messages.contains { $0.contains("accessible name") })
        check("html: vague link", messages.contains { $0.contains("Vague link text") })
        let clean = WDHTMLChecker.check("<!doctype html><html lang=en><head><meta charset=utf-8><meta name=viewport content=\"width=device-width\"><title>T</title></head><body><main><h1>Hi</h1><label for=a>A</label><input id=a name=a></main></body></html>")
        check("html: clean page has no errors/warnings", clean.filter { $0.severity != .info }.isEmpty, clean.map(\.message).joined(separator: "; "))
        let unbalanced = WDHTMLChecker.check("<div><span>x</div>")
        check("html: unclosed tag", unbalanced.contains { $0.message.contains("never closed") })
        if let fix = WDHTMLChecker.check("<!doctype html><html><head><title>T</title></head><body></body></html>").compactMap(\.fix).first(where: { $0.title.contains("lang") }) {
            check("html: lang fix", WDHTMLChecker.apply(fix, to: "<!doctype html><html><head>").contains("<html lang=\"en\">"))
        } else { check("html: lang fix offered", false) }

        // API tester
        check("header name validation", WDAPIModel.validHeaderName("X-Api-Key") && !WDAPIModel.validHeaderName("Bad Header") && !WDAPIModel.validHeaderName("a\r\nb"))
        check("secret-looking names", WDAPIModel.looksSecret("OWM_API_KEY") && !WDAPIModel.looksSecret("BASE_URL"))
        var req = WDAPIRequest(name: "t", method: "POST", url: "https://api.example.com/w?q=Rex&appid={{OWM_KEY}}")
        req.headers = [WDKV(key: "Authorization", value: "Bearer abc123")]
        req.bodyKind = "json"; req.body = "{\"city\":\"Rexburg\"}"
        let js = WDAPISnippets.fetchAsync(req, response: nil)
        check("fetch snippet uses Vite env for variables", js.contains("import.meta.env.VITE_OWM_KEY") && js.contains("`https://api.example.com/w?q=Rex&appid=${import.meta.env.VITE_OWM_KEY}`"), js)
        check("fetch snippet never contains the literal secret", !js.contains("abc123"))
        check("fetch snippet has ok check + JSON.stringify", js.contains("response.ok") && js.contains("JSON.stringify("))
        let sample = WDJSON.parse("{\"name\":\"x\",\"main\":{},\"weather\":[]}")
        if case .success(let v) = sample { check("snippet reads response keys", WDAPISnippets.fetchAsync(WDAPIRequest(url: "https://x.test"), response: v).contains("const { name, main, weather } = data;")) }
        let curl = WDAPISnippets.curl(req, variables: [])
        check("curl uses env var, not value", curl.contains("\"$OWM_KEY\"") && !curl.contains("abc123"), curl)
        let before = WDKeychain.get(account: "selftest")
        WDKeychain.set("s3cret", account: "selftest")
        check("keychain round trip", WDKeychain.get(account: "selftest") == "s3cret")
        WDKeychain.delete(account: "selftest")
        check("keychain delete", WDKeychain.get(account: "selftest") == before)

        // Reference
        if let url = Bundle.main.url(forResource: "curated", withExtension: "json", subdirectory: "WebRef"), let fURL = Bundle.main.url(forResource: "features", withExtension: "json", subdirectory: "WebRef"),
           let curated = try? JSONDecoder().decode(WDRefCuratedFile.self, from: Data(contentsOf: url)), let file = try? JSONDecoder().decode(WDRefFile.self, from: Data(contentsOf: fURL)) {
            check("reference data loads", curated.entries.count > 150 && file.features.count > 1000, "\(curated.entries.count) \(file.features.count)")
            let items = WDRefIndex.buildItems(curated: curated.entries, file: file)
            let index = WDRefIndex()
            index.items = items
            check("search: dialog", index.search("dialog", filter: .all).first?.title.lowercased().contains("dialog") == true)
            check("search: float finds the old-code pattern", index.search("float left", filter: .all).first?.source == .pattern)
            check("search: XMLHttpRequest finds fetch pattern", index.search("XMLHttpRequest", filter: .all).first?.title.contains("fetch") == true)
            check("search: natural language", index.search("how do i center a div", filter: .all).first?.title.contains("Center") == true)
            check("search: :has", index.search(":has", filter: .css).contains { $0.title.contains(":has()") })
            check("deprecated flagged", items.contains { $0.deprecated != nil })
            let nesting = items.first { $0.id == "c:css-nesting" }
            check("baseline merged for nesting", nesting?.baseline != nil && nesting?.support.count == 4, "\(String(describing: nesting?.support))")
        } else { check("reference data loads", false) }


        // Git extras
        let conflicted = "a\n<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> feature\nz"
        let segs = WDConflict.parse(conflicted)
        check("conflict parse", segs.count == 3)
        check("conflict keep both", WDConflict.resolve(conflicted, hunk: 0, choice: .both) == "a\nmine\ntheirs\nz")
        check("conflict keep theirs", WDConflict.resolve(conflicted, hunk: 0, choice: .theirs) == "a\ntheirs\nz")

        // SVG
        let svgIn = "<?xml version=\"1.0\"?><!-- c --><svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:inkscape=\"http://www.inkscape.org/namespaces/inkscape\" width=\"48\" height=\"48\" viewBox=\"0 0 24 24\" onload=\"alert(1)\"><script>alert(1)</script><metadata>x</metadata><path d=\"M1.000000 2.500000L3 4\" fill=\"rgb(255,0,0)\"/></svg>"
        let svgOut = WDSVG.optimize(svgIn, WDSVGOptions())
        check("svg removes scripts, handlers, comments, metadata", !svgOut.output.contains("script") && !svgOut.output.contains("onload") && !svgOut.output.contains("<!--") && !svgOut.output.contains("metadata") && !svgOut.output.contains("inkscape"), svgOut.output)
        check("svg rounds numbers and shortens colors", svgOut.output.contains("M1 2.5L3 4") && svgOut.output.contains("#f00"), svgOut.output)
        check("svg drops size but keeps viewBox", !svgOut.output.contains("width=") && svgOut.output.contains("viewBox"))
        check("svg warns about removed code", svgOut.warnings.contains { $0.contains("Removed scripts") })
        var recolor = WDSVGOptions(); recolor.currentColor = true
        check("svg currentColor", WDSVG.optimize(svgIn, recolor).output.contains("currentColor"))
        check("svg invalid input reports an error", WDSVG.optimize("<svg><path></svg>", WDSVGOptions()).error != nil)
        check("svg data uri has no raw < or #", !WDSVG.dataURI("<svg fill='#fff'/>").dropFirst(19).contains("<") && !WDSVG.dataURI("<svg fill='#fff'/>").dropFirst(19).contains("#"))

        // Markdown
        let md = WDMarkdown.html("# Title\n\nA **bold** and `<b>` and [bad](javascript:alert(1)).\n\n- one\n- [x] two\n\n```js\nlet a = 1 < 2;\n```")
        check("markdown basics", md.contains("<h1>Title</h1>") && md.contains("<strong>bold</strong>") && md.contains("<li>one</li>") && md.contains("checked"), md)
        check("markdown escapes code", md.contains("&lt;b&gt;") && md.contains("1 &lt; 2"))
        check("markdown neutralizes javascript links", !md.contains("javascript:"), md)

        // Snippet harness
        let answer = "A card.\n```html\n<article class=\"card\"><button class=\"btn\" onclick=\"x()\">Go</button></article>\n```\n```css\n.card { background: rgba(0, 0, 0, 0.1); -webkit-transition: all 1s;\n  float: left; }\n```\n```js\nvar n = 0;\ndocument.querySelector('.missing').addEventListener('click', () => n++);\nif (list.indexOf(x) !== -1) {}\n```\n## Notes\n- ok"
        let parsed = WDSnippetHarness.parse(answer)
        check("harness parses blocks", parsed.summary == "A card." && !parsed.html.isEmpty && !parsed.css.isEmpty && !parsed.js.isEmpty && parsed.notes == "- ok")
        let partial = WDSnippetHarness.parse("Hi\n```css\n.a { color: red;")
        check("harness parses a streaming block", partial.css.contains(".a { color: red;"))
        let snipFixed = WDSnippetLint.autoFix(html: parsed.html, css: parsed.css, js: parsed.js)
        check("autofix modernizes safe things", snipFixed.css.contains("rgb(0 0 0 / 0.1)") && !snipFixed.css.contains("-webkit-transition") && snipFixed.js.contains("let n") && snipFixed.js.contains("list.includes(x)"), snipFixed.css + snipFixed.js)
        let lintMessages = WDSnippetLint.run(html: snipFixed.html, css: snipFixed.css, js: snipFixed.js).map(\.message)
        check("lint flags inline handler, float, missing selector", lintMessages.contains { $0.contains("Inline event handler") } && lintMessages.contains { $0.contains("Float used") } && lintMessages.contains { $0.contains(".missing") }, "\(lintMessages)")
        check("lint passes clean code", WDSnippetLint.run(html: "<button type=\"button\" class=\"a\">Hi</button>", css: ".a { display: grid; }", js: "document.querySelector('.a').addEventListener('click', () => {});").filter { $0.severity != .info }.isEmpty)
        check("page builder", WDSnippetHarness.page(html: "<p>x</p>", css: "p{}", js: "let a = 1; </script>").contains("type=\"module\"") )

        // Form tester plan
        let emailField = WDFormField(selector: "#e", name: "email", type: "email", tag: "input", required: true, pattern: "", min: "", max: "", step: "", minlength: 0, maxlength: 0, autocomplete: "", label: "Email", placeholder: "", disabled: false, firstOptionEmpty: false)
        let plan = WDFormModel.plan(for: emailField)
        check("form plan for a required email", plan.contains { $0.value.isEmpty && $0.expectValid == false } && plan.contains { $0.value.contains("@") && $0.expectValid == true })
        let numberField = WDFormField(selector: "#n", name: "age", type: "number", tag: "input", required: false, pattern: "", min: "18", max: "99", step: "", minlength: 0, maxlength: 0, autocomplete: "", label: "Age", placeholder: "", disabled: false, firstOptionEmpty: false)
        check("form plan for number min/max", WDFormModel.plan(for: numberField).map(\.value) == ["17", "18", "100", "99"], "\(WDFormModel.plan(for: numberField).map(\.value))")

        // Mock API engine
        let engine = WDMockEngine()
        engine.configure(WDMockState(port: 1, cors: true, routes: [WDMockPresets.weather], resources: [WDMockPresets.users]), liveData: [:])
        func call(_ method: String, _ path: String, _ query: [String: String] = [:], _ body: String = "") -> WDMockEngine.Response {
            engine.respond(.init(method: method, path: path, query: query, headers: [:], body: Data(body.utf8)))
        }
        check("mock list", call("GET", "/api/users").status == 200 && String(decoding: call("GET", "/api/users").body, as: UTF8.self).contains("Ada"))
        check("mock get one and 404", call("GET", "/api/users/2").status == 200 && call("GET", "/api/users/99").status == 404)
        let created = call("POST", "/api/users", [:], "{\"name\":\"New\"}")
        check("mock create assigns an id", created.status == 201 && String(decoding: created.body, as: UTF8.self).contains("\"id\":4"), String(decoding: created.body, as: UTF8.self))
        check("mock delete", call("DELETE", "/api/users/4").status == 200 && call("GET", "/api/users/4").status == 404)
        check("mock search and paging", String(decoding: call("GET", "/api/users", ["q": "grace"]).body, as: UTF8.self).contains("Grace") && call("GET", "/api/users", ["_limit": "1"]).headers["X-Total-Count"] == "3")
        check("mock route substitutes the query", String(decoding: call("GET", "/api/weather", ["city": "Rexburg"]).body, as: UTF8.self).contains("\"Rexburg\""))
        check("mock cors and preflight", call("OPTIONS", "/api/users").status == 204 && call("GET", "/api/users").headers["Access-Control-Allow-Origin"] == "*")
        check("mock unknown path", call("GET", "/nope").status == 404)

        // Image prep
        let tmp = FileManager.default.temporaryDirectory.appending(path: "fluence-selftest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        if let ctx = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let image = { () -> CGImage? in ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400)); return ctx.makeImage() }() {
            let src = tmp.appending(path: "photo.png")
            _ = WDImageModel.encode(image, type: "public.png", to: src, quality: 1, flatten: false)
            let out = WDImageModel.process(src, widths: [200, 400], formats: ["jpeg", "avif", "png"], quality: 0.8, into: tmp.appending(path: "out"), cwebp: nil)
            check("image prep writes every size and format", out.0.count == 6 && out.0.allSatisfy { $0.bytes > 0 } && out.0.contains { $0.width == 200 && $0.format == "avif" }, "\(out.0.map { "\($0.format)\($0.width)" }) \(out.1 ?? "")")
            let first = WDImageModel.process(src, widths: [200], formats: ["jpeg"], quality: 0.8, into: tmp.appending(path: "again"), cwebp: nil)
            let again = WDImageModel.process(src, widths: [200], formats: ["jpeg"], quality: 0.8, into: tmp.appending(path: "again"), cwebp: nil)
            check("image prep never overwrites", first.0.first != nil && again.0.first != nil && first.0.first?.url != again.0.first?.url, again.0.first?.url.lastPathComponent ?? "")
            let big = WDImageModel.process(src, widths: [5000], formats: ["jpeg"], quality: 0.8, into: tmp.appending(path: "up"), cwebp: nil)
            check("image prep never scales up", big.0.first?.width == 600)
            let icons = WDImageModel.makeIcons(from: src, into: tmp.appending(path: "icons"))
            check("icon set", icons.0.count == 5 && icons.0.contains { $0.lastPathComponent == "favicon.ico" }, "\(icons.0.map(\.lastPathComponent))")
        } else { check("image fixture", false) }
        try? FileManager.default.removeItem(at: tmp)

        // Checklist
        check("checklist markdown", WDChecklistModel.shared.markdown(WDWeek(title: "Week 1", tasks: [WDTask(title: "A", done: true), WDTask(title: "B", note: "link")])) == "## Week 1\n\n- [x] A\n- [ ] B (link)\n")

        // Commit-message ideas never throw on empty input
        check("lorem", WDLorem.paragraph(WDLorem.classic, first: true).hasPrefix("Lorem ipsum dolor sit amet"))
        check("fake data json is valid", { if case .success = WDJSON.parse(WDFake.json((0..<3).map { WDFake.record($0, fields: ["id", "fullName", "price", "inStock"]) })) { return true } else { return false } }())

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        fflush(stdout)
    }
}
