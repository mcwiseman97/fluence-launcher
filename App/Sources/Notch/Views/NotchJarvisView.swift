import SwiftUI

/// Jarvis with eyes: asks about the screen or window in front, by typing or speaking, and answers with Markdown and
/// formulas as it streams.
struct NotchJarvisView: View {
    private let assistant = NotchScreenAssistant.shared
    @State private var hasPermission = ScreenGrabber.hasPermission
    @State private var mode = NotchScreenAssistant.shared.mode
    @State private var source = NotchScreenAssistant.shared.source
    @State private var includes = NotchScreenAssistant.shared.includesScreen
    @State private var speaks = NotchScreenAssistant.shared.speaksAnswers

    var body: some View {
        HStack(spacing: NotchLayout.gap) {
            lens.frame(width: 214)
            conversation
        }
        .onAppear {
            hasPermission = ScreenGrabber.hasPermission
            mode = assistant.mode
            source = assistant.source
            includes = assistant.includesScreen
            speaks = assistant.speaksAnswers
        }
        .onDisappear { assistant.dropPreview() }
    }

    // MARK: What it looks at

    private var lens: some View {
        NotchCard {
            VStack(alignment: .leading, spacing: 8) {
                NotchHeading("Looking at")
                preview
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                if includes, !hasPermission {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Screen Recording is off for Fluence.").font(.system(size: 10.5)).foregroundStyle(.orange)
                        NotchPillButton(title: String(localized: "Allow…"), symbol: "lock.open.fill", tint: .orange,
                                        identifier: "notch-jarvis-permission") {
                            ScreenGrabber.requestPermission()
                            hasPermission = ScreenGrabber.hasPermission
                        }
                    }
                }
                HStack(spacing: 4) {
                    ForEach(NotchScreenSource.allCases) { option in
                        Button {
                            source = option
                            assistant.source = option
                            assistant.dropPreview()
                        } label: {
                            Text(option.title)
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity).frame(height: 24)
                                .background(Capsule().fill(source == option ? Color.purple.opacity(0.35) : Color.primary.opacity(0.07)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option == .screen ? String(localized: "Look at the screen") : String(localized: "Look at the front window"))
                        .accessibilityIdentifier("notch-jarvis-source-" + option.rawValue)
                        .accessibilityAddTraits(source == option ? .isSelected : [])
                    }
                }
                HStack(spacing: 4) {
                    Menu {
                        ForEach(NotchScreenMode.allCases) { option in
                            Button { mode = option; assistant.mode = option } label: { Label(option.title, systemImage: option.symbol) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.symbol).font(.system(size: 11, weight: .bold))
                            Text(mode.title).font(.system(size: 12, weight: .semibold))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.5)
                        }
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Capsule().fill(Color.purple.opacity(0.18)))
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .help(mode.summary)
                    .accessibilityLabel(String(localized: "Help style: \(mode.title)"))
                    .accessibilityIdentifier("notch-jarvis-mode")
                    NotchIconButton(symbol: includes ? "eye.fill" : "eye.slash", label: includes ? String(localized: "Looking at the screen") : String(localized: "Not looking at the screen"),
                                    size: 28, tint: includes ? .purple : .primary, identifier: "notch-jarvis-include") {
                        includes.toggle()
                        assistant.includesScreen = includes
                        if !includes { assistant.dropPreview() }
                    }
                    .accessibilityValue(includes ? String(localized: "On") : String(localized: "Off"))
                    NotchIconButton(symbol: "camera.viewfinder", label: String(localized: "Preview what will be sent"), size: 28,
                                    identifier: "notch-jarvis-preview") {
                        hasPermission = ScreenGrabber.hasPermission
                        assistant.preview()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        // Pictures sit in an overlay so filling the cell never changes the cell's own size.
        Color.primary.opacity(0.08)
            .overlay {
                if let shot = assistant.shot {
                    Image(nsImage: shot.preview).resizable().scaledToFill()
                } else if assistant.capturing {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: includes ? (source == .screen ? "display" : "macwindow") : "eye.slash")
                            .font(.system(size: 20, weight: .medium)).foregroundStyle(.primary.opacity(0.4))
                        Text(includes ? (source == .screen ? "The screen in front" : "The window in front") : "Not looking")
                            .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.5))
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let shot = assistant.shot, !shot.label.isEmpty {
                    Text(shot.label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .padding(5)
                }
            }
            .clipped()
    }

    // MARK: Conversation

    private var conversation: some View {
        NotchCard(tint: .purple) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    NotchHeading("Jarvis")
                    Spacer()
                    NotchIconButton(symbol: speaks ? "speaker.wave.2.fill" : "speaker.slash", label: speaks ? String(localized: "Spoken answers on") : String(localized: "Spoken answers off"),
                                    size: 24, tint: speaks ? .purple : .primary, identifier: "notch-jarvis-speak") {
                        speaks.toggle()
                        assistant.speaksAnswers = speaks
                    }
                    .accessibilityValue(speaks ? String(localized: "On") : String(localized: "Off"))
                    if assistant.hasConversation {
                        NotchIconButton(symbol: "square.and.pencil", label: String(localized: "New chat"), size: 24,
                                        identifier: "notch-jarvis-new") { assistant.newChat() }
                    }
                }
                answerArea
                if let problem = assistant.problem {
                    Text(problem).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(3)
                        .accessibilityIdentifier("notch-jarvis-problem")
                }
                composer
            }
        }
    }

    @ViewBuilder
    private var answerArea: some View {
        if !assistant.ready && !assistant.hasConversation {
            NotchEmptyState(symbol: "sparkles", title: "Jarvis needs a model",
                            message: "Add an API key, or start a local model, in Settings › Ask AI.")
        } else if !assistant.hasConversation && !assistant.busy {
            VStack(spacing: 6) {
                Image(systemName: mode.symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(.purple.opacity(0.8))
                Text("Ask about your screen, or tell Jarvis to do something: volume, windows, timers, apps…")
                    .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(.primary.opacity(0.6))
                Text("Type below, or press the microphone and speak.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if assistant.hasConversation {
                    NotchMarkdownView(markdown: assistant.transcript, streaming: assistant.busy)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(assistant.capturing ? "Looking at your screen…" : "Thinking…")
                            .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.55))
                    }
                }
                if let ask = assistant.confirmation {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ask.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                            Text(ask.reason).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.6)).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        NotchPillButton(title: String(localized: "Don't"), tint: .primary, identifier: "notch-jarvis-deny") { assistant.answer(false) }
                        NotchPillButton(title: String(localized: "Allow"), symbol: "checkmark", tint: .purple, prominent: true,
                                        identifier: "notch-jarvis-allow") { assistant.answer(true) }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.18)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var composer: some View {
        HStack(spacing: 6) {
            NotchTextField(prompt: assistant.listening ? String(localized: "Listening…") : String(localized: "Ask or tell Jarvis…"),
                           text: Binding(get: { assistant.draft }, set: { assistant.draft = $0 }), identifier: "notch-jarvis-input") { assistant.ask() }
            NotchIconButton(symbol: assistant.listening ? "mic.fill" : "mic", label: assistant.listening ? String(localized: "Stop listening") : String(localized: "Speak"),
                            size: 30, tint: assistant.listening ? .red : .primary, filled: assistant.listening, identifier: "notch-jarvis-mic") {
                assistant.toggleDictation()
            }
            if assistant.busy {
                NotchPillButton(title: String(localized: "Stop"), symbol: "stop.fill", tint: .primary, identifier: "notch-jarvis-stop") { assistant.stop() }
            } else {
                NotchPillButton(title: String(localized: "Ask"), symbol: "arrow.up", tint: .purple, prominent: true, identifier: "notch-jarvis-ask") {
                    hasPermission = ScreenGrabber.hasPermission
                    assistant.ask()
                }
                .disabled(!assistant.ready)
            }
        }
    }
}

