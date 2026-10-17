import AppKit
import FluenceTools
import SwiftUI

/// Pipes text through steps typed with `|`: `clipboard | trim | upper | paste`. The first part is the text (or the word
/// `clipboard`); each step after it transforms the result; the last may be `copy` (the default) or `paste`. A
/// `script:name` step runs a script from the Scripts folder with the text as its argument, and asks first.
enum CommandChain {
    struct Step: Identifiable {
        let id: String
        let names: [String]
        let help: String
        let run: @Sendable (String) -> String?
    }

    static let steps: [Step] = {
        var list: [Step] = TextTransform.allCases.map { transform in
            let key = transform.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
            let short: [String] = switch transform {
            case .uppercase: ["upper", "uppercase"]
            case .lowercase: ["lower", "lowercase"]
            case .titleCase: ["title"]
            case .camelCase: ["camel"]
            case .snakeCase: ["snake"]
            case .kebabCase: ["kebab"]
            case .trimmed: ["trim"]
            case .singleLine: ["oneline", "join"]
            case .sorted: ["sort"]
            case .unique: ["unique", "dedupe"]
            }
            return Step(id: key, names: short, help: transform.rawValue) { transform.apply($0) }
        }
        list += [
            Step(id: "base64", names: ["b64", "base64"], help: "Base64 encode") { DevUtils.base64Encode($0) },
            Step(id: "unbase64", names: ["unb64", "unbase64", "b64d"], help: "Base64 decode") { DevUtils.base64Decode($0) },
            Step(id: "urlencode", names: ["urlencode", "urle"], help: "URL encode") { DevUtils.urlEncode($0) },
            Step(id: "urldecode", names: ["urldecode", "urld"], help: "URL decode") { DevUtils.urlDecode($0) },
            Step(id: "json", names: ["json", "prettyjson"], help: "JSON, formatted") { DevUtils.jsonFormat($0) },
            Step(id: "minjson", names: ["minjson", "jsonmin"], help: "JSON, minified") { DevUtils.jsonMinify($0) },
            Step(id: "reverse", names: ["reverse"], help: "Reverse the lines") { $0.split(separator: "\n", omittingEmptySubsequences: false).reversed().joined(separator: "\n") },
            Step(id: "commas", names: ["commas", "csv"], help: "Lines to a comma list") {
                $0.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            },
            Step(id: "lines", names: ["lines", "split"], help: "Comma list to lines") {
                $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            },
            Step(id: "quote", names: ["quote"], help: "Wrap each line in quotes") {
                $0.split(separator: "\n", omittingEmptySubsequences: false).map { "\"\($0)\"" }.joined(separator: "\n")
            },
            Step(id: "count", names: ["count"], help: "Characters, words and lines") {
                "\($0.count) characters · \($0.split(whereSeparator: \.isWhitespace).count) words · \($0.split(separator: "\n", omittingEmptySubsequences: false).count) lines"
            },
        ]
        list += DevUtils.HashKind.allCases.map { kind in
            Step(id: "hash-" + kind.rawValue, names: [kind.rawValue.lowercased().replacingOccurrences(of: "-", with: "")], help: kind.rawValue + " hash") { DevUtils.hash($0, kind) }
        }
        return list
    }()

