import AppKit
import EventKit
import FluenceTools
import Foundation

/// What the assistant is allowed to do. Each tool has a name, a description the model reads, and the code that runs.
@MainActor
enum JarvisTools {
    struct Tool {
        let name: String
        let description: String
        let arguments: String
    }

    static let catalog: [Tool] = [
        Tool(name: "now", description: "The current date, time and weekday.", arguments: "none"),
        Tool(name: "open_url", description: "Open a web address in the browser.", arguments: "url"),
        Tool(name: "search_web", description: "Search the web in the browser.", arguments: "query"),
        Tool(name: "open_app", description: "Open an application by name.", arguments: "name"),
        Tool(name: "open_file", description: "Open a file or folder by path.", arguments: "path"),
        Tool(name: "reveal_file", description: "Show a file in Finder.", arguments: "path"),
        Tool(name: "search_files", description: "Find files by name on this Mac.", arguments: "query"),
        Tool(name: "set_timer", description: "Start a countdown timer.", arguments: "seconds, label"),
        Tool(name: "add_reminder", description: "Add an Apple Reminder.", arguments: "title, due (optional, as YYYY-MM-DD HH:MM in local time), notes (optional), priority (optional: high, medium, low)"),
        Tool(name: "list_reminders", description: "List reminders due soon or overdue.", arguments: "none"),
        Tool(name: "calendar_today", description: "List today's and tomorrow's calendar events.", arguments: "none"),
        Tool(name: "copy_to_clipboard", description: "Put text on the clipboard.", arguments: "text"),
        Tool(name: "read_clipboard", description: "Read the text on the clipboard.", arguments: "none"),
        Tool(name: "run_shortcut", description: "Run one of the person's Apple Shortcuts.", arguments: "name, input (optional)"),
        Tool(name: "list_shortcuts", description: "List the person's Apple Shortcuts.", arguments: "none"),
        Tool(name: "run_script", description: "Run one of the person's script commands. Asks first.", arguments: "name, args (optional)"),
        Tool(name: "list_scripts", description: "List the person's script commands.", arguments: "none"),
        Tool(name: "run_shell", description: "Run a shell command in zsh. Reads run at once; anything that changes things asks the person first; dangerous commands never run.", arguments: "command"),
        Tool(name: "window_layout", description: "Move the front window: Left Half, Right Half, Top Half, Bottom Half, Maximize, Center, Left Third, Center Third, Right Third, Top Left, Top Right, Bottom Left, Bottom Right.", arguments: "layout"),
        Tool(name: "set_volume", description: "Set the output volume.", arguments: "percent (0-100)"),
        Tool(name: "set_dark_mode", description: "Turn dark mode on or off.", arguments: "on (true or false)"),
        Tool(name: "lofi", description: "Control the lofi player.", arguments: "action: play, pause, next or previous"),
        Tool(name: "screenshot", description: "Take a screenshot.", arguments: "mode: area, window or fullscreen"),
        Tool(name: "notify", description: "Show a short message on screen.", arguments: "text"),
        Tool(name: "quit_app", description: "Quit an application. Asks first.", arguments: "name"),
        Tool(name: "move_to_trash", description: "Move a file or folder to the Trash. Asks first.", arguments: "path"),
        Tool(name: "type_text", description: "Type text into whatever app is in front. Asks first.", arguments: "text"),
    ]

    static var toolList: String {
        catalog.map { "- \($0.name)(\($0.arguments)): \($0.description)" }.joined(separator: "\n")
    }

