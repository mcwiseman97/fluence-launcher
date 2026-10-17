import AppKit
import ServiceManagement
import FluenceTools
import SwiftUI

/// The keyboard shortcut that opens the launcher.
enum HotKeyPreset: String, CaseIterable, Identifiable {
    case optionSpace, controlSpace, optionShiftSpace, commandOptionSpace

    static let storageKey = "hotkeyPreset"
    static var current: HotKeyPreset {
        UserDefaults.standard.string(forKey: storageKey).flatMap(HotKeyPreset.init(rawValue:)) ?? .optionSpace
    }

    var id: String { rawValue }
    var keyCode: UInt32 { 49 }   // Space

    var modifiers: NSEvent.ModifierFlags {
        switch self {
        case .optionSpace: [.option]
        case .controlSpace: [.control]
        case .optionShiftSpace: [.option, .shift]
        case .commandOptionSpace: [.command, .option]
        }
    }

    var label: String {
        switch self {
        case .optionSpace: "⌥ Space"
        case .controlSpace: "⌃ Space"
        case .optionShiftSpace: "⌥⇧ Space"
        case .commandOptionSpace: "⌘⌥ Space"
        }
    }
}

struct GeneralSettings: View {
    @AppStorage(WebOpener.storageKey) private var linkBrowser = ""
    @AppStorage(FluenceActions.urlEnabledKey) private var urlLinks = true
    @AppStorage(WebSearchSettings.engineKey) private var searchEngine = SearchEngine.google.id
    @AppStorage(WebSearchSettings.customKey) private var customSearch = WebSearchSettings.defaultCustomTemplate
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Open the launcher with") { ShortcutRecorder(id: ShortcutStore.launcherID) }
            } header: {
                Text("Shortcut")
            } footer: {
                Text("Click, then press the keys you want. Works from any app and changes immediately. More shortcuts and aliases are under Shortcuts.")
            }

            Section {
                Toggle("Open Fluence Launcher at login", isOn: loginBinding)
                    .accessibilityIdentifier("setting-login")
                if SMAppService.mainApp.status == .requiresApproval {
                    Text("Allow it under System Settings → General → Login Items.")
                        .foregroundStyle(.secondary)
                }
                if let loginError {
                    Text(loginError).foregroundStyle(.red)
                }
            } header: {
                Text("Startup")
            }

            Section {
                Picker("Search the web with", selection: $searchEngine) {
                    ForEach(SearchEngine.builtIn) { Text($0.name).tag($0.id) }
                    Text("Custom address…").tag(SearchEngine.customID)
                }
                .accessibilityIdentifier("setting-search-engine")
                if searchEngine == SearchEngine.customID {
                    TextField("Address", text: $customSearch)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("setting-search-custom")
                    if !SearchEngine.isValidTemplate(customSearch) {
                        Text("Use a web address that contains {query}, for example https://example.com/search?q={query}.")
                            .foregroundStyle(.red)
                    }
                }
            } header: {
                Text("Web Search")
            } footer: {
                Text("Typing text that matches nothing offers to search for it. Results open in the browser chosen below.")
            }

            Section {
                Picker("Open links in", selection: $linkBrowser) {
                    Text("System default (\(WebOpener.systemDefault?.name ?? "none"))").tag("")
                    ForEach(WebOpener.installed) { Text($0.name).tag($0.id) }
                }
                .accessibilityIdentifier("setting-links")
            } header: {
                Text("Links")
            } footer: {
                Text("Applies to web addresses typed into the launcher. It doesn't change your Mac's default browser.")
            }

            Section {
                Toggle("Allow fluence:// links", isOn: $urlLinks).accessibilityIdentifier("setting-url-scheme")
            } header: {
                Text("Automation")
            } footer: {
                Text("Links like fluence://tool/clipboard, fluence://join-meeting and fluence://timer/25 open tools, join your next meeting or start a timer. Anything that runs a script or turns the Fluence Dock off always asks you first. The same actions are in the Shortcuts app.")
            }
        }
        .formStyle(.settingsPage)
    }

    private var loginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    loginError = nil
                } catch {
                    loginError = error.localizedDescription
                }
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        )
    }
}

extension SettingsPane {
    @MainActor static let general = SettingsPane(
        id: "general", title: "General", symbol: "gearshape", tint: .gray,
        group: "Launcher", subtitle: "The launcher shortcut, startup, web search and links.",
        content: { AnyView(GeneralSettings()) }
    )
}
