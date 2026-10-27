import AppKit
import Foundation
import SwiftUI

// Shared building blocks for the Web Dev Toolkit: where its data lives, how it runs other programs, and the
// small set of themed controls and the code editor every one of its tools uses.

// MARK: - Storage

enum WD {
    /// Everything the toolkit saves lives in one folder, never in UserDefaults.
    static var root: URL {
        // Test copies point this at a scratch folder so they never touch real data.
        if let override = ProcessInfo.processInfo.environment["FLUENCE_WEBDEV_DIR"] {
            let url = URL(filePath: override, directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        let url = base.appending(path: "Fluence Launcher/WebDev", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func file(_ name: String) -> URL { root.appending(path: name) }
}

/// A Codable value kept in one JSON file, written atomically.
struct WDJSONFile<T: Codable> {
    let name: String
    let fallback: T

    func load() -> T {
        guard let data = try? Data(contentsOf: WD.file(name)),
              let value = try? JSONDecoder().decode(T.self, from: data) else { return fallback }
        return value
    }

    func save(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: WD.file(name), options: .atomic)
    }
}

/// The folders the user keeps course work in. Git and Project Runner look inside these.
@MainActor
@Observable
final class WDWorkspace {
    static let shared = WDWorkspace()
    private let store = WDJSONFile<[String]>(name: "workspace.json", fallback: [])
    private(set) var folders: [String]

    init() { folders = store.load() }

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !folders.contains(path) else { return }
        folders.append(path)
        store.save(folders)
    }

    func remove(_ path: String) {
        folders.removeAll { $0 == path }
        store.save(folders)
    }

    /// Asks for a folder with the standard panel. The launcher is put away while it is open.
    func chooseFolder(prompt: String = "Add Folder", then: @escaping @MainActor () -> Void = {}) {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = true
            panel.prompt = prompt
            panel.message = "Choose the folder that holds your course projects (or a single project)."
            let response = panel.runModal()
            if response == .OK { for url in panel.urls { self.add(url) } }
            AppDelegate.shared?.resumeLauncher()
            then()
        }
    }

    /// Project folders under the workspace folders: any folder holding `.git` or `package.json`, two levels deep.
    nonisolated static func discoverProjects(in roots: [String], marker: @escaping @Sendable (URL) -> Bool) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        var seen = Set<String>()
        func consider(_ url: URL) {
            let path = url.standardizedFileURL.path
            guard !seen.contains(path), marker(url) else { return }
            seen.insert(path)
            found.append(url)
        }
        for root in roots {
            let rootURL = URL(filePath: root)
            consider(rootURL)
            guard let children = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let name = child.lastPathComponent
                if name == "node_modules" || name == "dist" || name == "build" { continue }
                consider(child)
                if let grand = try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    for g in grand where (try? g.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        let gn = g.lastPathComponent
                        if gn == "node_modules" || gn == "dist" || gn == "build" { continue }
                        consider(g)
                    }
                }
            }
        }
        return found.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }
}

// MARK: - Running programs

struct WDResult: Sendable {
    var status: Int32
    var out: String
    var err: String
    var timedOut = false
    var ok: Bool { status == 0 && !timedOut }
    var combined: String { [out, err].filter { !$0.isEmpty }.joined(separator: "\n") }
}

private final class WDBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
    var string: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

enum WDShell {
    private static let fallbackPATH = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    nonisolated(unsafe) private static var cachedPATH: String?
    private static let lock = NSLock()

