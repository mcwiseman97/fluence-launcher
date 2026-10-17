import SwiftUI
import WebKit

/// Shows a Markdown answer with LaTeX formulas, as it streams in. KaTeX and marked are bundled with the app and run
/// offline in a web view that can't load anything from the network and never navigates.
struct NotchMarkdownView: NSViewRepresentable {
    let markdown: String
    var streaming = false
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.add(context.coordinator, name: "ready")
        configuration.userContentController.add(context.coordinator, name: "link")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = false
        webView.setAccessibilityLabel(String(localized: "Answer"))
        webView.setAccessibilityIdentifier("notch-jarvis-answer")
        context.coordinator.webView = webView
        if let folder = Bundle.main.url(forResource: "ScreenMath", withExtension: nil) {
            webView.loadFileURL(folder.appendingPathComponent("index.html"), allowingReadAccessTo: folder)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.apply(markdown: markdown, streaming: streaming, dark: scheme == .dark)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.stopLoading()
        coordinator.webView = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        private var ready = false
        private var markdown = ""
        private var streaming = false
        private var dark = true
        private var sentMarkdown: String?
        private var sentStreaming: Bool?
        private var sentDark: Bool?

        func apply(markdown: String, streaming: Bool, dark: Bool) {
            self.markdown = markdown
            self.streaming = streaming
            self.dark = dark
            push()
        }

        private func push() {
            guard ready, let webView else { return }
            if sentDark != dark {
                sentDark = dark
                webView.evaluateJavaScript("fluenceTheme('\(dark ? "dark" : "light")')")
            }
            guard sentMarkdown != markdown || sentStreaming != streaming else { return }
            sentMarkdown = markdown
            sentStreaming = streaming
            // The text goes in as a JSON string literal, so nothing in it can end the statement.
            guard let data = try? JSONEncoder().encode(markdown), let literal = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("fluenceSet(\(literal), \(streaming))")
        }

        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let name = message.name, body = message.body
            MainActor.assumeIsolated {
                switch name {
                case "ready":
                    ready = true
                    push()
                case "link":
                    // Only web links, and only ones the person clicked.
                    if let text = body as? String, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                        NSWorkspace.shared.open(url)
                    }
                default:
                    break
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // The bundled page loads once; any other navigation (a clicked link, a script's redirect) is refused.
            action.navigationType == .other && action.request.url?.isFileURL == true ? .allow : .cancel
        }
    }
}
