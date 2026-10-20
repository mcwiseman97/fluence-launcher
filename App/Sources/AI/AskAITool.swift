import FluenceAI
import FluenceData
import SwiftData
import SwiftUI

extension LauncherTool {
    @MainActor static let askAI = LauncherTool(
        id: "ask-ai", title: "Ask AI", summary: "Chat with Claude, ChatGPT or a model running on your Mac",
        symbol: "sparkles", tint: .purple,
        keywords: ["ai", "chat", "assistant", "llm", "claude", "chatgpt", "gpt", "ollama", "ask"],
        screen: { dismiss in AnyView(ChatView(dismiss: dismiss)) },
        options: { AnyView(AskAIOptions()) }
    )

    @MainActor static let askAIHistory = LauncherTool(
        id: "ask-ai-history", title: "AI Chat History", summary: "Reopen, search, rename or delete earlier AI chats",
        symbol: "clock.arrow.circlepath", tint: .purple,
        keywords: ["chat history", "ai history", "old chats", "previous chats", "conversations"],
        screen: { dismiss in AnyView(ChatHistoryScreen(dismiss: dismiss)) }
    )
}

/// Settings → Ask AI: which providers to use, their keys and models, and the chat history.
struct AskAIOptions: View {
    @State private var settings = AISettings.shared
    @Environment(\.modelContext) private var context
    @Query private var chats: [ChatConversation]
    @State private var selectedID = ProviderConfig.anthropic.id
    @State private var keyDraft = ""
    @State private var status: String?
    @State private var statusIsError = false
    @State private var checking = false
    @State private var confirmClear = false
    @AppStorage(AISettings.fallbackKey) private var fallbackEnabled = true

    private var selected: ProviderConfig { settings.provider(id: selectedID) ?? .anthropic }
    private var selectedIndex: Int? { settings.providers.firstIndex { $0.id == selectedID } }

    var body: some View {
        Section {
            Picker("New chats use", selection: $settings.defaultProviderID) {
                Text("Automatic (\(settings.resolvedDefault.name))").tag("")
                ForEach(settings.providers) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("ai-default-provider")
            Toggle("Offer “Ask AI” when nothing else matches", isOn: $fallbackEnabled)
                .accessibilityIdentifier("ai-fallback")
        } header: { Text("Default") } footer: {
            Text("Automatic picks the first provider that has an API key, otherwise Ollama on this Mac.")
        }

        Section {
            Picker("Provider", selection: $selectedID) {
                ForEach(settings.providers) { Text($0.name).tag($0.id) }
            }
            .accessibilityIdentifier("ai-provider")
            if let index = selectedIndex {
                TextField("Server address", text: $settings.providers[index].baseURL)
                    .accessibilityIdentifier("ai-base-url")
                HStack {
                    TextField("Model", text: $settings.providers[index].model, prompt: Text(selected.isLocal ? "First installed model" : "Model name"))
                        .accessibilityIdentifier("ai-model")
                    if let models = settings.discoveredModels[selectedID], !models.isEmpty {
                        Menu("Choose") {
                            ForEach(models, id: \.self) { model in
                                Button(model) { settings.providers[index].model = model }
                            }
                        }
                        .fixedSize()
                        .accessibilityIdentifier("ai-model-menu")
                    }
                }
                keyRow
                HStack {
                    if let status {
                        Text(status).foregroundStyle(statusIsError ? .red : .secondary).lineLimit(3)
                            .accessibilityIdentifier("ai-status")
                    }
                    Spacer()
                    Button(checking ? "Checking…" : "Discover Models") { Task { await discover() } }
                        .disabled(checking)
                        .accessibilityIdentifier("ai-discover")
                }
            }
        } header: { Text("Providers") } footer: {
            Text("API keys are stored in your macOS Keychain, never in files. Local servers (Ollama, LM Studio) need no key; Custom works with any OpenAI-compatible address.")
        }

        Section {
            TextEditor(text: $settings.systemPrompt)
                .font(.body)
                .frame(minHeight: 70)
                .accessibilityIdentifier("ai-system-prompt")
            Button("Restore Default Prompt") { settings.systemPrompt = AISettings.defaultSystemPrompt }
                .disabled(settings.systemPrompt == AISettings.defaultSystemPrompt)
        } header: { Text("System Prompt") } footer: {
            Text("Sent at the start of every chat.")
        }

        Section {
            LabeledContent("Saved chats") { Text("\(chats.count)").accessibilityIdentifier("ai-chat-count") }
            Button("Clear All Chat History…", role: .destructive) { confirmClear = true }
                .disabled(chats.isEmpty)
                .accessibilityIdentifier("ai-clear")
                .confirmationDialog("Delete all \(chats.count) chats?", isPresented: $confirmClear) {
                    Button("Delete All Chats", role: .destructive) { ChatStore.deleteAll(in: context) }
                        .keyboardShortcut(.defaultAction)
                } message: { Text("This can't be undone.") }
        } header: { Text("History") } footer: {
            Text("Chats are saved on this Mac and are ready for iCloud sync when that is switched on.")
        }
    }

    @ViewBuilder
    private var keyRow: some View {
        if settings.hasKey(selected) {
            LabeledContent("API key") {
                HStack {
                    Label("Saved in Keychain", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                        .accessibilityIdentifier("ai-key-saved")
                    Button("Remove") { saveKey(nil) }.accessibilityIdentifier("ai-key-remove")
                }
            }
        } else {
            HStack {
                SecureField("API key", text: $keyDraft, prompt: Text(selected.isLocal ? "Optional for local servers" : "Paste your key"))
                    .accessibilityIdentifier("ai-key")
                Button("Save Key") { saveKey(keyDraft) }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("ai-key-save")
            }
        }
    }

    private func saveKey(_ key: String?) {
        do {
            try settings.setKey(key, for: selected)
            keyDraft = ""
            status = key == nil ? "Key removed." : "Key saved to the Keychain."
            statusIsError = false
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }

    private func discover() async {
        checking = true
        status = nil
        let error = await settings.discoverModels(for: selected)
        checking = false
        if let error {
            status = error
            statusIsError = true
        } else {
            status = "Found \(settings.discoveredModels[selected.id]?.count ?? 0) models."
            statusIsError = false
            if selected.model.isEmpty, let first = settings.discoveredModels[selected.id]?.first, let index = selectedIndex {
                settings.providers[index].model = first
            }
        }
    }
}
