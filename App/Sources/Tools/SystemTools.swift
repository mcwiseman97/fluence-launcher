import AppKit
import FluenceTools
import IOKit.pwr_mgt
import Observation
import SwiftUI

// MARK: Window management

@MainActor
enum WindowManager {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private struct Remembered { var position: CGPoint; var size: CGSize }
    /// The size and place each window had before the launcher moved it, so it can be put back.
    private static var previous: [Int32: Remembered] = [:]

    private static func focusedWindow() -> (app: NSRunningApplication, window: AXUIElement)? {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) == .success
                || AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &ref) == .success,
              let window = ref as! AXUIElement? else { return nil }
        // This app's own windows (Settings, About) can be moved too, but never its panels.
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
            guard (subrole as? String) == kAXStandardWindowSubrole else { return nil }
        }
        return (app, window)
    }

    private static func frame(of window: AXUIElement) -> (position: CGPoint, size: CGSize) {
        var pos = CGPoint.zero, size = CGSize.zero
        var p: CFTypeRef?, s: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &p) == .success, let v = p { AXValueGetValue(v as! AXValue, .cgPoint, &pos) }
        if AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &s) == .success, let v = s { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return (pos, size)
    }

    private static func place(_ window: AXUIElement, origin: CGPoint, size: CGSize) {
        var origin = origin, size = size
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
        if let v = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, v) }
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, v) }
    }

    /// Puts the front window back where it was before the launcher last moved it.
    static func restore() -> String? {
        guard isTrusted else { return "Allow Fluence Launcher under Privacy & Security → Accessibility first." }
        guard let (app, window) = focusedWindow() else { return "There is no other app in front." }
        guard let old = previous[app.processIdentifier] else { return "Nothing to restore: this window has not been moved yet." }
        place(window, origin: old.position, size: old.size)
        previous[app.processIdentifier] = nil
        return nil
    }

    /// Puts a particular window back where it was before the launcher last moved it.
    @discardableResult
    static func restore(window: AXUIElement, pid: Int32) -> Bool {
        guard isTrusted, let old = previous[pid] else { return false }
        place(window, origin: old.position, size: old.size)
        previous[pid] = nil
        return true
    }

    /// Moves and resizes a particular window, such as the one under a title-bar swipe.
    static func apply(_ layout: WindowLayout, to window: AXUIElement, pid: Int32) {
        guard isTrusted else { return }
        performLayout(layout, on: window, rememberKey: pid)
    }

    /// Sends the front window to the next display, keeping its relative place and size.
    static func moveToNextDisplay() -> String? {
        guard isTrusted else { return "Allow Fluence Launcher under Privacy & Security → Accessibility first." }
        guard NSScreen.screens.count > 1 else { return "There is only one display." }
        guard let (app, window) = focusedWindow() else { return "There is no other app in front." }
        let current = frame(of: window)
        previous[app.processIdentifier] = Remembered(position: current.position, size: current.size)
        let primaryHeight = NSScreen.screens[0].frame.height
        func axArea(_ s: NSScreen) -> CGRect { CGRect(x: s.visibleFrame.minX, y: primaryHeight - s.visibleFrame.maxY, width: s.visibleFrame.width, height: s.visibleFrame.height) }
        let center = CGPoint(x: current.position.x + current.size.width / 2, y: current.position.y + current.size.height / 2)
        let areas = NSScreen.screens.map(axArea)
        let from = areas.firstIndex { $0.contains(center) } ?? 0
        let source = areas[from], target = areas[(from + 1) % areas.count]
        let size = CGSize(width: min(current.size.width * target.width / source.width, target.width), height: min(current.size.height * target.height / source.height, target.height))
        let origin = CGPoint(x: target.minX + (current.position.x - source.minX) / source.width * target.width,
                             y: target.minY + (current.position.y - source.minY) / source.height * target.height)
        place(window, origin: CGPoint(x: min(origin.x, target.maxX - size.width), y: min(origin.y, target.maxY - size.height)), size: size)
        return nil
    }

    /// Moves and resizes the frontmost app's focused window. The launcher is a
    /// non-activating panel, so the app that was in use is still frontmost.
    /// Returns a message when it could not.
    static func apply(_ layout: WindowLayout) -> String? {
        guard isTrusted else { return "Allow Fluence Launcher under Privacy & Security → Accessibility first." }
        guard let (app, window) = focusedWindow() else {
            let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "That app"
            return "\(name) has no window to move."
        }

        var chosen = layout
        // Top Half pressed again, while the window is already there, maximizes it.
        if layout == .topHalf, topHalfRepeatMaximizes {
            let placed = geometry(for: .topHalf, window: window)
            let now = frame(of: window)
            let tolerance: CGFloat = 8
            if abs(now.position.x - placed.target.minX) <= tolerance, abs(now.position.y - placed.target.minY) <= tolerance,
               abs(now.size.width - placed.target.width) <= tolerance, abs(now.size.height - placed.target.height) <= tolerance {
                chosen = .maximize
            }
        }
        performLayout(chosen, on: window, rememberKey: app.processIdentifier)
        return nil
    }

    static let topHalfRepeatKey = "windowTopHalfTwiceMaximizes"
    static var topHalfRepeatMaximizes: Bool {
        UserDefaults.standard.object(forKey: topHalfRepeatKey) as? Bool ?? true
    }

    /// Where `layout` would put `window`, on the display the window is on (top-left origin).
    private static func geometry(for layout: WindowLayout, window: AXUIElement) -> (target: CGRect, position: CGPoint, size: CGSize) {
        let current = frame(of: window)
        let position = current.position, size = current.size
        // Accessibility uses a top-left origin on the primary screen; AppKit uses bottom-left.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let windowCenter = CGPoint(x: position.x + size.width / 2, y: primaryHeight - (position.y + size.height / 2))
        let screen = NSScreen.screens.first { $0.frame.contains(windowCenter) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let area = CGRect(x: visible.minX, y: primaryHeight - visible.maxY, width: visible.width, height: visible.height)
        return (layout.frame(in: area, current: size), position, size)
    }

    /// Moves `window` to `layout` on the display it is on. Returns the frame it was asked to take (top-left origin).
    @discardableResult
    static func performLayout(_ layout: WindowLayout, on window: AXUIElement, rememberKey: Int32?) -> CGRect {
        let (target, position, size) = geometry(for: layout, window: window)

        if let rememberKey { previous[rememberKey] = Remembered(position: position, size: size) }
        place(window, origin: target.origin, size: target.size)
        return target
    }

    struct SelfTestResult: Identifiable {
        let layout: WindowLayout
        let passed: Bool
        let detail: String
        var id: String { layout.id }
    }

    /// Opens a small window of its own, moves it through every layout with the same code used on other
    /// apps' windows, and checks where it ended up. Needs Accessibility access.
    static func selfTest() async -> [SelfTestResult] {
        guard isTrusted else { return [] }
        let testWindow = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 300), styleMask: [.titled, .resizable, .closable],
                                  backing: .buffered, defer: false)
        testWindow.title = "Fluence window test"
        testWindow.isReleasedWhenClosed = false
        testWindow.minSize = NSSize(width: 100, height: 80)
        testWindow.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        defer { testWindow.close() }

        let axApp = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &list) == .success,
              let windows = list as? [AXUIElement],
              let window = windows.first(where: { element in
                  var t: CFTypeRef?
                  return AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &t) == .success && (t as? String) == "Fluence window test"
              }) else { return [] }

        var results: [SelfTestResult] = []
        for layout in WindowLayout.allCases {
            let target = performLayout(layout, on: window, rememberKey: nil)
            try? await Task.sleep(for: .milliseconds(120))
            let got = frame(of: window)
            let off = max(abs(got.position.x - target.minX), abs(got.position.y - target.minY),
                          abs(got.size.width - target.width), abs(got.size.height - target.height))
            results.append(SelfTestResult(layout: layout, passed: off <= 4,
                                          detail: off <= 4 ? "OK" : "off by \(Int(off)) pt (wanted \(Int(target.width))×\(Int(target.height)), got \(Int(got.size.width))×\(Int(got.size.height)))"))
        }
        return results
    }
}

