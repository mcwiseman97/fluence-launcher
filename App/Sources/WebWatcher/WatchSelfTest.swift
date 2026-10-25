import Foundation

/// `--webwatch-selftest <server-url>` checks selectors, numbers, diffs and conditions, then watches a local test server
/// end to end (page changes, errors, size cap, request header, page scripts). The server is `Scripts/webwatch-testserver.py`.
@MainActor
enum WatchSelfTest {
    static func run(server: String?) {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
            if !ok { failures += 1 }
            fflush(stdout)
        }
        let html = """
        <html><head><title>Shop &amp; Co</title><style>.x{color:red}</style><script>var hidden = 1;</script></head>
        <body><div id="main" class="page wide"><h1>Running shoes</h1>
        <p>Intro text<br>second line</p>
        <div class="price-box"><span class="price sale" data-sku="A-1">$1,299.99</span> <span class="was">$1,499.00</span></div>
        <ul id="posts"><li><a href="/a">First post</a></li><li><a href="/b">Second post</a></li><li class="last">Third</li></ul>
        <p id="stock" data-state="in-stock-now">In stock (12 left)</p>
        <table><tr><td>a</td><td>b</td></tr></table><p>unclosed <b>bold
        </div></body></html>
        """
        let data = Data(html.utf8)
        func text(_ selector: String?) -> (String, Int)? {
            guard let e = try? HTMLQuery.extract(data, selector: selector) else { return nil }
            return (e.text, e.matches)
        }
        check("page text skips scripts and styles", !(text(nil)?.0 ?? "").contains("hidden") && !(text(nil)?.0 ?? "").contains("color:red") && (text(nil)?.0 ?? "").contains("Running shoes"), text(nil)?.0 ?? "nil")
        check("block elements make lines", (text(nil)?.0 ?? "").contains("Running shoes\nIntro text"), text(nil)?.0 ?? "nil")
        check("class selector", text(".price")?.0 == "$1,299.99", "\(String(describing: text(".price")))")
        check("compound selector", text("span.price.sale")?.0 == "$1,299.99")
        check("id selector", text("#stock")?.0 == "In stock (12 left)")
        check("descendant + tag", text("#main h1")?.0 == "Running shoes")
        check("child combinator", text("#posts > li")?.1 == 3)
        check("attribute equals", text("[data-sku=\"A-1\"]")?.0 == "$1,299.99" && text("[data-sku=A-1]")?.1 == 1)
        check("attribute starts/contains/ends", text("[data-state^=in-stock]")?.1 == 1 && text("[data-state*=stock]")?.1 == 1 && text("[data-state$=now]")?.1 == 1)
        check("selector list", text(".price, .was")?.1 == 2)
        check("first/last/nth-child", text("li:first-child")?.0 == "First post" && text("#posts li:last-child")?.0 == "Third" && text("#posts li:nth-child(2)")?.0 == "Second post")
        check("adjacent sibling", text(".price + .was")?.0 == "$1,499.00")
        check("class on multi-class element", text(".wide h1")?.0 == "Running shoes")
        check("no match is zero, not an error", text(".nope")?.1 == 0)
        check("title extracted", (try? HTMLQuery.extract(data, selector: nil))?.title == "Shop & Co")
        check("unsupported pseudo explained", { do { _ = try HTMLQuery.xpath(for: "a:hover"); return false } catch { return error.localizedDescription.contains(":hover") } }())
        check("empty selector explained", { do { _ = try HTMLQuery.xpath(for: "  "); return false } catch { return true } }())
        check("unclosed bracket explained", { do { _ = try HTMLQuery.xpath(for: "a[href"); return false } catch { return error.localizedDescription.contains("never closed") } }())
        check("quote-safe values", (try? HTMLQuery.xpath(for: "a[title=\"it's\"]"))?.contains("it's") == true)
        let rss = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Blog</title><item><title>Post one</title></item><item><title>Post two</title></item></channel></rss>"
        check("RSS items via selector", (try? HTMLQuery.extract(Data(rss.utf8), selector: "item > title"))?.text == "Post one\nPost two")
        let atom = "<?xml version=\"1.0\"?><feed xmlns=\"http://www.w3.org/2005/Atom\"><entry><title>A1</title></entry><entry><title>A2</title></entry></feed>"
        check("Atom with namespace", (try? HTMLQuery.extract(Data(atom.utf8), selector: "entry title"))?.text == "A1\nA2")

        // Numbers
        check("number: US price", NumberParser.parse("$1,299.99") == 1299.99)
        check("number: European price", NumberParser.parse("1.299,99 €") == 1299.99)
        check("number: decimal comma", NumberParser.parse("12,5 kg") == 12.5)
        check("number: thousands comma", NumberParser.parse("In stock (1,200)") == 1200)
        check("number: plain and first-wins", NumberParser.parse("Only 3 left, was 9") == 3)
        check("number: none", NumberParser.parse("Sold out") == nil)
        check("number: negative", NumberParser.parse("-4.5%") == -4.5)

