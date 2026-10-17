import AppKit
import SwiftUI

/// Runs one script command: asks for its arguments, shows what it printed.
struct ScriptRunScreen: View {
    let id: String
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var library = ScriptLibrary.shared
    @State private var values: [String] = ["", "", ""]
    @State private var result: ScriptRunner.Result?
    @State private var running = false
    @State private var started = false
    @FocusState private var focusedField: Int?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                Image(systemName: library.command(id: id)?.icon ?? "terminal").font(.title3).frame(width: 28)
                Text(library.command(id: id)?.title ?? "Script").font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
            }

            if let command = library.command(id: id) {
                if !command.arguments.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(Array(command.arguments.enumerated()), id: \.offset) { index, placeholder in
                            TextField(placeholder, text: $values[index])
                                .textFieldStyle(.plain)
                                .padding(12)
                                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .focused($focusedField, equals: index)
                                .onSubmit { run(command) }
                                .accessibilityIdentifier("script-arg-\(index)")
                        }
                    }
                }

                ScrollView {
                    Group {
                        if running {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Running…").foregroundStyle(.secondary) }
                        } else if let result {
                            VStack(alignment: .leading, spacing: 8) {
                                if result.timedOut { Text("Stopped after 60 seconds.").foregroundStyle(.orange) }
                                if !result.output.isEmpty {
                                    Text(result.output).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                                        .accessibilityIdentifier("script-output")
                                }
                                if !result.errorOutput.isEmpty {
                                    Text(result.errorOutput).font(.system(size: 12, design: .monospaced)).foregroundStyle(.red.opacity(0.9))
                                        .textSelection(.enabled)
                                }
                                if result.output.isEmpty, result.errorOutput.isEmpty, !result.timedOut {
                                    Text(result.status == 0 ? "Finished with no output." : "Exited with status \(result.status).")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text(command.summary.isEmpty ? "Press Return to run." : command.summary).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 10) {
                    Button { run(command) } label: { Label(result == nil ? "Run" : "Run again", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(running)
                        .accessibilityIdentifier("script-run")
                    if let result, !result.output.isEmpty {
                        Button { copyToPasteboard(result.output); navigation.show("Copied") } label: { Label("Copy output", systemImage: "doc.on.doc") }
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([command.url]) } label: { Label("Show file", systemImage: "folder") }
                }
                .padding(.leading, 48)
            } else {
                Text("This script is no longer in the folder.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar(.hidden)
        .onAppear {
            library.refresh(force: true)
            guard let command = library.command(id: id), !started else { return }
            started = true
            if command.arguments.isEmpty { run(command) } else { focusedField = 0 }
        }
    }

    private func run(_ command: ScriptCommand) {
        guard !running else { return }
        running = true
        let arguments = Array(values.prefix(command.arguments.count))
        Task {
            let outcome = await ScriptRunner.run(command, arguments: arguments)
            result = outcome
            running = false
            switch command.mode {
            case .output: break
            case .copy:
                if outcome.status == 0, !outcome.output.isEmpty {
                    copyToPasteboard(outcome.output)
                    navigation.show("Copied")
                    try? await Task.sleep(for: .milliseconds(500))
                    dismiss()
                }
            case .silent:
                if outcome.status == 0 {
                    navigation.show(outcome.output.isEmpty ? "\(command.title) finished" : outcome.output)
                    try? await Task.sleep(for: .milliseconds(400))
                    dismiss()
                }
            }
        }
    }
}

/// Settings page: where scripts live and what was found.
struct ScriptSettings: View {
    @State private var library = ScriptLibrary.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Folder") {
                    Text(ScriptLibrary.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                HStack {
                    Spacer()
                    Button("Add Sample Scripts") { ScriptLibrary.shared.createSamples() }
                        .accessibilityIdentifier("scripts-samples")
                    Button("Refresh") { library.refresh(force: true) }
                    Button("Open Folder") { NSWorkspace.shared.open(ScriptLibrary.folder) }
                }
            } header: { Text("Scripts") } footer: {
                Text("Put a shell, Python, AppleScript, JavaScript or Ruby file in the folder and start it with a header such as “# @fluence.title Say Hello”. It then shows up in the launcher. Add “# @fluence.argument1 Name” to ask for input, and “# @fluence.mode copy” to copy what it prints. Scripts only run when you choose them.")
            }

            Section("Found") {
                if library.commands.isEmpty {
                    Text("No script commands yet.").foregroundStyle(.secondary)
                }
                ForEach(library.commands) { command in
                    HStack(spacing: 10) {
                        Image(systemName: command.icon).frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(command.title)
                            Text(command.url.lastPathComponent + (command.group.map { " · " + $0 } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(command.mode.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.settingsPage)
        .onAppear { library.refresh(force: true) }
    }
}

extension SettingsPane {
    @MainActor static let scripts = SettingsPane(
        id: "scripts", title: "Script Commands", symbol: "terminal", tint: .gray,
        group: "Mac & Windows", subtitle: "Turn your own scripts into launcher commands.",
        content: { AnyView(ScriptSettings()) }
    )
}