struct WindowsScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ItemListScreen(prompt: "Snap the front window: left, right, top, thirds, maximize…", empty: "No layout matches",
                       leading: WindowManager.isTrusted ? "Applies to the app you were using" : "Needs Accessibility access", refresh: .seconds(1)) { query in
            var rows: [ToolItem] = []
            // Always visible, and rechecked every second, so granting access shows up straight away.
            if WindowManager.isTrusted {
                rows.append(ToolItem(id: "access", title: "Accessibility: Granted", subtitle: "Window Management can move windows",
                                     icon: .symbol("checkmark.shield.fill")) {})
            } else {
                rows.append(ToolItem(id: "access", title: "Accessibility: Not Granted", subtitle: "Press Return to open System Settings → Accessibility, then switch Fluence Launcher on",
                                     icon: .symbol("exclamationmark.shield.fill")) {
                    WindowManager.requestAccess()
                    WindowManager.openAccessibilitySettings()
                })
            }
            for (id, title, symbol, action) in [("restore", "Restore Previous Size", "arrow.uturn.backward", { WindowManager.restore() }),
                                                 ("next-display", "Move to Next Display", "rectangle.2.swap", { WindowManager.moveToNextDisplay() })]
            where query.isEmpty || title.localizedCaseInsensitiveContains(query) {
                rows.append(ToolItem(id: id, title: title, subtitle: nil, icon: .symbol(symbol)) {
                    dismiss()
                    Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        if let problem = action() { navigation.show(problem) }
                    }
                })
            }
            for layout in WindowLayout.allCases where query.isEmpty || layout.rawValue.localizedCaseInsensitiveContains(query) {
                rows.append(ToolItem(id: layout.id, title: layout.rawValue, subtitle: nil, icon: .symbol(layout.symbol)) {
                    // Hide first so the other app is certainly the one being moved.
                    dismiss()
                    Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        if let problem = WindowManager.apply(layout) { navigation.show(problem) }
                    }
                })
            }
            return rows
        }
    }
}

