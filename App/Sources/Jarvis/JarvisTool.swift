import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let jarvis = LauncherTool(
        id: "jarvis", title: "Jarvis", summary: "Ask for anything and it does it on your Mac, with a yes needed for risky things",
        symbol: "sparkles", tint: .gray,
        keywords: ["jarvis", "assistant", "agent", "do", "hey", "siri", "voice", "ask"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { JarvisController.shared.toggle() },
        options: { AnyView(JarvisOptions()) }
    )
}

struct JarvisOptions: View {
    @AppStorage(JarvisAgent.speakKey) private var speaks = true
    @AppStorage(JarvisAgent.autoSendKey) private var autoSend = false
    @AppStorage(JarvisLocalModel.enabledKey) private var localFastPath = true
    @AppStorage(JarvisAgent.characterKey) private var character = false
    @AppStorage(JarvisExtras.privateKey) private var privateMode = false
    @AppStorage(JarvisDictation.engineKey) private var engine = "builtin"
    @AppStorage(JarvisAgent.providerKey) private var jarvisProvider = ""
    @AppStorage(JarvisAgent.modelKey) private var jarvisModel = ""
    @AppStorage(JarvisDictation.micKey) private var micUID = ""
    @AppStorage("jarvisMode") private var mode = "window"
    @AppStorage(JarvisMini.visibleKey) private var miniVisible = true
    @AppStorage(JarvisAgent.dictationKey) private var dictation = ""
    @State private var shortcuts = ShortcutsLibrary.shared
    @AppStorage(JarvisVoice.regionKey) private var region = ""
    @AppStorage(JarvisVoice.voiceKey) private var azureVoice = ""
    @State private var key = ""
    @AppStorage(JarvisVoice.kokoroVoiceKey) private var kokoroVoice = "af_heart"
    @AppStorage(JarvisVoice.kokoroSpeedKey) private var kokoroSpeed = 1.0
    @State private var hasKey = JarvisVoice.azureKey != nil
    @State private var keyProblem: String?

