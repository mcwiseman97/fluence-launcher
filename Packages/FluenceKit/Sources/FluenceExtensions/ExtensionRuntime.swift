import Foundation
import JavaScriptCore

/// The native capabilities an extension is allowed to reach. Nothing else from
/// the host process is visible inside the JavaScript virtual machine.
public struct ExtensionHost: Sendable {
    public var readClipboard: @Sendable () -> String?
    public var writeClipboard: @Sendable (String) -> Void
    public var log: @Sendable (ExtensionLogEntry) -> Void
    /// The permissions the user has left switched on for an extension. Nil means all it asked for.
    public var grants: @Sendable (String) -> Set<ExtensionPermission>?
    /// Where extensions keep their data. Nil keeps it in memory only (tests).
    public var storageDirectory: URL?
    /// The session `fetch` uses.
    public var urlSession: URLSession

    public init(
        readClipboard: @escaping @Sendable () -> String?,
        writeClipboard: @escaping @Sendable (String) -> Void,
        log: @escaping @Sendable (ExtensionLogEntry) -> Void,
        grants: @escaping @Sendable (String) -> Set<ExtensionPermission>? = { _ in nil },
        storageDirectory: URL? = nil,
        urlSession: URLSession = .shared
    ) {
        self.readClipboard = readClipboard
        self.writeClipboard = writeClipboard
        self.log = log
        self.grants = grants
        self.storageDirectory = storageDirectory
        self.urlSession = urlSession
    }
}

/// Settles an async result exactly once.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}

/// One extension running in its own `JSVirtualMachine`, so its heap and globals
/// are never shared with another extension. All JavaScript runs on a private
/// serial queue, off the main thread.
final class ExtensionRuntime: @unchecked Sendable {
    let manifest: ExtensionManifest
    /// What the extension may actually use: what it asked for, narrowed by the user's switches.
    let permissions: Set<ExtensionPermission>

    private let queue: DispatchQueue
    private let host: ExtensionHost
    private let storage: ExtensionStorage
    // Only touched on `queue`.
    private var context: JSContext?
    private var lastException: String?

    static let responseTimeout: TimeInterval = 15
    static let maxResponseBytes = 1_000_000

    init(manifest: ExtensionManifest, host: ExtensionHost) {
        self.manifest = manifest
        self.host = host
        let granted = host.grants(manifest.id)
        permissions = granted.map { manifest.requestedPermissions.intersection($0) } ?? manifest.requestedPermissions
        storage = ExtensionStorage(extensionID: manifest.id, directory: host.storageDirectory)
        queue = DispatchQueue(label: "fluence.extension.\(manifest.id)", qos: .userInitiated)
    }

    func clearStorage() { storage.clear() }