        // Conditions
        func watch(_ c: WatchCondition, value: String = "") -> Watch { var w = Watch(); w.condition = c; w.value = value; return w }
        check("first reading never alerts", WatchEvaluator.evaluate(watch(.anyChange), old: nil, new: "x").alert == nil)
        check("any change alerts", WatchEvaluator.evaluate(watch(.anyChange), old: "a", new: "b").alert != nil && WatchEvaluator.evaluate(watch(.anyChange), old: "a", new: "a").alert == nil)
        check("price drops below limit once", WatchEvaluator.evaluate(watch(.below, value: "100"), old: "$120", new: "$90").alert?.contains("dropped below") == true
              && WatchEvaluator.evaluate(watch(.below, value: "100"), old: "$90", new: "$80").alert == nil
              && WatchEvaluator.evaluate(watch(.below, value: "100"), old: "$120", new: "$110").alert == nil)
        check("price rises above limit", WatchEvaluator.evaluate(watch(.above, value: "100"), old: "$90", new: "$101").alert?.contains("rose above") == true)
        check("text appears / disappears", WatchEvaluator.evaluate(watch(.appears, value: "in stock"), old: "Sold out", new: "In Stock now").alert != nil
              && WatchEvaluator.evaluate(watch(.appears, value: "in stock"), old: "In stock", new: "In stock!").alert == nil
              && WatchEvaluator.evaluate(watch(.disappears, value: "sale"), old: "Big sale", new: "Normal").alert != nil)
        let items = WatchEvaluator.evaluate(watch(.newItems), old: "A\nB", new: "C\nA\nB")
        check("new items alert names the new one", items.alert == "New: C", items.alert ?? "nil")
        check("removed items are not 'new'", WatchEvaluator.evaluate(watch(.newItems), old: "A\nB", new: "A").alert == nil)
        check("ignore pattern drops noisy lines", WatchEvaluator.normalized("Price 5\nUpdated 3 minutes ago", ignore: "Updated \\d+") == "Price 5")
        check("change summary for prices", WatchEvaluator.describe(old: "$120.00", new: "$99.99") == "120 → 99.99", WatchEvaluator.describe(old: "$120.00", new: "$99.99"))

        // Diff
        let d = TextDiff.compare("one\ntwo\nthree", "one\n2\nthree\nfour")
        check("line diff", d.map(\.kind) == [.same, .removed, .added, .same, .added] && d[1].text == "two" && d[2].text == "2", "\(d.map { "\($0.kind) \($0.text)" })")
        let w = TextDiff.compare("price is 5 today", "price is 7 today")
        check("word diff for one-liners", w.filter { $0.kind == .removed }.map(\.text) == ["5"] && w.filter { $0.kind == .added }.map(\.text) == ["7"])

        // Addresses
        func ok(_ s: String) -> Bool { if case .success = WebFetcher.validate(s) { return true } else { return false } }
        check("address validation", ok("example.com/x") && ok("http://localhost:8080") && !ok("file:///etc/passwd") && !ok("javascript:alert(1)") && !ok("https://user:pw@example.com") && !ok(""))

