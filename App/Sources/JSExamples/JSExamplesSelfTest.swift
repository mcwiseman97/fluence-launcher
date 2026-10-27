import AppKit
import Foundation
import WebKit

/// `--jsexamples-selftest` checks the catalog and then runs every demo in the real sandbox, reporting any uncaught error.
@MainActor
enum WDDemoSelfTest {
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
        if !ok { failures += 1 }
        fflush(stdout)
    }

    /// What a demo's console must contain once it has run.
    private static let expectedOutput: [String: [String]] = [
        "debounce": ["searching for: java"],
        "intl": ["$1,234,567.89"],
        "url-parse": ["https://shop.example.com:8080/products/tents?color=red&sort=price#reviews"],
        "memoize": ["fib(50) = 12586269025"],
        "event-emitter": ["first item only: tent"],
        "web-crypto": ["2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"],
        "concurrency-pool": ["most jobs running at once: 3", "[1, 4, 9, 16, 25, 36, 49, 64]"],
        "closures": ["var: [3, 3, 3] | let: [0, 1, 2]"],
        "web-worker": ["primes below 5 million: 348513"],
        "set-math": ["do both: [\"Grace\", \"Alan\"]"],
        "sequential-vs-parallel": ["sequential:", "parallel (Promise.all):"],
        "caesar-cipher": ["Round trip"],
        "mutation-observer": ["added: item 2"],
        "keyboard-shortcuts": [],
        "this-binding": ["Hi, I'm undefined", "Hi, I'm Grace"],
        "tagged-templates": ["&lt;script&gt;"],
        "retry-backoff": ["result: { ok: true, attempt: 3 }"],
        "fetch-json": ["request failed"],
    ]

    /// A page-side check, evaluated after the demo has run. It must evaluate to true.
    private static let pageChecks: [String: String] = [
        "todo-list": "document.querySelectorAll('#list li').length === 2 && document.querySelector('#count').textContent === '1 of 2 left'",
        "live-filter": "document.querySelector('#status').textContent === '2 of 8 shown'",
        "sortable-table": "document.querySelector('tbody tr td').textContent === 'Lantern'",
        "password-meter": "document.querySelector('#label').textContent === 'Excellent'",
        "accordion": "document.querySelector('#p1').hidden === false && document.querySelector('#p2').hidden === true",
        "rock-paper-scissors": "document.querySelector('#score').textContent.length > 0",
        "caesar-cipher": "document.querySelector('#output').textContent === 'Phhw ph dw wkh fdpsiluh dw plgqljkw!'",
        "tic-tac-toe": "(() => { const b = [...document.querySelectorAll('#board button')]; b[0].click(); return b.filter((x) => x.textContent === 'O').length === 1; })()",
        "memory-match": "document.querySelectorAll('.card').length === 16",
        "custom-element": "document.querySelector('rating-stars').shadowRoot.querySelectorAll('button:not(.off)').length === 4",
        "template-cards": "document.querySelectorAll('.card').length === 3 && document.querySelectorAll('.card button:disabled').length === 1",
        "safe-elements": "document.querySelector('#safe').textContent.includes('<b>Mallory</b>')",
        "dark-mode": "['light', 'dark'].includes(document.documentElement.dataset.theme)",
        "cookie-clicker": "document.querySelector('#count').textContent === '20 cookies (0/s)'",
        "form-data": "document.querySelector('#out').textContent.includes('ada@example.com')",
        "palette": "document.querySelectorAll('.swatch').length === 5",
        "resize-observer": "/\\d+ × \\d+ px/.test(document.querySelector('#size').textContent)",
        "magic-8-ball": "document.querySelector('#answer').textContent.startsWith('🎱')",
        "keyboard-shortcuts": "document.querySelectorAll('#log li').length === 2",
        "dice": "document.querySelectorAll('.die').length === 3",
        "snake": "(() => { document.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp' })); return document.querySelector('#info').textContent.includes('Score'); })()",
        "proxy-reactive": "document.querySelector('#out').textContent === '2'",
        "dialog": "(() => { const d = document.querySelector('#confirm'); d.showModal(); const open = d.open; d.close('delete'); return open && d.returnValue === 'delete'; })()",
        "typewriter": "document.querySelector('#type').textContent.length > 0",
        "countdown": "/^\\d+d \\d\\dh \\d\\dm \\d\\ds$/.test(document.querySelector('#out').textContent)",
    ]

    private static let errorPrefixes = ["Uncaught", "Unhandled", "SyntaxError", "ReferenceError", "TypeError", "RangeError", "The script ran for more than"]

    static func start() {
        Task { await run() }
    }

    private static func run() async {
        let all = WDDemoCatalog.all

        // Catalog integrity
        check("catalog has demos", all.count >= 50, "\(all.count)")
        check("ids are unique", Set(all.map(\.id)).count == all.count)
        check("every demo has text", all.allSatisfy { !$0.title.isEmpty && !$0.blurb.isEmpty && !$0.js.wdTrimmed.isEmpty })
        check("every category has demos", WDDemoCategory.allCases.allSatisfy { c in all.contains { $0.category == c } })
        check("every level has demos", WDDemoLevel.allCases.allSatisfy { l in all.contains { $0.level == l } })
        for category in WDDemoCategory.allCases {
            let n = all.filter { $0.category == category }.count
            check("\(category.title) has at least 5", n >= 5, "\(n)")
        }
        check("page builder", WDDemo.page(html: "<p>x</p>", css: "p{}", js: "a</script>b").contains("<\\/script>"))

        // Filtering
        let model = WDDemoModel()
        model.category = nil; model.level = nil; model.favoritesOnly = false
        model.query = "debounce"
        check("search by title", model.filtered.contains { $0.id == "debounce" })
        model.query = "canvas"
        check("search by tag", model.filtered.contains { $0.id == "snake" })
        model.query = "ADVANCED game"
        check("search by words in any order", model.filtered.contains { $0.id == "tic-tac-toe" } && model.filtered.allSatisfy { $0.level == .advanced })
        model.query = ""
        model.level = .simple
        check("level filter", !model.filtered.isEmpty && model.filtered.allSatisfy { $0.level == .simple })
        model.category = .fun
        check("category + level filter", model.filtered.allSatisfy { $0.level == .simple && $0.category == .fun })
        model.category = nil; model.level = nil
        model.query = "zzzzqqq"
        check("no match", model.filtered.isEmpty)
        model.query = ""

        // Drafts
        if let demo = all.first {
            var draft = model.draft(for: demo)
            check("untouched demo is not edited", !model.isEdited(demo))
            draft.js += "\n// changed"
            model.setDraft(draft, for: demo)
            check("edit is tracked", model.isEdited(demo))
            model.reset(demo)
            check("reset clears the edit", !model.isEdited(demo))
        }

        // Run every demo
        let runner = WDJSRunner()
        for demo in all {
            let start = Date()
            runner.clear()
            let page = WDDemoModel.runnable(WDDemoDraft(js: demo.js, html: demo.html, css: demo.css))
            await runner.run(js: page.js, html: page.html, css: page.css, network: false)
            // Give timers, animation frames and workers time to report.
            try? await Task.sleep(for: .milliseconds(demo.id == "web-worker" || demo.id == "retry-backoff" ? 1800 : 700))

            let entries = runner.entries
            let errors = entries.filter { entry in entry.level == .error && errorPrefixes.contains(where: { entry.text.hasPrefix($0) }) }
            check("runs: \(demo.id)", errors.isEmpty, errors.map { $0.text }.joined(separator: " | "))

            let text = entries.map { $0.text }.joined(separator: "\n")
            for expected in expectedOutput[demo.id] ?? [] {
                check("  output of \(demo.id) has “\(expected.prefix(40))”", text.contains(expected), String(text.prefix(300)))
            }
            if demo.id == "event-loop" {
                let order = ["sync 1", "sync 2", "sync 3", "microtask 1", "microtask 2", "microtask 3", "macrotask"]
                let positions = order.map { text.range(of: $0)?.lowerBound }
                let ok = positions.allSatisfy { $0 != nil } && zip(positions, positions.dropFirst()).allSatisfy { $0!.utf16Offset(in: text) < $1!.utf16Offset(in: text) }
                check("  event-loop prints in the documented order", ok, text)
            }
            if demo.html.isEmpty, let view = runner.webView, !text.isEmpty {
                let shown = await evaluate("document.querySelectorAll('#fl-out div').length > 0", in: view)
                check("  console shown on the page for \(demo.id)", shown == true)
            }
            if let expression = pageChecks[demo.id], let view = runner.webView {
                let value = await evaluate(expression, in: view)
                check("  page state of \(demo.id)", value == true, "got \(String(describing: value))")
            }
            _ = start
        }
        runner.stop()

        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    private static func evaluate(_ expression: String, in view: WKWebView) async -> Bool? {
        await withCheckedContinuation { (c: CheckedContinuation<Bool?, Never>) in
            view.evaluateJavaScript(expression) { value, _ in c.resume(returning: value as? Bool) }
        }
    }
}