    static func step(named name: String) -> Step? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        return steps.first { $0.names.contains(key) }
    }

    /// `--chain-selftest`: logs what a few chains produce.
    @MainActor static func selfTest() {
        let cases: [(String, String)] = [("hello world | upper", "HELLO WORLD"), ("b\na\nb | sort | unique | commas", "a, b"),
                                        ("Hello | base64 | unbase64 | lower", "hello"), ("abc | nonsense", "abc")]
        for (query, expected) in cases {
            let got = evaluate(query)
            NSLog("chain-selftest: %@ -> %@ %@", query, got?.text ?? "nil", got?.text == expected ? "PASS" : "FAIL(\(got?.problem ?? ""))")
        }
    }

    enum Ending { case copy, paste }

    struct Outcome {
        var text: String
        var ending: Ending = .copy
        /// Script names still to run (after the preview), each of which asks before it runs.
        var scripts: [String] = []
        var problem: String?
        var applied: [String] = []
    }

    /// Runs every built-in step; scripts are collected for the run.
    @MainActor static func evaluate(_ query: String) -> Outcome? {
        let parts = query.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { return nil }
        let first = parts[0]
        var text = (first.lowercased() == "clipboard" || first.lowercased() == "clip" || first.isEmpty)
            ? (NSPasteboard.general.string(forType: .string) ?? "") : first
        var outcome = Outcome(text: text)
        for raw in parts.dropFirst() where !raw.isEmpty {
            let lower = raw.lowercased()
            if lower == "paste" { outcome.ending = .paste; continue }
            if lower == "copy" { outcome.ending = .copy; continue }
            if lower.hasPrefix("script:") {
                outcome.scripts.append(String(raw.dropFirst(7)).trimmingCharacters(in: .whitespaces))
                continue
            }
            guard outcome.scripts.isEmpty else { outcome.problem = "Steps after a script run after it, so they are skipped in the preview."; continue }
            guard let step = step(named: raw), let result = step.run(text) else {
                outcome.problem = "Unknown step “\(raw)”"
                continue
            }
            text = result
            outcome.applied.append(step.help)
        }
        outcome.text = text
        return outcome
    }

    /// Finishes a chain: runs any scripts (each confirmed), then copies or pastes the result.
    @MainActor static func finish(_ query: String, dismiss: @escaping () -> Void) {
        guard var outcome = evaluate(query) else { return }
        Task { @MainActor in
            for name in outcome.scripts {
                ScriptLibrary.shared.refresh(force: true)
                guard let command = ScriptLibrary.shared.commands.first(where: {
                    $0.url.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame || $0.title.caseInsensitiveCompare(name) == .orderedSame
                }) else { NSSound.beep(); return }
                guard FluenceActions.confirm(String(localized: "Run the script “\(command.title)”?"),
                                             detail: command.url.path + "\n" + String(localized: "It receives the text as its argument."),
                                             source: String(localized: "a command chain")) else { return }
                let result = await ScriptRunner.run(command, arguments: [outcome.text])
                guard result.status == 0 else { NSSound.beep(); return }
                outcome.text = result.output.trimmingCharacters(in: .newlines)
            }
            switch outcome.ending {
            case .copy: copyToPasteboard(outcome.text); dismiss()
            case .paste: TextInsertion.deliver(outcome.text, dismiss: dismiss)
            }
        }
    }
}

struct CommandChainScreen: View {
    let dismiss: () -> Void

    var body: some View {
        ItemListScreen(prompt: "clipboard | trim | upper | paste", empty: "", leading: "Steps are separated by |") { query in
            guard let outcome = CommandChain.evaluate(query) else {
                var rows = [ToolItem(id: "intro", title: "Type text or “clipboard”, then | and a step", subtitle: "For example: clipboard | sort | unique | copy",
                                     icon: .symbol("arrow.triangle.branch")) {}]
                for step in CommandChain.steps {
                    rows.append(ToolItem(id: "step-" + step.id, title: step.names.joined(separator: ", "), subtitle: step.help, icon: .symbol("chevron.right")) {})
                }
                rows.append(ToolItem(id: "step-paste", title: "paste, copy", subtitle: "How the chain ends (copy is the default)", icon: .symbol("chevron.right")) {})
                rows.append(ToolItem(id: "step-script", title: "script:name", subtitle: "Runs a script with the text as its argument; asks first", icon: .symbol("terminal")) {})
                return rows
            }
            let preview = outcome.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? outcome.text
            var subtitle = outcome.applied.isEmpty ? "No steps yet" : outcome.applied.joined(separator: " → ")
            if !outcome.scripts.isEmpty { subtitle += " → run script \(outcome.scripts.joined(separator: ", ")) (asks first)" }
            subtitle += outcome.ending == .paste ? " · ↩ pastes" : " · ↩ copies"
            var rows = [ToolItem(id: "result", title: String(preview.prefix(140)).isEmpty ? "(empty)" : String(preview.prefix(140)), subtitle: subtitle,
                                 icon: .symbol("arrow.triangle.branch")) { CommandChain.finish(query, dismiss: dismiss) }]
            if let problem = outcome.problem {
                rows.append(ToolItem(id: "problem", title: problem, subtitle: "Steps: " + CommandChain.steps.flatMap(\.names).sorted().joined(separator: ", "),
                                     icon: .symbol("exclamationmark.triangle")) {})
            }
            return rows
        }
    }
}

extension LauncherTool {
    @MainActor static let commandChain = LauncherTool(
        id: "command-chain", title: "Command Chain", summary: "Pipe clipboard text through steps: trim, sort, encode, scripts, then paste",
        symbol: "arrow.triangle.branch", tint: .indigo, keywords: ["pipe", "chain", "transform", "pipeline", "clipboard transform", "workflow"],
        screen: { dismiss in AnyView(CommandChainScreen(dismiss: dismiss)) }
    )
}
