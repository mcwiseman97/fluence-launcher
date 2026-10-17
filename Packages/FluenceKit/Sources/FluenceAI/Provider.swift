import Foundation

public enum ChatRole: String, Codable, Sendable { case system, user, assistant }

/// A picture sent along with a message (a screenshot, for models that can see).
public struct ChatImage: Codable, Hashable, Sendable {
    /// "image/jpeg" or "image/png".
    public var mediaType: String
    public var data: Data
    public init(mediaType: String, data: Data) {
        self.mediaType = mediaType
        self.data = data
    }
}

/// One message sent to a model.
public struct ChatTurn: Codable, Hashable, Sendable {
    public var role: ChatRole
    public var content: String
    /// Pictures attached to this message. Only user messages carry them.
    public var images: [ChatImage]?
    public init(role: ChatRole, content: String, images: [ChatImage]? = nil) {
        self.role = role
        self.content = content
        self.images = images
    }
}

/// The wire format a provider speaks.
public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    /// api.anthropic.com Messages API.
    case anthropic
    /// OpenAI's Chat Completions API, which OpenAI, Ollama, LM Studio and many others implement.
    case openAICompatible
}

/// A place to send chats. It holds no secret: an API key lives in the Keychain, keyed by `id`.
public struct ProviderConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: ProviderKind
    public var baseURL: String
    /// The model used when a chat doesn't pick one.
    public var model: String
    /// A server on this Mac (Ollama, LM Studio): no key needed.
    public var isLocal: Bool

    public init(id: String, name: String, kind: ProviderKind, baseURL: String, model: String = "", isLocal: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
        self.isLocal = isLocal
    }

    public static let anthropic = ProviderConfig(id: "anthropic", name: "Anthropic", kind: .anthropic,
                                                 baseURL: "https://api.anthropic.com", model: "claude-sonnet-5-5")
    public static let openAI = ProviderConfig(id: "openai", name: "OpenAI", kind: .openAICompatible,
                                              baseURL: "https://api.openai.com/v1", model: "gpt-4o-mini")
    /// Google's OpenAI-compatible endpoint for Gemini.
    public static let gemini = ProviderConfig(id: "gemini", name: "Google Gemini", kind: .openAICompatible,
                                              baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash")
    public static let ollama = ProviderConfig(id: "ollama", name: "Ollama (local)", kind: .openAICompatible,
                                              baseURL: "http://localhost:11434/v1", model: "", isLocal: true)
    public static let lmStudio = ProviderConfig(id: "lmstudio", name: "LM Studio (local)", kind: .openAICompatible,
                                                baseURL: "http://localhost:1234/v1", model: "", isLocal: true)
    public static let custom = ProviderConfig(id: "custom", name: "Custom (OpenAI-compatible)", kind: .openAICompatible,
                                              baseURL: "https://", model: "")

    public static let presets: [ProviderConfig] = [.anthropic, .openAI, .gemini, .ollama, .lmStudio, .custom]
}

public enum AIError: LocalizedError, Equatable, Sendable {
    case missingKey(provider: String)
    case badAddress(String)
    case noModel
    case http(status: Int, message: String)
    case unreachable(String)
    case stream(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let provider): "No API key for \(provider). Add one in Settings → Ask AI."
        case .badAddress(let address): "“\(address)” isn't a valid server address."
        case .noModel: "Choose a model first (Settings → Ask AI)."
        case .http(let status, let message):
            switch status {
            case 401, 403: "The provider rejected the API key (\(status)). \(message)"
            case 404: "The provider doesn't know this model or address (404). \(message)"
            case 429: "Rate limited or out of quota (429). \(message)"
            default: "The provider returned an error (\(status)). \(message)"
            }
        case .unreachable(let detail): "Couldn't reach the server. \(detail)"
        case .stream(let message): message
        }
    }
}

/// Keeps what is sent to a model within a budget, newest messages first.
public enum ConversationTrimmer {
    public static func trim(_ turns: [ChatTurn], maxCharacters: Int = 60_000, maxMessages: Int = 60) -> [ChatTurn] {
        var kept: [ChatTurn] = []
        var total = 0
        for turn in turns.reversed() {
            if kept.count >= maxMessages { break }
            total += turn.content.count
            if total > maxCharacters, !kept.isEmpty { break }
            kept.append(turn)
        }
        var result = Array(kept.reversed())
        // Providers expect the first message to come from the user.
        while let first = result.first, first.role != .user { result.removeFirst() }
        return result
    }
}