    /// A Dock-launched app gets a bare PATH, so ask the user's login shell for the real one (once).
    static func userPATH() -> String {
        lock.lock(); defer { lock.unlock() }
        if let cachedPATH { return cachedPATH }
        var path = fallbackPATH
        let process = Process()
        process.executableURL = URL(filePath: "/bin/zsh")
        process.arguments = ["-l", "-c", "printf %s \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        if (try? process.run()) != nil {
            let deadline = Date().addingTimeInterval(4)
            while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            if process.isRunning { process.terminate() }
            else if let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), text.contains("/") {
                path = text.trimmingCharacters(in: .whitespacesAndNewlines) + ":" + fallbackPATH
            }
        }
        cachedPATH = path
        return path
    }

    static func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = userPATH()
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["NO_COLOR"] = "1"
        env["FORCE_COLOR"] = "0"
        env["CI"] = nil
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// Finds a program on the user's PATH.
    static func which(_ name: String) -> String? {
        for dir in userPATH().split(separator: ":") {
            let candidate = String(dir) + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Runs a program to completion with arguments passed as an array (never through a shell).
    static func run(_ executable: String, _ arguments: [String], in directory: URL? = nil, env: [String: String] = [:],
                    timeout: TimeInterval = 30, input: String? = nil) async -> WDResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            let resolved = executable.hasPrefix("/") ? executable : (which(executable) ?? executable)
            process.executableURL = URL(filePath: resolved)
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = environment(env)
            let out = WDBuffer(), err = WDBuffer()
            let outPipe = Pipe(), errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            let inPipe = Pipe()
            process.standardInput = input == nil ? FileHandle.nullDevice : inPipe
            outPipe.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { out.append(d) } }
            errPipe.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { err.append(d) } }
            let timedOut = WDFlag()
            process.terminationHandler = { p in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if let d = try? outPipe.fileHandleForReading.readToEnd() { out.append(d) }
                if let d = try? errPipe.fileHandleForReading.readToEnd() { err.append(d) }
                continuation.resume(returning: WDResult(status: p.terminationStatus, out: out.string, err: err.string, timedOut: timedOut.value))
            }
            do { try process.run() } catch {
                continuation.resume(returning: WDResult(status: 127, out: "", err: "Could not start \(executable): \(error.localizedDescription)"))
                return
            }
            if let input {
                inPipe.fileHandleForWriting.write(Data(input.utf8))
                try? inPipe.fileHandleForWriting.close()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { timedOut.set(); WDShell.killTree(process.processIdentifier) }
            }
        }
    }

    /// Stops a process and everything it started (a dev server runs under npm, which runs node).
    static func killTree(_ pid: Int32, signal: Int32 = SIGTERM) {
        var children: [Int32] = []
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/pgrep")
        probe.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.standardError = FileHandle.nullDevice
        if (try? probe.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            probe.waitUntilExit()
            children = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
        }
        for child in children { killTree(child, signal: signal) }
        kill(pid, signal)
    }
}

private final class WDFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

// MARK: - Small helpers

extension String {
    var wdTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

@MainActor func wdCopy(_ text: String, _ navigation: LauncherNavigation? = nil, message: String = "Copied") {
    copyToPasteboard(text)
    navigation?.show(message)
}

func wdOpen(_ url: URL) { NSWorkspace.shared.open(url) }

// MARK: - Page chrome

extension View {
    /// Text color for the active theme, applied at the root of each tool page.
    func wdRoot() -> some View {
        let theme = Theme.active
        return self
            .toolbar(.hidden)
            .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
    }
}

enum WDStyle {
    static var secondary: Color { Theme.active.id == .current ? .secondary : Theme.active.inkSecondary }
    static var tertiary: Color { Theme.active.id == .current ? Color.secondary.opacity(0.7) : Theme.active.inkTertiary }
    static var accent: Color { Theme.accentColor }
    static var danger: Color { Theme.active.id == .current ? .red : Theme.active.danger }
    static var cardFill: Color { Theme.active.id == .current ? Color.primary.opacity(0.055) : Theme.active.surface }
    static var cardStroke: Color { Theme.active.id == .current ? Color.primary.opacity(0.09) : Theme.active.border }
    static var good: Color { Color(light: 0x1E8E3E, dark: 0x57D17A) }
    static var warn: Color { Color(light: 0xB86E00, dark: 0xFFB84D) }
}

private struct WDWindowedKey: EnvironmentKey { static let defaultValue = false }
private struct WDBackActionKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: (() -> Void)? = nil }
extension EnvironmentValues {
    /// True when a toolkit screen is shown in its own window rather than inside the launcher panel.
    /// Set by a screen that has an inner page (a demo opened from a list): the page's back button then returns there
    /// instead of leaving the tool.
    var wdBackAction: (() -> Void)? {
        get { self[WDBackActionKey.self] }
        set { self[WDBackActionKey.self] = newValue }
    }
    var wdWindowed: Bool {
        get { self[WDWindowedKey.self] }
        set { self[WDWindowedKey.self] = newValue }
    }
}

/// Asks before a destructive step. In the launcher the card appears over the panel; in a window a standard alert does.
@MainActor
func wdConfirm(_ navigation: LauncherNavigation, windowed: Bool, title: String, message: String, confirmTitle: String, action: @escaping @MainActor () -> Void) {
    if windowed {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { action() }
    } else {
        navigation.confirmation = PendingConfirmation(title: title, message: message, confirmTitle: confirmTitle, action: action)
    }
}

