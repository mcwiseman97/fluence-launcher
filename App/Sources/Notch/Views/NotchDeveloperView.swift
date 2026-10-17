import SwiftUI
@preconcurrency import Translation

/// Developer tools: Git repositories, Bitbucket pull requests, translation, an AI coding helper, and Bluetooth.
struct NotchDeveloperView: View {
    enum Tool: String, CaseIterable, Identifiable {
        case usage, git, bitbucket, translate, ai
        var id: String { rawValue }
        var title: String {
            switch self {
            case .usage: String(localized: "AI Usage")
            case .git: "Git"
            case .bitbucket: "Bitbucket"
            case .translate: String(localized: "Translate")
            case .ai: String(localized: "AI Code")
            }
        }
        var symbol: String {
            switch self {
            case .usage: "gauge.with.dots.needle.67percent"
            case .git: "arrow.triangle.branch"
            case .bitbucket: "shippingbox.fill"
            case .translate: "character.bubble.fill"
            case .ai: "sparkles"
            }
        }
    }

    @AppStorage("notchDeveloperTool") private var tool = Tool.usage
    private let bluetooth = BluetoothPower.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(Tool.allCases) { option in
                    NotchPillButton(title: option.title, symbol: option.symbol, tint: .mint, prominent: tool == option, identifier: "notch-dev-" + option.rawValue) {
                        withAnimation(FluenceMotion.swap) { tool = option }
                    }
                }
                Spacer()
                if bluetooth.isAvailable {
                    let on = bluetooth.isOn ?? false
                    NotchPillButton(title: String(localized: "Bluetooth"), symbol: on ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash",
                                    tint: .blue, prominent: on, identifier: "notch-toggle-bluetooth") { bluetooth.set(!on) }
                        .accessibilityValue(on ? String(localized: "On") : String(localized: "Off"))
                }
            }
            Group {
                switch tool {
                case .usage: NotchAIUsagePanel()
                case .git: NotchGitPanel()
                case .bitbucket: NotchBitbucketPanel()
                case .translate: NotchTranslatePanel()
                case .ai: NotchAICodePanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { bluetooth.refresh() }
    }
}

// MARK: - Git

private struct NotchGitPanel: View {
    private let git = GitMonitor.shared

