import FluenceAI
import FluenceData
import SwiftData
import SwiftUI

extension BuiltInDockWidgets {
    /// Quick access to Ask AI from the Dock bar: start a chat, or pick up an earlier one.
    static let askAI = DockWidget(
        id: "ask-ai", title: "Ask AI", symbol: "sparkles",
        tile: { AnyView(AskAITile()) },
        detail: { AnyView(AskAIPopup()) },
        detailSize: CGSize(width: 440, height: 580),
        inline: { AnyView(AskAIInline()) },
        inlineWidth: 190
    )
}

// MARK: Tile

private struct AskAITile: View {
    @Query private var chats: [ChatConversation]
    @State private var settings = AISettings.shared

    var body: some View {
        DockTileLabel(symbol: "sparkles", value: "Ask AI",
                      caption: chats.isEmpty ? "new chat" : "\(chats.count) chat\(chats.count == 1 ? "" : "s")",
                      iconSize: 14)
    }
}

/// While the popup is open the tile widens to show the latest chat.
private struct AskAIInline: View {
    @Query(sort: \ChatConversation.updatedAt, order: .reverse) private var chats: [ChatConversation]

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles").font(.system(size: 20, weight: .medium))
            VStack(alignment: .leading, spacing: 1) {
                Text("Ask AI").font(.system(size: 13, weight: .semibold))
                Text(chats.first?.title ?? "Start a chat")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }
}

// MARK: Popup

/// Home (a question box and recent chats) and the conversation, in one popup.
private struct AskAIPopup: View {
    @Environment(\.modelContext) private var context
    @State private var openChat: UUID?
    @State private var pendingPrompt: String?

