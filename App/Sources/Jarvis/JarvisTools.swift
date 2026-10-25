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
        Tool(name: "set_brightness", description: "Set the screen brightness of the built-in display (not the sound volume).", arguments: "percent (0-100)"),
        Tool(name: "get_brightness", description: "Read the current screen brightness.", arguments: "none"),
        Tool(name: "set_dark_mode", description: "Turn dark mode on or off.", arguments: "on (true or false)"),
        Tool(name: "lofi", description: "Control the lofi player.", arguments: "action: play, pause, next or previous"),
        Tool(name: "screenshot", description: "Take a screenshot.", arguments: "mode: area, window or fullscreen"),
        Tool(name: "notify", description: "Show a short message on screen.", arguments: "text"),
        Tool(name: "quit_app", description: "Quit an application. Asks first.", arguments: "name"),
        Tool(name: "move_to_trash", description: "Move a file or folder to the Trash. Asks first.", arguments: "path"),
        Tool(name: "type_text", description: "Type text into whatever app is in front. Asks first.", arguments: "text"),
    ]

    /// The output volume before the last change Jarvis made, for "undo that".
    static var previousVolume: Int?

    static var allTools: [Tool] { catalog + JarvisFluenceTools.catalog + JarvisExtras.catalog + JarvisMore.catalog + JarvisToolBridge.catalog }

    // MARK: Apps by name

    /// Names of apps that are open now, then installed apps.
    static func appNames(installed: Bool = true) -> [String] {
        var names = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        if installed {
            for folder in ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"] {
                let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                names += items.filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
            }
        }
        var seen = Set<String>()
        return names.filter { seen.insert($0.lowercased()).inserted }
    }

    static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox",
        "com.brave.Browser", "com.microsoft.edgemac", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    /// The browser that "the browser" means: the one in front, otherwise the only one that is open.
    static func currentBrowserName() -> String? {
        if let front = NSWorkspace.shared.frontmostApplication, let id = front.bundleIdentifier, browserBundleIDs.contains(id) {
            return front.localizedName
        }
        let open = NSWorkspace.shared.runningApplications.filter { browserBundleIDs.contains($0.bundleIdentifier ?? "") }
        return open.count == 1 ? open[0].localizedName : nil
    }

    /// Turns what was said or guessed ("dia browser", "deer") into a real app name: open apps are preferred, then
    /// installed ones. Returns nil when nothing is close enough, so a wrong guess never quits the wrong app.
    static func resolveAppName(_ spoken: String) -> String? {
        var wanted = spoken.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // "the browser" with no name: the browser in front, else the only browser that is open.
        let generic = ["browser", "the browser", "web browser", "my browser", "the web browser", "the browser app", "browser app"]
        if generic.contains(wanted) { return currentBrowserName() }
        for noise in [" browser", " app", " application", "the "] { wanted = wanted.replacingOccurrences(of: noise, with: "") }
        wanted = wanted.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        let running = appNames(installed: false)
        let all = appNames()
        func distance(_ a: String, _ b: String) -> Int {
            let a = Array(a), b = Array(b)
            var row = Array(0...b.count)
            for i in 1...max(a.count, 1) where !a.isEmpty {
                var previous = row[0]
                row[0] = i
                for j in 1...max(b.count, 1) where !b.isEmpty {
                    let current = row[j]
                    row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                    previous = current
                }
            }
            return row[b.count]
        }
        for pool in [running, all] {
            if let exact = pool.first(where: { $0.lowercased() == wanted }) { return exact }
            if let prefix = pool.first(where: { $0.lowercased().hasPrefix(wanted) || wanted.hasPrefix($0.lowercased()) && $0.count >= 3 }) { return prefix }
            let limit = wanted.count <= 4 ? 1 : 2
            let close = pool.map { ($0, distance($0.lowercased(), wanted)) }.filter { $0.1 <= limit }.sorted { $0.1 < $1.1 }
            if let best = close.first { return best.0 }
        }
        return nil
    }

    // MARK: Being forgiving about what the model sends

    /// The argument names a tool expects, read from its description line.
    static func expectedArguments(_ tool: String) -> [String] {
        guard let entry = allTools.first(where: { $0.name == tool }), entry.arguments != "none" else { return [] }
        var names: [String] = [], current = "", depth = 0
        for ch in entry.arguments {
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            if ch == "," && depth == 0 { names.append(current); current = "" } else { current.append(ch) }
        }
        names.append(current)
        return names.map { segment in
            var name = segment
            if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
            if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
            return name.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    /// Maps a slightly wrong tool name ("open_application", "launch_app") to the closest real one, and a wrongly
    /// named argument ("app", "file", "url") to the one the tool expects, when there is only one way to read it.
    static func normalize(_ tool: String, _ args: [String: String]) -> (String, [String: String]) {
        var tool = tool.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        if !allTools.contains(where: { $0.name == tool }) {
            let aliases: [String: String] = [
                "launch_app": "open_app", "open_application": "open_app", "start_app": "open_app", "launch": "open_app",
                "google": "search_web", "web_search": "search_web", "search": "search_web", "browse": "open_url",
                "find_file": "search_files", "find_files": "find_files", "locate_file": "search_files",
                "remind": "add_reminder", "reminder": "add_reminder", "create_reminder": "add_reminder",
                "timer": "set_timer", "start_timer": "set_timer", "countdown": "set_timer",
                "volume": "set_volume", "mute": "set_volume", "brightness": "set_brightness", "screen_brightness": "set_brightness", "set_screen_brightness": "set_brightness", "dim_screen": "set_brightness", "dim": "set_brightness", "dark_mode": "set_dark_mode",
                "calendar": "calendar_today", "events": "calendar_today", "schedule": "calendar_today",
                "copy": "copy_to_clipboard", "clipboard": "read_clipboard", "paste": "read_clipboard",
                "shell": "run_shell", "terminal": "run_shell", "command": "run_shell", "bash": "run_shell",
                "move_window": "window_layout", "snap_window": "window_layout", "resize_window": "window_layout",
                "take_screenshot": "screenshot", "capture_screen": "screenshot", "close_app": "quit_app", "kill_app": "quit_app",
                "play_music": "music", "music_control": "music", "delete_file": "move_to_trash", "trash": "move_to_trash",
            ]
            if let mapped = aliases[tool] { tool = mapped }
            else {
                let words = Set(tool.split(separator: "_").map(String.init))
                var best: (name: String, score: Double)?
                for candidate in allTools.map(\.name) {
                    let other = Set(candidate.split(separator: "_").map(String.init))
                    let score = Double(words.intersection(other).count) / Double(max(1, words.union(other).count))
                    if best == nil || score > best!.score { best = (candidate, score) }
                }
                if let best, best.score >= 0.5 { tool = best.name }
            }
        }
        var args = args
        // App names from speech are often slightly off; settle them on a real app before anything is asked or done.
        if ["quit_app", "open_app"].contains(tool), let spoken = args["name"], let real = resolveAppName(spoken) {
            args["name"] = real
        }
        let expected = expectedArguments(tool)
        let missing = expected.filter { args[$0] == nil }
        let extra = args.keys.filter { !expected.contains($0) }
        if missing.count == 1, extra.count == 1, let key = extra.first, let value = args[key] {
            args.removeValue(forKey: key)
            args[missing[0]] = value
        } else if expected.count == 1, extra.count >= 1, args[expected[0]] == nil, let key = extra.first, let value = args[key] {
            args.removeValue(forKey: key)
            args[expected[0]] = value
        }
        return (tool, args)
    }

    /// The tools that are always listed to the model; the rest are offered when the request mentions them.
    private static let coreTools: Set<String> = [
        "now", "open_url", "search_web", "open_app", "open_file", "search_files", "set_timer", "add_reminder", "list_reminders",
        "calendar_today", "copy_to_clipboard", "read_clipboard", "run_shell", "window_layout", "set_volume", "set_brightness", "get_brightness", "set_dark_mode",
        "music", "lofi", "screenshot", "selected_text", "front_context", "read_url", "remember", "find_tools", "quit_app", "open_tool", "list_tools",
    ]

    /// A short list for the model: the core tools plus any whose name or description shares a word with the request or
    /// was used earlier. A shorter prompt means a faster answer, and `find_tools` reaches the rest.
    static func toolList(for request: String, used: Set<String>) -> String {
        let words = request.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }
        let stems = Set(words.map { String($0.prefix(5)) })
        var always: [Tool] = []
        var matched: [(tool: Tool, score: Int)] = []
        for tool in allTools {
            if coreTools.contains(tool.name) || used.contains(tool.name) { always.append(tool); continue }
            let haystack = (tool.name.replacingOccurrences(of: "_", with: " ") + " " + tool.description).lowercased()
            let hay = Set(haystack.split { !$0.isLetter }.map { String($0.prefix(5)) })
            let score = stems.intersection(hay).count
            if score > 0 { matched.append((tool, score)) }
        }
        // Tools that share the most words with the request come first, so a long tool list never cuts off the best fit.
        let best = matched.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }.map(\.element.tool)
        return (always + best).prefix(48).map { "- \($0.name)(\($0.arguments)): \($0.description)" }.joined(separator: "\n")
    }

    static var toolList: String {
        allTools.map { "- \($0.name)(\($0.arguments)): \($0.description)" }.joined(separator: "\n")
    }

    /// Plain-language description of a call, for the confirmation card and the transcript.
    static func describe(_ tool: String, _ args: [String: String]) -> String {
        if let text = JarvisFluenceTools.describe(tool, args) ?? JarvisExtras.describe(tool, args) ?? JarvisMore.describe(tool, args) ?? JarvisToolBridge.describe(tool, args) { return text }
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
        let base = baseRisk(tool, args)
        if case .blocked = base { return base }
        switch JarvisPolicy.setting(for: tool) {
        case .never: return .blocked("You turned this tool off in Jarvis settings.")
        case .ask:
            if case .confirm = base { return base }
            return .confirm("You set this tool to always ask.")
        case .allow:
            // Shell commands keep their own safety checks; for everything else a yes isn't needed any more.
            if tool == "run_shell" || tool == "move_to_trash" { return base }
            return .safe
        case .standard: return base
        }
    }

    private static func baseRisk(_ tool: String, _ args: [String: String]) -> JarvisRisk {
        if JarvisFluenceTools.names.contains(tool) { return JarvisFluenceTools.risk(tool, args) }
        if JarvisExtras.names.contains(tool) { return JarvisExtras.risk(tool, args) }
        if JarvisMore.names.contains(tool) { return JarvisMore.risk(tool, args) }
        if JarvisToolBridge.names.contains(tool) { return JarvisToolBridge.risk(tool, args) }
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
    /// Runs a tool and records it in the activity list, with an undo for the actions that can be taken back.
    static func run(_ tool: String, _ args: [String: String]) async -> String {
        let undo = await JarvisActivity.prepareUndo(tool, args)
        let result = await runUnrecorded(tool, args)
        var finalUndo = undo
        if tool == "set_timer", let timer = TimerService.shared.timers.last {
            let id = timer.id
            finalUndo = { TimerService.shared.cancel(id) }
        }
        JarvisActivity.shared.record(tool: tool, args: args, outcome: result, undo: finalUndo)
        return result
    }

    private static func runUnrecorded(_ tool: String, _ args: [String: String]) async -> String {
        if JarvisExtras.isPrivate, JarvisExtras.privateBlocked.contains(tool) || JarvisToolBridge.privateBlockedNames.contains(tool) { return "Private mode is on, so I won't read that." }
        if JarvisFluenceTools.names.contains(tool) { return await JarvisFluenceTools.run(tool, args) }
        if JarvisExtras.names.contains(tool) { return await JarvisExtras.run(tool, args) }
        if JarvisMore.names.contains(tool) { return await JarvisMore.run(tool, args) }
        if JarvisToolBridge.names.contains(tool) { return await JarvisToolBridge.run(tool, args) }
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
            let current = await runProcess("/usr/bin/osascript", ["-e", "output volume of (get volume settings)"])
            if let value = Int(current.output) { previousVolume = value }
            _ = await runProcess("/usr/bin/osascript", ["-e", "set volume output volume \(Int(percent))"])
            return "Volume set to \(Int(percent))%."

        case "set_brightness":
            guard let percent = Double(args["percent"] ?? ""), (0...100).contains(percent) else { return "I need a brightness from 0 to 100." }
            guard SystemLevels.brightness != nil else { return "I can't change the brightness of this display from software. Only the Mac's built-in display supports it." }
            SystemLevels.brightness = percent / 100
            let now = Int(((SystemLevels.brightness ?? percent / 100) * 100).rounded())
            return "Screen brightness set to \(now)%."

        case "get_brightness":
            guard let level = SystemLevels.brightness else { return "I can't read the brightness of this display." }
            return "Screen brightness is \(Int((level * 100).rounded()))%."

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
                var trashed: NSURL?
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &trashed)
                JarvisExtras.noteTrashed(original: URL(fileURLWithPath: path), trash: trashed as URL?)
                return "Moved it to the Trash. I can put it back if you ask."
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

    static func runProcess(_ path: String, _ arguments: [String], timeout: TimeInterval = 20, directory: URL? = nil) async -> ProcessResult {
        await Task.detached(priority: .userInitiated) { () -> ProcessResult in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            if let directory { process.currentDirectoryURL = directory }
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
