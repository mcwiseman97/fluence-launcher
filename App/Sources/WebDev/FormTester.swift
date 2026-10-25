import SwiftUI
import WebKit

// MARK: - Page scripts

private enum WDFormScripts {
    static let discover = #"""
    function path(el) {
      const parts = []; let n = el;
      while (n && n.nodeType === 1 && parts.length < 5) {
        if (n.id && /^[A-Za-z][\w-]*$/.test(n.id) && document.querySelectorAll('#' + n.id).length === 1) { parts.unshift('#' + n.id); break; }
        let s = n.localName;
        const sib = n.parentElement ? Array.from(n.parentElement.children).filter((c) => c.localName === n.localName) : [];
        if (sib.length > 1) s += ':nth-of-type(' + (sib.indexOf(n) + 1) + ')';
        parts.unshift(s); n = n.parentElement;
      }
      return parts.join(' > ');
    }
    const labelOf = (el) => {
      if (el.labels && el.labels.length) return Array.from(el.labels).map((l) => l.innerText.trim()).join(' ');
      return (el.getAttribute('aria-label') || '').trim();
    };
    const forms = Array.from(document.forms).map((f, i) => {
      const seen = new Set();
      const fields = [];
      for (const e of f.elements) {
        if (['submit', 'button', 'reset', 'image', 'hidden', 'fieldset', 'object', 'output'].includes(e.type) || e.localName === 'fieldset' || e.localName === 'button') continue;
        const key = e.type === 'radio' ? 'radio:' + e.name : path(e);
        if (seen.has(key)) continue; seen.add(key);
        const sel = e.type === 'radio' ? 'input[type=radio][name="' + e.name + '"]' : path(e);
        fields.push({
          selector: sel, name: e.name || e.id || '', type: (e.type || e.localName), tag: e.localName,
          required: e.required, pattern: e.pattern || '', min: e.min || '', max: e.max || '', step: e.step || '',
          minlength: e.minLength > 0 ? e.minLength : 0, maxlength: e.maxLength > 0 && e.maxLength < 524288 ? e.maxLength : 0,
          autocomplete: e.getAttribute('autocomplete') || '', label: labelOf(e), placeholder: e.placeholder || '', disabled: e.disabled,
          firstOptionEmpty: e.localName === 'select' ? (e.options.length > 0 && e.options[0].value === '') : false
        });
      }
      const submit = !!f.querySelector('button:not([type=button]):not([type=reset]), input[type=submit], input[type=image]');
      return { index: i, selector: path(f), name: f.getAttribute('name') || f.id || 'Form ' + (i + 1), action: f.getAttribute('action') || '', method: (f.method || 'get').toLowerCase(), novalidate: f.noValidate, hasSubmit: submit, fields };
    });
    return JSON.stringify(forms);
    """#

    /// Sets a value the way a person would (so "user edited" rules like minlength apply), then reports what the browser and the page say.
    static let probe = #"""
    const el = document.querySelector(selector);
    if (!el) return JSON.stringify({ error: 'The field is no longer on the page.' });
    const form = el.form;
    const originalValue = el.value, originalChecked = el.checked;
    el.scrollIntoView({ block: 'center' });
    const fire = (type) => el.dispatchEvent(new Event(type, { bubbles: true }));
    if (el.type === 'checkbox') { el.checked = value === 'true'; fire('input'); fire('change'); }
    else if (el.type === 'radio') { const group = document.querySelectorAll('input[type=radio][name="' + el.name + '"]'); group.forEach((r) => { r.checked = false; }); if (value === 'true' && group[0]) group[0].checked = true; fire('input'); fire('change'); }
    else if (el.localName === 'select') { el.value = value; fire('input'); fire('change'); }
    else {
      el.focus();
      let done = false;
      try { el.select(); done = value === '' ? document.execCommand('delete') : document.execCommand('insertText', false, value); } catch {}
      if (!done || (value !== '' && el.value !== value && el.type !== 'number')) { el.value = value; fire('input'); }
      fire('change');
    }
    el.blur();
    await new Promise((r) => setTimeout(r, 120));
    const v = el.validity;
    const flags = [];
    for (const k of ['valueMissing', 'typeMismatch', 'patternMismatch', 'tooLong', 'tooShort', 'rangeUnderflow', 'rangeOverflow', 'stepMismatch', 'badInput', 'customError']) if (v[k]) flags.push(k);
    // Messages the page itself shows.
    const texts = [];
    const add = (n) => { if (!n) return; const t = (n.innerText || '').trim(); if (t && t.length < 200 && n.getBoundingClientRect().height > 0 && !texts.includes(t)) texts.push(t); };
    for (const attr of ['aria-describedby', 'aria-errormessage']) { (el.getAttribute(attr) || '').split(/\s+/).forEach((id) => add(document.getElementById(id))); }
    // Only messages inside the smallest wrapper that holds this one control.
    let scope = el.parentElement;
    while (scope && scope.parentElement && scope.parentElement !== form && scope.parentElement.querySelectorAll('input:not([type=hidden]), select, textarea').length <= 1) scope = scope.parentElement;
    (scope || document).querySelectorAll('[role=alert], [aria-live], .error, .invalid-feedback, .error-message, [class*=error], [class*=invalid]').forEach((n) => { if (!n.contains(el)) add(n); });
    const result = { valid: el.checkValidity(), flags, message: el.validationMessage, pageMessages: texts.slice(0, 3), ariaInvalid: el.getAttribute('aria-invalid') || '' };
    // Put the page back as it was.
    if (el.type === 'checkbox') el.checked = originalChecked; else if (el.type !== 'radio') { el.value = originalValue; }
    fire('input');
    return JSON.stringify(result);
    """#
}

// MARK: - Model

struct WDFormField: Decodable, Identifiable, Hashable {
    var selector: String
    var name: String
    var type: String
    var tag: String
    var required: Bool
    var pattern: String
    var min: String
    var max: String
    var step: String
    var minlength: Int
    var maxlength: Int
    var autocomplete: String
    var label: String
    var placeholder: String
    var disabled: Bool
    var firstOptionEmpty: Bool
    var id: String { selector }

    var constraints: [String] {
        var out: [String] = []
        if required { out.append("required") }
        if !pattern.isEmpty { out.append("pattern") }
        if !min.isEmpty { out.append("min \(min)") }
        if !max.isEmpty { out.append("max \(max)") }
        if minlength > 0 { out.append("minlength \(minlength)") }
        if maxlength > 0 { out.append("maxlength \(maxlength)") }
        return out
    }
}

struct WDFormInfo: Decodable, Identifiable, Hashable {
    var index: Int
    var selector: String
    var name: String
    var action: String
    var method: String
    var novalidate: Bool
    var hasSubmit: Bool
    var fields: [WDFormField]
    var id: Int { index }
}

struct WDProbeResult: Decodable {
    var valid: Bool?
    var flags: [String]?
    var message: String?
    var pageMessages: [String]?
    var ariaInvalid: String?
    var error: String?
}

struct WDFormCase: Identifiable {
    enum Outcome { case pass, fail, info }
    let id = UUID()
    var field: String
    var value: String
    var expectValid: Bool?
    var result: WDProbeResult
    var outcome: Outcome
    var note: String
}

@MainActor
@Observable
final class WDFormModel {
    static let shared = WDFormModel()
    var urlText: String { didSet { WDPrefs.shared.set(urlText, for: "audit.url") } }
    var forms: [WDFormInfo] = []
    var selectedForm = 0
    var webView: WKWebView?
    var loading = false
    var error: String?
    var cases: [WDFormCase] = []
    var running = false
    var tryValue = ""
    var tryField: String?
    var tryResult: WDProbeResult?
    @ObservationIgnored private let delegate = WDAuditLoadDelegate()

    init() { urlText = WDPrefs.shared.string("audit.url") ?? "http://localhost:5173" }

    var runnerURLs: [String] { WDRunnerModel.shared.runs.values.compactMap { $0.url?.absoluteString } }
    var form: WDFormInfo? { forms.first { $0.index == selectedForm } ?? forms.first }

    func normalizedURL() -> URL? {
        var text = urlText.wdTrimmed
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let host = text.split(separator: "/").first.map(String.init) ?? ""
            text = ((host.hasPrefix("localhost") || host.hasPrefix("127.")) ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    func load() async {
        guard let url = normalizedURL() else { error = "Enter an http or https address, such as localhost:5173."; return }
        error = nil; loading = true; cases = []; forms = []; tryResult = nil
        wdTerminateWebContent(webView)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // Submissions never leave the page being tested.
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 700, height: 600), configuration: config)
        view.navigationDelegate = delegate
        webView = view
        let failure: String? = await withCheckedContinuation { c in
            delegate.continuation = c
            view.load(URLRequest(url: url, timeoutInterval: 20))
            Task { try? await Task.sleep(for: .seconds(25)); delegate.continuation?.resume(returning: "The page took too long to load."); delegate.continuation = nil }
        }
        if let failure { error = failure; loading = false; return }
        try? await Task.sleep(for: .seconds(1))
        await discover()
        loading = false
    }

    func discover() async {
        guard let view = webView, let json = await evaluate(WDFormScripts.discover, [:], in: view), let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([WDFormInfo].self, from: data) else { error = "Couldn't read the page's forms."; return }
        forms = list
        selectedForm = list.first?.index ?? 0
        if list.isEmpty { error = "This page has no <form> elements. Open the page that contains the form you want to test." }
    }

    private func evaluate(_ script: String, _ args: [String: Any], in view: WKWebView) async -> String? {
        await withCheckedContinuation { c in
            view.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { result in
                if case .success(let v) = result { c.resume(returning: v as? String) } else { c.resume(returning: nil) }
            }
        }
    }

    func probe(_ field: WDFormField, value: String) async -> WDProbeResult {
        guard let view = webView, let json = await evaluate(WDFormScripts.probe, ["selector": field.selector, "value": value], in: view),
              let data = json.data(using: .utf8), let result = try? JSONDecoder().decode(WDProbeResult.self, from: data) else { return WDProbeResult(error: "The probe didn't run.") }
        return result
    }

    func tryProbe(_ field: WDFormField) async {
        tryField = field.selector
        tryResult = await probe(field, value: tryValue)
    }

    // MARK: Automatic cases

    /// Values to try for a field, and whether the browser should accept each.
    static func plan(for f: WDFormField) -> [(value: String, expectValid: Bool?, why: String)] {
        guard !f.disabled else { return [] }
        var out: [(String, Bool?, String)] = []
        let isCheck = f.type == "checkbox", isRadio = f.type == "radio"
        if isCheck || isRadio {
            if f.required { out.append(("false", false, isRadio ? "nothing chosen" : "unchecked")); out.append(("true", true, isRadio ? "an option chosen" : "checked")) }
            return out
        }
        if f.tag == "select" {
            if f.required { out.append(("", false, "no option chosen")) }
            return out
        }
        if f.required { out.append(("", false, "left empty")) }
        switch f.type {
        case "email": out.append(("not-an-email", false, "no @")); out.append(("name@example.com", true, "a normal address"))
        case "url": out.append(("example", false, "no scheme")); out.append(("https://example.com", true, "a normal URL"))
        case "number", "range":
            if let lo = Double(f.min) { out.append((trim(lo - 1), false, "below min")); out.append((trim(lo), true, "at min")) }
            if let hi = Double(f.max) { out.append((trim(hi + 1), false, "above max")); out.append((trim(hi), true, "at max")) }
            if f.min.isEmpty && f.max.isEmpty { out.append(("5", true, "a number")) }
        case "date":
            if !f.min.isEmpty { out.append((f.min, true, "at min")) }
            if !f.max.isEmpty { out.append((f.max, true, "at max")) }
        case "tel": out.append(("12", nil, "too short to be a phone number")); out.append(("208-555-0100", nil, "a normal number"))
        default:
            if f.minlength > 1 { out.append((String(repeating: "a", count: f.minlength - 1), false, "one character too short")) }
            if f.minlength > 0 { out.append((String(repeating: "a", count: f.minlength), true, "exactly minlength")) }
            if !f.pattern.isEmpty { out.append(("!!!", nil, "symbols")); out.append(("abc123", nil, "letters and digits")); out.append(("1234567890", nil, "digits only")) }
            if f.minlength == 0 && f.pattern.isEmpty && f.type != "password" { out.append(("Test value", f.required ? true : nil, "ordinary text")) }
            if f.type == "password" { out.append(("short", nil, "5 characters")); out.append(("a-long-enough-Pass1", nil, "a strong password")) }
        }
        return out
    }

    private static func trim(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }

    func runAll() async {
        guard let form, !running else { return }
        running = true; cases = []
        for field in form.fields {
            for step in Self.plan(for: field) {
                let r = await probe(field, value: step.value)
                var outcome = WDFormCase.Outcome.info
                var note = step.why
                if let expect = step.expectValid, let valid = r.valid {
                    outcome = valid == expect ? .pass : .fail
                    if valid != expect {
                        note = expect ? "Expected to be accepted (\(step.why)) but the browser rejected it" + (r.message.map { $0.isEmpty ? "" : ": \($0)" } ?? "")
                                      : "Expected to be rejected (\(step.why)) but the browser accepted it. A constraint is missing."
                    }
                }
                cases.append(WDFormCase(field: field.name.isEmpty ? field.type : field.name, value: step.value, expectValid: step.expectValid, result: r, outcome: outcome, note: note))
            }
        }
        running = false
    }

    // MARK: Static advice

    func advice(for form: WDFormInfo) -> [WDFinding] {
        var out: [WDFinding] = []
        if form.novalidate { out.append(WDFinding(level: .info, title: "novalidate is set", detail: "The browser won't show its validation bubbles on submit. Your JavaScript must show errors itself (checkValidity / reportValidity).")) }
        if !form.hasSubmit { out.append(WDFinding(level: .warn, title: "No submit button", detail: "Add <button type=\"submit\"> so the form works with Enter and assistive tech.")) }
        if form.method == "get" && form.fields.contains(where: { $0.type == "password" }) { out.append(WDFinding(level: .bad, title: "Password form uses GET", detail: "GET puts the password in the URL. Use method=\"post\".")) }
        for f in form.fields where !f.disabled {
            let name = f.name.isEmpty ? f.type : f.name
            if f.label.isEmpty { out.append(WDFinding(level: .bad, title: "“\(name)” has no label", detail: "Add a <label for>. Placeholders are not labels.")) }
            let probe = (f.name + " " + f.label).lowercased()
            if f.type == "text" && probe.contains("email") { out.append(WDFinding(level: .warn, title: "“\(name)” looks like an email field", detail: "Use type=\"email\" for validation and the right keyboard.")) }
            if f.type == "text" && (probe.contains("phone") || probe.contains("tel")) { out.append(WDFinding(level: .warn, title: "“\(name)” looks like a phone field", detail: "Use type=\"tel\" with autocomplete=\"tel\".")) }
            if f.type == "password" && f.minlength == 0 { out.append(WDFinding(level: .warn, title: "“\(name)” has no minlength", detail: "Set minlength (8 or more) so weak passwords are caught in the browser.")) }
            if ["email", "password", "tel"].contains(f.type) && f.autocomplete.isEmpty { out.append(WDFinding(level: .info, title: "“\(name)” has no autocomplete", detail: "Add an autocomplete token so password managers and autofill work.")) }
            if f.type == "number" && f.min.isEmpty && f.max.isEmpty { out.append(WDFinding(level: .info, title: "“\(name)” has no min or max", detail: "Numbers without limits accept anything, including negatives.")) }
            if !f.pattern.isEmpty && f.placeholder.isEmpty && f.label.isEmpty { out.append(WDFinding(level: .info, title: "“\(name)” has a pattern but no hint", detail: "Add a title attribute or visible text that explains the expected format.")) }
        }
        return out
    }
}

final class WDAuditLoadDelegate: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<String?, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(returning: nil); continuation = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        continuation?.resume(returning: ns.code == NSURLErrorCannotConnectToHost ? "Couldn't connect. Is the dev server running at that address?" : error.localizedDescription); continuation = nil
    }
}

// MARK: - Screen

struct WDFormScreen: View {
    let dismiss: () -> Void
    @State private var model = WDFormModel.shared
    @State private var side: Side = .results
    enum Side: String { case results, page }

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Form Tester", subtitle: "Probe a form's validation with good and bad input") {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    WDField(prompt: "localhost:5173/signup", text: $model.urlText, mono: true, identifier: "form-url").onSubmit { Task { await model.load() } }
                    if !model.runnerURLs.isEmpty {
                        Menu { ForEach(model.runnerURLs, id: \.self) { u in Button(u) { model.urlText = u; Task { await model.load() } } } } label: { Label("Running", systemImage: "play.rectangle") }
                            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize()
                    }
                    WDButton(title: model.loading ? "Loading…" : "Load page", symbol: "arrow.down.circle", prominent: true, id: "form-load") { Task { await model.load() } }.disabled(model.loading)
                }
                if let error = model.error { WDBanner(text: error, tint: WDStyle.danger) }
                HStack(alignment: .top, spacing: 8) {
                    fieldsPane.frame(width: 300)
                    VStack(spacing: 6) {
                        HStack {
                            WDSegmented(options: [(Side.results, "Results"), (.page, "Page")], selection: $side, identifier: "form-side")
                            Spacer()
                            WDButton(title: model.running ? "Testing…" : "Run all tests", symbol: "play.fill", prominent: true, id: "form-run") { side = .results; Task { await model.runAll() } }
                                .disabled(model.form == nil || model.running)
                        }
                        if side == .results { resultsPane } else { pagePane }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .onAppear { if model.webView == nil { Task { await model.load() } } }
        .onDisappear { wdTerminateWebContent(model.webView); model.webView = nil }
    }

    private var fieldsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if model.forms.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(model.forms) { f in Button(f.name) { model.selectedForm = f.index; model.cases = [] }.buttonStyle(WDChipStyle(prominent: model.selectedForm == f.index)) }
                        }
                    }.scrollIndicators(.never)
                }
                if let form = model.form {
                    Text("\(form.method.uppercased()) \(form.action.isEmpty ? "(this page)" : form.action)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.tertiary).lineLimit(1)
                    ForEach(form.fields) { f in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(f.name.isEmpty ? f.type : f.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                WDBadge(text: f.type)
                                Spacer(minLength: 0)
                            }
                            if !f.constraints.isEmpty { Text(f.constraints.joined(separator: " · ")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary) }
                            if model.tryField == f.selector, let r = model.tryResult { probeLine(r) }
                            HStack(spacing: 5) {
                                WDField(prompt: "Try a value", text: Binding(get: { model.tryField == f.selector ? model.tryValue : "" }, set: { model.tryField = f.selector; model.tryValue = $0 }), mono: true, identifier: "form-try-" + (f.name.isEmpty ? f.type : f.name))
                                    .onSubmit { Task { await model.tryProbe(f) } }
                                WDIconButton(symbol: "checkmark.circle", label: "Test Value") { Task { await model.tryProbe(f) } }
                            }
                        }
                        .padding(8).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                } else if model.loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
                } else if model.error == nil {
                    Text("Load a page that contains a form.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary).padding(8)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private func probeLine(_ r: WDProbeResult) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: r.error != nil ? "exclamationmark.triangle.fill" : (r.valid == true ? "checkmark.circle.fill" : "xmark.circle.fill"))
                .foregroundStyle(r.error != nil ? WDStyle.warn : (r.valid == true ? WDStyle.good : WDStyle.danger)).font(.system(size: 11))
            VStack(alignment: .leading, spacing: 1) {
                Text(r.error ?? (r.valid == true ? "Accepted" : "Rejected: " + (r.message ?? ""))).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                if let pm = r.pageMessages, !pm.isEmpty { Text("Page says: " + pm.joined(separator: " / ")).font(.system(size: 10.5)).foregroundStyle(WDStyle.accent) }
            }
        }
        .accessibilityIdentifier("form-probe-result")
    }

    private var resultsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                if model.cases.isEmpty && !model.running {
                    if let form = model.form {
                        let advice = model.advice(for: form)
                        WDLabel("Static checks")
                        if advice.isEmpty { WDBanner(text: "The form's markup looks good. Press Run all tests to try real input.", tint: WDStyle.good) }
                        ForEach(advice) { f in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: f.level == .bad ? "xmark.octagon.fill" : f.level == .warn ? "exclamationmark.triangle.fill" : "info.circle.fill").foregroundStyle(f.level == .bad ? WDStyle.danger : f.level == .warn ? WDStyle.warn : WDStyle.accent).font(.system(size: 11))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(f.title).font(.system(size: 12, weight: .semibold))
                                    Text(f.detail).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                } else {
                    let fails = model.cases.filter { $0.outcome == .fail }.count
                    HStack(spacing: 6) {
                        WDBadge(text: fails == 0 ? "All expectations met" : wdPlural(fails, "problem"), tint: fails == 0 ? WDStyle.good : WDStyle.danger).accessibilityIdentifier("form-summary")
                        Text("\(model.cases.count) inputs tried").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                    }
                    ForEach(model.cases) { c in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: c.outcome == .pass ? "checkmark.circle.fill" : c.outcome == .fail ? "xmark.octagon.fill" : "circle.dashed").foregroundStyle(c.outcome == .pass ? WDStyle.good : c.outcome == .fail ? WDStyle.danger : WDStyle.tertiary).font(.system(size: 11)).padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(c.field).font(.system(size: 11.5, weight: .semibold))
                                    Text(c.value.isEmpty ? "(empty)" : c.value.prefix(30) + (c.value.count > 30 ? "…" : "")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                                }
                                Text(c.note).font(.system(size: 11)).foregroundStyle(c.outcome == .fail ? WDStyle.danger : WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                                Text((c.result.valid == true ? "Accepted" : "Rejected" + ((c.result.message ?? "").isEmpty ? "" : ": " + (c.result.message ?? ""))) + ((c.result.pageMessages ?? []).isEmpty ? "" : "  ·  page shows “" + (c.result.pageMessages ?? []).joined(separator: " / ") + "”"))
                                    .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                        .background(c.outcome == .fail ? WDStyle.danger.opacity(0.1) : WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityIdentifier("form-case")
                    }
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var pagePane: some View {
        Group {
            if let view = model.webView { WDHostedWebView(view: view) } else { WDEmpty(symbol: "safari", title: "No page", message: "Load a page first.") }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}
