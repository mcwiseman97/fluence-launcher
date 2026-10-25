import AppKit
import FluenceTools
import Foundation

/// A command a tool offers Jarvis. A tool lists these in `LauncherTool.jarvis`; everything else (the model's tool list,
/// the confirmation card, private mode, the activity log, the per-tool permission rows in Jarvis settings) is built from
/// them, so a new tool needs no change inside Jarvis.
///
/// The screens' own safety steps stay in the screens: a command may open a tool, fill it in and read what it found, but
/// nothing here applies a rename, moves a file to the Trash or accepts a code fix. Those still need a click on the
/// tool's own confirmation.
struct JarvisToolCommand {
    /// Lowercase with underscores, like every Jarvis tool.
    let name: String
    /// What the model reads to decide when to use it. Say what it is for in the words a person would use.
    let description: String
    let arguments: String
    var risk: @MainActor ([String: String]) -> JarvisRisk = { _ in .safe }
    /// The plain-language line on the card and in the transcript.
    var describe: (@MainActor ([String: String]) -> String)?
    /// The result holds text from a web page or a file, so a risky call straight after it asks first.
    var untrusted = false
    /// Reads the browser, a web page or the person's files, so private mode turns it off.
    var readsPrivate = false
    let run: @MainActor ([String: String]) async -> String
}

/// Jarvis's side of the tool registry: turns every tool's declared commands, plus a generic "open any tool by name",
/// into Jarvis tools.
@MainActor
enum JarvisToolBridge {
    static let all: [JarvisToolCommand] = {
        var seen = Set<String>()
        return (generic + ToolRegistry.tools.flatMap(\.jarvis)).filter { seen.insert($0.name).inserted }
    }()

    static let catalog: [JarvisTools.Tool] = all.map { .init(name: $0.name, description: $0.description, arguments: $0.arguments) }
    static let names = Set(all.map(\.name))
    static let untrustedNames = Set(all.filter(\.untrusted).map(\.name))
    static let privateBlockedNames = Set(all.filter(\.readsPrivate).map(\.name))

    private static func command(_ tool: String) -> JarvisToolCommand? { all.first { $0.name == tool } }

    static func risk(_ tool: String, _ args: [String: String]) -> JarvisRisk { command(tool)?.risk(args) ?? .safe }
    static func describe(_ tool: String, _ args: [String: String]) -> String? { command(tool)?.describe?(args) }
    static func run(_ tool: String, _ args: [String: String]) async -> String {
        guard let command = command(tool) else { return "I don't have that tool." }
        return await command.run(args)
    }

    // MARK: Opening any tool

    private static let generic: [JarvisToolCommand] = [
        JarvisToolCommand(
            name: "open_tool",
            description: "Open one of Fluence's own tools by name (Page Audit, Code Audit, Responsive Preview, Image Prep, Git, Smart Rename, Disk Explorer, Whiteboard, Markdown, Cheatsheet, Web Reference, Mock API, Calculator & Converter, and every other tool). Use list_tools to see what exists.",
            arguments: "name",
            describe: { "Open the tool “\($0["name"] ?? "")”" },
            run: { openTool($0["name"] ?? "") }
        ),
        JarvisToolCommand(
            name: "list_tools",
            description: "List Fluence's built-in tools and what each is for, optionally only those matching a word. Also says which have their own Jarvis commands.",
            arguments: "query (optional)",
            run: { listTools($0["query"] ?? "") }
        ),
    ]

    /// Finds the tool a person means from what they said: its name, its id or one of its search words.
    static func resolve(_ spoken: String) -> LauncherTool? {
        var wanted = spoken.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for noise in ["open ", "the ", " tool", " screen"] { wanted = wanted.replacingOccurrences(of: noise, with: " ") }
        wanted = wanted.split(separator: " ").joined(separator: " ")
        guard !wanted.isEmpty else { return nil }
        let words = Set(wanted.split(separator: " ").map(String.init).filter { $0.count >= 3 })
        var best: (tool: LauncherTool, score: Int)?
        for tool in ToolRegistry.tools where tool.directAction == nil && !tool.id.hasPrefix("jarvis") {
            let title = tool.title.lowercased(), id = tool.id.replacingOccurrences(of: "-", with: " ")
            var score = 0
            if wanted == title || wanted == id || wanted == tool.id { score = 100 }
            else if title.contains(wanted) || (title.count >= 4 && wanted.contains(title)) { score = 80 }
            else if tool.keywords.contains(where: { $0.lowercased() == wanted }) { score = 70 }
            else {
                let own = Set((title + " " + tool.keywords.joined(separator: " ")).split { !$0.isLetter && !$0.isNumber }.map { String($0).lowercased() })
                score = 12 * words.intersection(own).count
            }
            if score > (best?.score ?? 19) { best = (tool, score) }
        }
        return best?.tool
    }

    private static func openTool(_ spoken: String) -> String {
        guard let tool = resolve(spoken) else { return "I couldn't find a tool called “\(spoken)”. list_tools shows what there is." }
        guard ToolSettings.shared.isEnabled(tool) else { return "\(tool.title) is switched off. It can be turned on in Settings." }
        AppDelegate.shared?.ensureToolOpen(tool.id)
        let extra = tool.jarvis.isEmpty ? "" : " I can also run it for you: " + tool.jarvis.map(\.name).joined(separator: ", ") + "."
        return "Opened \(tool.title)." + extra
    }

