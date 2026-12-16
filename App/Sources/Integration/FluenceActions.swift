import AppKit
import AppIntents
import Foundation

/// The things Siri, Shortcuts, Spotlight and `fluence://` links may ask Fluence to do, behind one policy:
/// harmless actions (open a tool, start a timer, join the meeting on screen's calendar) run when asked, and anything
/// that runs code or switches a feature off asks you first, every time. A link from a web page can never skip that.
@MainActor
enum FluenceActions {
    static let urlEnabledKey = "fluenceURLSchemeEnabled"

    static var urlSchemeEnabled: Bool { UserDefaults.standard.object(forKey: urlEnabledKey) as? Bool ?? true }

    /// Asks in a window that names the action and what asked for it. False when you decline.
    static func confirm(_ title: String, detail: String, source: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail + "\n\n" + String(localized: "Asked by: \(source)")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Allow"))
        alert.addButton(withTitle: String(localized: "Don't Allow"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Actions

    static func openTool(_ id: String) -> Bool {
        guard ToolRegistry.tool(id: id) != nil else { return false }
        AppDelegate.shared?.openTool(id, immediately: true)
        return true
    }

    static func startTimer(minutes: Double, label: String) -> Bool {
        guard minutes > 0, minutes <= 24 * 60 else { return false }
        TimerService.shared.start(seconds: minutes * 60, label: String(label.prefix(60)), isFocus: false)
        return true
    }

    /// Runs a script by file name from the Scripts folder after you confirm it.
    static func runScript(named name: String, source: String) async -> String? {
        ScriptLibrary.shared.refresh(force: true)
        guard let command = ScriptLibrary.shared.commands.first(where: {
            $0.url.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame || $0.title.caseInsensitiveCompare(name) == .orderedSame
        }) else { return nil }
        guard confirm(String(localized: "Run the script “\(command.title)”?"),
                      detail: command.url.path, source: source) else { return "declined" }
        let result = await ScriptRunner.run(command, arguments: [])
        return result.status == 0 ? result.output : "failed"
    }

    static func setDock(_ on: Bool, source: String) -> Bool {
        if !on, !confirm(String(localized: "Turn the Fluence Dock off?"), detail: String(localized: "The macOS Dock comes back."), source: source) { return false }
        UserDefaults.standard.set(on, forKey: FluenceDockController.enabledKey)
        FluenceDockController.shared.apply()
        return true
    }

    // MARK: fluence:// links

    /// `fluence://tool/<id>`, `fluence://join-meeting`, `fluence://timer/<minutes>?label=…`, `fluence://script/<file>`,
    /// `fluence://dock/on|off`, and Side Notes' links (see `SideNotesAutomation`).
    static func handle(_ url: URL) {
        guard url.scheme == "fluence" else { return }
        guard urlSchemeEnabled else {
            NotchActivityCenter.shared.flash(symbol: "link.badge.plus", text: String(localized: "fluence:// links are off"), tint: .orange)
            return
        }
        let host = url.host ?? ""
        let path = url.pathComponents.dropFirst().map { $0 }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let source = String(localized: "a fluence:// link")
        switch host {
        case "tool":
            if let id = path.first { _ = openTool(id) }
        case "join-meeting":
            MeetingJoiner.joinNext()
        case "timer":
            let minutes = Double(path.first ?? "") ?? 0
            let label = items.first { $0.name == "label" }?.value ?? "Timer"
            _ = startTimer(minutes: minutes, label: label)
        case "script":
            if let name = path.first { Task { _ = await runScript(named: name, source: source) } }
        case "dock":
            if let state = path.first { _ = setDock(state == "on", source: source) }
        case "sidenotes", "sidenote", "sidefolder":
            SideNotesAutomation.handle(host: host, path: path, query: items)
        default:
            break
        }
    }
}

// MARK: - App Intents

struct JoinNextMeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Join Next Meeting"
    static let description = IntentDescription("Opens the call link of the meeting that is on now or starts next.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        MeetingJoiner.joinNext()
        return .result()
    }
}

struct StartFluenceTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a Timer"
    static let description = IntentDescription("Starts a countdown timer in Fluence.")

    @Parameter(title: "Minutes", default: 25, inclusiveRange: (1, 1440)) var minutes: Int
    @Parameter(title: "Label", default: "Timer") var label: String

    @MainActor func perform() async throws -> some IntentResult {
        _ = FluenceActions.startTimer(minutes: Double(minutes), label: label)
        return .result()
    }
}

struct OpenFluenceToolIntent: AppIntent {
    static let title: LocalizedStringResource = "Open a Fluence Tool"
    static let description = IntentDescription("Opens a tool in the Fluence launcher, such as clipboard, snippets or the window switcher.")
    static let openAppWhenRun = true

    @Parameter(title: "Tool ID", description: "For example clipboard, snippets, window-switcher, color-picker") var tool: String

    @MainActor func perform() async throws -> some IntentResult {
        guard FluenceActions.openTool(tool) else { throw $tool.needsValueError("That isn't a Fluence tool.") }
        return .result()
    }
}

struct RunFluenceScriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a Fluence Script"
    static let description = IntentDescription("Runs a script from Fluence's Scripts folder. Fluence asks you to confirm each time.")
    static let openAppWhenRun = true

    @Parameter(title: "Script", description: "The script's file name or title") var script: String

    @MainActor func perform() async throws -> some ReturnsValue<String> {
        let result = await FluenceActions.runScript(named: script, source: String(localized: "a Shortcut or Siri"))
        return .result(value: result ?? "No such script")
    }
}

struct FluenceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: JoinNextMeetingIntent(), phrases: ["Join my next meeting with \(.applicationName)"],
                    shortTitle: "Join Next Meeting", systemImageName: "video.fill")
        AppShortcut(intent: StartFluenceTimerIntent(), phrases: ["Start a timer with \(.applicationName)"],
                    shortTitle: "Start a Timer", systemImageName: "timer")
    }
}
