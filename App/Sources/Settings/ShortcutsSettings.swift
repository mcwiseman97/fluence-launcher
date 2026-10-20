import FluenceTools
import SwiftUI

/// A short name typed in the launcher to reach a tool. Saved when you press Return or leave the field.
struct AliasField: View {
    let toolID: String
    @State private var store = ShortcutStore.shared
    @State private var text = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            TextField("Alias", text: $text, prompt: Text("e.g. " + Self.example(for: toolID)))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .accessibilityLabel("Alias")
                .accessibilityIdentifier("alias-" + toolID)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("alias-problem-" + toolID)
            }
        }
        .onAppear { text = store.alias(for: toolID) }
    }

    private func commit() {
        problem = store.setAlias(text, for: toolID)
        if problem != nil { text = store.alias(for: toolID) }
    }

    private static func example(for id: String) -> String {
        ["notes": "nt", "clipboard": "cb", "ask-ai": "ai", "define-word": "def"][id] ?? "short name"
    }
}

/// The shortcut and alias controls shown on every tool's own Settings page.
struct ToolShortcutSection: View {
    let tool: LauncherTool

    var body: some View {
        Section {
            LabeledContent("Alias") { AliasField(toolID: tool.id) }
            LabeledContent("Global shortcut") { ShortcutRecorder(id: ShortcutStore.toolKey(tool.id)) }
        } header: {
            Text("Shortcut & Alias")
        } footer: {
            Text("The alias is a short name you can type in the launcher. The shortcut opens \(tool.title) directly from any app.")
        }
    }
}

/// One page that lists every shortcut and alias, so conflicts are easy to see and fix.
/// Settings for the Hyper key: one key that acts as ⌃⌥⇧⌘.
struct HyperKeySection: View {
    @State private var service = HyperKeyService.shared
    @AppStorage(HyperKeyService.enabledKey) private var enabled = false
    @AppStorage(HyperKeyService.sourceKey) private var source = HyperSource.capsLock.rawValue
    @AppStorage(HyperKeyService.tapKey) private var tap = HyperTapAction.escape.rawValue

    var body: some View {
        Section {
            Toggle("Use a Hyper key", isOn: $enabled)
                .accessibilityIdentifier("hyper-enabled")
            if enabled {
                Picker("Key", selection: $source) {
                    ForEach(HyperSource.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("hyper-source")
                Picker("When tapped alone", selection: $tap) {
                    ForEach(HyperTapAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .accessibilityIdentifier("hyper-tap")
                LabeledContent("Status") {
                    statusLabel
                }
                if service.status == .needsPermission {
                    Button("Open Accessibility Settings") { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
                        .accessibilityIdentifier("hyper-open-settings")
                }
                LabeledContent("Try it: hold the key") {
                    Label(service.isHeld ? "Hyper is held" : "Not held", systemImage: service.isHeld ? "circle.fill" : "circle")
                        .foregroundStyle(service.isHeld ? .green : .secondary)
                        .accessibilityIdentifier("hyper-held")
                }
            }
        } header: {
            Text("Hyper Key")
        } footer: {
            Text("Hyper makes one key act as ⌃⌥⇧⌘ together, so it can start shortcuts nothing else uses. Record a shortcut below while holding it, for example Hyper+D. Fluence Launcher remaps the key while it is running and restores it when it quits. It needs the Accessibility permission.")
        }
        .onChange(of: enabled) { service.apply() }
        .onChange(of: source) { service.apply() }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch service.status {
        case .off:
            Text("Off").foregroundStyle(.secondary).accessibilityIdentifier("hyper-status")
        case .needsPermission:
            Label("Needs Accessibility access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .accessibilityIdentifier("hyper-status")
        case .active:
            Label("Active", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityIdentifier("hyper-status")
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                .accessibilityIdentifier("hyper-status")
        }
    }
}

struct ShortcutsSettings: View {
    @State private var settings = ToolSettings.shared

    var body: some View {
        Form {
            HyperKeySection()

            Section {
                LabeledContent("Open the launcher") { ShortcutRecorder(id: ShortcutStore.launcherID) }
            } header: {
                Text("Launcher")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Works from any app and changes immediately. Shortcuts that macOS or another Fluence shortcut already use are refused.")
                    if SpotlightShortcut.isEnabled {
                        Text("⌘Space still belongs to Spotlight. To use it for Fluence, turn Spotlight's shortcut off in System Settings › Keyboard › Keyboard Shortcuts › Spotlight.")
                    } else {
                        Text("Spotlight's shortcut is off, so ⌘Space is free to use here.")
                    }
                }
            }

            Section {
                ForEach(ToolRegistry.tools.filter { settings.isEnabled($0) && $0.listedInSearch }) { tool in
                    LabeledContent {
                        HStack(alignment: .top, spacing: 16) {
                            AliasField(toolID: tool.id)
                            ShortcutRecorder(id: ShortcutStore.toolKey(tool.id))
                        }
                    } label: {
                        Label(tool.title, systemImage: tool.symbol)
                    }
                }
            } header: {
                Text("Tools")
            } footer: {
                Text("Give a tool a short alias to find it by typing, and a global shortcut to jump straight into it from anywhere, such as ⌃⌥D for Define Word.")
            }
        }
        .formStyle(.settingsPage)
    }
}

extension SettingsPane {
    @MainActor static let shortcuts = SettingsPane(
        id: "shortcuts", title: "Shortcuts", symbol: "keyboard", tint: .indigo,
        subtitle: "The launcher shortcut, tool shortcuts and aliases, and the Hyper key.",
        content: { AnyView(ShortcutsSettings()) }
    )
}
