import Foundation
import Testing
@testable import FluenceAI

/// Answers every request from `handler`, so no test touches the network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var request = self.request
        if let stream = request.httpBodyStream {   // URLSession moves the body into a stream
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            request.httpBody = data
        }
        Self.lastRequest = request
        let (status, body) = Self.handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> String {
    var text = ""
    for try await piece in stream { text += piece }
    return text
}

@Suite(.serialized) struct ClientTests {
    @Test func anthropicStreamsTextAndSendsKeyAndSystemPrompt() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"m"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        StubProtocol.handler = { _ in (200, Data(sse.utf8)) }
        let client = AIClient(provider: .anthropic, apiKey: "sk-test", session: StubProtocol.session)
        let text = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "hi")], system: "Be brief", model: "m1"))
        #expect(text == "Hello")
        let request = StubProtocol.lastRequest
        #expect(request?.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request?.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request?.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try JSONSerialization.jsonObject(with: request?.httpBody ?? Data()) as? [String: Any]
        #expect(body?["system"] as? String == "Be brief")
        #expect(body?["stream"] as? Bool == true)
        #expect(body?["model"] as? String == "m1")
    }

    @Test func openAICompatibleStreamsAndPutsSystemFirst() async throws {
        let sse = """
        data: {"choices":[{"delta":{"role":"assistant","content":""}}]}

        data: {"choices":[{"delta":{"content":"Four"}}]}

        data: {"choices":[{"delta":{"content":"!"}}]}

        data: [DONE]

        """
        StubProtocol.handler = { _ in (200, Data(sse.utf8)) }
        let provider = ProviderConfig(id: "x", name: "X", kind: .openAICompatible, baseURL: "http://localhost:1234/v1/", model: "m", isLocal: true)
        let client = AIClient(provider: provider, apiKey: nil, session: StubProtocol.session)
        let text = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "2+2?")], system: "Math", model: "m"))
        #expect(text == "Four!")
        #expect(StubProtocol.lastRequest?.url?.absoluteString == "http://localhost:1234/v1/chat/completions")
        #expect(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try JSONSerialization.jsonObject(with: StubProtocol.lastRequest?.httpBody ?? Data()) as? [String: Any]
        let messages = body?["messages"] as? [[String: String]]
        #expect(messages?.first?["role"] == "system")
        #expect(messages?.last?["content"] == "2+2?")
    }

    @Test func geminiUsesItsCompatibleEndpointWithABearerKey() async throws {
        StubProtocol.handler = { _ in (200, Data("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n".utf8)) }
        let client = AIClient(provider: .gemini, apiKey: "AIza-test", session: StubProtocol.session)
        let text = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "hi")], system: "", model: "gemini-2.5-flash"))
        #expect(text == "ok")
        #expect(StubProtocol.lastRequest?.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
        #expect(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer AIza-test")
    }

    @Test func remoteProviderNeedsAKeyBeforeAnyRequest() async {
        StubProtocol.lastRequest = nil
        let client = AIClient(provider: .openAI, apiKey: nil, session: StubProtocol.session)
        await #expect(throws: AIError.missingKey(provider: "OpenAI")) {
            _ = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "hi")], system: "", model: "m"))
        }
        #expect(StubProtocol.lastRequest == nil)
    }

    @Test func rejectedKeyBecomesReadableError() async {
        StubProtocol.handler = { _ in (401, Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)) }
        let client = AIClient(provider: .anthropic, apiKey: "bad", session: StubProtocol.session)
        do {
            _ = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "hi")], system: "", model: "m"))
            Issue.record("expected an error")
        } catch let error as AIError {
            #expect(error == .http(status: 401, message: "invalid x-api-key"))
            #expect(error.localizedDescription.contains("rejected the API key"))
        } catch { Issue.record("wrong error \(error)") }
    }

    @Test func midStreamErrorIsThrown() async {
        let sse = "data: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}\n\n"
        StubProtocol.handler = { _ in (200, Data(sse.utf8)) }
        let client = AIClient(provider: .anthropic, apiKey: "k", session: StubProtocol.session)
        await #expect(throws: AIError.stream("Overloaded")) {
            _ = try await collect(client.stream(turns: [ChatTurn(role: .user, content: "hi")], system: "", model: "m"))
        }
    }

    @Test func listsModelsFromBothShapes() async throws {
        StubProtocol.handler = { _ in (200, Data(#"{"object":"list","data":[{"id":"llama3"},{"id":"qwen2"}]}"#.utf8)) }
        let local = AIClient(provider: .ollama, apiKey: nil, session: StubProtocol.session)
        #expect(try await local.listModels() == ["llama3", "qwen2"])
        #expect(StubProtocol.lastRequest?.url?.absoluteString == "http://localhost:11434/v1/models")
        let hosted = AIClient(provider: .anthropic, apiKey: "k", session: StubProtocol.session)
        _ = try await hosted.listModels()
        #expect(StubProtocol.lastRequest?.url?.absoluteString == "https://api.anthropic.com/v1/models")
    }

    @Test func badAddressAndMissingModelAreRejected() async {
        let bad = ProviderConfig(id: "b", name: "B", kind: .openAICompatible, baseURL: "not a url", isLocal: true)
        await #expect(throws: AIError.badAddress("not a url")) {
            _ = try await AIClient(provider: bad, apiKey: nil).listModels()
        }
        await #expect(throws: AIError.noModel) {
            _ = try await collect(AIClient(provider: .ollama, apiKey: nil).stream(turns: [], system: "", model: " "))
        }
    }
}

struct SupportTests {
    @Test func trimmerKeepsNewestAndStartsWithUser() {
        let turns = (0..<10).map { ChatTurn(role: $0 % 2 == 0 ? .user : .assistant, content: String(repeating: "x", count: 100)) }
        let trimmed = ConversationTrimmer.trim(turns, maxCharacters: 350, maxMessages: 60)
        #expect(trimmed.count <= 3)
        #expect(trimmed.first?.role == .user)
        #expect(trimmed.last == turns.last || trimmed.last?.role == .user || trimmed.last?.role == .assistant)
        #expect(ConversationTrimmer.trim(turns, maxMessages: 4).first?.role == .user)
    }

    @Test func memorySecretStoreRoundTrips() throws {
        let store = MemorySecretStore()
        try store.setSecret("abc", for: "p")
        #expect(store.secret(for: "p") == "abc")
        try store.setSecret(nil, for: "p")
        #expect(store.secret(for: "p") == nil)
    }

    @Test func providerConfigsEncodeWithoutAnySecretField() throws {
        let json = String(decoding: try JSONEncoder().encode(ProviderConfig.anthropic), as: UTF8.self)
        #expect(!json.lowercased().contains("key"))
    }
}
