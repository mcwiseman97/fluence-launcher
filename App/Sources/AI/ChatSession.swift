import FluenceAI
import FluenceData
import Foundation
import Observation
import SwiftData

/// Drives one conversation: stores messages, streams the reply into the last one, and stops on request.
@MainActor
@Observable
final class ChatSession {
    let conversationID: UUID
    private let context: ModelContext
    private let settings: AISettings
    private(set) var isGenerating = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(conversationID: UUID, context: ModelContext, settings: AISettings = .shared) {
        self.conversationID = conversationID
        self.context = context
        self.settings = settings
    }

    private func fetchConversation() -> ChatConversation? {
        let id = conversationID
        return (try? context.fetch(FetchDescriptor<ChatConversation>(predicate: #Predicate { $0.id == id })))?.first
    }

    private func fetchMessages() -> [ChatMessage] {
        let id = conversationID
        return (try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.conversationID == id },
                                                                sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Adds the user's message and starts the reply.
    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        let conversation = fetchConversation() ?? {
            let provider = settings.resolvedDefault
            let created = ChatConversation(providerID: provider.id, model: provider.model)
            created.id = conversationID
            context.insert(created)
            return created
        }()
        conversation.adoptTitle(from: trimmed)
        conversation.updatedAt = Date()
        context.insert(ChatMessage(conversationID: conversationID, role: "user", content: trimmed))
        try? context.save()
        generate()
    }

    /// Replies to the conversation as it stands. Also used to retry after an error.
    func generate() {
        guard !isGenerating, let conversation = fetchConversation() else { return }
        // A failed or stopped reply is replaced by the retry.
        var messages = fetchMessages()
        while let last = messages.last, last.role == "assistant", last.errorText != nil || last.content.isEmpty {
            context.delete(last)
            messages.removeLast()
        }
        guard messages.last?.role == "user" else { return }
        let provider = settings.provider(id: conversation.providerID) ?? settings.resolvedDefault
        let system = settings.systemPrompt
        let turns = ConversationTrimmer.trim(messages.map { ChatTurn(role: $0.role == "user" ? .user : .assistant, content: $0.content) })
        let reply = ChatMessage(conversationID: conversationID, role: "assistant", content: "", model: conversation.model)
        context.insert(reply)
        try? context.save()
        isGenerating = true

        task = Task { [weak self] in
            guard let self else { return }
            var model = conversation.model.isEmpty ? provider.model : conversation.model
            let client = settings.client(for: provider)
            do {
                if model.isEmpty {
                    // Local servers have no fixed model name: use the first one they report.
                    model = try await client.listModels().first ?? ""
                    if model.isEmpty { throw AIError.stream("No models are installed on \(provider.name). Pull one first (for Ollama: ollama pull llama3.2).") }
                    conversation.model = model
                }
                reply.model = model
                for try await piece in client.stream(turns: turns, system: system, model: model) {
                    reply.content += piece
                }
                if reply.content.isEmpty { reply.errorText = "The model sent an empty reply." }
            } catch {
                reply.errorText = error.localizedDescription
            }
            conversation.updatedAt = Date()
            try? context.save()
            isGenerating = false
        }
    }

    /// Stops a reply in progress, keeping what has arrived.
    func stop() {
        task?.cancel()
        task = nil
        if isGenerating {
            isGenerating = false
            try? context.save()
        }
    }

    func setModel(provider: ProviderConfig, model: String) {
        guard let conversation = fetchConversation() else { return }
        conversation.providerID = provider.id
        conversation.model = model
        try? context.save()
    }

    func rename(to title: String) {
        guard let conversation = fetchConversation() else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        conversation.title = trimmed
        conversation.hasCustomTitle = true
        try? context.save()
    }
}

/// Where a chat screen starts.
struct ChatLaunch: Hashable {
    /// An existing conversation, or nil for a new one.
    var conversationID: UUID?
    /// Sent as the first message of a new chat.
    var prompt: String?
    /// Opens with the title ready to edit.
    var rename = false
    /// Keeps two "new chat" routes from comparing equal.
    var nonce = UUID()
}

enum ChatStore {
    static func delete(_ conversation: ChatConversation, in context: ModelContext) {
        let id = conversation.id
        if let messages = try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.conversationID == id })) {
            messages.forEach(context.delete)
        }
        context.delete(conversation)
        try? context.save()
    }

    static func deleteAll(in context: ModelContext) {
        try? context.delete(model: ChatMessage.self)
        try? context.delete(model: ChatConversation.self)
        try? context.save()
    }
}
