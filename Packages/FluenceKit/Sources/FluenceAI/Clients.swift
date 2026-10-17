import Foundation

/// Talks to one provider. Streams a reply as it is written.
public struct AIClient: Sendable {
    public let provider: ProviderConfig
    private let apiKey: String?
    private let session: URLSession

    public init(provider: ProviderConfig, apiKey: String?, session: URLSession = .shared) {
        self.provider = provider
        self.apiKey = apiKey
        self.session = session
    }

    // MARK: Streaming

    /// Yields pieces of the assistant's reply. `system` may be empty.
    public func stream(turns: [ChatTurn], system: String, model: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeChatRequest(turns: turns, system: system, model: model)
                    let (bytes, response) = try await send(request) { try await session.bytes(for: $0) }
                    try await Self.checkStatus(response, bytes: bytes)
                    for try await line in bytes.lines {
                        if let piece = try SSE.piece(fromLine: line, kind: provider.kind) {
                            if piece == SSE.done { break }
                            continuation.yield(piece)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeChatRequest(turns: [ChatTurn], system: String, model: String) throws -> URLRequest {
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { throw AIError.noModel }
        let trimmedSystem = system.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: [String: Any]
        let path: String
        switch provider.kind {
        case .anthropic:
            path = "v1/messages"
            body = ["model": model, "max_tokens": 4096, "stream": true,
                    "messages": turns.map { ["role": $0.role.rawValue, "content": Self.anthropicContent($0)] }]
            if !trimmedSystem.isEmpty { body["system"] = trimmedSystem }
        case .openAICompatible:
            path = "chat/completions"
            var messages: [[String: Any]] = turns.map { ["role": $0.role.rawValue, "content": Self.openAIContent($0)] }
            if !trimmedSystem.isEmpty { messages.insert(["role": "system", "content": trimmedSystem], at: 0) }
            body = ["model": model, "stream": true, "messages": messages]
        }
        var request = try makeRequest(path: path, method: "POST")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 120
        return request
    }

    /// Plain text, or text plus pictures in each API's own block format. Pictures go first, as providers advise.
    private static func anthropicContent(_ turn: ChatTurn) -> Any {
        guard let images = turn.images, !images.isEmpty else { return turn.content }
        let blocks: [[String: Any]] = images.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
        }
        return blocks + [["type": "text", "text": turn.content]]
    }

    private static func openAIContent(_ turn: ChatTurn) -> Any {
        guard let images = turn.images, !images.isEmpty else { return turn.content }
        let blocks: [[String: Any]] = images.map {
            ["type": "image_url", "image_url": ["url": "data:\($0.mediaType);base64,\($0.data.base64EncodedString())"]]
        }
        return blocks + [["type": "text", "text": turn.content]]
    }

    // MARK: Models

    /// The models the provider offers, for the picker. Throws when the server can't be reached.
    public func listModels() async throws -> [String] {
        let request = try makeRequest(path: provider.kind == .anthropic ? "v1/models" : "models", method: "GET")
        let (data, response) = try await send(request) { try await session.data(for: $0) }
        try Self.checkStatus(response, data: data)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { $0["id"] as? String }.sorted()
    }

    // MARK: Plumbing

    private func makeRequest(path: String, method: String) throws -> URLRequest {
        var base = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/" + path), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host() != nil
        else { throw AIError.badAddress(provider.baseURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch provider.kind {
        case .anthropic:
            guard let key = apiKey, !key.isEmpty else { throw AIError.missingKey(provider: provider.name) }
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openAICompatible:
            if let key = apiKey, !key.isEmpty {
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            } else if !provider.isLocal {
                throw AIError.missingKey(provider: provider.name)
            }
        }
        return request
    }

    private func send<T>(_ request: URLRequest, _ perform: (URLRequest) async throws -> (T, URLResponse)) async throws -> (T, URLResponse) {
        do { return try await perform(request) } catch let error as URLError where error.code != .cancelled {
            let local = provider.isLocal ? " Is \(provider.name.replacingOccurrences(of: " (local)", with: "")) running at \(provider.baseURL)?" : ""
            throw AIError.unreachable(error.localizedDescription + local)
        }
    }

    private static func checkStatus(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        var data = Data()
        for try await byte in bytes { data.append(byte); if data.count > 8_000 { break } }
        throw AIError.http(status: http.statusCode, message: errorMessage(in: data))
    }

    private static func checkStatus(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw AIError.http(status: http.statusCode, message: errorMessage(in: data))
    }

    /// Both APIs wrap failures as {"error": {"message": …}}.
    static func errorMessage(in data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let error = json["error"] as? String { return error }
            if let message = json["message"] as? String { return message }
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }
}

/// Reads server-sent events line by line.
public enum SSE {
    /// Marks the end of the stream.
    static let done = "\u{0}done"

    /// The text carried by one line, nil for lines that carry none (comments, event names, role-only chunks).
    static func piece(fromLine line: String, kind: ProviderKind) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return done }
        guard let data = payload.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        switch kind {
        case .anthropic:
            switch json["type"] as? String {
            case "content_block_delta":
                return (json["delta"] as? [String: Any])?["text"] as? String
            case "message_stop":
                return done
            case "error":
                let message = (json["error"] as? [String: Any])?["message"] as? String ?? "The provider reported an error."
                throw AIError.stream(message)
            default:
                return nil
            }
        case .openAICompatible:
            if let error = json["error"] as? [String: Any] {
                throw AIError.stream(error["message"] as? String ?? "The provider reported an error.")
            }
            guard let choice = (json["choices"] as? [[String: Any]])?.first else { return nil }
            let text = (choice["delta"] as? [String: Any])?["content"] as? String
            return text?.isEmpty == false ? text : nil
        }
    }
}
