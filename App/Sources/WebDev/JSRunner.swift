import AppKit
import Foundation
import Darwin
import WebKit

/// Ends a web view's content process. Dropping the view isn't enough when a script is stuck in a loop.
@MainActor func wdTerminateWebContent(_ view: WKWebView?) {
    guard let view else { return }
    let selector = NSSelectorFromString("_killWebContentProcess")
    if view.responds(to: selector) { view.perform(selector) }
    // A process stuck in a tight loop doesn't answer, so signal it directly too.
    if let pid = (view.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 1 { kill(pid, SIGKILL) }
}

// MARK: - Console output

struct WDConsoleEntry: Identifiable, Sendable {
    enum Level: String, Sendable { case log, info, warn, error, debug, result, system }
    let id: Int
    let level: Level
    let text: String
    var line: Int?
}

// MARK: - Sandbox page

private let wdConsoleBootstrap = #"""
(() => {
  let count = 0;
  const LIMIT = 4000;
  const post = (level, text) => {
    if (count > LIMIT) return;
    if (count === LIMIT) { count++; webkit.messageHandlers.fl.postMessage({ level: 'warn', text: 'Output limit reached; further messages are dropped.' }); return; }
    count++;
    webkit.messageHandlers.fl.postMessage({ level, text });
  };
  const fmt = (v, d = 0, seen = []) => {
    const t = typeof v;
    if (v === null) return 'null';
    if (v === undefined) return 'undefined';
    if (t === 'string') return d === 0 ? v : JSON.stringify(v);
    if (t === 'number' || t === 'boolean') return String(v);
    if (t === 'bigint') return String(v) + 'n';
    if (t === 'symbol') return v.toString();
    if (t === 'function') return `[Function ${v.name || '(anonymous)'}]`;
    if (v instanceof Error) return v.stack ? `${v.name}: ${v.message}\n${v.stack}` : `${v.name}: ${v.message}`;
    if (seen.includes(v)) return '[Circular]';
    if (v instanceof Date) return isNaN(v) ? 'Invalid Date' : v.toISOString();
    if (v instanceof RegExp) return String(v);
    if (v instanceof Promise) return 'Promise { … }';
    if (typeof Node !== 'undefined' && v instanceof Node) {
      if (v.nodeType !== 1) return String(v);
      const cls = typeof v.className === 'string' && v.className.trim() ? '.' + v.className.trim().split(/\s+/).join('.') : '';
      return `<${v.localName}${v.id ? '#' + v.id : ''}${cls}>`;
    }
    if (d >= 3) return Array.isArray(v) ? '[Array]' : '[Object]';
    const next = [...seen, v];
    if (Array.isArray(v)) return '[' + v.slice(0, 100).map(x => fmt(x, d + 1, next)).join(', ') + (v.length > 100 ? `, … ${v.length - 100} more` : '') + ']';
    if (v instanceof Map) return `Map(${v.size}) { ` + [...v].slice(0, 50).map(([k, x]) => fmt(k, d + 1, next) + ' => ' + fmt(x, d + 1, next)).join(', ') + ' }';
    if (v instanceof Set) return `Set(${v.size}) { ` + [...v].slice(0, 50).map(x => fmt(x, d + 1, next)).join(', ') + ' }';
    if (typeof NodeList !== 'undefined' && (v instanceof NodeList || v instanceof HTMLCollection)) return `${v.constructor.name}(${v.length}) [` + [...v].slice(0, 50).map(x => fmt(x, d + 1, next)).join(', ') + ']';
    const keys = Object.keys(v);
    const name = v.constructor && v.constructor !== Object ? v.constructor.name + ' ' : '';
    if (!keys.length) return name + '{}';
    return name + '{ ' + keys.slice(0, 50).map(k => (/^[A-Za-z_$][\w$]*$/.test(k) ? k : JSON.stringify(k)) + ': ' + fmt(v[k], d + 1, next)).join(', ') + (keys.length > 50 ? ', …' : '') + ' }';
  };
  window.__fmt = fmt;
  let indent = '';
  const line = (args) => indent + args.map(a => fmt(a)).join(' ').split('\n').join('\n' + indent);
  for (const level of ['log', 'info', 'warn', 'error', 'debug']) console[level] = (...args) => post(level, line(args));
  console.trace = (...args) => post('log', line(['Trace:', ...args]));
  console.dir = (v) => post('log', line([v]));
  console.group = (...args) => { if (args.length) post('log', line(args)); indent += '  '; };
  console.groupCollapsed = console.group;
  console.groupEnd = () => { indent = indent.slice(2); };
  console.assert = (cond, ...args) => { if (!cond) post('error', line(['Assertion failed:', ...args])); };
  const counts = {}, timers = {};
  console.count = (label = 'default') => { counts[label] = (counts[label] || 0) + 1; post('log', line([`${label}: ${counts[label]}`])); };
  console.countReset = (label = 'default') => { counts[label] = 0; };
  console.time = (label = 'default') => { timers[label] = performance.now(); };
  console.timeEnd = (label = 'default') => { if (label in timers) { post('log', line([`${label}: ${(performance.now() - timers[label]).toFixed(2)} ms`])); delete timers[label]; } };
  console.timeLog = (label = 'default') => { if (label in timers) post('log', line([`${label}: ${(performance.now() - timers[label]).toFixed(2)} ms`])); };
  console.clear = () => webkit.messageHandlers.fl.postMessage({ level: 'clear', text: '' });
  console.table = (data) => {
    if (data === null || typeof data !== 'object') return post('log', line([data]));
    const rows = Array.isArray(data) ? data.map((v, i) => [i, v]) : Object.entries(data);
    const cols = [];
    const cells = rows.map(([k, v]) => {
      const row = { '(index)': String(k) };
      if (v !== null && typeof v === 'object') { for (const [c, x] of Object.entries(v)) { if (!cols.includes(c)) cols.push(c); row[c] = fmt(x, 1); } }
      else { if (!cols.includes('Value')) cols.push('Value'); row.Value = fmt(v, 1); }
      return row;
    });
    const heads = ['(index)', ...cols];
    const widths = heads.map(h => Math.max(h.length, ...cells.map(r => (r[h] ?? '').length)));
    const row = (r) => '│ ' + heads.map((h, i) => (r[h] ?? '').padEnd(widths[i])).join(' │ ') + ' │';
    const sep = (l, m, r) => l + widths.map(w => '─'.repeat(w + 2)).join(m) + r;
    post('log', [sep('┌', '┬', '┐'), row(Object.fromEntries(heads.map(h => [h, h]))), sep('├', '┼', '┤'), ...cells.map(row), sep('└', '┴', '┘')].join('\n'));
  };
  window.addEventListener('error', (e) => post('error', `Uncaught ${e.error && e.error.name ? e.error.name : 'Error'}: ${e.message}` + (e.lineno ? ` (line ${e.lineno})` : '')));
  window.addEventListener('unhandledrejection', (e) => post('error', 'Unhandled promise rejection: ' + fmt(e.reason)));
})();
"""#

/// Forwards script messages without keeping the runner alive.
private final class WDScriptRelay: NSObject, WKScriptMessageHandler {
    let handler: @MainActor (String, String) -> Void
    init(_ handler: @escaping @MainActor (String, String) -> Void) { self.handler = handler }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let level = body["level"] as? String, let text = body["text"] as? String else { return }
        MainActor.assumeIsolated { handler(level, text) }
    }
}

private final class WDNavigationWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.navigationType == .linkActivated ? .cancel : .allow
    }
    private func finish() { continuation?.resume(); continuation = nil }
}

/// Runs the user's JavaScript in a throwaway web view, so it can touch a real DOM and fetch, but nothing of the app.
@MainActor
@Observable
final class WDJSRunner {
    var entries: [WDConsoleEntry] = []
    var running = false
    var webView: WKWebView?
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let waiter = WDNavigationWaiter()

    private static let blockRules = #"[{"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}}]"#

    private func add(_ level: WDConsoleEntry.Level, _ text: String, line: Int? = nil) {
        counter += 1
        entries.append(WDConsoleEntry(id: counter, level: level, text: text, line: line))
        if entries.count > 3000 { entries.removeFirst(500) }
    }

    func clear() { entries.removeAll() }

    func stop() {
        generation += 1
        wdTerminateWebContent(webView)
        webView = nil
        running = false
    }

    func run(js: String, html: String, css: String, network: Bool) async {
        generation += 1
        let mine = generation
        running = true
        entries.removeAll()
        wdTerminateWebContent(webView)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let relay = WDScriptRelay { [weak self] level, text in
            guard let self, self.generation == mine else { return }
            if level == "clear" { self.entries.removeAll(); return }
            self.add(WDConsoleEntry.Level(rawValue: level) ?? .log, text)
        }
        config.userContentController.add(relay, name: "fl")
        config.userContentController.addUserScript(WKUserScript(source: wdConsoleBootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if !network, let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "fl-no-network", encodedContentRuleList: Self.blockRules) {
            config.userContentController.add(list)
        }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 400), configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = waiter
        webView = view

        let safeCSS = css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        let page = "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>body{font-family:system-ui,sans-serif}\(safeCSS)</style></head><body>\(html)</body></html>"
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            waiter.continuation = c
            view.loadHTMLString(page, baseURL: URL(string: "https://sandbox.invalid/"))
            Task { try? await Task.sleep(for: .seconds(5)); waiter.continuation?.resume(); waiter.continuation = nil }
        }
        guard generation == mine, !js.wdTrimmed.isEmpty else { running = false; return }

        let usesAwait = js.range(of: #"\bawait\b"#, options: .regularExpression) != nil
        let outcome = await Self.execute(view, js: js, usesAwait: usesAwait, timeout: 8)
        guard generation == mine else { return }
        switch outcome {
        case .value(let text): if let text { add(.result, text) }
        case .failure(let message, let line): add(.error, message, line: line)
        case .timedOut:
            add(.error, "The script ran for more than 8 seconds and was stopped. Check for an endless loop.")
            wdTerminateWebContent(webView)
            webView = nil
        }
        running = false
    }

    enum Outcome { case value(String?), failure(String, Int?), timedOut }

    private static func execute(_ view: WKWebView, js: String, usesAwait: Bool, timeout: Double) async -> Outcome {
        await withCheckedContinuation { (c: CheckedContinuation<Outcome, Never>) in
            let once = OnceBox(c)
            func handle(_ result: Result<Any?, Error>) {
                switch result {
                case .success(let value): once.resume(.value(describe(value)))
                case .failure(let error):
                    let ns = error as NSError
                    let message = (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
                    let line = ns.userInfo["WKJavaScriptExceptionLineNumber"] as? Int
                    once.resume(.failure(message.contains("SyntaxError") || message.contains("Error") ? message : "Error: " + message, line))
                }
            }
            if usesAwait {
                view.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in handle(result.map { Optional($0) }) }
            } else {
                view.evaluateJavaScript(js) { value, error in
                    if let error { handle(.failure(error)) } else { handle(.success(value)) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.resume(.timedOut) }
        }
    }

    private final class OnceBox: @unchecked Sendable {
        private var continuation: CheckedContinuation<Outcome, Never>?
        private let lock = NSLock()
        init(_ c: CheckedContinuation<Outcome, Never>) { continuation = c }
        func resume(_ outcome: Outcome) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(returning: outcome)
        }
    }

    /// The value a script finished with, shown the way a console shows it.
    nonisolated static func describe(_ value: Any?) -> String? {
        guard let value else { return nil }
        if value is NSNull { return "null" }
        if let s = value as? String { return WDJSON.escape(s) }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        }
        if let a = value as? [Any] { return "[" + a.prefix(100).map { describe($0) ?? "undefined" }.joined(separator: ", ") + (a.count > 100 ? ", …" : "") + "]" }
        if let d = value as? [String: Any] { return "{ " + d.keys.sorted().prefix(50).map { "\($0): \(describe(d[$0]) ?? "undefined")" }.joined(separator: ", ") + " }" }
        return String(describing: value)
    }
}

// MARK: - Regex engine

struct WDRegexMatch: Identifiable, Sendable {
    let id: Int
    var index: Int
    var end: Int
    var text: String
    var groups: [String?]
    var named: [(String, String?)]
}

struct WDRegexOutcome: Sendable {
    var error: String?
    var matches: [WDRegexMatch] = []
    var replaced: String?
    var truncated = false
    var timedOut = false
}

/// Evaluates regular expressions with the real JavaScript engine, in a web view that is thrown away if a pattern backtracks forever.
@MainActor
final class WDRegexEngine {
    static let shared = WDRegexEngine()
    private var view: WKWebView?

    private func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let v = WKWebView(frame: .zero, configuration: config)
        v.loadHTMLString("<!doctype html><html></html>", baseURL: nil)
        return v
    }

    private static let script = #"""
    try {
      const f = flags.includes('d') ? flags : flags + 'd';
      const re = new RegExp(pattern, f);
      const out = [];
      let truncated = false;
      if (re.global || re.sticky) {
        re.lastIndex = 0;
        let m;
        while ((m = re.exec(text)) !== null) {
          out.push(m);
          if (m[0] === '') re.lastIndex++;
          if (out.length >= 1000) { truncated = true; break; }
        }
      } else {
        const m = re.exec(text);
        if (m) out.push(m);
      }
      const matches = out.map((m) => ({
        index: m.index, end: m.index + m[0].length, text: m[0],
        groups: Array.from(m).slice(1).map(g => g === undefined ? null : g),
        named: m.groups ? Object.entries(m.groups).map(([k, v]) => [k, v === undefined ? null : v]) : []
      }));
      let replaced = null;
      if (replacement !== null) { replaced = text.replace(new RegExp(pattern, flags), replacement); }
      return JSON.stringify({ matches, truncated, replaced });
    } catch (e) {
      return JSON.stringify({ error: e.name + ': ' + e.message });
    }
    """#

    func evaluate(pattern: String, flags: String, text: String, replacement: String?) async -> WDRegexOutcome {
        if view == nil { view = makeView() }
        let v = view!
        let args: [String: Any] = ["pattern": pattern, "flags": flags, "text": text, "replacement": replacement.map { $0 as Any } ?? NSNull()]
        let json: String? = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let once = OnceString(c)
            v.callAsyncJavaScript(Self.script, arguments: args, in: nil, in: .page) { result in
                if case .success(let value) = result { once.resume(value as? String) } else { once.resume("{\"error\":\"The pattern couldn't be evaluated.\"}") }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { once.resume(nil) }
        }
        guard let json else {
            wdTerminateWebContent(v)
            view = nil     // a runaway pattern: drop the page that is stuck on it
            return WDRegexOutcome(error: "This pattern took longer than 2 seconds. It probably backtracks catastrophically (nested quantifiers like (a+)+).", timedOut: true)
        }
        guard let data = json.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return WDRegexOutcome(error: "Unreadable result.")
        }
        if let error = obj["error"] as? String { return WDRegexOutcome(error: error) }
        var outcome = WDRegexOutcome()
        outcome.truncated = obj["truncated"] as? Bool ?? false
        outcome.replaced = obj["replaced"] as? String
        for (i, m) in (obj["matches"] as? [[String: Any]] ?? []).enumerated() {
            outcome.matches.append(WDRegexMatch(
                id: i, index: m["index"] as? Int ?? 0, end: m["end"] as? Int ?? 0, text: m["text"] as? String ?? "",
                groups: (m["groups"] as? [Any] ?? []).map { $0 as? String },
                named: (m["named"] as? [[Any]] ?? []).map { ($0[0] as? String ?? "", $0[1] as? String) }))
        }
        return outcome
    }

    private final class OnceString: @unchecked Sendable {
        private var continuation: CheckedContinuation<String?, Never>?
        private let lock = NSLock()
        init(_ c: CheckedContinuation<String?, Never>) { continuation = c }
        func resume(_ s: String?) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(returning: s)
        }
    }
}
