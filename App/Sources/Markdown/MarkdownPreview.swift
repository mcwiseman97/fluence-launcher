import AppKit
import SwiftUI
import WebKit

/// Lets the screen scroll the preview and the exporter reach it.
@MainActor
final class MDPreviewHandle {
    fileprivate weak var webView: WKWebView?
    /// The editor line the preview should line up with after its content changes.
    var line: Double = 1

    func scroll(toLine value: Double) {
        line = value
        let script = """
        (function(n){var els=document.querySelectorAll('[data-l]');var best=null,next=null;
        for(var i=0;i<els.length;i++){var l=+els[i].getAttribute('data-l');if(l<=n){best=els[i]}else{next=els[i];break}}
        if(!best){window.scrollTo(0,0);return}
        var bt=best.getBoundingClientRect().top+window.scrollY,y=bt;
        if(next){var nt=next.getBoundingClientRect().top+window.scrollY,bl=+best.getAttribute('data-l'),nl=+next.getAttribute('data-l');
        if(nl>bl){y=bt+(nt-bt)*Math.min(1,Math.max(0,(n-bl)/(nl-bl)))}}
        window.scrollTo(0,Math.max(0,y-18))})(\(value))
        """
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    /// Formatting commands for text being edited in the preview.
    func exec(_ command: String, _ value: String? = nil) {
        let argument = value.map { "'\($0)'" } ?? "null"
        webView?.evaluateJavaScript("document.execCommand('\(command)',false,\(argument))", completionHandler: nil)
    }

    func inlineCode() {
        webView?.evaluateJavaScript("(function(){var s=String(getSelection());if(!s)return;var d=document.createElement('div');d.textContent=s;document.execCommand('insertHTML',false,'<code>'+d.innerHTML+'</code>')})()", completionHandler: nil)
    }

    func focus() { if let view = webView { view.window?.makeFirstResponder(view) } }

    func scroll(toAnchor id: String) {
        guard let data = try? JSONEncoder().encode(id), let literal = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("(function(id){var e=document.getElementById(id);if(e){window.scrollTo(0,Math.max(0,e.getBoundingClientRect().top+window.scrollY-18))}})(\(literal))", completionHandler: nil)
    }
}

/// A web view that reports double-clicks, so a part of the preview can be edited in place.
final class MDWebView: WKWebView {
    var onDoubleClick: ((NSPoint) -> Void)?
    var editable = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard editable, event.type == .keyDown, window?.firstResponder === self || (window?.firstResponder as? NSView)?.isDescendant(of: self) == true else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        func run(_ js: String) { evaluateJavaScript(js, completionHandler: nil) }
        if mods == .command {
            switch key {
            case "b": run("document.execCommand('bold')"); return true
            case "i": run("document.execCommand('italic')"); return true
            case "z": run("document.execCommand('undo')"); return true
            case "a": run("document.execCommand('selectAll')"); return true
            case "c": NSApp.sendAction(Selector(("copy:")), to: nil, from: self); return true
            case "x":
                NSApp.sendAction(Selector(("copy:")), to: nil, from: self)
                run("document.execCommand('delete')")
                return true
            case "v":
                // Plain text only, so nothing styled or hidden comes in from another page.
                if let text = NSPasteboard.general.string(forType: .string), let data = try? JSONEncoder().encode(text), let literal = String(data: data, encoding: .utf8) {
                    run("document.execCommand('insertText',false,\(literal))")
                }
                return true
            default: break
            }
        } else if mods == [.command, .shift] {
            switch key {
            case "z": run("document.execCommand('redo')"); return true
            case "x": run("document.execCommand('strikeThrough')"); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { onDoubleClick?(convert(event.locationInWindow, from: nil)) }
    }
}

/// The live preview: a web view that runs no scripts, loads nothing from the network unless allowed, and never leaves the
/// page it was given. Links open in the browser, or in the editor when they point at another Markdown file.
struct MarkdownPreviewView: NSViewRepresentable {
    var html: String
    var properties: [MDProperty]
    var remoteImages: Bool
    var dark: Bool
    var width: MarkdownPage.Width
    var serif: Bool
    var fontSize: Int
    var handle: MDPreviewHandle
    var onLocalLink: (String) -> Void
    var onEditBlock: ((Int, Int) -> Void)?
    var editable = false
    var onInlineEdit: ((Int, Int, String) -> (String, [Int]))?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = MDWebView(frame: .zero, configuration: configuration)
        view.editable = editable
        let coordinator = context.coordinator
        view.onDoubleClick = { [weak view, weak coordinator] point in
            guard let view, let coordinator, !coordinator.editable else { return }
            let script = "(function(x,y){var e=document.elementFromPoint(x,y);while(e&&e.parentElement&&e.parentElement.id!=='doc'){e=e.parentElement}if(!e||!e.getAttribute||!e.getAttribute('data-l'))return null;var n=e.nextElementSibling;while(n&&!n.getAttribute('data-l')){n=n.nextElementSibling}return [+e.getAttribute('data-l'),n?+n.getAttribute('data-l'):0]})(\(point.x),\(point.y))"
            view.evaluateJavaScript(script) { result, _ in
                if let pair = result as? [Int], pair.count == 2 { MainActor.assumeIsolated { coordinator.onEditBlock?(pair[0], pair[1]) } }
            }
        }
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = true
        view.setAccessibilityLabel("Markdown preview")
        view.setAccessibilityIdentifier("md-preview")
        context.coordinator.webView = view
        context.coordinator.onLocalLink = onLocalLink
        context.coordinator.onEditBlock = onEditBlock
        context.coordinator.onInlineEdit = onInlineEdit
        context.coordinator.setEditable(editable)
        handle.webView = view
        loadShell(view, context.coordinator)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.onLocalLink = onLocalLink
        c.onEditBlock = onEditBlock
        c.onInlineEdit = onInlineEdit
        (view as? MDWebView)?.editable = editable
        c.setEditable(editable)
        handle.webView = view
        if c.shellRemote != remoteImages { loadShell(view, c); return }
        c.apply(look: look, content: content, handle: handle)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.setEditable(false)
        view.stopLoading()
        view.navigationDelegate = nil
    }