    /// Plain-language description of a call, for the confirmation card and the transcript.
    static func describe(_ tool: String, _ args: [String: String]) -> String {
        switch tool {
        case "run_shell": return "Run: " + (args["command"] ?? "")
        case "run_script": return "Run the script “\(args["name"] ?? "")”" + ((args["args"]?.isEmpty ?? true) ? "" : " with \(args["args"]!)")
        case "quit_app": return "Quit \(args["name"] ?? "an app")"
        case "move_to_trash": return "Move to the Trash: \(args["path"] ?? "")"
        case "type_text": return "Type into the front app: “\(args["text"] ?? "")”"
        case "set_timer": return "Start a timer for \(args["seconds"] ?? "?") seconds"
        case "add_reminder": return "Add reminder “\(args["title"] ?? "")”"
        case "open_url": return "Open \(args["url"] ?? "")"
        case "open_app": return "Open \(args["name"] ?? "")"
        default: return tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// The risk of one call: blocked, asks first, or goes ahead.
    static func risk(_ tool: String, _ args: [String: String]) -> JarvisRisk {
        switch tool {
        case "run_shell": return JarvisSafety.shell(args["command"] ?? "")
        case "move_to_trash":
            if JarvisSafety.isProtectedPath((args["path"] ?? "").replacingOccurrences(of: "~", with: NSHomeDirectory())) {
                return .blocked("That location is protected.")
            }
            return .confirm("It moves \(args["path"] ?? "that") to the Trash.")
        case "quit_app": return .confirm("It closes \(args["name"] ?? "the app"), and unsaved work can be lost.")
        case "type_text": return .confirm("It types into whatever is in front of you.")
        case "run_script": return .confirm("It runs one of your scripts.")
        case "open_url":
            let url = args["url"] ?? ""
            guard let parsed = URL(string: url.contains("://") ? url : "https://" + url), ["http", "https"].contains(parsed.scheme?.lowercased() ?? "") else {
                return .blocked("Only web addresses can be opened this way.")
            }
            return .safe
        default: return .safe
        }
    }

    // MARK: Running

    /// Runs the tool and returns what to tell the model. Never throws: failures come back as text.
    static func run(_ tool: String, _ args: [String: String]) async -> String {
        switch tool {
        case "now":
            let f = DateFormatter()
            f.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a (zzz)"
            return f.string(from: Date())

        case "open_url":
            let raw = args["url"] ?? ""
            guard let url = URL(string: raw.contains("://") ? raw : "https://" + raw) else { return "That isn't a valid address." }
            WebOpener.open(url)
            return "Opened \(url.absoluteString)."

        case "search_web":
            guard let query = args["query"], let url = WebSearchSettings.engine.url(for: query) else { return "Nothing to search for." }
            WebOpener.open(url)
            return "Searched the web for “\(query)”."

        case "open_app":
            guard let name = args["name"], !name.isEmpty else { return "Which app?" }
            let ok = await runProcess("/usr/bin/open", ["-a", name])
            return ok.status == 0 ? "Opened \(name)." : "Couldn't find an app called \(name)."

        case "open_file", "reveal_file":
            guard let path = args["path"] else { return "Which path?" }
            let expanded = (path as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else { return "There is no file at \(path)." }
            if tool == "open_file" { NSWorkspace.shared.open(URL(fileURLWithPath: expanded)) }
            else { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: expanded)]) }
            return tool == "open_file" ? "Opened \(path)." : "Showed \(path) in Finder."

        case "search_files":
            guard let query = args["query"], !query.isEmpty else { return "What should I look for?" }
            let result = await runProcess("/usr/bin/mdfind", ["-name", query])
            let lines = result.output.split(separator: "\n").prefix(12).map(String.init)
            return lines.isEmpty ? "No files matched “\(query)”." : lines.joined(separator: "\n")

        case "set_timer":
            guard let seconds = Double(args["seconds"] ?? ""), seconds > 0, seconds < 86_400 * 2 else { return "I need a number of seconds." }
            TimerService.shared.start(seconds: seconds, label: args["label"].flatMap { $0.isEmpty ? nil : $0 } ?? "Timer")
            return "Timer set for \(Int(seconds)) seconds."

        case "add_reminder":
            var draft = ReminderDraft()
            draft.title = args["title"] ?? ""
            draft.notes = args["notes"] ?? ""
            if let due = args["due"], !due.isEmpty, let date = parseDate(due) {
                draft.hasDate = true
                draft.hasTime = due.contains(":")
                draft.date = date
            }
            switch (args["priority"] ?? "").lowercased() {
            case "high": draft.priority = 1
            case "medium": draft.priority = 5
            case "low": draft.priority = 9
            default: break
            }
            await RemindersStore.shared.ensureAccess()
            draft.listID = RemindersStore.shared.defaultListID
            if let problem = await RemindersStore.shared.save(draft) { return problem }
            return "Added the reminder “\(draft.title)”" + (draft.hasDate ? " for \(draft.date.formatted(date: .abbreviated, time: draft.hasTime ? .shortened : .omitted))." : ".")

        case "list_reminders":
            guard await RemindersStore.shared.ensureAccess() else { return "I don't have access to Reminders." }
            await RemindersStore.shared.refresh()
            let items = RemindersStore.shared.upcoming.prefix(10)
            return items.isEmpty ? "Nothing is due in the next 24 hours." : items.map { "- \($0.title) (\($0.summary))" }.joined(separator: "\n")

        case "calendar_today":
            guard await CalendarStore.shared.ensureAccess() else { return "I don't have access to Calendar." }
            CalendarStore.shared.load(month: Date())
            var lines: [String] = []
            for offset in 0...1 {
                let day = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
                let events = CalendarStore.shared.events(on: day)
                lines.append((offset == 0 ? "Today" : "Tomorrow") + ": " + (events.isEmpty ? "nothing scheduled" : events.map { "\($0.timeText) \($0.title)" }.joined(separator: "; ")))
            }
            return lines.joined(separator: "\n")

        case "copy_to_clipboard":
            copyToPasteboard(args["text"] ?? "")
            return "Copied to the clipboard."

        case "read_clipboard":
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            return text.isEmpty ? "The clipboard has no text." : String(text.prefix(4000))

        case "list_shortcuts":
            ShortcutsLibrary.shared.refresh(force: true)
            try? await Task.sleep(for: .milliseconds(700))
            return ShortcutsLibrary.shared.names.joined(separator: "\n")

        case "run_shortcut":
            guard let name = args["name"], !name.isEmpty else { return "Which shortcut?" }
            let outcome = await ShortcutsLibrary.run(name, input: args["input"])
            return outcome.ok ? (outcome.output.isEmpty ? "The shortcut finished." : outcome.output) : "The shortcut failed: \(outcome.error)"

        case "list_scripts":
            ScriptLibrary.shared.refresh(force: true)
            return ScriptLibrary.shared.commands.map { "\($0.title): \($0.summary)" }.joined(separator: "\n")

        case "run_script":
            ScriptLibrary.shared.refresh(force: true)
            let wanted = (args["name"] ?? "").lowercased()
            guard let command = ScriptLibrary.shared.commands.first(where: { $0.title.lowercased() == wanted || $0.url.lastPathComponent.lowercased() == wanted }) else {
                return "No script command is called “\(args["name"] ?? "")”."
            }
            let extra = (args["args"] ?? "").split(separator: " ").map(String.init)
            let result = await ScriptRunner.run(command, arguments: extra)
            return [result.output, result.errorOutput].filter { !$0.isEmpty }.joined(separator: "\n").prefix(4000).description
                + (result.status == 0 ? "" : "\n(exit status \(result.status))")

        case "run_shell":
            let result = await runProcess("/bin/zsh", ["-lc", args["command"] ?? ""], timeout: 30)
            let text = [result.output, result.error].filter { !$0.isEmpty }.joined(separator: "\n")
            return String(text.prefix(4000)) + (result.status == 0 ? "" : "\n(exit status \(result.status))")

        case "window_layout":
            guard let layout = WindowLayout.allCases.first(where: { $0.rawValue.lowercased() == (args["layout"] ?? "").lowercased() }) else {
                return "Unknown layout. Options: " + WindowLayout.allCases.map(\.rawValue).joined(separator: ", ")
            }
            if let problem = WindowManager.apply(layout) { return problem }
            return "Moved the front window to \(layout.rawValue)."

        case "set_volume":
            guard let percent = Double(args["percent"] ?? ""), (0...100).contains(percent) else { return "I need a volume from 0 to 100." }
            _ = await runProcess("/usr/bin/osascript", ["-e", "set volume output volume \(Int(percent))"])
            return "Volume set to \(Int(percent))%."

        case "set_dark_mode":
            let on = (args["on"] ?? "").lowercased() == "true"
            _ = await runProcess("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)"])
            return "Dark mode is \(on ? "on" : "off")."

        case "lofi":
            let player = LofiPlayer.shared
            switch (args["action"] ?? "").lowercased() {
            case "play": player.play(); return "Playing lofi."
            case "pause": player.pause(); return "Paused."
            case "next": player.next(); return "Next song."
            case "previous": player.previous(); return "Previous song."
            default: return "Use play, pause, next or previous."
            }

        case "screenshot":
            switch (args["mode"] ?? "area").lowercased() {
            case "fullscreen": ScreenshotService.shared.captureFullscreen()
            case "window": ScreenshotService.shared.captureWindow()
            default: ScreenshotService.shared.captureArea()
            }
            return "Started a screenshot."

        case "notify":
            Toast.show(args["text"] ?? "", near: nil)
            return "Shown."

        case "quit_app":
            let wanted = (args["name"] ?? "").lowercased()
            guard let app = NSWorkspace.shared.runningApplications.first(where: { ($0.localizedName ?? "").lowercased() == wanted }) else {
                return "\(args["name"] ?? "That app") isn't running."
            }
            app.terminate()
            return "Asked \(app.localizedName ?? "the app") to quit."

        case "move_to_trash":
            let path = ((args["path"] ?? "") as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return "There is no file at \(args["path"] ?? "")." }
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                return "Moved it to the Trash."
            } catch { return "Couldn't move it: \(error.localizedDescription)" }