    var body: some View {
        NotchCard() {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    NotchHeading("Repositories")
                    Spacer()
                    NotchIconButton(symbol: "arrow.clockwise", label: String(localized: "Refresh"), size: 22, identifier: "notch-git-refresh") { git.refresh() }
                    NotchIconButton(symbol: "plus", label: String(localized: "Add Repository"), size: 22, identifier: "notch-git-add", action: addRepository)
                }
                if git.statuses.isEmpty {
                    Text(NotchPreferences.shared.data.gitRepositories.isEmpty ? "Add a local repository with +." : "Reading repositories…")
                        .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(git.statuses) { status in row(status) }
                        }
                    }
                    .scrollIndicators(.never)
                }
                if let message = git.message { Text(message).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1) }
            }
        }
        .onAppear { git.refresh() }
    }

    private func row(_ status: GitRepositoryStatus) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 13, weight: .semibold)).foregroundStyle(.mint)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(status.name).font(.system(size: 12.5, weight: .semibold))
                    Text(status.branch).font(.system(size: 11, design: .monospaced)).foregroundStyle(.mint).lineLimit(1)
                    if status.ahead > 0 { Label("\(status.ahead)", systemImage: "arrow.up").font(.system(size: 10)).foregroundStyle(.green) }
                    if status.behind > 0 { Label("\(status.behind)", systemImage: "arrow.down").font(.system(size: 10)).foregroundStyle(.orange) }
                    if status.changed + status.untracked > 0 {
                        Text("\(status.changed + status.untracked) changed").font(.system(size: 10)).foregroundStyle(.yellow)
                    }
                }
                Text(status.problem ?? (status.lastCommit.isEmpty ? "" : "\(status.lastCommit) · \(status.lastCommitAge)"))
                    .font(.system(size: 10.5)).foregroundStyle(status.problem == nil ? Color.primary.opacity(0.5) : Color.orange).lineLimit(1)
            }
            Spacer(minLength: 4)
            if git.busy.contains(status.path) { ProgressView().controlSize(.mini) }
            Menu {
                Button(String(localized: "Fetch")) { git.fetch(status.path) }
                Button(String(localized: "Pull (fast-forward only)")) { git.pull(status.path) }
                Divider()
                Button(String(localized: "Open in Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: status.path)) }
                Button(String(localized: "Open in Terminal")) {
                    if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                        NSWorkspace.shared.open([URL(fileURLWithPath: status.path)], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                Divider()
                Button(String(localized: "Remove from List"), role: .destructive) { git.remove(status.path) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 14))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(String(localized: "Actions for \(status.name)"))
            .accessibilityIdentifier("notch-git-actions-" + status.name)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
        .accessibilityIdentifier("notch-git-" + status.name)
    }

    private func addRepository() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose a folder that holds a Git repository.")
        NotchController.shared.holdCount += 1
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { git.add(url) }
        NotchController.shared.holdCount -= 1
    }
}

// MARK: - Bitbucket

private struct NotchBitbucketPanel: View {
    private let client = BitbucketClient.shared

    var body: some View {
        NotchCard() {
            if !client.isConfigured {
                NotchEmptyState(symbol: "shippingbox", title: "Connect Bitbucket",
                                message: "Add your workspace, username and an API token in Settings › Fluence Notch. The token is kept in your Keychain.",
                                actionTitle: String(localized: "Open Settings")) {
                    NotchController.shared.collapse()
                    SettingsNavigator.shared.request = "notch"
                    AppDelegate.shared?.openSettings()
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NotchHeading("Pull Requests")
                        Spacer()
                        if client.loading { ProgressView().controlSize(.mini) }
                        NotchIconButton(symbol: "arrow.clockwise", label: String(localized: "Refresh"), size: 22, identifier: "notch-bitbucket-refresh") { client.refresh() }
                    }
                    if let problem = client.problem {
                        Text(problem).font(.system(size: 11)).foregroundStyle(.orange)
                    }
                    if client.pullRequests.isEmpty, !client.loading, client.problem == nil {
                        Text("No open pull requests for you.").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(client.pullRequests) { pr in
                                Button { if let url = pr.url { NSWorkspace.shared.open(url); NotchController.shared.collapse() } } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: pr.isReviewRequest ? "eye.fill" : "arrow.triangle.pull").font(.system(size: 12))
                                            .foregroundStyle(pr.isReviewRequest ? .orange : .blue)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(pr.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                            Text("\(pr.repository) · \(pr.author)\(pr.updated.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? "")")
                                                .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.5)).lineLimit(1)
                                        }
                                        Spacer()
                                        if pr.comments > 0 { Label("\(pr.comments)", systemImage: "bubble.left").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.5)) }
                                    }
                                    .padding(.horizontal, 6).frame(height: 36).contentShape(Rectangle())
                                }
                                .buttonStyle(NotchRowStyle())
                                .accessibilityIdentifier("notch-pr-" + pr.id)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
                .onAppear { if client.pullRequests.isEmpty { client.refresh() } }
            }
        }
    }
}

// MARK: - Translate

private struct NotchTranslatePanel: View {
    private let prefs = NotchPreferences.shared
    @State private var source = ""
    @State private var result = ""
    @State private var languages: [Locale.Language] = []
    @State private var configuration: TranslationSession.Configuration?
    @State private var problem: String?
    @State private var working = false

    private var target: Locale.Language {
        let saved = prefs.data.translationTarget
        if !saved.isEmpty { return Locale.Language(identifier: saved) }
        return Locale.current.language.languageCode?.identifier == "en" ? Locale.Language(identifier: "es") : Locale.Language(identifier: "en")
    }

