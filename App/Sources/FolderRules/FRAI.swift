import FluenceAI
import FluenceFiles
import Foundation
import FoundationModels
import ImageIO

// The AI ladder: the cheapest backend that is sure enough wins. On this Mac first (Apple's on-device model, or a local
// vision model served by Ollama or LM Studio); a cloud model only when the folder allows it and the local answer is
// below the rule's confidence floor. Every backend answers in one fixed shape, and its answer is cleaned before use.

@Generable
struct FRAppleTitle {
    @Guide(description: "3 to 8 plain words in sentence case naming what the file is, with no date, no extension and no words like 'photo of'")
    var title: String
    @Guide(description: "One plain sentence describing the file")
    var summary: String
    @Guide(description: "The date the content itself is about, written like Nov 27, 2026, or an empty string when there is none")
    var contentDate: String
    @Guide(description: "How sure you are, from 0 to 1", .range(0...1))
    var confidence: Double
}

/// For a picture the model looks at: it describes the scene first and titles that, which names the main subject far
/// more reliably than asking for a title straight away.
@Generable
struct FRApplePicture {
    @Guide(description: "One detailed sentence saying what the picture mainly shows: the main subject, its colors, setting and what stands out")
    var scene: String
    @Guide(description: "A title of 4 to 8 words for that sentence: the main subject plus its most distinctive detail")
    var title: String
    @Guide(description: "The date the picture is about, written like Nov 27, 2026, or an empty string when none is clearly shown")
    var contentDate: String
    @Guide(description: "How sure you are, from 0 to 1", .range(0...1))
    var confidence: Double
}

@Generable
struct FRAppleAnswer {
    var answer: Bool
    @Guide(description: "How sure you are, from 0 to 1", .range(0...1))
    var confidence: Double
}

@Generable
struct FRAppleCategory {
    @Guide(description: "The number of the category that fits best, or -1 when none fits", .range(-1...40))
    var index: Int
    @Guide(description: "How sure you are, from 0 to 1", .range(0...1))
    var confidence: Double
}

/// The settings the ladder reads, gathered on the main actor once per batch.
struct FRAISettings: Sendable {
    var localVisionModel: String
    var ollamaBase: String
    var cloud: AIClient?
    var cloudModel: String
    var cloudCapReached: Bool
    var neverSend: [String]

    static let localVisionModelKey = "folderRulesLocalVisionModel"
    static let cloudProviderKey = "folderRulesCloudProvider"
    static let cloudDailyCapKey = "folderRulesCloudDailyCap"
    static let neverSendKey = "folderRulesNeverSend"
    static let defaultVisionModel = "qwen2.5vl:7b"

    /// `cloud` is false for folders that stay on this Mac: then the saved API keys are never even looked up.
    @MainActor static func current(cloudCallsToday: Int, cloud: Bool) -> FRAISettings {
        let d = UserDefaults.standard
        let ai = AISettings.shared
        let chosen = d.string(forKey: cloudProviderKey) ?? ""
        let hosted = cloud ? ai.providers.filter { !$0.isLocal && ai.hasKey($0) && !$0.model.isEmpty } : []
        let provider = hosted.first { $0.id == chosen } ?? hosted.first { $0.id == ai.defaultProviderID } ?? hosted.first
        let cap = d.object(forKey: cloudDailyCapKey) as? Int ?? 200
        let ollama = ai.provider(id: ProviderConfig.ollama.id)?.baseURL ?? ProviderConfig.ollama.baseURL
        return FRAISettings(localVisionModel: d.string(forKey: localVisionModelKey) ?? "",
                            ollamaBase: ollama, cloud: provider.map { ai.client(for: $0) }, cloudModel: provider?.model ?? "",
                            cloudCapReached: cloudCallsToday >= cap, neverSend: d.stringArray(forKey: neverSendKey) ?? [])
    }

    /// Whether this file may go to a cloud model at all.
    func cloudAllowed(for facts: FRFacts, policy: FRAIPolicy) -> Bool {
        guard policy != .localOnly, cloud != nil, !cloudCapReached else { return false }
        if facts.tags.contains(where: { $0.caseInsensitiveCompare("Private") == .orderedSame }) { return false }
        let p = FRPaths.standard(facts.path)
        return !neverSend.contains { !$0.isEmpty && FRPaths.isUnder(p, FRPaths.standard($0)) }
    }
}

/// One AI call's outcome, with whether it went to the cloud.
struct FRAIResult<T: Sendable>: Sendable {
    var value: T
    var cloud: Bool
}

enum FRAI {
    static var appleAvailable: Bool { SystemLanguageModel.default.isAvailable }
    /// Whether Apple's on-device model can look at a picture itself, not only at words read out of it.
    static var appleSees: Bool { appleAvailable && SystemLanguageModel.default.capabilities.contains(.vision) }