        case "type_text":
            let text = args["text"] ?? ""
            let source = CGEventSource(stateID: .combinedSessionState)
            for chunk in text.utf16.chunked(16) {
                var units = Array(chunk)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    event?.post(tap: .cghidEventTap)
                }
            }
            return "Typed it."

        default:
            return "There is no tool called \(tool)."
        }
    }

    static func parseDate(_ text: String) -> Date? {
        let formats = ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"]
        for format in formats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = format
            if let date = f.date(from: text) { return date }
        }
        return ISO8601DateFormatter().date(from: text)
    }

    struct ProcessResult: Sendable { var output: String; var error: String; var status: Int32 }

    static func runProcess(_ path: String, _ arguments: [String], timeout: TimeInterval = 20) async -> ProcessResult {
        await Task.detached(priority: .userInitiated) { () -> ProcessResult in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
            process.environment = env
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return ProcessResult(output: "", error: "Couldn't start it.", status: -1) }
            let killer = DispatchWorkItem { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            async let o = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
            async let e = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
            let (od, ed) = await (o, e)
            process.waitUntilExit()
            killer.cancel()
            return ProcessResult(output: String(decoding: od.prefix(200_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                                 error: String(decoding: ed.prefix(50_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                                 status: process.terminationStatus)
        }.value
    }
}

private extension Collection {
    func chunked(_ size: Int) -> [[Element]] {
        var result: [[Element]] = []
        var current: [Element] = []
        for element in self {
            current.append(element)
            if current.count == size { result.append(current); current = [] }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