    private static func listTools(_ query: String) -> String {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 }
        var lines: [String] = []
        for tool in ToolRegistry.tools where tool.directAction == nil && !tool.id.hasPrefix("jarvis") && ToolSettings.shared.isEnabled(tool) {
            let haystack = (tool.title + " " + tool.summary + " " + tool.keywords.joined(separator: " ")).lowercased()
            guard words.isEmpty || words.contains(where: { haystack.contains($0) }) else { continue }
            let jarvis = tool.jarvis.isEmpty ? "" : " [Jarvis: " + tool.jarvis.map(\.name).joined(separator: ", ") + "]"
            lines.append("- \(tool.title): \(tool.summary)\(jarvis)")
        }
        return lines.isEmpty ? "No tool matched." : lines.prefix(40).joined(separator: "\n")
    }
}

// MARK: - Helpers the commands share

@MainActor
enum JarvisToolKit {
    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }

    static func expandedPath(_ raw: String) -> String {
        (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    /// Why a file or folder can't be handed to a tool, or nil when it can.
    static func protectedReason(_ path: String) -> String? {
        if JarvisSafety.isProtectedPath(path) || JarvisMore.blockedNames.contains(where: { path.contains($0) }) { return "That location is protected." }
        return nil
    }

    /// An http or https address, adding the scheme when it was left off (http for localhost, https otherwise).
    static func webURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let host = text.split(separator: "/").first.map(String.init) ?? ""
            text = ((host.hasPrefix("localhost") || host.hasPrefix("127.")) ? "http://" : "https://") + text
        }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Shows a tool's screen (without hiding it if it is already showing).
    static func show(_ toolID: String) {
        AppDelegate.shared?.ensureToolOpen(toolID)
    }

    /// Lets a screen that was just opened run its own on-appear work before the command changes what it holds.
    static func settle(_ milliseconds: Int = 700) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Polls until the condition holds or the time is up. Returns whether it held.
    static func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return condition()
    }

    static func yes(_ value: String?) -> Bool {
        ["yes", "true", "1", "on", "y"].contains((value ?? "").lowercased())
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    // MARK: The browser's front tab

    private static let chromeLike: Set<String> = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "company.thebrowser.dia",
    ]

    /// The address and title of the page in the browser's front tab. A problem is a sentence Jarvis can say.
    static func browserTab() async -> (url: URL?, title: String, browser: String, problem: String?) {
        let running = NSWorkspace.shared.runningApplications
        var app = NSWorkspace.shared.frontmostApplication.flatMap { JarvisTools.browserBundleIDs.contains($0.bundleIdentifier ?? "") ? $0 : nil }
        if app == nil {
            let open = running.filter { JarvisTools.browserBundleIDs.contains($0.bundleIdentifier ?? "") }
            if open.count == 1 { app = open[0] }
            else if open.isEmpty { return (nil, "", "", "No browser is open. Tell me the address to use.") }
            else { return (nil, "", "", "More than one browser is open and I can't tell which page you mean. Bring the browser to the front or tell me the address.") }
        }
        guard let app, let id = app.bundleIdentifier else { return (nil, "", "", "I can't tell which browser is in use.") }
        let name = app.localizedName ?? "the browser"
        let script: String
        if id == "com.apple.Safari" {
            script = "tell application id \"\(id)\" to return (URL of current tab of front window) & linefeed & (name of current tab of front window)"
        } else if chromeLike.contains(id) {
            script = "tell application id \"\(id)\" to return (URL of active tab of front window) & linefeed & (title of active tab of front window)"
        } else {
            return (nil, "", name, "\(name) doesn't share its page address with me. Tell me the address to use.")
        }
        let result = await JarvisTools.runProcess("/usr/bin/osascript", ["-e", script], timeout: 6)
        guard result.status == 0, !result.output.isEmpty else {
            return (nil, "", name, "I couldn't read the page address from \(name). It may need Automation access for Fluence in System Settings, or it has no window open.")
        }
        let lines = result.output.split(separator: "\n", maxSplits: 1).map(String.init)
        guard let url = webURL(lines.first ?? "") else {
            return (nil, lines.count > 1 ? lines[1] : "", name, "The front tab of \(name) isn't a web page I can check (\(clip(lines.first ?? "", 80))).")
        }
        return (url, lines.count > 1 ? lines[1] : "", name, nil)
    }

    /// The address to work on: the one given, otherwise the browser's front tab.
    static func pageAddress(_ args: [String: String]) async -> (url: URL?, from: String, problem: String?) {
        let given = (args["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !given.isEmpty {
            guard let url = webURL(given) else { return (nil, "", "Only http and https addresses work here.") }
            // A site's bare address ("example.github.io") given while that site is open in the front tab means the
            // page in the tab, not the site's home page.
            let path = url.path
            if path.isEmpty || path == "/" || url.query == nil {
                let tab = await browserTab()
                if let open = tab.url, open.host?.lowercased() == url.host?.lowercased(), open.port == url.port,
                   open.path.hasPrefix(path == "/" ? "" : path) {
                    return (open, "the \(tab.browser) tab “\(clip(tab.title, 60))”", nil)
                }
            }
            return (url, "", nil)
        }
        let tab = await browserTab()
        guard let url = tab.url else { return (nil, "", tab.problem) }
        return (url, "the \(tab.browser) tab “\(clip(tab.title, 60))”", nil)
    }
}