    /// The picture a model should look at: photos, screenshots, and PDFs with no text of their own.
    static func picture(of facts: FRFacts) -> Data? {
        // A video with little said in it is named from what it shows.
        let quietVideo = facts.kind == .video && (facts.content?.text.split(whereSeparator: \.isWhitespace).count ?? 0) < 12
        let isPicture = facts.kind == .image || facts.kind == .screenshot || quietVideo || (facts.kind == .pdf && (facts.content?.text.isEmpty ?? true))
        return isPicture ? facts.content?.preview : nil
    }

    static func cgImage(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    // MARK: Titles

    /// A recording with no words, no title and no picture gives a model nothing to go on, so it would only invent a name.
    static func hasSomethingToName(_ facts: FRFacts) -> Bool {
        guard facts.kind == .audio || facts.kind == .video else { return true }
        let c = facts.content
        return !(c?.text.isEmpty ?? true) || !(c?.title?.isEmpty ?? true) || c?.preview != nil
    }

    static func describe(_ facts: FRFacts, policy: FRAIPolicy, floor: Double, settings: FRAISettings) async -> FRAIResult<FRInsight>? {
        guard hasSomethingToName(facts) else { return nil }
        guard var result = await ladderDescribe(facts, policy: policy, floor: floor, settings: settings) else { return nil }
        // Models often lowercase real names; put back the capitals the file itself uses (Lisbon, iCloud, FRStore). Not
        // for pictures: stray words around a photo must not leak into its name.
        if facts.kind == .image || facts.kind == .screenshot {
            result.value.title = FRPrompt.preferReceipt(result.value.title, text: facts.content?.text ?? "")
            return result
        }
        let source = [facts.content?.title ?? "", facts.content?.text ?? ""].joined(separator: "\n")
        result.value.title = FRNames.restoreCasing(result.value.title, from: source)
        return result
    }

    private static func ladderDescribe(_ facts: FRFacts, policy: FRAIPolicy, floor: Double, settings: FRAISettings) async -> FRAIResult<FRInsight>? {
        let cloudOK = settings.cloudAllowed(for: facts, policy: policy)
        if policy == .cloudFirst, cloudOK, let i = await cloudDescribe(facts, settings) { return FRAIResult(value: i, cloud: true) }
        var best = await localDescribe(facts, settings)
        if (best?.confidence ?? 0) < floor, policy == .localThenCloud, cloudOK, let i = await cloudDescribe(facts, settings) {
            if i.confidence >= (best?.confidence ?? 0) { return FRAIResult(value: i, cloud: true) }
        }
        if best == nil { best = FRPrompt.basicInsight(facts) }
        return best.map { FRAIResult(value: $0, cloud: false) }
    }

    static func localDescribe(_ facts: FRFacts, _ settings: FRAISettings) async -> FRInsight? {
        if let preview = picture(of: facts) {
            if !settings.localVisionModel.isEmpty,
               let text = await chat(client: localClient(settings), model: settings.localVisionModel, prompt: FRPrompt.describePicture(json: true),
                                     image: preview, timeout: 90, system: FRPrompt.pictureInstructions),
               let i = FRPrompt.insight(from: text, source: .localModel) { return i }
            if appleSees, let image = cgImage(preview), let i = await applePicture(image) { return i }
        }
        guard appleAvailable else { return nil }
        let session = LanguageModelSession(instructions: FRPrompt.instructions)
        let reply = try? await withTimeout(25) {
            try await session.respond(to: FRPrompt.describe(facts, json: false), generating: FRAppleTitle.self,
                                      options: GenerationOptions(temperature: 0.2)).content
        }
        guard let reply else { return nil }
        // Without having seen the picture (only Vision's labels and any text), certainty is capped.
        let cap = facts.kind == .image || facts.kind == .screenshot ? 0.5 : 1.0
        return FRPrompt.insight(title: reply.title, summary: reply.summary, date: reply.contentDate, confidence: min(reply.confidence, cap), source: .apple)
    }

    /// Apple's on-device model looking at the picture itself.
    static func applePicture(_ image: CGImage) async -> FRInsight? {
        let session = LanguageModelSession(instructions: FRPrompt.pictureInstructions)
        let reply = try? await withTimeout(40) {
            // Greedy: the same picture always gets the same name.
            try await session.respond(generating: FRApplePicture.self, options: GenerationOptions(samplingMode: .greedy)) {
                FRPrompt.describePicture(json: false) + (max(image.width, image.height) <= 300 ? FRPrompt.iconHint : "")
                Attachment(image)
            }.content
        }
        guard let reply else { return nil }
        return FRPrompt.insight(title: reply.title, summary: reply.scene, date: reply.contentDate, confidence: reply.confidence, source: .apple)
    }

    static func cloudDescribe(_ facts: FRFacts, _ settings: FRAISettings) async -> FRInsight? {
        guard let client = settings.cloud else { return nil }
        let seen = picture(of: facts)
        guard let text = await chat(client: client, model: settings.cloudModel,
                                    prompt: seen == nil ? FRPrompt.describe(facts, json: true) : FRPrompt.describePicture(json: true),
                                    image: seen, timeout: 60, system: seen == nil ? FRPrompt.instructions : FRPrompt.pictureInstructions) else { return nil }
        return FRPrompt.insight(from: text, source: .cloud)
    }

    // MARK: Questions

    static func answer(_ condition: FRCondition, _ facts: FRFacts, description: String?, policy: FRAIPolicy, floor: Double,
                       settings: FRAISettings) async -> FRAnswer? {
        let cloudOK = settings.cloudAllowed(for: facts, policy: policy)
        if policy == .cloudFirst, cloudOK, let a = await cloudAnswer(condition, facts, description, settings) { return a }
        let local = await localAnswer(condition, facts, description, settings)
        if (local?.confidence ?? 0) < floor, policy == .localThenCloud, cloudOK, let a = await cloudAnswer(condition, facts, description, settings) {
            return a
        }
        return local
    }

    static func localAnswer(_ condition: FRCondition, _ facts: FRFacts, _ description: String?, _ settings: FRAISettings) async -> FRAnswer? {
        guard appleAvailable else { return nil }
        let session = LanguageModelSession(instructions: FRPrompt.instructions)
        let seen = appleSees ? picture(of: facts).flatMap(cgImage) : nil
        switch condition {
        case .aiSays(let q):
            let prompt = FRPrompt.question(facts, q, description: description, json: false)
            let r = try? await withTimeout(30) {
                try await session.respond(generating: FRAppleAnswer.self, options: GenerationOptions(temperature: 0)) {
                    prompt
                    if let seen { Attachment(seen) }
                }.content
            }
            return r.map { FRAnswer(yes: $0.answer, confidence: min(1, max(0, $0.confidence))) }
        case .aiCategory(let list):
            let prompt = FRPrompt.category(facts, list, description: description, json: false)
            let r = try? await withTimeout(30) {
                try await session.respond(generating: FRAppleCategory.self, options: GenerationOptions(temperature: 0)) {
                    prompt
                    if let seen { Attachment(seen) }
                }.content
            }
            return r.map { FRPrompt.categoryAnswer(index: $0.index, categories: list, confidence: $0.confidence, cloud: false) }
        default:
            return nil
        }
    }

    static func cloudAnswer(_ condition: FRCondition, _ facts: FRFacts, _ description: String?, _ settings: FRAISettings) async -> FRAnswer? {
        guard let client = settings.cloud else { return nil }
        switch condition {
        case .aiSays(let q):
            guard let text = await chat(client: client, model: settings.cloudModel, prompt: FRPrompt.question(facts, q, description: description, json: true),
                                        image: nil, timeout: 45) else { return nil }
            return FRPrompt.answer(from: text, cloud: true)
        case .aiCategory(let list):
            guard let text = await chat(client: client, model: settings.cloudModel, prompt: FRPrompt.category(facts, list, description: description, json: true),
                                        image: nil, timeout: 45) else { return nil }
            return FRPrompt.category(from: text, categories: list, cloud: true)
        default:
            return nil
        }
    }

    // MARK: Plumbing

    static func localClient(_ settings: FRAISettings) -> AIClient {
        var provider = ProviderConfig.ollama
        provider.baseURL = settings.ollamaBase
        return AIClient(provider: provider, apiKey: nil)
    }

    /// Sends one message (with an optional picture) and returns the whole reply, or nil on any failure.
    static func chat(client: AIClient, model: String, prompt: String, image: Data?, timeout: TimeInterval,
                     system: String = FRPrompt.instructions) async -> String? {
        let turn = ChatTurn(role: .user, content: prompt, images: image.map { [ChatImage(mediaType: "image/jpeg", data: $0)] })
        return try? await withTimeout(timeout) {
            var out = ""
            for try await piece in client.stream(turns: [turn], system: system, model: model) {
                out += piece
                if out.count > 4000 { break }
            }
            return out
        }
    }

    /// Asks Ollama to unload the local vision model now instead of keeping it in memory for minutes.
    static func unloadLocalModel(_ settings: FRAISettings) async {
        guard !settings.localVisionModel.isEmpty, let url = ollamaURL(settings.ollamaBase, "api/generate") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": settings.localVisionModel, "keep_alive": 0])
        _ = try? await URLSession.shared.data(for: request)
    }

    /// The native Ollama address for a path, from the OpenAI-style base ("http://localhost:11434/v1").
    static func ollamaURL(_ base: String, _ path: String) -> URL? {
        var b = base.trimmingCharacters(in: .whitespaces)
        if b.hasSuffix("/") { b.removeLast() }
        if b.hasSuffix("/v1") { b.removeLast(3) }
        return URL(string: b + "/" + path)
    }

    struct Timeout: Error {}

    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask { try await Task.sleep(for: .seconds(seconds)); throw Timeout() }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw Timeout() }
            return first
        }
    }
}
