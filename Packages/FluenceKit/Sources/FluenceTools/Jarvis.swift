import Foundation

/// What the assistant asked for in one step: use a tool with arguments, or give the final answer.
public enum JarvisStep: Equatable, Sendable {
    case call(tool: String, args: [String: String], say: String?)
    case final(String)
}

public enum JarvisParser {
    /// Reads one step from the model's reply. The reply should be a single JSON object
    /// (`{"tool": …, "args": {…}, "say": …}` or `{"final": …}`), possibly wrapped in a code fence or prose. Anything
    /// that isn't JSON is treated as the final answer, so a chatty model still gets through.
    public static func parse(_ reply: String) -> JarvisStep {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = firstObject(in: text),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .final(text)
        }
        if let final = object["final"] as? String { return .final(final) }
        if let tool = object["tool"] as? String, !tool.isEmpty {
            var args: [String: String] = [:]
            for (key, value) in (object["args"] as? [String: Any]) ?? [:] {
                switch value {
                case let s as String: args[key] = s
                case let n as NSNumber: args[key] = n.stringValue
                case let b as Bool: args[key] = b ? "true" : "false"
                default: break
                }
            }
            return .call(tool: tool, args: args, say: object["say"] as? String)
        }
        return .final(text)
    }

    /// The first balanced `{ … }` in `text`, respecting strings.
    static func firstObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let c = text[index]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
            } else if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return String(text[start...index]) }
            }
            index = text.index(after: index)
        }
        return nil
    }
}

public enum JarvisRisk: Equatable, Sendable {
    case safe
    /// Needs a yes from the person, with the reason shown.
    case confirm(String)
    /// Never runs.
    case blocked(String)
}

public enum JarvisSafety {
    /// Commands that only read. Everything else needs a yes.
    private static let readOnly: Set<String> = [
        "ls", "cat", "head", "tail", "pwd", "date", "whoami", "uname", "df", "du", "uptime", "ps", "echo", "wc", "grep",
        "sw_vers", "system_profiler", "which", "id", "hostname", "printenv", "env", "file", "stat", "basename", "dirname",
        "sort", "uniq", "cut", "tr", "awk", "sed", "diff", "cal", "ioreg", "mdfind", "mdls", "lsof", "netstat", "ifconfig",
        "ping", "dig", "nslookup", "vm_stat", "top", "pmset", "defaults", "caffeinate", "say", "open", "pbpaste",
    ]

    private static let blockedPatterns: [(pattern: String, reason: String)] = [
        (#"(^|[\s;&|])sudo(\s|$)"#, "It would run as the administrator."),
        (#"(^|[\s;&|])rm\s+(-[a-zA-Z]*\s+)*-[a-zA-Z]*[rR][a-zA-Z]*\s+(-[a-zA-Z]*\s+)*(/|~|\$HOME|\*|\.)(\s|$|/\*)"#, "It would delete a whole folder tree."),
        (#"(^|[\s;&|])rm\s+-[a-zA-Z]*[rR][a-zA-Z]*f?\s+/"#, "It would delete from the root of the disk."),
        (#"(^|[\s;&|])(mkfs|fdisk|diskutil\s+(erase|reformat|partition|secureErase|apfs\s+delete))"#, "It would erase a disk."),
        (#"(^|[\s;&|])dd\s+.*of=/dev/"#, "It would write straight onto a disk."),
        (#">\s*/dev/(r?disk|sd)"#, "It would write straight onto a disk."),
        (#":\(\)\s*\{"#, "That is a fork bomb."),
        (#"(curl|wget)[^|;]*\|\s*(sudo\s+)?(ba|z|da)?sh"#, "It would run a downloaded script without a look."),
        (#"(^|[\s;&|])(shutdown|reboot|halt|poweroff)(\s|$)"#, "It would shut the Mac down."),
        (#"(^|[\s;&|])chmod\s+(-[a-zA-Z]+\s+)*[0-7]*7[0-7]*\s+/(\s|$)"#, "It would change permissions on the whole disk."),
        (#"(^|[\s;&|])(launchctl\s+(unload|remove|bootout)|csrutil|nvram|spctl\s+--master-disable)"#, "It would change protected system settings."),
        (#"(^|[\s;&|])(security\s+(delete|add|import|export)|dscl\s+.*-(delete|create))"#, "It would touch passwords or accounts."),
        (#"(\.ssh/|\.aws/|\.gnupg/|Keychains)"#, "It would touch keys or credentials."),
    ]

    /// How risky a shell command is. Blocked patterns win; a command made only of read-only parts is safe;
    /// everything else asks first.
    public static func shell(_ command: String) -> JarvisRisk {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .blocked("The command is empty.") }
        for (pattern, reason) in blockedPatterns where text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
            return .blocked(reason)
        }
        // Writing, chaining into unknown things, or substitutions mean it isn't plainly a read.
        if text.contains(">") || text.contains("`") || text.contains("$(") { return .confirm("It writes or runs something nested.") }
        let segments = text.split(whereSeparator: { "|;&\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for segment in segments {
            var words = segment.split(separator: " ").map(String.init)
            while let first = words.first, first.contains("="), !first.hasPrefix("-") { words.removeFirst() }   // VAR=value cmd
            guard let name = words.first.map({ ($0 as NSString).lastPathComponent }) else { return .confirm("It runs a command.") }
            guard readOnly.contains(name) else { return .confirm("It runs \(name), which can change things.") }
            // A few "read-only" tools can still write or run other programs.
            let joined = words.joined(separator: " ")
            if name == "defaults", !(words.contains("read") || words.contains("read-type")) { return .confirm("It changes a setting.") }
            if name == "sed", words.contains(where: { $0.hasPrefix("-i") }) { return .confirm("It edits a file in place.") }
            if name == "awk" || name == "find" { return .confirm("It can run other commands.") }
            if name == "open", joined.contains("-a ") == false, !joined.contains("http") { continue }
            if name == "top" || name == "ping" { continue }
        }
        return .safe
    }

    /// Tools that always ask, however they are called.
    public static let alwaysConfirm: Set<String> = ["run_shell", "run_script", "quit_app", "type_text", "move_to_trash", "run_applescript"]

    /// Whether a path is somewhere the assistant must not delete from or write to.
    public static func isProtectedPath(_ path: String) -> Bool {
        let p = (path as NSString).standardizingPath
        let home = NSHomeDirectory()
        let protectedRoots = ["/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/Applications", "/etc", "/var",
                              home + "/Library", home + "/.ssh", home + "/.aws", home + "/.gnupg"]
        if p == "/" || p == home { return true }
        return protectedRoots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
}