    var body: some View {
        Group {
            Section {
                Picker("Style", selection: $mode) {
                    Text("Window").tag("window")
                    Text("Mini pet (Pennywise on the desktop)").tag("mini")
                }
                .onChange(of: mode) { _, _ in JarvisMini.shared.sync(); JarvisCharacter.shared.sync() }
                .accessibilityIdentifier("jarvis-mode")
                if mode == "mini" {
                    Toggle("Show Pennywise", isOn: $miniVisible)
                        .onChange(of: miniVisible) { _, _ in JarvisMini.shared.sync() }
                } else {
                    Toggle("Show the desktop character", isOn: $character)
                        .onChange(of: character) { _, _ in JarvisCharacter.shared.sync() }
                        .accessibilityIdentifier("jarvis-show-character")
                }
                Toggle("Speak the answers", isOn: $speaks)
                if JarvisLocalModel.isAvailable {
                    Toggle("Handle simple commands on this Mac (timers, volume, dark mode, music) without a network call", isOn: $localFastPath)
                        .accessibilityIdentifier("jarvis-local-fast-path")
                }
                Toggle("Private mode (Jarvis won't read the screen, selection, clipboard, browser or web pages)", isOn: $privateMode)
            } header: { Text("Assistant") } footer: {
                Text("Jarvis uses the AI provider chosen in Ask AI settings. In Mini pet style Pennywise sits on the desktop with a small bar: type, dictate with Superwhisper, or open the window. The shortcut brings him up and puts the cursor in his box. He dances when your lofi is playing.")
            }

            Section {
                JarvisActivityList()
            } header: { Text("Recent actions") } footer: {
                Text("What Jarvis did in this session. Timers, the volume, dark mode and music can be undone from here.")
            }

            Section {
                if JarvisVoice.kokoroInstalled {
                    Picker("Voice", selection: $kokoroVoice) {
                        ForEach(JarvisVoice.kokoroVoices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    HStack {
                        Text("Speed").frame(width: 130, alignment: .leading)
                        Slider(value: $kokoroSpeed, in: 0.8...1.3, step: 0.05)
                        Text(String(format: "%.2f×", kokoroSpeed)).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                    }
                } else {
                    Text("The local voice model isn't installed.").foregroundStyle(.secondary)
                }
            } header: { Text("Local voice (Kokoro)") } footer: {
                Text("A small neural voice model that runs on this Mac, offline. It loads for each answer and exits right after, so nothing stays in memory. It's kept in Application Support › Fluence Launcher › Voice (about 120 MB). Delete that folder to remove it.")
            }

            Section {
                LabeledContent("edge-tts on this Mac") {
                    if let path = JarvisVoice.edgeTTSPath {
                        Label(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Text("Not found").foregroundStyle(.secondary)
                    }
                }
                if hasKey {
                    LabeledContent("Azure Speech key") {
                        HStack {
                            Label("Saved in the Keychain", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                            Button("Remove") { try? JarvisVoice.secrets.setSecret(nil, for: JarvisVoice.account); hasKey = false }
                        }
                    }
                } else {
                    HStack {
                        SecureField("Azure Speech key", text: $key)
                        Button("Save") {
                            do { try JarvisVoice.secrets.setSecret(key.trimmingCharacters(in: .whitespacesAndNewlines), for: JarvisVoice.account); key = ""; hasKey = true; keyProblem = nil }
                            catch { keyProblem = "Couldn't save to the Keychain." }
                        }
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let keyProblem { Text(keyProblem).font(.callout).foregroundStyle(.red) }
                TextField("Region (for example eastus)", text: $region)
                TextField("Voice (default en-US-AvaNeural)", text: $azureVoice)
                LabeledContent("Ava on this Mac") {
                    HStack {
                        let installed = JarvisVoice.systemVoice()?.name.hasPrefix("Ava") == true
                        Text(installed ? "Installed" : "Not installed").foregroundStyle(.secondary)
                        Button("Open Voice Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                Link("Get a free Azure Speech key", destination: URL(string: "https://portal.azure.com/#create/Microsoft.CognitiveServicesSpeechServices")!)
            } header: { Text("Voice") } footer: {
                Text((JarvisVoice.edgeTTSPath != nil
                      ? "Jarvis uses the edge-tts command you already have installed, with the Ava voice. It starts for each answer, saves one small audio file and exits, so nothing stays running. "
                      : "Install edge-tts (pipx install edge-tts) and Jarvis will use it, with the Ava voice. ")
                     + "Without it, an Azure Speech key below works, then the Ava voice built into your Mac if installed, then your Mac's default voice. Only the text of each answer is sent, and only by edge-tts or Azure.")
            }

            Section {
                Picker("Model for Jarvis", selection: $jarvisProvider) {
                    Text("Same as Ask AI").tag("")
                    ForEach(AISettings.shared.providers.filter { AISettings.shared.isUsable($0) }, id: \.id) { Text($0.name + " (" + $0.model + ")").tag($0.id) }
                }
                if !jarvisProvider.isEmpty {
                    TextField("Model name (blank uses the provider's)", text: $jarvisModel)
                }
                Picker("Dictation", selection: $engine) {
                    Text("Built in (this Mac's microphone, on device)").tag("builtin")
                    Text("Superwhisper").tag("superwhisper")
                }
                Picker("Microphone", selection: $micUID) {
                    Text("Automatic (external mic, then iPhone, then this Mac)").tag("")
                    ForEach(JarvisDictation.availableMicrophones(), id: \.uid) { Text($0.name).tag($0.uid) }
                }
                Button("Forget remembered approvals (\(JarvisApprovals.all.count))") { JarvisApprovals.forgetAll() }
            } header: { Text("Voice input and approvals") } footer: {
                Text("Built-in dictation uses Apple's on-device recognizer, so audio never leaves this Mac. With no microphone on the Mac it uses a nearby, unlocked iPhone if macOS offers it as one. Assign a keyboard shortcut to “Jarvis Voice” in Settings > Shortcuts to speak a request hands-free: it sends when you stop talking. When you approve a command, the same exact command isn't asked again; trashing, typing for you and sending are always asked.")
            }

            Section {
                Picker("Dictation shortcut", selection: $dictation) {
                    Text("Automatic (a shortcut with “Superwhisper” in its name)").tag("")
                    ForEach(shortcuts.names, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Send by itself when dictation stops", isOn: $autoSend)
                    .accessibilityIdentifier("jarvis-autosend")
            } header: { Text("Superwhisper") } footer: {
                Text("The microphone button runs the Apple Shortcut that toggles Superwhisper, which types what you say into Jarvis's box. You can also use Superwhisper's own hotkey while Jarvis is open. Nothing is recorded by Fluence.")
            }

            Section {
                ForEach(JarvisTools.allTools, id: \.name) { tool in
                    JarvisPolicyRow(tool: tool)
                }
            } header: { Text("Tool permissions") } footer: {
                Text("Standard uses the built-in rule. Always ask shows a yes/no card first. Never blocks the tool. Allow skips the card (shell commands and trashing keep their own safety checks). Everything Jarvis does is logged to jarvis-activity.log in Application Support.")
            }

            JarvisMemoryOptions()

            Section {
                Label("Opening links, apps and files, timers, reminders, reading the calendar and clipboard, window layouts, volume and music run straight away.", systemImage: "checkmark.circle")
                Label("Shell commands that only read run straight away. Anything that writes, quits an app, types for you or trashes a file asks first.", systemImage: "hand.raised")
                Label("Commands that need administrator rights, erase disks, wipe folders, touch keys and passwords or shut down never run.", systemImage: "nosign")
            } header: { Text("What it can do on its own") }
        }
        .onAppear { shortcuts.refresh(force: true) }
    }
}

private struct JarvisPolicyRow: View {
    let tool: JarvisTools.Tool
    @State private var policy: JarvisPolicy

    init(tool: JarvisTools.Tool) {
        self.tool = tool
        _policy = State(initialValue: JarvisPolicy.setting(for: tool.name))
    }

    var body: some View {
        Picker(selection: $policy) {
            ForEach(JarvisPolicy.allCases) { Text($0.label).tag($0) }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.name.replacingOccurrences(of: "_", with: " ").capitalized)
                Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .onChange(of: policy) { _, new in JarvisPolicy.set(new, for: tool.name) }
    }
}

extension LauncherTool {
    @MainActor static let jarvisVoice = LauncherTool(
        id: "jarvis-voice", title: "Jarvis Voice", summary: "Speak a request to Jarvis with the microphone; it sends when you stop talking",
        symbol: "mic.circle", tint: .gray,
        keywords: ["jarvis", "voice", "microphone", "mic", "dictate", "speak", "talk"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { JarvisAgent.shared.toggleDictation(handsFree: true) },
        options: { AnyView(JarvisOptions()) }
    )
}

extension LauncherTool {
    @MainActor static let jarvisVoiceSelection = LauncherTool(
        id: "jarvis-voice-selection", title: "Jarvis Voice with Selection",
        summary: "Speak a request about the text you have selected in any app: “shorten this”, “translate this”",
        symbol: "text.cursor", tint: .gray,
        keywords: ["jarvis", "voice", "selection", "selected", "this", "rewrite", "translate"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: {
            Task { @MainActor in
                if !JarvisExtras.isPrivate, let selected = await SelectionReader.read(copyFallback: false), !selected.text.isEmpty {
                    JarvisAgent.shared.attachedSelection = (selected.text, selected.appName)
                } else {
                    JarvisAgent.shared.attachedSelection = nil
                }
                JarvisAgent.shared.toggleDictation(handsFree: true)
            }
        },
        options: { AnyView(JarvisOptions()) }
    )
}

/// What Jarvis remembers and what it has done lately, with a way to edit both.
struct JarvisMemoryOptions: View {
    @State private var facts = JarvisMemory.facts
    @State private var activity: [String] = []

    var body: some View {
        Section {
            if facts.isEmpty {
                Text("Nothing yet. Say “remember that …” to Jarvis.").foregroundStyle(.secondary)
            }
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                HStack {
                    Text(fact).lineLimit(2)
                    Spacer()
                    Button { facts.remove(at: index); JarvisMemory.facts = facts } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Forget this")
                }
            }
        } header: { Text("What Jarvis remembers") }

        Section {
            if activity.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
            ForEach(Array(activity.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
            }
            Button("Clear the activity log") {
                try? FileManager.default.removeItem(at: JarvisMemory.activityFile)
                activity = []
            }
        } header: { Text("Recent activity") } footer: {
            Text("Kept on this Mac only. What you typed or copied is never written here, only that it happened.")
        }
        .onAppear {
            facts = JarvisMemory.facts
            let lines = ((try? String(contentsOf: JarvisMemory.activityFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            activity = Array(lines.suffix(15).reversed())
        }
    }
}


struct JarvisActivityList: View {
    @State private var activity = JarvisActivity.shared

    var body: some View {
        if activity.entries.isEmpty {
            Text("Nothing yet.").foregroundStyle(.secondary)
        } else {
            ForEach(activity.entries.prefix(10)) { entry in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title).lineLimit(1)
                        Text(entry.outcome).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
                    if entry.undo != nil {
                        Button(entry.undone ? "Undone" : "Undo") { activity.undo(entry.id) }
                            .buttonStyle(.borderless)
                            .disabled(entry.undone)
                            .accessibilityIdentifier("jarvis-undo")
                    }
                }
            }
            Button("Clear list") { activity.clear() }.buttonStyle(.borderless)
        }
    }
}