struct WindowsOptions: View {
    private func swipeBinding(_ direction: TitleBarSwipe.Direction) -> Binding<String> {
        Binding(get: { TitleBarSwipe.action(for: direction) },
                set: { UserDefaults.standard.set($0, forKey: direction.storageKey) })
    }

    @AppStorage(WindowManager.topHalfRepeatKey) private var topHalfTwice = true
    @AppStorage(TitleBarSwipe.enabledKey) private var swipeEnabled = true
    @AppStorage(GreenButtonMaximize.enabledKey) private var greenMaximizes = true
    @State private var results: [WindowManager.SelfTestResult] = []
    @State private var testing = false

    var body: some View {
        // Rechecked every second, so the status flips as soon as access is granted in System Settings.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let trusted = WindowManager.isTrusted
            Section {
                LabeledContent("Accessibility access") {
                    Label(trusted ? "Granted" : "Not granted", systemImage: trusted ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(trusted ? .green : .red)
                        .accessibilityIdentifier("windows-access")
                }
                Button("Open Accessibility Settings") { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
                    .accessibilityIdentifier("windows-open-settings")
                Button(testing ? "Testing…" : "Run Self-Test") {
                    testing = true
                    Task {
                        results = await WindowManager.selfTest()
                        testing = false
                    }
                }
                .disabled(!trusted || testing)
                .accessibilityIdentifier("windows-selftest")
            } header: { Text("Permission") } footer: {
                Text(trusted
                     ? "The self-test opens a small window and moves it through every layout, then reports which ones landed where they should."
                     : "Moving other apps' windows needs your permission once: add Fluence Launcher under Privacy & Security → Accessibility. The launcher never reads window contents.")
            }
        }
        Section {
            Toggle("The green button maximizes instead of entering full screen", isOn: $greenMaximizes)
                .accessibilityIdentifier("windows-green-maximize")
        } header: { Text("Green Button") } footer: {
            Text("Clicking a window's green button fills the screen's usable area and never switches to full screen. Hold ⇧ while clicking for true full screen. A window that is already full screen still leaves it normally.")
        }
        Section {
            Toggle("Swipe on a title bar to snap the window", isOn: $swipeEnabled)
                .accessibilityIdentifier("windows-swipe-enable")
            ForEach(TitleBarSwipe.Direction.allCases) { direction in
                Picker("Swipe \(direction.title.lowercased())", selection: swipeBinding(direction)) {
                    Text("Nothing").tag("none")
                    Text("Minimize").tag("minimize")
                    Text("Restore Previous Size").tag("restore")
                    ForEach(WindowLayout.allCases) { layout in
                        Text(layout.rawValue).tag("layout:" + layout.rawValue)
                    }
                }
                .disabled(!swipeEnabled)
                .accessibilityIdentifier("windows-swipe-" + direction.rawValue)
            }
        } header: { Text("Title-Bar Swipes") } footer: {
            Text("Put two fingers on the trackpad over a window's title bar and swipe: the window snaps the way you swiped. Scrolling anywhere else is not affected. Needs the same Accessibility access as the shortcuts.")
        }
        Section {
            Toggle("Pressing Top Half again maximizes the window", isOn: $topHalfTwice)
                .accessibilityIdentifier("windows-tophalf-twice")
        } header: { Text("Repeat Presses") } footer: {
            Text("Press the Top Half shortcut once to snap the window to the top half; press it again and the window fills the screen. Works from a shortcut, the launcher or the radial menu.")
        }
        Section {
            ForEach(WindowShortcut.all) { action in
                LabeledContent {
                    ShortcutRecorder(id: action.key)
                } label: {
                    Label(action.title, systemImage: action.symbol)
                }
            }
        } header: { Text("Keyboard Shortcuts") } footer: {
            Text("Each layout can have its own global shortcut, for example ⌃⌥← for Left Half. It moves the window you are using without opening the launcher. A shortcut can't be used twice, or match one that macOS owns.")
        }
        if !results.isEmpty {
            Section {
                ForEach(results) { result in
                    Label {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(result.layout.rawValue)
                            if !result.passed { Text(result.detail).font(.caption).foregroundStyle(.secondary) }
                        }
                    } icon: {
                        Image(systemName: result.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(result.passed ? .green : .orange)
                    }
                    .accessibilityIdentifier("selftest:" + result.layout.id)
                }
            } header: { Text("Self-test results") }
        }
    }
}

extension LauncherTool {
    @MainActor static let windows = LauncherTool(
        id: "windows", title: "Window Management", summary: "Snap the front window to halves, thirds, corners or full screen",
        symbol: "rectangle.split.2x1", tint: .mint,
        keywords: ["window", "windows", "snap", "tile", "left half", "right half", "maximize", "center window", "resize"],
        screen: { dismiss in AnyView(WindowsScreen(dismiss: dismiss)) },
        options: { AnyView(WindowsOptions()) }
    )
}

// MARK: System commands

enum SystemCommand: String, CaseIterable, Identifiable {
    case sleep, sleepDisplay, lock, emptyTrash, toggleDarkMode, logOut, restart, shutDown
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleep: "Sleep"
        case .sleepDisplay: "Sleep Display"
        case .lock: "Lock Screen"
        case .emptyTrash: "Empty Trash"
        case .toggleDarkMode: "Toggle Dark Mode"
        case .logOut: "Log Out"
        case .restart: "Restart Computer"
        case .shutDown: "Shut Down Computer"
        }
    }

    var summary: String {
        switch self {
        case .sleep: "Put the Mac to sleep"
        case .sleepDisplay: "Turn the display off"
        case .lock: "Turns the display off; asks for your password if that is required"
        case .emptyTrash: "Permanently deletes everything in the Trash"
        case .toggleDarkMode: "Switch between light and dark appearance"
        case .logOut: "Close all apps and log out"
        case .restart: "Close all apps and restart"
        case .shutDown: "Close all apps and shut down"
        }
    }

    var symbol: String {
        switch self {
        case .sleep: "moon.zzz"
        case .sleepDisplay: "display"
        case .lock: "lock"
        case .emptyTrash: "trash"
        case .toggleDarkMode: "circle.lefthalf.filled"
        case .logOut: "rectangle.portrait.and.arrow.right"
        case .restart: "arrow.clockwise.circle"
        case .shutDown: "power"
        }
    }

    /// Everything that finds the command when typed in the main list.
    var aliases: [String] {
        switch self {
        case .sleep: [title, "Sleep Mac", "Put Mac to Sleep", "Suspend"]
        case .sleepDisplay: [title, "Turn Off Display", "Display Off", "Screen Off"]
        case .lock: [title, "Lock", "Lock Mac"]
        case .emptyTrash: [title, "Empty Bin", "Clear Trash"]
        case .toggleDarkMode: [title, "Dark Mode", "Light Mode", "Switch Appearance"]
        case .logOut: [title, "Logout", "Sign Out"]
        case .restart: [title, "Restart", "Reboot", "Restart Mac"]
        case .shutDown: [title, "Shut Down", "Shutdown", "Power Off", "Turn Off Mac"]
        }
    }

    /// Restart, shut down, log out and empty Trash ask first, unless that is switched off in Settings.
    var needsConfirmation: Bool {
        [.emptyTrash, .logOut, .restart, .shutDown].contains(self) && SystemCommand.confirmRisky
    }

    static let confirmKey = "systemConfirmRisky"
    static var confirmRisky: Bool { UserDefaults.standard.object(forKey: confirmKey) as? Bool ?? true }

    /// Shown in the main list unless hidden in Settings.
    var isShown: Bool { UserDefaults.standard.object(forKey: "systemShow." + rawValue) as? Bool ?? true }

    /// Runs the command, asking first when it can lose work or is hard to undo.
    @MainActor func perform(navigation: LauncherNavigation, dismiss: @escaping () -> Void) {
        if needsConfirmation {
            navigation.confirmation = PendingConfirmation(
                title: title + "?", message: summary + ".", confirmTitle: title,
                action: { self.run(); dismiss() }
            )
        } else {
            dismiss()
            run()
        }
    }

    @MainActor func run() {
        switch self {
        case .sleep: Self.process("/usr/bin/pmset", ["sleepnow"])
        case .sleepDisplay, .lock: Self.process("/usr/bin/pmset", ["displaysleepnow"])
        case .emptyTrash: Self.script("tell application \"Finder\" to empty the trash")
        case .toggleDarkMode: Self.script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
        case .logOut: Self.script("tell application \"System Events\" to log out")
        case .restart: Self.script("tell application \"System Events\" to restart")
        case .shutDown: Self.script("tell application \"System Events\" to shut down")
        }
    }

    @MainActor private static func process(_ path: String, _ args: [String]) {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = args
        try? process.run()
    }

    /// Needs the user's permission to control Finder or System Events the first time.
    @MainActor private static func script(_ source: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("System command failed: %@", error) }
    }
}

