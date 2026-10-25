import Foundation
import Observation
import Security

// MARK: - Keychain

enum WDKeychain {
    private static var service: String { (Bundle.main.bundleIdentifier ?? "FluenceLauncher") + ".webdev" }

    static func set(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        if value.isEmpty { SecItemDelete(base as CFDictionary); return }
        let data = Data(value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func get(account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) { set("", account: account) }
}

// MARK: - Data

struct WDKV: Codable, Identifiable, Hashable {
    var id = UUID()
    var key = ""
    var value = ""
    var enabled = true
}

struct WDAPIRequest: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "New request"
    var method = "GET"
    var url = ""
    var headers: [WDKV] = []
    var bodyKind = "none"      // none, json, text, form
    var body = ""
    var authKind = "none"      // none, bearer, basic, apikey
    var authName = ""          // basic: user name · apikey: header name
    var authSecret = ""        // never written to the JSON file; lives in the Keychain
}

struct WDAPIVariable: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = ""
    var value = ""
    var isSecret: Bool { WDAPIModel.looksSecret(name) }
}

struct WDAPIResponse {
    var status = 0
    var statusText = ""
    var seconds = 0.0
    var size = 0
    var headers: [(String, String)] = []
    var body = Data()
    var truncated = false
    var finalURL: URL?
    var error: String?

    var contentType: String { headers.first { $0.0.lowercased() == "content-type" }?.1 ?? "" }
    var text: String? {
        String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1)
    }
    var isTextual: Bool {
        let t = contentType.lowercased()
        return t.isEmpty || t.contains("text") || t.contains("json") || t.contains("xml") || t.contains("javascript") || t.contains("html") || t.contains("urlencoded")
    }
}

// MARK: - Model

@MainActor
@Observable
final class WDAPIModel {
    static let shared = WDAPIModel()