    func load(source: String, sourceURL: URL? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result { try self.evaluate(source: source, sourceURL: sourceURL) }) }
        }
    }

    /// Calls the script's `run(query, command)`. `run` may return the response directly or a Promise for it.
    func run(query: String, command: String) async throws -> ExtensionResponse {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { self.call(query: query, command: command, continuation: continuation) }
        }
    }

    private func evaluate(source: String, sourceURL: URL?) throws {
        guard let context = JSContext(virtualMachine: JSVirtualMachine()) else {
            throw ExtensionError.javaScriptException("Could not create a JavaScript context.")
        }
        context.name = manifest.id
        context.exceptionHandler = { [weak self] _, exception in
            self?.lastException = exception?.toString() ?? "Unknown error"
        }
        installHostAPI(in: context)

        lastException = nil
        context.evaluateScript(source, withSourceURL: sourceURL)
        if let message = lastException { throw ExtensionError.javaScriptException(message) }

        guard let run = context.objectForKeyedSubscript("run"), !run.isUndefined, run.isObject else {
            throw ExtensionError.missingRunFunction
        }
        self.context = context
    }

    private func call(query: String, command: String, continuation: CheckedContinuation<ExtensionResponse, Error>) {
        guard let context, let run = context.objectForKeyedSubscript("run") else {
            continuation.resume(throwing: ExtensionError.missingRunFunction)
            return
        }
        lastException = nil
        let result = run.call(withArguments: [query, command])
        if let message = lastException {
            continuation.resume(throwing: ExtensionError.javaScriptException(message))
            return
        }
        guard let result else {
            continuation.resume(throwing: ExtensionError.invalidResponse("run(query) must return a JSON-serializable object."))
            return
        }

        // A Promise (from an async function or fetch) is waited for; anything else is the answer.
        if result.isObject, let then = result.objectForKeyedSubscript("then"), then.isObject {
            let once = Once()
            let resolve: @convention(block) (JSValue) -> Void = { [weak self] value in
                guard let self, once.claim() else { return }
                continuation.resume(with: Result { try self.decode(value) })
            }
            let reject: @convention(block) (JSValue) -> Void = { error in
                guard once.claim() else { return }
                let message = error.objectForKeyedSubscript("message")?.toString() ?? error.toString() ?? "The promise was rejected."
                continuation.resume(throwing: ExtensionError.javaScriptException(message))
            }
            result.invokeMethod("then", withArguments: [
                JSValue(object: resolve, in: context) as Any, JSValue(object: reject, in: context) as Any,
            ])
            queue.asyncAfter(deadline: .now() + Self.responseTimeout) {
                if once.claim() { continuation.resume(throwing: ExtensionError.timedOut) }
            }
        } else {
            continuation.resume(with: Result { try decode(result) })
        }
    }

    /// Round-trips through JSON so only plain data crosses back into Swift.
    private func decode(_ value: JSValue) throws -> ExtensionResponse {
        guard let context,
              let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [value]),
              json.isString,
              let data = json.toString()?.data(using: .utf8)
        else {
            throw ExtensionError.invalidResponse("run(query) must return a JSON-serializable object.")
        }
        do {
            return try JSONDecoder().decode(ExtensionResponse.self, from: data)
        } catch {
            throw ExtensionError.invalidResponse(String(describing: error))
        }
    }

    // MARK: Host API

    /// The only bridges into native code: `console`, `clipboard`, `storage` and `fetch`.
    /// Each is gated by a permission; without it the call throws an Error that says which one is missing.
    private func installHostAPI(in context: JSContext) {
        let host = host
        let extensionID = manifest.id
        let permissions = permissions
        let storage = storage
        let requested = manifest.requestedPermissions

        func throwMissing(_ permission: ExtensionPermission) {
            let declared = requested.contains(permission)
            let message = declared
                ? "The “\(permission.rawValue)” permission is switched off for this extension (Settings → Extensions)."
                : "This extension needs the “\(permission.rawValue)” permission. Add it to “permissions” in manifest.json."
            JSContext.current()?.exception = JSValue(newErrorFromMessage: message, in: JSContext.current())
        }

        let console = JSValue(newObjectIn: context)
        for level in [ExtensionLogEntry.Level.log, .warn, .error] {
            let log: @convention(block) () -> Void = {
                let message = (JSContext.currentArguments() ?? [])
                    .map { ($0 as? JSValue)?.toString() ?? "" }
                    .joined(separator: " ")
                host.log(ExtensionLogEntry(extensionID: extensionID, level: level, message: message))
            }
            console?.setObject(log, forKeyedSubscript: level.rawValue as NSString)
        }
        context.setObject(console, forKeyedSubscript: "console" as NSString)

        let clipboard = JSValue(newObjectIn: context)
        let readText: @convention(block) () -> String? = {
            guard permissions.contains(.clipboardRead) else { throwMissing(.clipboardRead); return nil }
            return host.readClipboard()
        }
        let writeText: @convention(block) (JSValue) -> Void = { value in
            guard permissions.contains(.clipboardWrite) else { throwMissing(.clipboardWrite); return }
            guard value.isString, let text = value.toString() else { return }
            host.writeClipboard(text)
        }
        clipboard?.setObject(readText, forKeyedSubscript: "readText" as NSString)
        clipboard?.setObject(writeText, forKeyedSubscript: "writeText" as NSString)
        context.setObject(clipboard, forKeyedSubscript: "clipboard" as NSString)

        // storage: values are JSON on disk; the wrapper below parses and stringifies.
        let nativeStorage = JSValue(newObjectIn: context)
        let storageGet: @convention(block) (String) -> String? = { key in
            guard permissions.contains(.storage) else { throwMissing(.storage); return nil }
            return storage.get(key)
        }
        let storageSet: @convention(block) (String, String) -> Void = { key, json in
            guard permissions.contains(.storage) else { throwMissing(.storage); return }
            do { try storage.set(key, json: json) } catch {
                JSContext.current()?.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: JSContext.current())
            }
        }
        let storageRemove: @convention(block) (String) -> Void = { key in
            guard permissions.contains(.storage) else { throwMissing(.storage); return }
            storage.remove(key)
        }
        let storageKeys: @convention(block) () -> [String] = {
            guard permissions.contains(.storage) else { throwMissing(.storage); return [] }
            return storage.keys()
        }
        nativeStorage?.setObject(storageGet, forKeyedSubscript: "get" as NSString)
        nativeStorage?.setObject(storageSet, forKeyedSubscript: "set" as NSString)
        nativeStorage?.setObject(storageRemove, forKeyedSubscript: "remove" as NSString)
        nativeStorage?.setObject(storageKeys, forKeyedSubscript: "keys" as NSString)
        context.setObject(nativeStorage, forKeyedSubscript: "__storage" as NSString)

        // fetch: native does the request and calls back; the wrapper turns that into a Promise.
        let hosts = manifest.hosts
        let session = host.urlSession
        let queue = queue
        let nativeFetch: @convention(block) (String, String, JSValue, JSValue) -> Void = { urlString, optionsJSON, resolve, reject in
            func fail(_ message: String) {
                reject.call(withArguments: [message])
            }
            guard permissions.contains(.network) else {
                fail(requested.contains(.network)
                     ? "The “network” permission is switched off for this extension (Settings → Extensions)."
                     : "This extension needs the “network” permission. Add it to “permissions” in manifest.json.")
                return
            }
            switch ExtensionNetwork.check(urlString, allowedHosts: hosts) {
            case .failure(let problem):
                fail(problem.message)
                return
            case .success(let url):
                var request = URLRequest(url: url, timeoutInterval: 10)
                let options = (try? JSONSerialization.jsonObject(with: Data(optionsJSON.utf8))) as? [String: Any] ?? [:]
                request.httpMethod = (options["method"] as? String)?.uppercased() ?? "GET"
                for (name, value) in options["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
                if let body = options["body"] as? String { request.httpBody = Data(body.utf8) }
                let task = session.dataTask(with: request) { data, response, error in
                    queue.async {
                        if let error { fail(error.localizedDescription); return }
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        let body = String(decoding: (data ?? Data()).prefix(Self.maxResponseBytes), as: UTF8.self)
                        resolve.call(withArguments: [status, body])
                    }
                }
                task.resume()
            }
        }
        context.setObject(nativeFetch, forKeyedSubscript: "__fetch" as NSString)

        context.evaluateScript("""
        (function (global) {
          var nativeStorage = global.__storage, nativeFetch = global.__fetch;
          delete global.__storage; delete global.__fetch;
          global.storage = {
            get: function (key) { var raw = nativeStorage.get(String(key)); return raw == null ? undefined : JSON.parse(raw); },
            set: function (key, value) { nativeStorage.set(String(key), JSON.stringify(value === undefined ? null : value)); },
            remove: function (key) { nativeStorage.remove(String(key)); },
            keys: function () { return nativeStorage.keys(); }
          };
          global.fetch = function (url, options) {
            return new Promise(function (resolve, reject) {
              nativeFetch(String(url), options ? JSON.stringify(options) : "{}", function (status, body) {
                resolve({
                  status: status, ok: status >= 200 && status < 300,
                  text: function () { return Promise.resolve(body); },
                  json: function () { try { return Promise.resolve(JSON.parse(body)); } catch (e) { return Promise.reject(e); } }
                });
              }, function (message) { reject(new Error(message)); });
            });
          };
        })(this);
        """)
    }
}

/// Which web addresses an extension's `fetch` may reach.
enum ExtensionNetwork {
    struct Problem: Error { let message: String }

    static func check(_ urlString: String, allowedHosts: [String]?) -> Result<URL, Problem> {
        guard let url = URL(string: urlString), let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else {
            return .failure(Problem(message: "“\(urlString)” isn't a valid address."))
        }
        let local = host == "localhost" || host == "127.0.0.1" || host == "::1"
        // https only, apart from this Mac itself, which extension developers use for testing.
        guard scheme == "https" || (scheme == "http" && local) else {
            return .failure(Problem(message: "Extensions can only use https addresses."))
        }
        if let allowedHosts, !allowedHosts.isEmpty {
            let allowed = allowedHosts.map { $0.lowercased() }
            guard allowed.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
                return .failure(Problem(message: "manifest.json doesn't list \(host) under “hosts”."))
            }
        }
        return .success(url)
    }
}