struct SystemScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ItemListScreen(prompt: "Sleep, lock, restart, empty Trash, dark mode…", empty: "No command matches",
                       leading: "Risky commands ask first") { query in
            SystemCommand.allCases
                .filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
                .map { command in
                    ToolItem(id: command.id, title: command.title, subtitle: command.summary, icon: .symbol(command.symbol)) {
                        command.perform(navigation: navigation, dismiss: dismiss)
                    }
                }
        }
    }
}

struct SystemOptions: View {
    @AppStorage(SystemCommand.confirmKey) private var confirm = true

    var body: some View {
        Section {
            Toggle("Ask before restarting, shutting down, logging out or emptying the Trash", isOn: $confirm)
                .accessibilityIdentifier("system-confirm")
        } header: { Text("Safety") } footer: {
            Text("Keep this on unless you are sure. A confirmation card shows before anything that can lose work.")
        }
        Section {
            ForEach(SystemCommand.allCases) { command in
                SystemCommandToggle(command: command)
            }
        } header: { Text("Commands in the launcher") } footer: {
            Text("Turn off any command you never want to find by accident.")
        }
    }
}

private struct SystemCommandToggle: View {
    let command: SystemCommand
    @AppStorage private var shown: Bool

    init(command: SystemCommand) {
        self.command = command
        _shown = AppStorage(wrappedValue: true, "systemShow." + command.rawValue)
    }