    var body: some View {
        Group {
            if let id = openChat {
                AskAIConversation(conversationID: id, prompt: pendingPrompt, close: { openChat = nil; pendingPrompt = nil })
                    .id(id)
            } else {
                AskAIHome(start: { text in
                    pendingPrompt = text
                    openChat = UUID()
                }, resume: { openChat = $0 })
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AskAIHome: View {
    let start: (String) -> Void
    let resume: (UUID) -> Void

    @Environment(\.modelContext) private var context
    @Query(sort: \ChatConversation.updatedAt, order: .reverse) private var chats: [ChatConversation]
    @State private var settings = AISettings.shared
    @State private var draft = ""
    @State private var search = ""
    @State private var deleting: ChatConversation?
    @FocusState private var focused: Bool

    private var visible: [ChatConversation] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return Array(chats.prefix(40)) }
        let ids = Set((try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.content.localizedStandardContains(needle) })))?
            .map(\.conversationID) ?? [])
        return chats.filter { $0.title.localizedCaseInsensitiveContains(needle) || ids.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Ask AI", systemImage: "sparkles").font(.headline)

            HStack(spacing: 8) {
                TextField("Ask anything…", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(send)
                    .accessibilityIdentifier("dock-ai-input")
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("dock-ai-send")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if !settings.isUsable(settings.resolvedDefault) {
                NotConfiguredBanner(provider: settings.resolvedDefault)
            }

            HStack {
                Text("Recent chats").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if !chats.isEmpty {
                    TextField("Search", text: $search)
                        .textFieldStyle(.plain)
                        .font(.caption)
                        .frame(width: 120)
                        .accessibilityIdentifier("dock-ai-search")
                }
            }

            if let chat = deleting {
                HStack {
                    Text("Delete “\(chat.title)”?").font(.callout).lineLimit(1)
                    Spacer()
                    Button("Cancel") { deleting = nil }.buttonStyle(.bordered).controlSize(.small)
                    Button("Delete", role: .destructive) {
                        ChatStore.delete(chat, in: context)
                        deleting = nil
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityIdentifier("dock-ai-confirm-delete")
                }
                .padding(10)
                .background(.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if visible.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.title)
                    Text(chats.isEmpty ? "No chats yet" : "No chats match").font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(visible) { chat in
                            Button { resume(chat.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "bubble.left").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(chat.title).lineLimit(1)
                                        Text(chat.updatedAt.formatted(.relative(presentation: .named)) + (chat.model.isEmpty ? "" : " · " + chat.model))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .contentShape(.rect)
                            }
                            .buttonStyle(DockRowButtonStyle())
                            .contextMenu {
                                Button("Delete…", role: .destructive) { deleting = chat }
                            }
                            .accessibilityIdentifier("dock-ai-chat-" + chat.id.uuidString)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .task {
            // The popup is still becoming key when this appears; ask for focus again once it is.
            focused = true
            try? await Task.sleep(for: .milliseconds(150))
            focused = true
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        start(text)
    }
}

private struct NotConfiguredBanner: View {
    let provider: ProviderConfig

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key").foregroundStyle(.secondary)
            Text("\(provider.name) needs an API key.").font(.callout)
            Spacer()
            Button("Settings") { AppDelegate.shared?.openSettings() }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("dock-ai-not-configured")
    }
}

private struct AskAIConversation: View {
    let conversationID: UUID
    let prompt: String?
    let close: () -> Void

    @Environment(\.modelContext) private var context
    @Query private var messages: [ChatMessage]
    @Query private var conversations: [ChatConversation]
    @State private var session: ChatSession?
    @State private var draft = ""
    @State private var started = false
    @FocusState private var focused: Bool

    init(conversationID: UUID, prompt: String?, close: @escaping () -> Void) {
        self.conversationID = conversationID
        self.prompt = prompt
        self.close = close
        _messages = Query(filter: #Predicate<ChatMessage> { $0.conversationID == conversationID }, sort: \.createdAt)
        _conversations = Query(filter: #Predicate<ChatConversation> { $0.id == conversationID })
    }

    private var conversation: ChatConversation? { conversations.first }
    private var generating: Bool { session?.isGenerating ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: close) { Image(systemName: "chevron.left").font(.body.weight(.semibold)) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back to chats")
                    .accessibilityIdentifier("dock-ai-back")
                Text(conversation?.title ?? "New chat").font(.headline).lineLimit(1)
                Spacer()
                if let model = conversation?.model, !model.isEmpty {
                    Text(model).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            bubble(message, index: index)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: messages.last?.content) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: messages.count) { proxy.scrollTo("end", anchor: .bottom) }
            }

            HStack(spacing: 8) {
                TextField("Message", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(send)
                    .accessibilityIdentifier("dock-ai-message")
                if generating {
                    Button { session?.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop")
                        .accessibilityIdentifier("dock-ai-stop")
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel("Send")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .onAppear {
            let chat = session ?? ChatSession(conversationID: conversationID, context: context)
            session = chat
            Task {
                focused = true
                try? await Task.sleep(for: .milliseconds(150))
                focused = true
            }
            if !started, let prompt, messages.isEmpty {
                started = true
                chat.send(prompt)
            }
        }
        .onDisappear { session?.stop() }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage, index: Int) -> some View {
        let isUser = message.role == "user"
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            if !message.content.isEmpty || message.errorText == nil {
                Text(ChatView.markdown(message.content.isEmpty ? "…" : message.content))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background {
                        if isUser { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.tint.opacity(0.25)) }
                    }
                    .accessibilityLabel(message.content)
                    .accessibilityIdentifier("dock-ai-msg:\(message.role):\(index)")
            }
            if let error = message.errorText {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout)
                    Button("Retry") { session?.generate() }.buttonStyle(.bordered).controlSize(.small)
                }
                .padding(.horizontal, 12)
                .accessibilityIdentifier("dock-ai-error")
            }
            if !isUser, !generating, !message.content.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.content, forType: .string)
                } label: { Label("Copy", systemImage: "doc.on.doc").font(.caption) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        session?.send(text)
    }
}

/// A flat row that highlights under the pointer.
struct DockRowButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.09 : 0)),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onHover { hovering = $0 }
    }
}