    var body: some View {
        HStack(spacing: 10) {
            NotchCard() {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NotchHeading("Text")
                        Spacer()
                        Button(String(localized: "Paste")) { source = NSPasteboard.general.string(forType: .string) ?? source }
                            .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.mint)
                            .accessibilityIdentifier("notch-translate-paste")
                    }
                    TextEditor(text: $source)
                        .font(.system(size: 12.5)).scrollContentBackground(.hidden)
                        .accessibilityLabel(String(localized: "Text to translate"))
                        .accessibilityIdentifier("notch-translate-source")
                    HStack {
                        Picker("", selection: Binding(get: { target.minimalIdentifier }, set: { prefs.data.translationTarget = $0 })) {
                            ForEach(languages.isEmpty ? [target] : languages, id: \.minimalIdentifier) { language in
                                Text(Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier).tag(language.minimalIdentifier)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).controlSize(.small).frame(maxWidth: 150)
                        .accessibilityIdentifier("notch-translate-target")
                        Spacer()
                        NotchPillButton(title: String(localized: "Translate"), symbol: "arrow.right", tint: .mint, prominent: true, identifier: "notch-translate-go") {
                            translate()
                        }
                        .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            NotchCard(tint: .mint) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NotchHeading("Translation")
                        Spacer()
                        if working { ProgressView().controlSize(.mini) }
                        if !result.isEmpty {
                            Button(String(localized: "Copy")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(result, forType: .string)
                            }
                            .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.mint)
                        }
                    }
                    ScrollView {
                        Text(result.isEmpty ? (problem ?? String(localized: "Translated on this Mac with Apple Translation.")) : result)
                            .font(.system(size: 12.5)).foregroundStyle(result.isEmpty ? Color.primary.opacity(0.45) : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            .accessibilityIdentifier("notch-translate-result")
                    }
                }
            }
        }
        .translationTask(configuration) { session in
            do {
                let response = try await session.translate(source)
                result = response.targetText
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            working = false
        }
        .task {
            languages = await Self.supportedLanguages()
                .sorted { (Locale.current.localizedString(forIdentifier: $0.minimalIdentifier) ?? "") < (Locale.current.localizedString(forIdentifier: $1.minimalIdentifier) ?? "") }
        }
    }

    nonisolated private static func supportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    private func translate() {
        working = true
        result = ""
        if configuration?.target == target {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: nil, target: target)
        }
    }
}

// MARK: - AI coding

private struct NotchAICodePanel: View {
    private let assistant = NotchCodeAssistant.shared
    private let ai = NotchController.shared.services.ai
    @State private var request = ""
    @State private var code = ""
    @State private var mode = NotchCodeAssistant.Mode.explain

    var body: some View {
        HStack(spacing: 10) {
            NotchCard() {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(NotchCodeAssistant.Mode.allCases) { option in
                            Button(option.title) { mode = option }
                                .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 7).frame(height: 20)
                                .background(Capsule().fill(mode == option ? Color.mint.opacity(0.3) : Color.primary.opacity(0.06)))
                                .accessibilityIdentifier("notch-ai-mode-" + option.rawValue)
                        }
                        Text("Beta").font(.system(size: 8.5, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.25))).foregroundStyle(.orange)
                    }
                    NotchTextField(prompt: mode == .write ? String(localized: "Describe the code you need") : String(localized: "Question (optional)"),
                                   text: $request, identifier: "notch-ai-request") { ask() }
                    ZStack(alignment: .topLeading) {
                        if code.isEmpty {
                            Text("Paste code here, or use the clipboard.").font(.system(size: 11, design: .monospaced)).foregroundStyle(.primary.opacity(0.3))
                                .padding(.leading, 5).allowsHitTesting(false)
                        }
                        TextEditor(text: $code).font(.system(size: 11, design: .monospaced)).scrollContentBackground(.hidden)
                            .accessibilityLabel(String(localized: "Code"))
                            .accessibilityIdentifier("notch-ai-code")
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                    HStack {
                        Button(String(localized: "Use Clipboard")) { code = NSPasteboard.general.string(forType: .string) ?? code }
                            .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.mint)
                        Spacer()
                        if assistant.running {
                            NotchPillButton(title: String(localized: "Stop"), symbol: "stop.fill", tint: .primary, identifier: "notch-ai-stop") { assistant.stop() }
                        } else {
                            NotchPillButton(title: String(localized: "Ask"), symbol: "sparkles", tint: .mint, prominent: true, identifier: "notch-ai-ask") { ask() }
                                .disabled(!ai.notchAIReady)
                        }
                    }
                }
            }
            NotchCard(tint: .mint) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        NotchHeading(LocalizedStringKey(ai.notchAIName))
                        Spacer()
                        if !assistant.answer.isEmpty {
                            Button(String(localized: "Copy Code")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(assistant.codeInAnswer, forType: .string)
                            }
                            .buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.mint)
                            .accessibilityIdentifier("notch-ai-copy")
                        }
                    }
                    ScrollView {
                        Text(display).font(.system(size: 11.5, design: assistant.answer.contains("```") ? .monospaced : .default))
                            .foregroundStyle(assistant.answer.isEmpty ? Color.primary.opacity(0.45) : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            .accessibilityIdentifier("notch-ai-answer")
                    }
                }
            }
        }
    }

    private var display: String {
        if let problem = assistant.problem { return problem }
        if !assistant.answer.isEmpty { return assistant.answer }
        if !ai.notchAIReady { return String(localized: "Set up a provider in Settings › Ask AI to use this.") }
        return assistant.running ? String(localized: "Thinking…") : String(localized: "Answers stream in here.")
    }

    private func ask() { assistant.ask(request, code: code, mode: mode) }
}