/// A tool's page: back button, title, optional trailing controls, then the content.
struct WDPage<Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    @Environment(\.wdWindowed) private var windowed
    @Environment(\.wdBackAction) private var backAction

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                if !windowed {
                    if let backAction { WDInnerBackButton(action: backAction) } else { BackButton() }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                trailing()
            }
            content()
                // Keeps clear of the launcher's gear button in the bottom-left corner.
                .padding(.bottom, windowed ? 0 : 40)
                // Whatever a tool puts here can never be wider than the panel.
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
        }
        .wdRoot()
        .overlay { WDFixOverlay(service: WDFixService.shared) }
    }
}

extension WDPage where Trailing == EmptyView {
    init(title: String, subtitle: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }, content: content)
    }
}

/// A rounded panel for grouping content.
struct WDCard<Content: View>: View {
    var padding: CGFloat = 10
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}

struct WDChipStyle: ButtonStyle {
    var prominent = false
    var tint: Color?
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let accent = tint ?? WDStyle.accent
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .foregroundStyle(prominent ? Color.white : (tint ?? Color.primary.opacity(0.85)))
            .background(Capsule().fill(prominent ? accent : Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .overlay(Capsule().strokeBorder(prominent ? Color.clear : WDStyle.cardStroke, lineWidth: 0.75))
            .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

struct WDButton: View {
    let title: String
    var symbol: String?
    var prominent = false
    var tint: Color?
    var id: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(WDChipStyle(prominent: prominent, tint: tint))
        .accessibilityIdentifier(id ?? "wd-" + title.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

struct WDIconButton: View {
    let symbol: String
    let label: String
    var tint: Color?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26)
        }
        .buttonStyle(WDChipStyle(tint: tint))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("wd-icon-" + label.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

/// A row of choices that reads as one control.
struct WDSegmented<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var identifier = "wd-segmented"
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                Button { withAnimation(.smooth(duration: 0.15)) { selection = value } } label: {
                    Text(title)
                        .lineLimit(1).fixedSize()
                        .font(.system(size: 12, weight: selection == value ? .semibold : .medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(selection == value ? Color.white : Color.primary.opacity(0.75))
                        .background(Capsule().fill(selection == value ? WDStyle.accent : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
                .accessibilityIdentifier(identifier + "-" + title.lowercased().replacingOccurrences(of: " ", with: "-"))
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .overlay(Capsule().strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}

/// A plain single-line text field in the toolkit's look.
struct WDField: View {
    let prompt: String
    @Binding var text: String
    var mono = false
    var identifier: String?
    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: mono ? .monospaced : .default))
            .autocorrectionDisabled()
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .accessibilityIdentifier(identifier ?? "wd-field-" + prompt.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

/// A small caption above a group.
struct WDLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(WDStyle.tertiary)
    }
}

/// Read-only monospaced text with a copy button.
struct WDCodeBlock: View {
    let text: String
    var language: WDLanguage = .plain
    var maxHeight: CGFloat?
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.vertical) {
                Text(WDHighlighter.attributed(text, language: language))
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 10).padding(.vertical, 10).padding(.trailing, 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            WDIconButton(symbol: "doc.on.doc", label: "Copy") { wdCopy(text, navigation) }
                .padding(6)
        }
        .frame(maxHeight: maxHeight)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }
}

struct WDEmpty: View {
    let symbol: String
    let title: String
    let message: String
    var action: (title: String, run: () -> Void)?
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(WDStyle.tertiary)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(message).font(.system(size: 12)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            if let action { WDButton(title: action.title, prominent: true, action: action.run).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A coloured dot plus text, for status.
struct WDBadge: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        Text(text)
            .lineLimit(1).fixedSize()
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}

// MARK: - Remembered choices

/// Small remembered choices (the repo you last looked at, a tab) kept beside the toolkit's other files.
@MainActor
final class WDPrefs {
    static let shared = WDPrefs()
    private let store = WDJSONFile<[String: String]>(name: "prefs.json", fallback: [:])
    private var values: [String: String]
    init() { values = store.load() }
    func string(_ key: String) -> String? { values[key] }
    func set(_ value: String?, for key: String) {
        values[key] = value
        store.save(values)
    }
}

func wdPlural(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

/// The round back button, for a screen whose back step stays inside the tool.
struct WDInnerBackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .themedControl(.circle)
        .accessibilityLabel("Back")
    }
}
