import FluenceAI
import Foundation
import Observation

/// Provider choices, the default model and the system prompt. API keys are not kept
/// here: they go straight to the macOS Keychain (see `FluenceAI.KeychainSecretStore`).
@MainActor
@Observable
final class AISettings {
    static let shared = AISettings()

    static let providersKey = "aiProviders"
    static let defaultProviderKey = "aiDefaultProvider"
    static let systemPromptKey = "aiSystemPrompt"
    static let fallbackKey = "aiFallbackRow"
    static let defaultSystemPrompt = "You are a helpful assistant inside a macOS launcher. Answer clearly and concisely."

    @ObservationIgnored let secrets: SecretStore
    private let defaults = UserDefaults.standard

    var providers: [ProviderConfig] {
        didSet { defaults.set(try? JSONEncoder().encode(providers), forKey: Self.providersKey) }
    }
    /// Empty means "automatic": see `resolvedDefault`.
    var defaultProviderID: String {
        didSet { defaults.set(defaultProviderID, forKey: Self.defaultProviderKey) }
    }
    var systemPrompt: String {
        didSet { defaults.set(systemPrompt, forKey: Self.systemPromptKey) }
    }
    /// Models found by "Discover Models", per provider id. Not persisted: servers change.
    private(set) var discoveredModels: [String: [String]] = [:]
    /// Bumped whenever a key is saved or removed so views re-check the Keychain.
    private(set) var keyRevision = 0

    init() {
        // A test copy can use its own Keychain service so it never touches real keys.
        let args = CommandLine.arguments
        let service = args.firstIndex(of: "--keychain-service").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        secrets = service.map { KeychainSecretStore(service: $0) } ?? KeychainSecretStore()

        var saved = (defaults.data(forKey: Self.providersKey).flatMap { try? JSONDecoder().decode([ProviderConfig].self, from: $0) }) ?? []
        for preset in ProviderConfig.presets where !saved.contains(where: { $0.id == preset.id }) { saved.append(preset) }
        providers = saved
        defaultProviderID = defaults.string(forKey: Self.defaultProviderKey) ?? ""
        systemPrompt = defaults.string(forKey: Self.systemPromptKey) ?? Self.defaultSystemPrompt
    }

    func provider(id: String) -> ProviderConfig? { providers.first { $0.id == id } }

    func hasKey(_ provider: ProviderConfig) -> Bool {
        _ = keyRevision
        return secrets.hasSecret(for: provider.id)
    }

    /// A local server needs nothing; a hosted one needs a saved key.
    func isUsable(_ provider: ProviderConfig) -> Bool { provider.isLocal || hasKey(provider) }

    func setKey(_ key: String?, for provider: ProviderConfig) throws {
        try secrets.setSecret(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: provider.id)
        keyRevision += 1
    }

    /// The provider a new chat uses: the one chosen in Settings, else the first hosted
    /// provider that has a key, else local Ollama.
    var resolvedDefault: ProviderConfig {
        if let chosen = provider(id: defaultProviderID) { return chosen }
        if let keyed = providers.first(where: { !$0.isLocal && hasKey($0) }) { return keyed }
        return provider(id: ProviderConfig.ollama.id) ?? .ollama
    }

    func client(for provider: ProviderConfig) -> AIClient {
        AIClient(provider: provider, apiKey: secrets.secret(for: provider.id))
    }

    /// Asks the server which models it has. Returns an error message on failure.
    @discardableResult
    func discoverModels(for provider: ProviderConfig) async -> String? {
        do {
            let models = try await client(for: provider).listModels()
            discoveredModels[provider.id] = models
            return models.isEmpty ? "Connected, but the server lists no models." : nil
        } catch {
            discoveredModels[provider.id] = nil
            return error.localizedDescription
        }
    }

    /// Whether the "Ask AI: …" row is offered when nothing else matches.
    var fallbackEnabled: Bool { defaults.object(forKey: Self.fallbackKey) as? Bool ?? true }
}