    var requests: [WDAPIRequest]
    var variables: [WDAPIVariable]
    var selectedID: UUID?
    var response: WDAPIResponse?
    var sending = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private static let requestsFile = WDJSONFile<[WDAPIRequest]>(name: "api-requests.json", fallback: [])
    private static let variablesFile = WDJSONFile<[WDAPIVariable]>(name: "api-variables.json", fallback: [])
    nonisolated static let sensitiveHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "x-api-key", "api-key", "apikey", "x-auth-token", "x-access-token"]

    init() {
        var loaded = Self.requestsFile.load()
        for r in loaded.indices {
            loaded[r].authSecret = WDKeychain.get(account: "\(loaded[r].id).auth") ?? ""
            for h in loaded[r].headers.indices where Self.sensitiveHeaders.contains(loaded[r].headers[h].key.lowercased()) {
                loaded[r].headers[h].value = WDKeychain.get(account: "\(loaded[r].id).h.\(loaded[r].headers[h].id)") ?? ""
            }
        }
        var vars = Self.variablesFile.load()
        for v in vars.indices where Self.looksSecret(vars[v].name) { vars[v].value = WDKeychain.get(account: "var.\(vars[v].name)") ?? "" }
        requests = loaded
        variables = vars
        selectedID = loaded.first?.id
        if loaded.isEmpty { requests = Self.starters(); selectedID = requests.first?.id }
    }

    nonisolated static func looksSecret(_ name: String) -> Bool {
        let n = name.uppercased()
        return ["KEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "AUTH", "BEARER"].contains { n.contains($0) }
    }

    static func starters() -> [WDAPIRequest] {
        [WDAPIRequest(name: "Sample: users list", method: "GET", url: "https://jsonplaceholder.typicode.com/users?_limit=3"),
         WDAPIRequest(name: "Sample: create post", method: "POST", url: "https://jsonplaceholder.typicode.com/posts",
                      headers: [WDKV(key: "Accept", value: "application/json")], bodyKind: "json", body: "{\n  \"title\": \"Hello\",\n  \"body\": \"From Fluence\",\n  \"userId\": 1\n}")]
    }

    var selected: WDAPIRequest? {
        get { requests.first { $0.id == selectedID } }
        set { if let v = newValue, let i = requests.firstIndex(where: { $0.id == v.id }) { requests[i] = v; scheduleSave() } }
    }

    func add() {
        let r = WDAPIRequest()
        requests.append(r)
        selectedID = r.id
        response = nil
        scheduleSave()
    }

    func duplicate() {
        guard var copy = selected else { return }
        copy.id = UUID()
        copy.name += " copy"
        copy.headers = copy.headers.map { var h = $0; h.id = UUID(); return h }
        requests.append(copy)
        selectedID = copy.id
        scheduleSave()
    }

    func deleteSelected() {
        guard let id = selectedID, let i = requests.firstIndex(where: { $0.id == id }) else { return }
        WDKeychain.delete(account: "\(id).auth")
        for h in requests[i].headers { WDKeychain.delete(account: "\(id).h.\(h.id)") }
        requests.remove(at: i)
        selectedID = requests.indices.contains(i) ? requests[i].id : requests.last?.id
        response = nil
        scheduleSave()
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            persist()
        }
    }

    /// Writes the files with every secret blanked out, and puts the secrets in the Keychain.
    func persist() {
        var clean = requests
        for r in clean.indices {
            let id = clean[r].id
            WDKeychain.set(clean[r].authSecret, account: "\(id).auth")
            clean[r].authSecret = ""
            for h in clean[r].headers.indices where Self.sensitiveHeaders.contains(clean[r].headers[h].key.lowercased()) {
                WDKeychain.set(clean[r].headers[h].value, account: "\(id).h.\(clean[r].headers[h].id)")
                clean[r].headers[h].value = ""
            }
        }
        Self.requestsFile.save(clean)
        var vars = variables
        for v in vars.indices where Self.looksSecret(vars[v].name) {
            WDKeychain.set(vars[v].value, account: "var.\(vars[v].name)")
            vars[v].value = ""
        }
        Self.variablesFile.save(vars)
    }

    // MARK: Building and sending

    struct BuildError: Error { var message: String }

    func substitute(_ text: String) throws -> String {
        var out = text
        let regex = try NSRegularExpression(pattern: #"\{\{\s*([A-Za-z0-9_.-]+)\s*\}\}"#)
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
        for m in matches {
            guard let whole = Range(m.range, in: out), let nameRange = Range(m.range(at: 1), in: text) else { continue }
            let name = String(text[nameRange])
            guard let v = variables.first(where: { $0.name == name }) else { throw BuildError(message: "The variable {{\(name)}} isn't defined. Add it under Variables.") }
            out.replaceSubrange(whole, with: v.value)
        }
        return out
    }

    nonisolated static func validHeaderName(_ n: String) -> Bool {
        n.range(of: #"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$"#, options: .regularExpression) != nil
    }

    func buildRequest(_ r: WDAPIRequest) throws -> URLRequest {
        var urlText = try substitute(r.url).wdTrimmed
        guard !urlText.isEmpty else { throw BuildError(message: "Enter a URL first.") }
        if !urlText.contains("://") {
            let host = urlText.split(separator: "/").first.map(String.init) ?? ""
            let local = host.hasPrefix("localhost") || host.hasPrefix("127.") || host.hasPrefix("[::1]")
            urlText = (local ? "http://" : "https://") + urlText
        }
        guard let url = URL(string: urlText), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            throw BuildError(message: "That isn't a valid http or https URL.")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        req.httpMethod = r.method
        for h in r.headers where h.enabled && !h.key.wdTrimmed.isEmpty {
            let name = h.key.wdTrimmed
            guard Self.validHeaderName(name) else { throw BuildError(message: "“\(name)” isn't a valid header name.") }
            req.setValue(try substitute(h.value), forHTTPHeaderField: name)
        }
        switch r.authKind {
        case "bearer" where !r.authSecret.isEmpty: req.setValue("Bearer " + (try substitute(r.authSecret)), forHTTPHeaderField: "Authorization")
        case "basic" where !r.authSecret.isEmpty || !r.authName.isEmpty:
            let pair = "\(try substitute(r.authName)):\(try substitute(r.authSecret))"
            req.setValue("Basic " + Data(pair.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        case "apikey" where !r.authSecret.isEmpty && !r.authName.wdTrimmed.isEmpty:
            guard Self.validHeaderName(r.authName.wdTrimmed) else { throw BuildError(message: "“\(r.authName)” isn't a valid header name.") }
            req.setValue(try substitute(r.authSecret), forHTTPHeaderField: r.authName.wdTrimmed)
        default: break
        }
        if !["GET", "HEAD"].contains(r.method), r.bodyKind != "none" {
            let body = try substitute(r.body)
            switch r.bodyKind {
            case "json":
                if case .failure(let e) = WDJSON.parse(body), !body.wdTrimmed.isEmpty { throw BuildError(message: "The JSON body has an error: " + e.description) }
                if req.value(forHTTPHeaderField: "Content-Type") == nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            case "form":
                if req.value(forHTTPHeaderField: "Content-Type") == nil { req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
            default:
                if req.value(forHTTPHeaderField: "Content-Type") == nil { req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type") }
            }
            if r.bodyKind == "form" {
                let pairs = body.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                    guard let (rawKey, rawValue) = wdSplitPair(line) else { return nil }
                    let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#"))
                    let k = rawKey.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                    let v = rawValue.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                    return k + "=" + v
                }
                req.httpBody = Data(pairs.joined(separator: "&").utf8)
            } else {
                req.httpBody = Data(body.utf8)
            }
        }
        return req
    }

    func send() {
        guard let r = selected, !sending else { return }
        let request: URLRequest
        do { request = try buildRequest(r) } catch let e as BuildError {
            response = WDAPIResponse(error: e.message); return
        } catch { response = WDAPIResponse(error: error.localizedDescription); return }
        persist()
        sending = true
        response = nil
        task = Task { [self] in
            let result = await Self.perform(request)
            if !Task.isCancelled { response = result }
            sending = false
        }
    }

    func cancel() {
        task?.cancel()
        sending = false
    }

    nonisolated static func perform(_ request: URLRequest) async -> WDAPIResponse {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let start = Date()
        let cap = 5 * 1024 * 1024
        do {
            let (bytes, urlResponse) = try await session.bytes(for: request)
            var data = Data()
            var truncated = false
            for try await byte in bytes {
                data.append(byte)
                if data.count >= cap { truncated = true; break }
            }
            guard let http = urlResponse as? HTTPURLResponse else { return WDAPIResponse(error: "The server didn't send an HTTP response.") }
            var headers: [(String, String)] = []
            for (k, v) in http.allHeaderFields { headers.append(("\(k)", "\(v)")) }
            headers.sort { $0.0.lowercased() < $1.0.lowercased() }
            return WDAPIResponse(status: http.statusCode, statusText: statusName(http.statusCode),
                                 seconds: Date().timeIntervalSince(start), size: data.count, headers: headers, body: data, truncated: truncated, finalURL: http.url)
        } catch let e as URLError {
            if e.code == .cancelled { return WDAPIResponse(error: "Cancelled.") }
            return WDAPIResponse(seconds: Date().timeIntervalSince(start), error: friendly(e))
        } catch {
            return WDAPIResponse(error: error.localizedDescription)
        }
    }

    nonisolated static func statusName(_ code: Int) -> String {
        let names = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 301: "Moved Permanently", 302: "Found", 304: "Not Modified", 307: "Temporary Redirect",
                     308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
                     415: "Unsupported Media Type", 422: "Unprocessable Content", 429: "Too Many Requests", 500: "Internal Server Error", 502: "Bad Gateway",
                     503: "Service Unavailable", 504: "Gateway Timeout"]
        return names[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

    nonisolated static func friendly(_ e: URLError) -> String {
        switch e.code {
        case .cannotConnectToHost: return "Couldn't connect. Is the server running, and is the port right?"
        case .cannotFindHost, .dnsLookupFailed: return "That host name doesn't exist. Check the spelling of the URL."
        case .timedOut: return "The request timed out after 30 seconds."
        case .notConnectedToInternet: return "You're offline."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
            return "The secure connection failed: the server's certificate isn't trusted."
        case .appTransportSecurityRequiresSecureConnection: return "macOS blocks plain http:// to public sites. Use https://."
        case .networkConnectionLost: return "The connection dropped before the server finished."
        default: return e.localizedDescription
        }
    }
}

// MARK: - Code generation

enum WDAPISnippets {
    private static func viteName(_ name: String) -> String {
        "VITE_" + name.uppercased().map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
    }

    /// Turns {{NAME}} into a JavaScript template expression that reads a Vite env variable.
    private static func template(_ s: String, usesVars: inout Bool) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([A-Za-z0-9_.-]+)\s*\}\}"#) else { return s }
        var out = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`").replacingOccurrences(of: "${", with: "\\${")
        let ns = out as NSString
        for m in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let name = ns.substring(with: m.range(at: 1))
            out = (out as NSString).replacingCharacters(in: m.range, with: "${import.meta.env.\(viteName(name))}")
            usesVars = true
        }
        return out
    }

    private static func literal(_ s: String) -> String {
        var uses = false
        let t = template(s, usesVars: &uses)
        if uses { return "`" + t + "`" }
        return WDJSON.escape(s)
    }

    private static func key(_ k: String) -> String {
        k.range(of: #"^[A-Za-z_$][A-Za-z0-9_$]*$"#, options: .regularExpression) != nil ? k : WDJSON.escape(k)
    }

    private struct Parts { var url: String; var headers: [(String, String)]; var body: String?; var note: Bool }

    private static func parts(_ r: WDAPIRequest) -> Parts {
        var note = false
        var headers: [(String, String)] = []
        for h in r.headers where h.enabled && !h.key.wdTrimmed.isEmpty {
            let sensitive = WDAPIModel.sensitiveHeaders.contains(h.key.lowercased()) && !h.value.contains("{{")
            headers.append((h.key.wdTrimmed, sensitive ? "{{API_KEY}}" : h.value))
            if sensitive { note = true }
        }
        switch r.authKind {
        case "bearer" where !r.authSecret.isEmpty:
            headers.append(("Authorization", r.authSecret.contains("{{") ? "Bearer \(r.authSecret)" : "Bearer {{API_TOKEN}}")); note = true
        case "apikey" where !r.authName.isEmpty:
            headers.append((r.authName, r.authSecret.contains("{{") ? r.authSecret : "{{API_KEY}}")); note = true
        case "basic":
            headers.append(("Authorization", "Basic ${btoa(`${import.meta.env.VITE_API_USER}:${import.meta.env.VITE_API_PASSWORD}`)}")); note = true
        default: break
        }
        if r.bodyKind == "json", !headers.contains(where: { $0.0.lowercased() == "content-type" }) { headers.insert(("Content-Type", "application/json"), at: 0) }
        if r.bodyKind == "text", !headers.contains(where: { $0.0.lowercased() == "content-type" }) { headers.insert(("Content-Type", "text/plain"), at: 0) }
        if r.body.contains("{{") || r.url.contains("{{") || r.headers.contains(where: { $0.value.contains("{{") }) { note = true }
        return Parts(url: r.url, headers: headers, body: (["GET", "HEAD"].contains(r.method) || r.bodyKind == "none" || r.body.wdTrimmed.isEmpty) ? nil : r.body, note: note)
    }

    private static func headerLines(_ headers: [(String, String)], indent: String) -> String {
        headers.map { k, v in
            // The Basic header is already a template expression.
            let value = v.hasPrefix("Basic ${") ? "`\(v)`" : literal(v)
            return "\(indent)\(key(k)): \(value),"
        }.joined(separator: "\n")
    }

    private static func bodyExpression(_ r: WDAPIRequest, body: String, indent: String) -> String {
        switch r.bodyKind {
        case "json":
            if case .success(let v) = WDJSON.parse(body) {
                let pretty = WDJSON.print(v, indent: "  ").replacingOccurrences(of: "\n", with: "\n" + indent)
                return "JSON.stringify(\(pretty))"
            }
            return "JSON.stringify(\(literal(body)))"   // contains variables; keep it readable
        case "form":
            let pairs = body.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                guard let (k, v) = wdSplitPair(line) else { return nil }
                return "\(indent)  \(key(k)): \(literal(v)),"
            }
            return "new URLSearchParams({\n" + pairs.joined(separator: "\n") + "\n\(indent)})"
        default: return literal(body)
        }
    }

    private static func readResponse(_ json: WDJSONValue?, indent: String) -> String {
        guard let json, let info = WDJSON.destructurableKeys(json), !info.keys.isEmpty else { return "" }
        if info.isList {
            return "\n\(indent)// The response is a list. Loop over it:\n\(indent)for (const item of data) {\n\(indent)  console.log(\(info.keys.prefix(3).map { "item.\($0)" }.joined(separator: ", ")));\n\(indent)}"
        }
        return "\n\(indent)// Pick out the fields you need:\n\(indent)const { \(info.keys.joined(separator: ", ")) } = data;"
    }

    static func fetchAsync(_ r: WDAPIRequest, response: WDJSONValue?) -> String {
        let p = parts(r)
        var out = ""
        if p.note { out += "// Variables become Vite env vars (VITE_…) read from your .env file.\n// Anything with VITE_ is visible in the browser, so don't ship real secrets in front-end code.\n\n" }
        out += "const url = \(literal(p.url));\n\nasync function getData() {\n  try {\n    const response = await fetch(url"
        var options: [String] = []
        if r.method != "GET" { options.append("      method: \(WDJSON.escape(r.method)),") }
        if !p.headers.isEmpty { options.append("      headers: {\n\(headerLines(p.headers, indent: "        "))\n      },") }
        if let b = p.body { options.append("      body: \(bodyExpression(r, body: b, indent: "      ")),") }
        if !options.isEmpty { out += ", {\n" + options.joined(separator: "\n") + "\n    }" }
        out += ");\n\n    if (!response.ok) {\n      throw new Error(`Request failed: ${response.status} ${response.statusText}`);\n    }\n\n"
        out += "    const data = await response.json();\(readResponse(response, indent: "    "))\n    return data;\n  } catch (error) {\n    console.error(error);\n  }\n}\n\ngetData();\n"
        return out
    }

    static func fetchThen(_ r: WDAPIRequest, response: WDJSONValue?) -> String {
        let p = parts(r)
        var out = "fetch(\(literal(p.url))"
        var options: [String] = []
        if r.method != "GET" { options.append("  method: \(WDJSON.escape(r.method)),") }
        if !p.headers.isEmpty { options.append("  headers: {\n\(headerLines(p.headers, indent: "    "))\n  },") }
        if let b = p.body { options.append("  body: \(bodyExpression(r, body: b, indent: "  ")),") }
        if !options.isEmpty { out += ", {\n" + options.joined(separator: "\n") + "\n}" }
        out += ")\n  .then((response) => {\n    if (!response.ok) throw new Error(`Request failed: ${response.status}`);\n    return response.json();\n  })\n  .then((data) => {\n    console.log(data);\(readResponse(response, indent: "    "))\n  })\n  .catch((error) => console.error(error));\n"
        return out
    }

    static func curl(_ r: WDAPIRequest, variables: [WDAPIVariable]) -> String {
        func shell(_ s: String) -> String {
            // {{NAME}} reads an environment variable of the same name, so secrets stay out of the command.
            var parts: [String] = []
            var rest = s[...]
            while let open = rest.range(of: "{{"), let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) {
                let literalPart = String(rest[..<open.lowerBound])
                if !literalPart.isEmpty { parts.append("'" + literalPart.replacingOccurrences(of: "'", with: "'\\''") + "'") }
                let name = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
                parts.append("\"$" + name.replacingOccurrences(of: "[^A-Za-z0-9_]", with: "_", options: .regularExpression) + "\"")
                rest = rest[close.upperBound...]
            }
            if !rest.isEmpty || parts.isEmpty { parts.append("'" + String(rest).replacingOccurrences(of: "'", with: "'\\''") + "'") }
            return parts.joined()
        }
        var lines = ["curl -sS -X \(r.method) \(shell(r.url))"]
        for h in r.headers where h.enabled && !h.key.wdTrimmed.isEmpty {
            let sensitive = WDAPIModel.sensitiveHeaders.contains(h.key.lowercased()) && !h.value.contains("{{")
            lines.append("-H \(shell("\(h.key.wdTrimmed): \(sensitive ? "{{API_KEY}}" : h.value)"))")
        }
        switch r.authKind {
        case "bearer" where !r.authSecret.isEmpty: lines.append("-H \(shell("Authorization: Bearer " + (r.authSecret.contains("{{") ? r.authSecret : "{{API_TOKEN}}")))")
        case "basic": lines.append("-u \(shell("{{API_USER}}:{{API_PASSWORD}}"))")
        case "apikey" where !r.authName.isEmpty: lines.append("-H \(shell("\(r.authName): " + (r.authSecret.contains("{{") ? r.authSecret : "{{API_KEY}}")))")
        default: break
        }
        if !["GET", "HEAD"].contains(r.method), r.bodyKind != "none", !r.body.wdTrimmed.isEmpty {
            if r.bodyKind == "json" { lines.append("-H 'Content-Type: application/json'") }
            lines.append(r.bodyKind == "form" ? r.body.split(whereSeparator: \.isNewline).map { "--data-urlencode \(shell(String($0)))" }.joined(separator: " \\\n  ") : "-d \(shell(r.body))")
        }
        return lines.joined(separator: " \\\n  ")
    }
}

/// Splits `key=value` at the first equals sign.
func wdSplitPair(_ line: Substring) -> (String, String)? {
    let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    return (String(parts[0]), String(parts[1]))
}
