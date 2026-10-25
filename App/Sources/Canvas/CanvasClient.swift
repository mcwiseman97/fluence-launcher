import Foundation
import Security

// MARK: - Token storage

/// The access token lives only in the macOS Keychain (this Mac only), never in a file, in defaults or in a log.
enum CanvasKeychain {
    private static var service: String { (Bundle.main.bundleIdentifier ?? "FluenceLauncher") + ".canvas" }
    private static let account = "access-token"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func token() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var hasToken: Bool { token() != nil }

    @discardableResult
    static func setToken(_ value: String) -> Bool {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }
        let data = Data(token.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func deleteToken() { SecItemDelete(base as CFDictionary) }
}

// MARK: - Settings that are not secret

enum CanvasConfig {
    static let hostKey = "canvasHost"
    static let defaultHost = "byupw.instructure.com"

    /// The bare host name of the school's Canvas, validated so a token can only ever be sent to it over HTTPS.
    static var host: String {
        get { normalize(UserDefaults.standard.string(forKey: hostKey) ?? "") ?? defaultHost }
        set { UserDefaults.standard.set(normalize(newValue) ?? defaultHost, forKey: hostKey) }
    }

    /// Accepts "school.instructure.com", "https://school.instructure.com/anything" and rejects anything that is not a plain host.
    static func normalize(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("https://") { s.removeFirst(8) }
        else if s.hasPrefix("http://") { return nil }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        guard !s.isEmpty, s.count < 120, s.contains("."),
              s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
              !s.hasPrefix("."), !s.hasSuffix("."), !s.hasPrefix("-") else { return nil }
        return s
    }

    static var baseURL: URL { URL(string: "https://\(host)")! }
    static var tokenSettingsURL: URL { URL(string: "https://\(host)/profile/settings")! }
}

// MARK: - Errors

enum CanvasError: Error, LocalizedError, Sendable {
    case noToken
    case unauthorized
    case forbidden(String)
    case notFound
    case rateLimited
    case http(Int, String)
    case offline(String)
    case badResponse
    case suspended

    var errorDescription: String? {
        switch self {
        case .noToken: "No Canvas access token is saved yet."
        case .unauthorized: "Canvas rejected the access token. It has probably expired or been deleted."
        case .forbidden(let why): why.isEmpty ? "Canvas won't share that with this token." : why
        case .notFound: "Canvas couldn't find that."
        case .rateLimited: "Canvas asked Fluence to slow down. Try again in a moment."
        case .http(let code, let message): "Canvas answered \(code)\(message.isEmpty ? "" : ": " + message)."
        case .offline(let why): why
        case .badResponse: "Canvas sent something Fluence couldn't read."
        case .suspended: "Canvas requests are paused until a new token is saved."
        }
    }

    var isAuth: Bool { if case .unauthorized = self { return true }; return false }
}

// MARK: - Client

/// Talks to the Canvas REST API. Read-only unless a `write…` method is called, which only the confirmed actions do.
/// The token is read from the Keychain per request and is only ever attached to requests for the configured host.
actor CanvasClient {
    static let shared = CanvasClient()

    struct Page { var data: Data; var next: URL?; var remaining: Double?; var cost: Double? }

    private let session: URLSession
    private let delegate = RedirectGuard()
    private var etags: [URL: (tag: String, body: Data)] = [:]
    private var remaining: Double = 700
    private var suspended = false
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxConcurrent = 3

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// After a 401 nothing more is sent until the person saves a new token.
    func setSuspended(_ value: Bool) { suspended = value; if !value { etags.removeAll() } }
    var isSuspended: Bool { suspended }

    // MARK: Gate (low concurrency, polite when the bucket runs low)

    private func acquire() async {
        if inFlight < maxConcurrent { inFlight += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if !waiters.isEmpty { waiters.removeFirst().resume() } else { inFlight -= 1 }
    }

    // MARK: Requests

    private func url(_ path: String, _ query: [URLQueryItem]) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = CanvasConfig.host
        components.path = path.hasPrefix("/") ? path : "/" + path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw CanvasError.badResponse }
        return url
    }