    private var look: Coordinator.Look { .init(dark: dark, width: width, serif: serif, fontSize: fontSize) }
    private var content: String { MarkdownPage.propertiesHTML(properties) + html }

    private func loadShell(_ view: WKWebView, _ c: Coordinator) {
        c.shellRemote = remoteImages
        c.ready = false
        c.pendingLook = look
        c.pendingContent = content
        c.sentLook = nil
        c.sentContent = nil
        view.loadHTMLString(MarkdownPage.previewShell(dark: dark, remoteImages: remoteImages, width: width, serif: serif, fontSize: fontSize), baseURL: URL(string: "https://preview.invalid/"))
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        struct Look: Equatable { var dark: Bool; var width: MarkdownPage.Width; var serif: Bool; var fontSize: Int }
        weak var webView: WKWebView?
        var shellRemote = false
        var ready = false
        var pendingLook: Look?
        var pendingContent: String?
        var sentLook: Look?
        var sentContent: String?
        var onLocalLink: (String) -> Void = { _ in }
        var onEditBlock: ((Int, Int) -> Void)?
        var onInlineEdit: ((Int, Int, String) -> (String, [Int]))?
        private(set) var editable = false
        private var polling: Task<Void, Never>?
        private var busy = false

        /// Turns editing in the page on or off. While it is on, the page is checked a few times a second for changes.
        func setEditable(_ on: Bool) {
            guard on != editable else { return }
            editable = on
            polling?.cancel()
            polling = nil
            if on {
                enableEditing()
                polling = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(250))
                        await self?.poll()
                    }
                }
            } else {
                webView?.evaluateJavaScript("document.getElementById('doc')&&document.getElementById('doc').removeAttribute('contenteditable')", completionHandler: nil)
            }
        }

        private func enableEditing() {
            guard ready else { return }
            webView?.evaluateJavaScript("window.__md&&window.__md.enable()", completionHandler: nil)
        }

        private struct Change: Decodable { var md: String; var start: Int; var next: Int }

        private func poll() async {
            guard editable, ready, !busy, let webView, webView.window?.isKeyWindow == true, let commit = onInlineEdit else { return }
            busy = true
            defer { busy = false }
            guard let json = try? await webView.evaluateJavaScript("JSON.stringify(window.__md?window.__md.poll():null)") as? String,
                  let change = try? JSONDecoder().decode(Change.self, from: Data(json.utf8)) else { return }
            let (content, lines) = commit(change.start, change.next, change.md)
            // What the page shows is already right; remember it so the update that follows doesn't rebuild the page.
            sentContent = content
            pendingContent = content
            let list = (try? String(data: JSONEncoder().encode(lines), encoding: .utf8)) ?? "[]"
            let patched = (try? await webView.evaluateJavaScript("window.__md.patch(\(list))") as? Bool) ?? false
            if patched != true {
                // The blocks no longer line up with the file: rebuild the page (the caret moves to the start).
                sentContent = nil
                flush()
            }
        }

        func apply(look: Look, content: String, handle: MDPreviewHandle) {
            pendingLook = look
            pendingContent = content
            flush(handle: handle)
        }

        func flush(handle: MDPreviewHandle? = nil) {
            guard ready, let webView else { return }
            if let look = pendingLook, look != sentLook {
                sentLook = look
                let css = ":root{--measure:\(look.width.css);--size:\(look.fontSize)px}"
                if let data = try? JSONEncoder().encode(css), let literal = String(data: data, encoding: .utf8) {
                    webView.evaluateJavaScript("document.documentElement.setAttribute('data-theme','\(look.dark ? "dark" : "light")');document.body.classList.toggle('serif',\(look.serif));document.getElementById('user').textContent=\(literal)", completionHandler: nil)
                }
            }
            if let content = pendingContent, content != sentContent {
                sentContent = content
                if let data = try? JSONEncoder().encode(content), let literal = String(data: data, encoding: .utf8) {
                    webView.evaluateJavaScript("document.getElementById('doc').innerHTML=\(literal)") { [weak self, weak handle] _, _ in
                        MainActor.assumeIsolated {
                            if self?.editable == true { self?.enableEditing() }
                            if let handle { handle.scroll(toLine: handle.line) }
                        }
                    }
                }
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            MainActor.assumeIsolated {
                ready = true
                webView.evaluateJavaScript(MarkdownInlineEdit.library, completionHandler: nil)
                flush()
            }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            MainActor.assumeIsolated {
                ready = false
                sentContent = nil
                sentLook = nil
                webView.reload()
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            let type = navigationAction.navigationType
            let url = navigationAction.request.url
            if type == .other || type == .reload { return url?.scheme == "https" && url?.host != "preview.invalid" ? .cancel : .allow }
            guard type == .linkActivated, let url else { return .cancel }
            let scheme = url.scheme?.lowercased() ?? ""
            if url.host == "preview.invalid" {
                // A link inside the page: a heading anchor stays here, a relative path may be another Markdown file.
                let path = url.path
                if path.isEmpty || path == "/" {
                    if let fragment = url.fragment {
                        await MainActor.run { webView.evaluateJavaScript("(function(id){var e=document.getElementById(id);if(e){window.scrollTo(0,Math.max(0,e.getBoundingClientRect().top+window.scrollY-18))}})(\(Self.literal(fragment)))", completionHandler: nil) }
                    }
                } else {
                    let relative = String(path.dropFirst()).removingPercentEncoding ?? String(path.dropFirst())
                    await MainActor.run { self.onLocalLink(relative) }
                }
                return .cancel
            }
            if ["http", "https", "mailto", "tel"].contains(scheme) { await MainActor.run { _ = NSWorkspace.shared.open(url) } }
            return .cancel
        }

        nonisolated private static func literal(_ s: String) -> String {
            guard let data = try? JSONEncoder().encode(s), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
            return text
        }
    }
}
