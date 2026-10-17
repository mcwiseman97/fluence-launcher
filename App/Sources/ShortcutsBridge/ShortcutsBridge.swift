import AppKit
import Foundation
import Observation
import SwiftUI

/// The shortcuts in the Shortcuts app, listed and run through Apple's `shortcuts` command.
@MainActor
@Observable
final class ShortcutsLibrary {
    static let shared = ShortcutsLibrary()

    private(set) var names: [String] = []
    private(set) var loaded = false
    @ObservationIgnored private var lastLoad = Date.distantPast
    @ObservationIgnored private var loading = false

    nonisolated static let tool = "/usr/bin/shortcuts"
    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool) }

    /// Reads the list again when it is more than half a minute old.
    func refresh(force: Bool = false) {
        guard Self.isAvailable, !loading, force || Date().timeIntervalSince(lastLoad) > 30 else { return }
        loading = true
        Task {
            let output = await Self.capture(arguments: ["list"])
            names = output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            loaded = true
            lastLoad = Date()
            loading = false
        }
    }

    nonisolated private static func capture(arguments: [String]) async -> String {
        await Task.detached(priority: .utility) { () -> String in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return "" }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    struct Outcome: Sendable {
        var output: String
        var error: String
        var ok: Bool
    }

    /// Runs a shortcut, with optional text as its input, and returns any text it produced.
    nonisolated static func run(_ name: String, input: String?) async -> Outcome {
        await Task.detached(priority: .userInitiated) { () -> Outcome in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FluenceShortcuts-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let outputFile = folder.appendingPathComponent("output.txt")
            var arguments = ["run", name, "--output-path", outputFile.path, "--output-type", "public.plain-text"]
            if let input, !input.isEmpty {
                let inputFile = folder.appendingPathComponent("input.txt")
                try? input.write(to: inputFile, atomically: true, encoding: .utf8)
                arguments += ["--input-path", inputFile.path]
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let err = Pipe()
            process.standardError = err
            process.standardOutput = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return Outcome(output: "", error: error.localizedDescription, ok: false) }
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = (try? String(contentsOf: outputFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return Outcome(output: text, error: message, ok: process.terminationStatus == 0)
        }.value
    }
}

/// Asks for optional input, runs the shortcut and shows what it returned.
struct ShortcutRunScreen: View {
    let name: String
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @State private var input = ""
    @State private var outcome: ShortcutsLibrary.Outcome?
    @State private var running = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                Image(systemName: "square.stack.3d.up.fill").font(.title3).frame(width: 28)
                Text(name).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
            }

            HStack(spacing: 8) {
                TextField("Input for the shortcut (optional)", text: $input)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { run() }
                    .accessibilityIdentifier("shortcut-input")
                Button("Use clipboard") { input = NSPasteboard.general.string(forType: .string) ?? "" }
                    .buttonStyle(.borderless)
            }
            .padding(12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            ScrollView {
                Group {
                    if running {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Running…").foregroundStyle(.secondary) }
                    } else if let outcome {
                        VStack(alignment: .leading, spacing: 8) {
                            if !outcome.output.isEmpty {
                                Text(outcome.output).font(.system(size: 13)).textSelection(.enabled)
                                    .accessibilityIdentifier("shortcut-output")
                            }
                            if !outcome.ok {
                                Text(outcome.error.isEmpty ? "The shortcut didn't finish." : outcome.error)
                                    .font(.callout).foregroundStyle(.red.opacity(0.9)).textSelection(.enabled)
                            } else if outcome.output.isEmpty {
                                Text("Finished.").foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Press Return to run it. Anything it returns is shown here.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button { run() } label: { Label(outcome == nil ? "Run" : "Run again", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).disabled(running)
                    .accessibilityIdentifier("shortcut-run")
                if let outcome, !outcome.output.isEmpty {
                    Button { copyToPasteboard(outcome.output); navigation.show("Copied") } label: { Label("Copy output", systemImage: "doc.on.doc") }
                }
                Spacer()
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app")) } label: {
                    Label("Open Shortcuts", systemImage: "arrow.up.forward.app")
                }
            }
            .padding(.leading, 48)
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
    }

    private func run() {
        guard !running else { return }
        running = true
        let text = input
        Task {
            outcome = await ShortcutsLibrary.run(name, input: text)
            running = false
        }
    }
}

extension LauncherTool {
    @MainActor static let appleShortcuts = LauncherTool(
        id: "apple-shortcuts", title: "Apple Shortcuts", summary: "Run any of your Apple Shortcuts, with input and output",
        symbol: "square.stack.3d.up.fill", tint: .gray,
        keywords: ["shortcuts", "shortcut", "automation", "workflow", "run shortcut"],
        screen: { dismiss in AnyView(ShortcutsListScreen(dismiss: dismiss)) }
    )
}

struct ShortcutsListScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var library = ShortcutsLibrary.shared

    var body: some View {
        ItemListScreen(prompt: "Search your shortcuts", empty: library.loaded ? "You have no shortcuts yet. Create one in the Shortcuts app." : "Loading…",
                       refresh: .seconds(1)) { query in
            let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
            return library.names
                .filter { needle.isEmpty || $0.lowercased().contains(needle) }
                .map { name in
                    ToolItem(id: "shortcut:" + name, title: name, subtitle: "Apple Shortcut · ↩ opens", icon: .symbol("square.stack.3d.up.fill")) {
                        navigation.path.append(.shortcut(name))
                    }
                }
        }
        .onAppear { library.refresh(force: true) }
    }
}
