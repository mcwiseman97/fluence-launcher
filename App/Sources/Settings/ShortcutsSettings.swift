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
struct ShortcutsSettings: View {
    @State private var settings = ToolSettings.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Open the launcher") { ShortcutRecorder(id: ShortcutStore.launcherID) }
            } header: {
                Text("Launcher")
            } footer: {
                Text("Works from any app and changes immediately. ⌘Space is left out because Spotlight uses it. Shortcuts that macOS or another Fluence shortcut already use are refused.")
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
        .formStyle(.grouped)
    }
}

extension SettingsPane {
    @MainActor static let shortcuts = SettingsPane(
        id: "shortcuts", title: "Shortcuts", symbol: "keyboard", tint: .indigo,
        content: { AnyView(ShortcutsSettings()) }
    )
}