// MARK: - Settings

/// Settings → Fluence Notch → Modules → Jarvis (screen).
struct NotchJarvisSettingsSection: View {
    @AppStorage(NotchScreenSettings.modeKey) private var mode = NotchScreenMode.auto.rawValue
    @AppStorage(NotchScreenSettings.sourceKey) private var source = NotchScreenSource.screen.rawValue
    @AppStorage(NotchScreenSettings.includeScreenKey) private var include = true

    var body: some View {
        Section {
            Picker(String(localized: "Help style"), selection: $mode) {
                ForEach(NotchScreenMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
            }
            .accessibilityIdentifier("notch-settings-jarvis-mode")
            Picker(String(localized: "Look at"), selection: $source) {
                ForEach(NotchScreenSource.allCases) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
            }
            .accessibilityIdentifier("notch-settings-jarvis-source")
            Toggle(String(localized: "Send a picture with each question"), isOn: $include)
                .accessibilityIdentifier("notch-settings-jarvis-include")
        } header: {
            Text("Jarvis (screen)")
        } footer: {
            Text("This page is Jarvis itself: it can do everything Jarvis can (volume, windows, timers…, asking first when it matters) and, when you ask, look at the display or window in front by sending that picture with your request to the model chosen for Jarvis. Speaking answers follows Jarvis's own setting. Pictures are held in memory for the one request, never saved, and Fluence's own notch is left out. Needs Screen Recording permission for Fluence in System Settings › Privacy & Security.")
        }
    }
}
