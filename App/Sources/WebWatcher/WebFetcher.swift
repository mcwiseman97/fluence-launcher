import Foundation
import WebKit

struct FetchResult: Sendable {
    var data: Data
    var statusCode: Int
    var contentType: String?
    var finalURL: URL
    var durationMs: Int
}

struct FetchFailure: LocalizedError, Sendable {
    var message: String
    var statusCode: Int?
    var errorDescription: String? { message }
}

/// Fetches a page for a watcher: web addresses only, no cookies kept, a size cap, no downgrade from https to http, and an
/// optional request header whose value comes from the Keychain.
enum WebFetcher {
    static let maxBytes = 3 * 1024 * 1024
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15 FluenceWebWatcher/1.0"

    /// Checks an address typed by the user. Returns the URL, or a plain-language reason it can't be watched.
    static func validate(_ text: String) -> Result<URL, FetchFailure> {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return .failure(FetchFailure(message: "Enter the page's web address.")) }
        if !raw.contains("://") { raw = "https://" + raw }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
            return .failure(FetchFailure(message: "That doesn't look like a web address."))
        }
        guard scheme == "https" || scheme == "http" else { return .failure(FetchFailure(message: "Only http and https addresses can be watched.")) }
        guard url.user == nil, url.password == nil else {
            return .failure(FetchFailure(message: "Don't put a username or password in the address. Use the header field below; it is kept in the Keychain."))
        }
        return .success(url)
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            // A secure page must not bounce to an unencrypted one, and a custom header must not follow a redirect to another site.
            if task.originalRequest?.url?.scheme == "https", request.url?.scheme != "https" { return nil }
            var next = request
            if let original = task.originalRequest?.url?.host, request.url?.host != original {
                for name in task.originalRequest?.allHTTPHeaderFields?.keys ?? [:].keys where !["user-agent", "accept", "accept-language"].contains(name.lowercased()) {
                    next.setValue(nil, forHTTPHeaderField: name)
                }
            }
            return next
        }
    }

    static func fetch(_ url: URL, header: (name: String, value: String)?, timeout: TimeInterval = 20) async throws -> FetchResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 10
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let header, !header.name.isEmpty, !header.value.isEmpty, header.name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }
        let started = Date()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw FetchFailure(message: "The server sent something that isn't a web response.") }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw FetchFailure(message: "The page is bigger than \(maxBytes / 1_048_576) MB, which is more than a watcher reads.", statusCode: http.statusCode) }
            }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            guard (200..<400).contains(http.statusCode) else {
                throw FetchFailure(message: "The server answered \(http.statusCode) (\(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))).", statusCode: http.statusCode)
            }
            return FetchResult(data: data, statusCode: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"), finalURL: http.url ?? url, durationMs: ms)
        } catch let failure as FetchFailure {
            throw failure
        } catch let error as URLError {
            throw FetchFailure(message: friendly(error))
        } catch is CancellationError {
            throw FetchFailure(message: "Cancelled.")
        } catch {
            throw FetchFailure(message: error.localizedDescription)
        }
    }

    static func friendly(_ error: URLError) -> String {
        switch error.code {
        case .timedOut: return "The server didn't answer in time."
        case .notConnectedToInternet, .dataNotAllowed: return "This Mac isn't connected to the internet."
        case .cannotFindHost, .dnsLookupFailed: return "The address couldn't be found. Check the spelling."
        case .cannotConnectToHost: return "The server refused the connection."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
            return "The site's security certificate isn't valid, so Fluence won't read it."
        case .appTransportSecurityRequiresSecureConnection: return "macOS blocks unencrypted connections to this address."
        case .httpTooManyRedirects: return "The page redirects in a loop."
        case .cancelled: return "The page tried to leave a secure connection, so it was stopped."
        default: return error.localizedDescription
        }
    }

    static func decode(_ data: Data, contentType: String?) -> String {
        if let ct = contentType?.lowercased(), let range = ct.range(of: "charset=") {
            let name = ct[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ;\"'"))
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId, let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}

// MARK: - Pages that build themselves in the browser

/// Loads a page in a throwaway WebKit view (no stored cookies or site data), lets its scripts run, and returns the
/// resulting HTML. Slower and heavier than a plain fetch, so it is opt-in per watch.
@MainActor
final class PageRenderer: NSObject, WKNavigationDelegate {
    private var web: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    static func render(_ url: URL, header: (name: String, value: String)?, settle: Double = 2.5, timeout: Double = 30) async throws -> String {
        let renderer = PageRenderer()
        return try await renderer.load(url, header: header, settle: settle, timeout: timeout)
    }

    private func load(_ url: URL, header: (name: String, value: String)?, settle: Double, timeout seconds: Double) async throws -> String {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        view.customUserAgent = WebFetcher.userAgent
        view.navigationDelegate = self
        web = view
        var request = URLRequest(url: url, timeoutInterval: seconds)
        if let header, !header.name.isEmpty, !header.value.isEmpty, header.name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }
        defer { view.stopLoading(); view.navigationDelegate = nil; web = nil }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            continuation = c
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.finish(.failure(FetchFailure(message: "The page didn't finish loading in \(Int(seconds)) seconds.")))
            }
            view.load(request)
        } as String
        try await Task.sleep(for: .seconds(settle))
        let html = try await view.evaluateJavaScript("document.documentElement.outerHTML") as? String
        guard let html, !html.isEmpty else { throw FetchFailure(message: "The page rendered nothing.") }
        return html
    }

    private func finish(_ result: Result<String, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        timeout?.cancel()
        c.resume(with: result)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased() else { return .cancel }
        return scheme == "https" || scheme == "http" || scheme == "about" ? .allow : .cancel
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = navigationResponse.response as? HTTPURLResponse, navigationResponse.isForMainFrame, http.statusCode >= 400 {
            finish(.failure(FetchFailure(message: "The server answered \(http.statusCode) (\(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))).", statusCode: http.statusCode)))
            return .cancel
        }
        return .allow
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success("")) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(FetchFailure(message: error.localizedDescription))) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let u = error as? URLError { finish(.failure(FetchFailure(message: WebFetcher.friendly(u)))) } else { finish(.failure(FetchFailure(message: error.localizedDescription))) }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(FetchFailure(message: "The page crashed while loading."))) }
}
