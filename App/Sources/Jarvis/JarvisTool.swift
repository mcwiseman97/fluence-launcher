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
    @AppStorage(JarvisAgent.characterKey) private var character = false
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
                LabeledContent("Open Jarvis") { ShortcutRecorder(id: ShortcutStore.toolKey("jarvis")) }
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
            } header: { Text("Jarvis") } footer: {
                Text("Jarvis uses the AI provider chosen in Ask AI settings. In Mini pet style Pennywise sits on the desktop with a small bar: type, dictate with Superwhisper, or open the window. The shortcut brings him up and puts the cursor in his box. He dances when your lofi is playing.")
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
                Label("Opening links, apps and files, timers, reminders, reading the calendar and clipboard, window layouts, volume and music run straight away.", systemImage: "checkmark.circle")
                Label("Shell commands that only read run straight away. Anything that writes, quits an app, types for you or trashes a file asks first.", systemImage: "hand.raised")
                Label("Commands that need administrator rights, erase disks, wipe folders, touch keys and passwords or shut down never run.", systemImage: "nosign")
            } header: { Text("What it can do on its own") }
        }
        .onAppear { shortcuts.refresh(force: true) }
    }
}