        guard let server, let base = URL(string: server) else {
            print(failures == 0 ? "ALL PASS (no server given: end-to-end checks skipped)" : "\(failures) FAILED"); fflush(stdout); exit(failures == 0 ? 0 : 1)
        }
        Task { @MainActor in
            func get(_ path: String) async { if let u = URL(string: base.absoluteString + "/" + path) { _ = try? await URLSession.shared.data(from: u) } }
            func w(_ path: String, _ edit: (inout Watch) -> Void) -> Watch { var x = Watch(); x.name = path; x.url = base.appending(path: path).absoluteString; edit(&x); return x }

            // Fetch + extract
            let price = w("shop") { $0.target = .element; $0.selector = ".price" }
            let p1 = try? await WatchEngine.probe(price)
            check("e2e: reads the price element", p1?.text == "$120.00" && p1?.matches == 1, "\(String(describing: p1?.text))")
            let missing = w("shop") { $0.target = .element; $0.selector = ".nothing-here" }
            check("e2e: selector matching nothing reports zero", (try? await WatchEngine.probe(missing))?.matches == 0)
            do { _ = try await WatchEngine.probe(w("does-not-exist") { _ in }); check("e2e: 404 is an error", false) } catch { check("e2e: 404 is an error", error.localizedDescription.contains("404"), error.localizedDescription) }
            do { _ = try await WatchEngine.probe(w("big") { _ in }); check("e2e: size cap", false) } catch { check("e2e: size cap", error.localizedDescription.contains("bigger than"), error.localizedDescription) }
            do { var refused = Watch(); refused.url = "http://127.0.0.1:9/"; _ = try await WatchEngine.probe(refused); check("e2e: refused connection", false) } catch { check("e2e: refused connection explained", error.localizedDescription.contains("refused") || error.localizedDescription.contains("couldn"), error.localizedDescription) }
            let rss = try? await WatchEngine.probe(w("feed.xml") { $0.target = .element; $0.selector = "item > title" })
            check("e2e: RSS feed", rss?.text == "Post one\nPost two", "\(String(describing: rss?.text))")
            let latin = try? await WatchEngine.probe(w("latin1") { $0.target = .element; $0.selector = "p" })
            check("e2e: other charsets decode", latin?.text == "Café crème", "\(String(describing: latin?.text))")

            // Request header goes to the Keychain-backed store and is sent
            var secret = w("echo-header") { $0.target = .page; $0.headerName = "X-Watch-Token" }
            secret.id = UUID()
            WatchSecrets.set("s3cret-token", for: secret.id)
            let echoed = try? await WatchEngine.probe(secret)
            check("e2e: header value sent from the secret store", echoed?.text.contains("s3cret-token") == true, "\(String(describing: echoed?.text))")
            WatchSecrets.set(nil, for: secret.id)
            let saved = (try? String(contentsOf: ToolStorage.directory("WebWatcher").appending(path: "watches.json"), encoding: .utf8)) ?? ""
            check("secret never written to the watch file", !saved.contains("s3cret-token"))

            // Page scripts
            let jsPlain = try? await WatchEngine.probe(w("js") { $0.target = .element; $0.selector = "#price" })
            check("e2e: plain fetch doesn't see script-built content", jsPlain?.text == "loading…", "\(String(describing: jsPlain?.text))")
            let jsRendered = try? await WatchEngine.probe(w("js") { $0.target = .element; $0.selector = "#price"; $0.renderScripts = true })
            check("e2e: run page scripts sees it", jsRendered?.text == "$42.00", "\(String(describing: jsRendered?.text))")

            // Engine: baseline, change, alert, versions
            let engine = WatchEngine.shared
            engine.loadIfNeeded()
            await get("reset")
            var drop = w("shop") { $0.name = "Shoes"; $0.target = .element; $0.selector = ".price"; $0.condition = .below; $0.value = "100" }
            drop.id = UUID()
            engine.add(drop, headerValue: nil)
            try? await Task.sleep(for: .seconds(2))
            var state = engine.watches.first { $0.id == drop.id }
            check("engine: first reading is a baseline", state?.current == "$120.00" && state?.health == .ok && state?.unread == false && state?.versions.count == 1, "\(String(describing: state?.current))")
            let before = NotificationHub.shared.items.count
            await get("set?price=95.00")
            await engine.check(drop.id)
            state = engine.watches.first { $0.id == drop.id }
            check("engine: change detected with before/after", state?.unread == true && state?.versions.count == 2 && state?.latestSummary == "120 → 95" && state?.current == "$95.00", "\(String(describing: state?.latestSummary))")
            check("engine: condition met raises a Fluence notification", NotificationHub.shared.items.count == before + 1 && NotificationHub.shared.items.first?.body.contains("dropped below") == true, NotificationHub.shared.items.first?.body ?? "none")
            await get("set?price=90.00")
            await engine.check(drop.id)
            check("engine: already below the limit does not alert again", NotificationHub.shared.items.count == before + 1)
            await get("set?price=150.00")
            await engine.check(drop.id)
            await get("set?price=80.00")
            await engine.check(drop.id)
            check("engine: crossing again alerts again", NotificationHub.shared.items.count == before + 2)
            check("engine: history is kept", (engine.watches.first { $0.id == drop.id }?.versions.count ?? 0) >= 5)

            // Down detection
            var up = w("flaky") { $0.name = "Flaky"; $0.condition = .down; $0.intervalMinutes = 1 }
            up.id = UUID()
            await get("flaky?mode=up")
            engine.add(up, headerValue: nil)
            try? await Task.sleep(for: .seconds(2))
            let n0 = NotificationHub.shared.items.count
            await get("flaky?mode=down")
            await engine.check(up.id)
            check("down: one failure is not an outage yet", engine.watches.first { $0.id == up.id }?.isDown == false && NotificationHub.shared.items.count == n0)
            await engine.check(up.id)
            check("down: second failure raises the alert", engine.watches.first { $0.id == up.id }?.isDown == true && NotificationHub.shared.items.first?.title.contains("is down") == true, NotificationHub.shared.items.first?.title ?? "none")
            await get("flaky?mode=up")
            await engine.check(up.id)
            check("down: recovery is announced", engine.watches.first { $0.id == up.id }?.isDown == false && NotificationHub.shared.items.first?.title.contains("back up") == true, NotificationHub.shared.items.first?.title ?? "none")

            // Editing resets the baseline
            var moved = engine.watches.first { $0.id == drop.id }!
            moved.selector = ".was"
            engine.update(moved, headerValue: nil)
            try? await Task.sleep(for: .seconds(2))
            let after = engine.watches.first { $0.id == drop.id }
            check("editing what is watched starts a fresh baseline", after?.versions.count == 1 && after?.unread == false && after?.current.contains("150") == true, "\(String(describing: after?.current)) \(String(describing: after?.versions.count))")

            engine.remove(drop.id); engine.remove(up.id)
            engine.saveNow()
            let file = (try? String(contentsOf: ToolStorage.directory("WebWatcher").appending(path: "watches.json"), encoding: .utf8)) ?? ""
            check("removed watches are gone from disk", !file.contains("Shoes") && !file.contains("Flaky"))
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
