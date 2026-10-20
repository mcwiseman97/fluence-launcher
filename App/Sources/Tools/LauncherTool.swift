import Observation
import SwiftUI

/// A built-in tool: it is found by name in the main list, opens its own screen
/// inside the launcher, and has its own page in Settings.
///
/// To add a tool, write its screen, define a `LauncherTool` for it, and add that
/// one value to `ToolRegistry.tools`. Search, the screen and the Settings page
/// (an enable switch plus any options) all come from that single entry.
struct LauncherTool: Identifiable, Hashable {
    let id: String
    let title: String
    let summary: String
    /// SF Symbol.
    let symbol: String
    let tint: Color
    /// Extra words that find the tool when typed in the main list.
    let keywords: [String]
    var defaultEnabled = true
    /// False when the tool's own commands appear in the main list instead (System Commands).
    var listedInSearch = true
    /// False for helper entries (like the extra Screenshot actions) that are configured on another tool's page.
    var hasSettingsPage = true
    let screen: @MainActor (_ dismiss: @escaping () -> Void) -> AnyView
    /// When set, choosing the tool runs this at once instead of opening its screen.
    var directAction: (@MainActor () -> Void)?
    var options: (@MainActor () -> AnyView)?

    static func == (lhs: LauncherTool, rhs: LauncherTool) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var aliases: [String] { [title] + keywords }
    /// What the main list matches: the tool's names, plus the alias the user gave it.
    @MainActor var searchAliases: [String] {
        guard listedInSearch else { return [] }
        let own = ShortcutStore.shared.alias(for: id)
        return aliases + (own.isEmpty ? [] : [own])
    }
    var route: LauncherRoute { .tool(id) }

    /// The Settings sidebar section this tool's page sits in.
    var category: String {
        switch id {
        case "clipboard", "snippets", "notes", "emoji", "gifs", "text-grab", "text-actions", "reminders", "apple-shortcuts": "Write & Clipboard"
        case "search-files", "define-word", "converter", "color-picker", "dev-tools": "Find & Calculate"
        case "ask-ai", "ask-ai-history", "jarvis", "jarvis-voice", "jarvis-voice-selection": "AI"
        case "window-switcher", "displays", "window-layouts": "Mac & Windows"
        default: "Mac & Windows"
        }
    }

    @MainActor var settingsPane: SettingsPane {
        let tool = self
        return SettingsPane(
            id: "tool-" + id, title: title, symbol: symbol, tint: tint, group: category,
            subtitle: summary,
            content: { AnyView(ToolSettingsPage(tool: tool)) }
        )
    }
}

/// Which tools are switched on. Observable, so the main list reacts the moment
/// a switch is flipped in Settings.
@MainActor
@Observable
final class ToolSettings {
    static let shared = ToolSettings()
    private static let key = "toolEnabled"

    private var overrides: [String: Bool]
    /// Called after a tool is switched, so background services can start or stop.
    @ObservationIgnored var onChange: ((String, Bool) -> Void)?

    init() {
        overrides = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    }

    func isEnabled(_ tool: LauncherTool) -> Bool { overrides[tool.id] ?? tool.defaultEnabled }

    func setEnabled(_ tool: LauncherTool, _ enabled: Bool) {
        overrides[tool.id] = enabled
        UserDefaults.standard.set(overrides, forKey: Self.key)
        onChange?(tool.id, enabled)
    }
}

@MainActor
enum ToolRegistry {
    static let tools: [LauncherTool] = [
        .clipboard, .notes, .snippets, .converter, .emoji, .colorPicker, .windows, .system,
        .gifs, .processes, .timers, .caffeine, .devTools, .network, .textGrab, .defineWord, .searchFiles,
        .askAI, .askAIHistory,
        .screenshot, .screenshotArea, .screenshotFullscreen, .screenshotWindow, .screenshotAnnotate, .screenshotToPhone,
        .screenshotText, .screenshotScroll, .screenshotRecord, .screenshotHistory,
        .textActions, .textFix, .reminders, .reminderAdd, .appleShortcuts, .windowSwitcher, .displays, .jarvis, .jarvisVoice, .jarvisVoiceSelection, .shelveSelection, .hop, .joinMeeting, .windowLayouts, .commandChain, .unifiedSearch, .shelf, .barber, .barberHiddenIcons,
    ]

    static func tool(id: String) -> LauncherTool? { tools.first { $0.id == id } }
}

/// The Settings page every tool gets: an enable switch, what it does, how to find it, and its options.
struct ToolSettingsPage: View {
    let tool: LauncherTool
    @State private var settings = ToolSettings.shared

    var body: some View {
        Form {
            Section {
                Toggle("Enable \(tool.title)", isOn: Binding(
                    get: { settings.isEnabled(tool) },
                    set: { settings.setEnabled(tool, $0) }
                ))
                .accessibilityIdentifier("tool-enable-" + tool.id)
            } footer: {
                // The title and a keyword are often the same word; each is listed once.
                Text("Find it in the launcher by typing: " + tool.aliases.reduce(into: [String]()) { names, name in
                    if !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { names.append(name) }
                }.joined(separator: ", ") + ".")
            }
            if tool.listedInSearch { ToolShortcutSection(tool: tool) }
            if let options = tool.options {
                options()
            }
        }
        .formStyle(.settingsPage)
    }
}
