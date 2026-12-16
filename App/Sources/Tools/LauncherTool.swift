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
    /// For an extra entry of another tool: it is on only while that tool is.
    var requires: String?
    let screen: @MainActor (_ dismiss: @escaping () -> Void) -> AnyView
    /// When set, choosing the tool runs this at once instead of opening its screen.
    var directAction: (@MainActor () -> Void)?
    var options: (@MainActor () -> AnyView)?
    /// What Jarvis can do with this tool, beyond opening its screen (which every tool allows by name). Each command is
    /// picked up by Jarvis the moment the tool is in `ToolRegistry`, with no other list to edit.
    var jarvis: [JarvisToolCommand] = []
    /// How much room the launcher gives the screen. Assigned in `ToolRegistry.panelSizes`; the default keeps the standard panel.
    var panelSize: LauncherPanelSize = .standard

    static func == (lhs: LauncherTool, rhs: LauncherTool) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var aliases: [String] { [title] + keywords }
    var route: LauncherRoute { .tool(id) }

    @MainActor var settingsPane: SettingsPane {
        let tool = self
        return SettingsPane(
            id: "tool-" + id, title: title, symbol: symbol, tint: tint,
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

    /// Switches the user has changed from their defaults.
    private(set) var overrides: [String: Bool]
    /// Called after a tool is switched, so background services can start or stop.
    @ObservationIgnored var onChange: ((String, Bool) -> Void)?

    init() {
        overrides = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    }

    func isEnabled(_ tool: LauncherTool) -> Bool {
        (overrides[tool.id] ?? tool.defaultEnabled) && (tool.requires.map { overrides[$0] ?? true } ?? true)
    }

    func setEnabled(_ tool: LauncherTool, _ enabled: Bool) {
        overrides[tool.id] = enabled
        UserDefaults.standard.set(overrides, forKey: Self.key)
        onChange?(tool.id, enabled)
    }
}

@MainActor
enum ToolRegistry {
    static let tools: [LauncherTool] = definitions.map { tool in
        var tool = tool
        tool.panelSize = panelSizes[tool.id] ?? .standard
        return tool
    }

    /// Tools whose screens need more than the standard panel; every other tool stays at 720 × 460.
    private static let panelSizes: [String: LauncherPanelSize] = {
        var sizes: [String: LauncherPanelSize] = [:]
        func set(_ size: LauncherPanelSize, _ ids: [String]) { for id in ids { sizes[id] = size } }
        set(.large, ["disk-explorer", "whiteboard"])
        set(.wide, ["wd-css", "wd-html", "wd-js", "wd-api", "wd-responsive", "wd-mock", "wd-codeaudit", "wd-audit",
                    "wd-perf", "wd-images", "wd-svg", "wd-forms"])
        set(.wide, ["canvas"])
        set(.medium, ["folder-rules"])
        set(.medium, ["web-dev-toolkit", "wd-ref", "wd-snippets", "wd-text", "wd-regex", "wd-json"])
        set(.wide, ["wd-demos"])
        set(.document, ["markdown"])
        set(.columns, ["clipboard"])
        set(.medium, ["keys"])
        set(.slight, ["notes", "side-note-search", "ask-ai", "snippets", "command-chain", "smart-rename", "screenshot-history", "gifs", "emoji"])
        return sizes
    }()

    private static let definitions: [LauncherTool] = [
        .clipboard, .notes, .sideNotes, .sideNoteNew, .sideNoteClipboard, .sideNoteSearch, .snippets, .converter, .emoji, .colorPicker, .windows, .system,
        .gifs, .processes, .timers, .caffeine, .devTools, .network, .textGrab, .defineWord, .searchFiles,
        .askAI, .askAIHistory,
        .screenshot, .screenshotArea, .screenshotFullscreen, .screenshotWindow, .screenshotAnnotate, .screenshotToPhone,
        .screenshotText, .screenshotScroll, .screenshotRecord, .screenshotHistory,
        .textActions, .textFix, .reminders, .reminderAdd, .appleShortcuts, .windowSwitcher, .displays, .jarvis, .jarvisVoice, .jarvisVoiceSelection, .shelveSelection, .hop, .joinMeeting, .windowLayouts, .commandChain, .unifiedSearch, .shelf, .barber, .barberHiddenIcons, .smartRename, .folderRules, .diskExplorer, .whiteboard, .markdown, .volumeMixer, .connectionMonitor, .webWatcher, .journal, .keys, .keysWindow, .reader, .canvas,
        .cheatsheet, .webDevToolkit, .wdGit, .wdRunner, .wdCSS, .wdAPI, .wdHTML, .wdRef, .wdSnippets, .wdAudit, .wdCodeAudit, .wdPerf, .wdResponsive, .wdImages, .wdForms, .wdMock, .wdSVG, .wdText, .wdChecklist, .wdJS, .wdRegex, .wdJSON, .wdDemos,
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
