import FluenceAI
import FluenceData
import SwiftData
import SwiftUI

/// One Ask AI conversation: transcript, composer, model choice and a title that can be renamed.
struct ChatView: View {
    let launch: ChatLaunch
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @Query private var messages: [ChatMessage]
    @Query private var conversations: [ChatConversation]
    @State private var session: ChatSession?
    @State private var draft = ""
    @State private var titleDraft = ""
    @State private var didStart = false
    @State private var settings = AISettings.shared
    private enum Field { case composer, title }
    @FocusState private var focus: Field?
    private let conversationID: UUID

    init(launch: ChatLaunch = ChatLaunch(), dismiss: @escaping () -> Void) {
        self.launch = launch
        self.dismiss = dismiss
        let id = launch.conversationID ?? UUID()
        conversationID = id
        _messages = Query(filter: #Predicate<ChatMessage> { $0.conversationID == id }, sort: \.createdAt)
        _conversations = Query(filter: #Predicate<ChatConversation> { $0.id == id })
    }

    private var conversation: ChatConversation? { conversations.first }
    private var provider: ProviderConfig {
        conversation.flatMap { settings.provider(id: $0.providerID) } ?? settings.resolvedDefault
    }
    private var modelName: String {
        if let model = conversation?.model, !model.isEmpty { return model }
        return provider.model.isEmpty ? "auto" : provider.model
    }
    private var generating: Bool { session?.isGenerating ?? false }

    var body: some View {
        VStack(spacing: 12) {
            header
            transcript
            if !settings.isUsable(provider) { notConfigured }
            composer
            footer
        }
        .toolbar(.hidden)
        .onAppear {
            let chat = session ?? ChatSession(conversationID: conversationID, context: context)
            session = chat
            titleDraft = conversation?.title ?? "New Chat"
            // The field is not in the hierarchy yet while the screen slides in, so ask again once it is.
            let first: Field = launch.rename ? .title : .composer
            focus = first
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                focus = first
            }
            if !didStart, let prompt = launch.prompt, messages.isEmpty {
                didStart = true
                chat.send(prompt)
            }
        }
        .onDisappear { session?.stop() }
        .onChange(of: navigation.focusRequest) { focus = .composer }
        .onChange(of: navigation.hasOverlay) { _, open in if !open { focus = .composer } }
        .onChange(of: conversation?.title) { _, title in if focus != .title { titleDraft = title ?? "New Chat" } }
        .background {
            Group {
                Button("Stop") { session?.stop() }.keyboardShortcut(".", modifiers: .command)
                Button("Rename") { focus = .title }.keyboardShortcut("r", modifiers: .command)
                Button("New Chat", action: newChat).keyboardShortcut("n", modifiers: .command)
                Button("History") { navigation.path.append(.tool("ask-ai-history")) }.keyboardShortcut("y", modifiers: .command)
                Button("Copy Reply", action: copyLastReply).keyboardShortcut("c", modifiers: [.command, .shift])
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 10) {
            BackButton()
            TextField("Chat title", text: $titleDraft)
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .focused($focus, equals: .title)
                .onSubmit {
                    if conversation != nil { session?.rename(to: titleDraft) }
                    focus = .composer
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityIdentifier("chat-title")

            modelMenu
            iconButton("clock.arrow.circlepath", "Chat history", id: "chat-history") {
                navigation.path.append(.tool("ask-ai-history"))
            }
            iconButton("square.and.pencil", "New chat", id: "chat-new", action: newChat)
        }
    }

    private var modelMenu: some View {
        Menu {
            ForEach(settings.providers.filter { settings.isUsable($0) }) { candidate in
                Menu(candidate.name) {
                    let models = settings.discoveredModels[candidate.id] ?? [candidate.model].filter { !$0.isEmpty }
                    ForEach(models, id: \.self) { model in
                        Button(model) { choose(candidate, model) }
                    }
                    Button("Refresh model list") { Task { await settings.discoverModels(for: candidate) } }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                Text(provider.name.replacingOccurrences(of: " (local)", with: "") + " · " + modelName)
                    .lineLimit(1)
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .frame(height: 48)
            .frame(maxWidth: 230)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Model")
        .accessibilityValue(provider.name + " " + modelName)
        .accessibilityIdentifier("chat-model")
    }

    private func iconButton(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        bubble(message, index: index)
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            .onChange(of: messages.last?.content) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: messages.count) { proxy.scrollTo("end", anchor: .bottom) }
            .frame(maxWidth: .infinity)
            .overlay {
                if messages.isEmpty {
                    ContentUnavailableView("Ask Anything", systemImage: "sparkles",
                                           description: Text("Chats are saved on this Mac. ⌘Y shows earlier ones."))
                }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage, index: Int) -> some View {
        let isUser = message.role == "user"
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            if !message.content.isEmpty || message.errorText == nil {
                Text(Self.markdown(message.content.isEmpty ? "…" : message.content))
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background {
                        if isUser {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.tint.opacity(0.22))
                        }
                    }
                    .accessibilityLabel(message.content)
                    .accessibilityIdentifier("msg:\(message.role):\(index)")
            }
            if let error = message.errorText {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout).textSelection(.enabled)
                        .accessibilityIdentifier("chat-error")
                    Button("Retry") { session?.generate() }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("chat-retry")
                }
                .padding(.horizontal, 14)
            }
            if !isUser, !generating, !message.content.isEmpty {
                Button {
                    copyToPasteboard(message.content)
                    navigation.show("Copied reply")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .accessibilityIdentifier("copy-reply:\(index)")
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    private var notConfigured: some View {
        HStack(spacing: 10) {
            Image(systemName: "key").foregroundStyle(.secondary)
            Text("\(provider.name) needs an API key.").font(.callout)
            Spacer()
            Button("Open Settings") {
                openWindow(id: SettingsView.windowID)
                AppDelegate.bringToFront()
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("chat-open-settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityIdentifier("chat-not-configured")
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("Message", text: $draft)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focus, equals: .composer)
                .onSubmit(send)
                .accessibilityIdentifier("chat-input")
            if generating {
                Button { session?.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                    .accessibilityIdentifier("chat-stop")
            } else {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.plain)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("chat-send")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var footer: some View {
        Group {
            if let notice = navigation.notice {
                Text(notice).lineLimit(2).accessibilityIdentifier("notice")
            } else {
                HStack(spacing: 16) {
                    Label("Send", systemImage: "return")
                    Label("Stop", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "."))
                    Label("Rename", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "R"))
                    Label("History", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "Y"))
                }
            }
        }
        .hintBar(hideable: navigation.notice == nil)
    }

    // MARK: Actions

    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        draft = ""
        session?.send(text)
        titleDraft = conversation?.title ?? titleDraft
    }

    private func newChat() {
        session?.stop()
        if !navigation.path.isEmpty { navigation.path.removeLast() }
        navigation.path.append(.chat(ChatLaunch()))
    }

    private func choose(_ provider: ProviderConfig, _ model: String) {
        if conversation == nil {
            // Nothing sent yet: remember the choice by creating the chat when the first message goes out.
            settings.defaultProviderID = provider.id
            if let index = settings.providers.firstIndex(where: { $0.id == provider.id }) { settings.providers[index].model = model }
        } else {
            session?.setModel(provider: provider, model: model)
        }
    }

    private func copyLastReply() {
        guard let reply = messages.last(where: { $0.role == "assistant" && !$0.content.isEmpty }) else { return }
        copyToPasteboard(reply.content)
        navigation.show("Copied reply")
    }

    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

// MARK: - History

/// Earlier chats: search by title or content, reopen, rename (⌘R) or delete (⌘⌫).
struct ChatHistoryScreen: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.modelContext) private var context
    @Query(sort: \ChatConversation.updatedAt, order: .reverse) private var conversations: [ChatConversation]
    @State private var selectedID: String?

    var body: some View {
        ItemListScreen(
            prompt: "Search chats, or type a question to ask",
            empty: "No chats yet",
            footer: [
                AnyView(Label("Rename", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "R"))),
                AnyView(Label("Delete", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "⌫"))),
            ],
            leading: "\(conversations.count) saved",
            onSelect: { selectedID = $0 }
        ) { query in
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            var rows: [ToolItem] = []
            rows.append(ToolItem(
                id: "new", title: needle.isEmpty ? "New Chat" : "Ask AI: \(needle)",
                subtitle: needle.isEmpty ? "Start a blank conversation" : "Start a new chat with this question",
                icon: .symbol("square.and.pencil")
            ) {
                navigation.path.append(.chat(ChatLaunch(prompt: needle.isEmpty ? nil : needle)))
            })
            for chat in matches(needle) {
                rows.append(ToolItem(
                    id: "chat:" + chat.id.uuidString, title: chat.title,
                    subtitle: chat.updatedAt.formatted(.relative(presentation: .named)) + (chat.model.isEmpty ? "" : " · " + chat.model),
                    icon: .symbol("bubble.left.and.text.bubble.right")
                ) {
                    navigation.path.append(.chat(ChatLaunch(conversationID: chat.id)))
                })
            }
            return rows
        }
        .background {
            Group {
                Button("Rename") { rename() }.keyboardShortcut("r", modifiers: .command)
                Button("Delete") { askToDelete() }.keyboardShortcut(.delete, modifiers: .command)
            }
            .opacity(0).accessibilityHidden(true)
        }
    }

    private func matches(_ needle: String) -> [ChatConversation] {
        guard !needle.isEmpty else { return conversations }
        let inMessages = (try? context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.content.localizedStandardContains(needle) })))?
            .map(\.conversationID) ?? []
        let ids = Set(inMessages)
        return conversations.filter { $0.title.localizedCaseInsensitiveContains(needle) || ids.contains($0.id) }
    }

    private var selectedChat: ChatConversation? {
        guard let id = selectedID, id.hasPrefix("chat:"), let uuid = UUID(uuidString: String(id.dropFirst(5))) else { return nil }
        return conversations.first { $0.id == uuid }
    }

    private func rename() {
        guard let chat = selectedChat else { return }
        navigation.path.append(.chat(ChatLaunch(conversationID: chat.id, rename: true)))
    }

    private func askToDelete() {
        guard let chat = selectedChat else { return }
        navigation.confirmation = PendingConfirmation(
            title: "Delete this chat?", message: "“\(chat.title)” and its messages will be removed from this Mac.",
            confirmTitle: "Delete", action: { ChatStore.delete(chat, in: context) }
        )
    }
}