    var body: some View {
        Toggle(isOn: $shown) { Label(command.title, systemImage: command.symbol) }
            .accessibilityIdentifier("system-show-" + command.rawValue)
    }
}

extension LauncherTool {
    @MainActor static let system = LauncherTool(
        id: "system", title: "System Commands", summary: "Sleep, lock, log out, restart, shut down, empty Trash, dark mode",
        symbol: "power.circle", tint: .red,
        keywords: ["system", "sleep", "lock", "restart", "shut down", "shutdown", "log out", "logout", "empty trash", "dark mode", "reboot"],
        listedInSearch: false,
        screen: { dismiss in AnyView(SystemScreen(dismiss: dismiss)) },
        options: { AnyView(SystemOptions()) }
    )
}

// MARK: Caffeine

@MainActor
@Observable
final class CaffeineService {
    static let shared = CaffeineService()

    private(set) var isActive = false
    private(set) var until: Date?
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var timer: Task<Void, Never>?

    var keepDisplayAwake: Bool {
        get { UserDefaults.standard.object(forKey: "caffeineDisplay") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "caffeineDisplay") }
    }

    func start(for duration: TimeInterval?) {
        stop()
        let type = keepDisplayAwake ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "Fluence Launcher: Caffeine" as CFString, &assertion) == kIOReturnSuccess else { return }
        isActive = true
        until = duration.map { Date().addingTimeInterval($0) }
        if let duration {
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if isActive { IOPMAssertionRelease(assertion) }
        assertion = 0
        isActive = false
        until = nil
    }
}