    private func send(_ url: URL, method: String = "GET", body: Data? = nil, contentType: String? = nil, useETag: Bool = true) async throws -> (Data, HTTPURLResponse) {
        guard !suspended else { throw CanvasError.suspended }
        guard url.scheme == "https", url.host == CanvasConfig.host else { throw CanvasError.badResponse }
        guard let token = CanvasKeychain.token() else { throw CanvasError.noToken }
        await acquire()
        defer { release() }

        var attempt = 0
        while true {
            attempt += 1
            if remaining < 120 { try? await Task.sleep(for: .seconds(remaining < 40 ? 6 : 2)) }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json+canvas-string-ids, application/json", forHTTPHeaderField: "Accept")
            if let body { request.httpBody = body }
            if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            if method == "GET", useETag, let cached = etags[url] { request.setValue(cached.tag, forHTTPHeaderField: "If-None-Match") }

            let data: Data, response: URLResponse
            do { (data, response) = try await session.data(for: request) }
            catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                if attempt < 2, error.code == .networkConnectionLost || error.code == .timedOut { continue }
                throw CanvasError.offline(error.code == .notConnectedToInternet ? "You're offline." : error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else { throw CanvasError.badResponse }
            if let value = http.value(forHTTPHeaderField: "X-Rate-Limit-Remaining"), let n = Double(value) { remaining = n }

            switch http.statusCode {
            case 200...299:
                if method == "GET", let tag = http.value(forHTTPHeaderField: "ETag") { etags[url] = (tag, data) }
                return (data, http)
            case 304:
                if let cached = etags[url] { return (cached.body, http) }
                throw CanvasError.badResponse
            case 401:
                throw CanvasError.unauthorized
            case 403, 429:
                let text = String(data: data, encoding: .utf8) ?? ""
                if http.statusCode == 429 || text.localizedCaseInsensitiveContains("rate limit") {
                    if attempt <= 3 { try? await Task.sleep(for: .seconds(Double(1 << attempt))); remaining = max(remaining, 100); continue }
                    throw CanvasError.rateLimited
                }
                // A 403 on one feature (grades hidden, a tool switched off for the course) is not a bad token.
                throw CanvasError.forbidden(Self.message(in: data))
            case 404: throw CanvasError.notFound
            default: throw CanvasError.http(http.statusCode, Self.message(in: data))
            }
        }
    }

    private static func message(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        if let errors = object["errors"] as? [[String: Any]], let first = errors.first?["message"] as? String { return first }
        if let message = object["message"] as? String { return message }
        return ""
    }

    /// `rel="next"` from the Link header, only if it stays on the Canvas host.
    private static func next(from http: HTTPURLResponse) -> URL? {
        guard let link = http.value(forHTTPHeaderField: "Link") else { return nil }
        for part in link.split(separator: ",") where part.contains("rel=\"next\"") {
            guard let open = part.firstIndex(of: "<"), let close = part.firstIndex(of: ">"), open < close,
                  let url = URL(string: String(part[part.index(after: open)..<close])),
                  url.scheme == "https", url.host == CanvasConfig.host else { continue }
            return url
        }
        return nil
    }

    // MARK: Public reads

    func get<T: Decodable & Sendable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async throws -> T {
        let (data, _) = try await send(try url(path, query))
        do { return try CanvasCoding.decoder.decode(T.self, from: data) }
        catch { throw CanvasError.badResponse }
    }

    /// Follows pagination (`per_page=100`) up to `maxPages`.
    func list<T: Decodable & Sendable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = [], maxPages: Int = 20) async throws -> [T] {
        var query = query
        if !query.contains(where: { $0.name == "per_page" }) { query.append(.init(name: "per_page", value: "100")) }
        var next: URL? = try url(path, query)
        var all: [T] = []
        var pages = 0
        while let current = next, pages < maxPages {
            let (data, http) = try await send(current)
            do { all += try CanvasCoding.decoder.decode([T].self, from: data) }
            catch { throw CanvasError.badResponse }
            next = Self.next(from: http)
            pages += 1
        }
        return all
    }

    struct Probe: Sendable {
        var status: Int
        var remaining: Double?
        var cost: Double?
        /// Field names and counts only, never values.
        var shape: String
    }

    /// Used by the connection test: the status, the rate-limit headers and the shape (names, not content) of the answer.
    func raw(_ path: String, _ query: [URLQueryItem] = []) async throws -> Probe {
        let (data, http) = try await send(try url(path, query), useETag: false)
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        var shape = "value"
        if let dict = object as? [String: Any] { shape = "object {" + dict.keys.sorted().joined(separator: ", ") + "}" }
        else if let list = object as? [Any] { shape = "list of \(list.count)" }
        return Probe(status: http.statusCode, remaining: Double(http.value(forHTTPHeaderField: "X-Rate-Limit-Remaining") ?? ""),
                     cost: Double(http.value(forHTTPHeaderField: "X-Request-Cost") ?? ""), shape: shape)
    }

    /// For the self-test: where a response stops matching our model (field path only, never values).
    func decodeReport<T: Decodable & Sendable>(_ type: T.Type, _ path: String, _ query: [URLQueryItem] = []) async -> String {
        do {
            let (data, _) = try await send(try url(path, query), useETag: false)
            _ = try CanvasCoding.decoder.decode([T].self, from: data)
            return "decodes"
        } catch let DecodingError.keyNotFound(key, context) { return "missing key \(key.stringValue) at \(context.codingPath.map(\.stringValue))" }
        catch let DecodingError.typeMismatch(_, context) { return "type mismatch at \(context.codingPath.map(\.stringValue))" }
        catch let DecodingError.valueNotFound(_, context) { return "null at \(context.codingPath.map(\.stringValue))" }
        catch let DecodingError.dataCorrupted(context) { return "corrupt at \(context.codingPath.map(\.stringValue))" }
        catch { return "error \(error.localizedDescription)" }
    }

    func graphQL(_ query: String) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["query": query])
        let (data, _) = try await send(try url("/api/graphql", []), method: "POST", body: body, contentType: "application/json", useETag: false)
        return data
    }

    // MARK: Writes (each is behind its own setting and a confirmation sheet in the UI)

    func writeForm(_ method: String, _ path: String, fields: [(String, String)]) async throws -> Data {
        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        let body = Data((components.percentEncodedQuery ?? "").utf8)
        let (data, _) = try await send(try url(path, []), method: method, body: body, contentType: "application/x-www-form-urlencoded", useETag: false)
        return data
    }

    // MARK: Downloads

    /// File links carry their own verifier and may redirect to storage on another host, so they use a session that never
    /// has the access token attached.
    func download(_ link: URL, to destination: URL) async throws {
        guard link.scheme == "https" else { throw CanvasError.badResponse }
        let plain = URLSession(configuration: .ephemeral)
        defer { plain.finishTasksAndInvalidate() }
        let (temp, response) = try await plain.download(from: link)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: temp)
            throw CanvasError.http((response as? HTTPURLResponse)?.statusCode ?? 0, "download failed")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: temp, to: destination)
    }
}

/// Never follows a redirect to another host (or to plain http), so the Authorization header can't leak.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let url = request.url, url.scheme == "https", url.host == CanvasConfig.host { completionHandler(request) }
        else { completionHandler(nil) }
    }
}