struct CaffeineScreen: View {
    let dismiss: () -> Void
    private let caffeine = CaffeineService.shared

    var body: some View {
        ItemListScreen(prompt: "Keep your Mac awake", empty: "", leading: caffeine.isActive ? "Awake" : "Off") { query in
            var rows: [ToolItem] = []
            if caffeine.isActive {
                let when = caffeine.until.map { "until " + $0.formatted(date: .omitted, time: .shortened) } ?? "until you turn it off"
                rows.append(ToolItem(id: "stop", title: "Turn Caffeine Off", subtitle: "Awake " + when, icon: .symbol("cup.and.saucer.fill")) { caffeine.stop() })
            }
            for (id, title, seconds) in [("forever", "Keep awake until I turn it off", nil), ("30m", "Keep awake for 30 minutes", 1800.0),
                                         ("1h", "Keep awake for 1 hour", 3600.0), ("2h", "Keep awake for 2 hours", 7200.0), ("8h", "Keep awake for 8 hours", 28800.0)] as [(String, String, Double?)] {
                if query.isEmpty || title.localizedCaseInsensitiveContains(query) {
                    rows.append(ToolItem(id: id, title: title, subtitle: caffeine.keepDisplayAwake ? "The display stays on too" : "The display may still turn off",
                                         icon: .symbol("cup.and.saucer")) { caffeine.start(for: seconds) })
                }
            }
            return rows
        }
    }
}

struct CaffeineOptions: View {
    @State private var caffeine = CaffeineService.shared
    @AppStorage(StatusItemController.leftClickTogglesKey) private var leftClick = true

    var body: some View {
        Section {
            Toggle("Keep the display on as well", isOn: Binding(get: { caffeine.keepDisplayAwake }, set: { caffeine.keepDisplayAwake = $0 }))
                .accessibilityIdentifier("caffeine-display")
            Toggle("Left-click the menu bar icon to toggle Caffeine", isOn: $leftClick)
                .accessibilityIdentifier("caffeine-left-click")
            LabeledContent("Status") { Text(caffeine.isActive ? "Keeping your Mac awake" : "Off").foregroundStyle(.secondary)
                .accessibilityIdentifier("caffeine-status") }
            if caffeine.isActive { Button("Turn Off") { caffeine.stop() } }
        } header: { Text("Caffeine") } footer: { Text("A menu bar cup shows while it is on. With the option above, a left click on the menu bar icon turns Caffeine on or off, and a right click opens the menu.") }
    }
}

extension LauncherTool {
    @MainActor static let caffeine = LauncherTool(
        id: "caffeine", title: "Caffeine", summary: "Keep your Mac and its display awake",
        symbol: "cup.and.saucer", tint: .brown, keywords: ["caffeine", "awake", "keep awake", "no sleep", "amphetamine", "insomnia"],
        screen: { dismiss in AnyView(CaffeineScreen(dismiss: dismiss)) },
        options: { AnyView(CaffeineOptions()) }
    )
}
