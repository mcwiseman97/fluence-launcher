import AppKit
import FluenceApps
import FluenceData
import FluenceExtensions
import FluenceTools
import SwiftData
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let navigation = LauncherNavigation()
    let extensions = ExtensionManager(host: .system)
    let appIndex = AppIndex()
    let usage = UsageStore()
    /// Notes, clipboard history and snippets. The schema is CloudKit-ready; sync stays off for now.
    let dataContainer: ModelContainer = {
        // `--store-path <file>` points a test copy at its own store, so testing never touches real data.
        let args = CommandLine.arguments
        let override = args.firstIndex(of: "--store-path").flatMap { args.indices.contains($0 + 1) ? URL(filePath: args[$0 + 1]) : nil }
        do { return try FluenceStore.makeContainer(url: override) } catch {
            NSLog("Fluence data store could not open (%@); using memory only", String(describing: error))
            return (try? FluenceStore.makeContainer(inMemory: true)) ?? { fatalError("SwiftData unavailable") }()
        }
    }()

    /// Reachable from menu actions, which can't get at the delegate through
    /// `NSApp.delegate` because SwiftUI wraps it.
    static weak var shared: AppDelegate?

    private var panel: LauncherPanel?
    private var extensionWatcher: ExtensionWatcher?
    private var statusItem: StatusItemController?
    /// Set by a SwiftUI view, since only SwiftUI can open the Settings window scene.
    var openSettingsHandler: (() -> Void)?
    private var signalSources: [DispatchSourceSignal] = []
    /// Live global shortcuts by feature id ("launcher", "tool:<id>"), with what each was registered as.
    private var hotKeys: [String: (shortcut: Shortcut, key: GlobalHotKey)] = [:]

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    /// The launcher lives in the menu bar and a hidden panel; closing the Settings window must not quit it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppearanceMode.migrateLegacy()
        let panel = LauncherPanel(
            rootView: LauncherView(dismiss: { [weak self] in self?.hideLauncher() })
                .environment(navigation)
                .environment(extensions)
                .environment(appIndex)
                .environment(usage)
                .modelContainer(dataContainer)
        )
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onResignKey = { [weak self] in
            // Choosing a screenshot area takes the keys for a moment; the launcher stays so it can be captured.
            if ScreenshotService.shared.holdsWindowsOpen { return }
            self?.hideLauncher()
        }
        self.panel = panel

        ShortcutStore.shared.onChange = { [weak self] in self?.syncHotKeys() }
        ToolSettings.shared.onChange = { [weak self] id, enabled in
            if id == LauncherTool.clipboard.id {
                if enabled { ClipboardMonitor.shared.start() } else { ClipboardMonitor.shared.stop() }
            }
            self?.syncHotKeys()
        }
        statusItem = StatusItemController(appDelegate: self)
        syncHotKeys()
        HyperKeyService.shared.apply()
        ExternalDockWidgetHost.shared.reload()
        ShelfShake.shared.start()
        RadialMenuController.shared.sync()
        FinderCutPaste.shared.sync()
        TitleBarSwipe.shared.sync()
        QuitOnLastWindow.shared.sync()
        GreenButtonMaximize.shared.sync()
        TypingAssist.shared.sync()
        SmoothScroll.shared.sync()
        LiveRates.shared.start()
        DragSnap.shared.sync()
        DisplayLayouts.shared.sync()
        AppearanceSchedule.shared.sync()
        DisplayControls.shared.reapplySoftware()
        JarvisCharacter.shared.sync()
        JarvisMini.shared.sync()
        SettingsBackup.shared.startICloud()
        TextActionsController.shared.sync()
        CaffeineService.shared.launch()
        CleanerModel.shared.syncSchedule()
        if let index = CommandLine.arguments.firstIndex(of: "--settings-pane"), CommandLine.arguments.indices.contains(index + 1) {
            SettingsNavigator.shared.request = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.openSettings() } }
        }
        // Test runs: `--test-snippet "keyword|text"` adds a snippet to the (test) store.
        if let index = CommandLine.arguments.firstIndex(of: "--test-snippet"), CommandLine.arguments.indices.contains(index + 1) {
            let parts = CommandLine.arguments[index + 1].split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                dataContainer.mainContext.insert(Snippet(name: parts[0], keyword: parts[0], text: parts[1]))
                try? dataContainer.mainContext.save()
            }
        }
        if CommandLine.arguments.contains("--smoothscroll-selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { SmoothScroll.shared.selfTest() } }
        }
        // Test runs: `--screenshot-test fullscreen|annotate` takes a picture (or opens the editor on one) after launch.
        if let index = CommandLine.arguments.firstIndex(of: "--screenshot-test"), CommandLine.arguments.indices.contains(index + 1) {
            let mode = CommandLine.arguments[index + 1]
            NSLog("screenshot-test: permission=%@", ScreenGrabber.hasPermission ? "yes" : "no")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    if mode == "fullscreen" { ScreenshotService.shared.captureFullscreen() }
                    if mode == "annotate" { ScreenshotService.shared.annotateLast() }
                    if mode == "area" { ScreenshotService.shared.captureArea() }
                    if mode == "window" { ScreenshotService.shared.captureWindow() }
                }
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--open-tool"), CommandLine.arguments.indices.contains(index + 1) {
            let id = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { self.openTool(id) } }
        }
        // Test runs: `--text-actions-test palette|bar "some text"` shows the palette or bar for that text.
        if let index = CommandLine.arguments.firstIndex(of: "--text-actions-test"), CommandLine.arguments.indices.contains(index + 2) {
            let mode = CommandLine.arguments[index + 1], text = CommandLine.arguments[index + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { TextActionsController.shared.debugShow(mode: mode, text: text) }
            }
        }
        // Test runs: `--backup-test export|restore /path` writes or reads a settings backup file.
        if let index = CommandLine.arguments.firstIndex(of: "--backup-test"), CommandLine.arguments.indices.contains(index + 2) {
            let mode = CommandLine.arguments[index + 1], path = CommandLine.arguments[index + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    if mode == "export" { try? SettingsBackup.shared.makeBackup().write(to: URL(fileURLWithPath: path)) }
                    if mode == "restore" { SettingsBackup.shared.restore(from: URL(fileURLWithPath: path)) }
                }
            }
        }
        // Test runs: `--jarvis-ask "question"` puts the question to Jarvis a few seconds after launch.
        if let index = CommandLine.arguments.firstIndex(of: "--jarvis-ask"), CommandLine.arguments.indices.contains(index + 1) {
            let question = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { JarvisAgent.shared.submit(question) } }
        }
        if CommandLine.arguments.contains("--start-keyboard-cleaning") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { KeyboardCleaning.shared.start() } }
        }
        if CommandLine.arguments.contains("--learn-radial-button") {
            RadialModel.shared.learnMouseButton()
            RadialMenuController.shared.sync()
        }
        if CommandLine.arguments.contains("--show-radial") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { RadialMenuController.shared.open(at: NSEvent.mouseLocation) }
            }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                RadialMenuController.shared.sync()
                TitleBarSwipe.shared.sync()
                GreenButtonMaximize.shared.sync()
                TypingAssist.shared.sync()
                TextActionsController.shared.sync()
                DragSnap.shared.sync()
            }
        }
        DockBarController.shared.apply()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HyperKeyService.shared.shutdown(); DockBarController.shared.shutdown(); ExternalDockWidgetHost.shared.shutdown(); CaffeineService.shared.shutdown() }
        }
        // A plain `kill` would otherwise leave Caps Lock remapped, so release it on SIGTERM and SIGINT too.
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { HyperKeyService.shared.shutdown(); DockBarController.shared.shutdown(); ExternalDockWidgetHost.shared.shutdown(); CaffeineService.shared.shutdown() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }

        // App indexing follows the folders chosen in Settings → Apps & Search.
        appIndex.scopeProvider = { ScopeStore.shared.scope }
        ScopeStore.shared.onChange = { [weak self] in Task { await self?.appIndex.reload() } }

        // The clipboard watcher runs only while Clipboard History is on.
        ClipboardMonitor.shared.context = dataContainer.mainContext
        if ToolSettings.shared.isEnabled(.clipboard) { ClipboardMonitor.shared.start() }

        // Lets a second copy (e.g. a test build) open its panel without the
        // global shortcut, which another running copy may already own.
        if CommandLine.arguments.contains("--show-launcher") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                showLauncher()
            }
        }

        Task {
            await appIndex.reload()
            await extensions.reload(from: ExtensionManager.searchDirectories)
        }

        // Edits to extensions in the Extensions folder show up on their own, unless switched off in Settings.
        ExtensionPaths.ensureUserFolder()
        extensionWatcher = ExtensionWatcher(path: ExtensionPaths.user) { [weak self] in
            guard let self, UserDefaults.standard.object(forKey: "extensionHotReload") as? Bool ?? true else { return }
            Task { await self.extensions.reload(from: ExtensionManager.searchDirectories) }
        }
    }

    /// Makes the registered global shortcuts match Settings: the launcher's own, plus one per tool that
    /// has one. A copy that is restarting may still own the launcher shortcut for a moment, so a failed
    /// registration is retried briefly. `--hotkey-shift` forces ⌥⇧Space for the launcher, so a test copy
    /// can run beside another copy.
    private func syncHotKeys(attempt: Int = 0) {
        let store = ShortcutStore.shared
        var wanted: [String: (shortcut: Shortcut, action: () -> Void)] = [:]
        if !store.isRecording {
            let launcher = CommandLine.arguments.contains("--hotkey-shift")
                ? Shortcut(keyCode: 49, modifiers: [.option, .shift]) : store.launcherShortcut
            wanted[ShortcutStore.launcherID] = (launcher, { [weak self] in self?.toggleLauncher() })
            for tool in ToolRegistry.tools where ToolSettings.shared.isEnabled(tool) {
                let key = ShortcutStore.toolKey(tool.id)
                if let shortcut = store.map.bindings[key] {
                    wanted[key] = (shortcut, { [weak self] in self?.openTool(tool.id) })
                }
            }
            // Window layouts act on the front window directly; the launcher doesn't open.
            if ToolSettings.shared.isEnabled(.windows) {
                for action in WindowShortcut.all {
                    guard let shortcut = store.map.bindings[action.key] else { continue }
                    wanted[action.key] = (shortcut, {
                        if let problem = action.perform() {
                            NSLog("Window shortcut %@: %@", action.title, problem)
                            NSSound.beep()
                            if !WindowManager.isTrusted { WindowManager.requestAccess() }
                        }
                    })
                }
            }
        }
        // Shortcuts using all four modifiers are also run directly by the Hyper key's event tap.
        let hyperModifiers: Shortcut.Modifier = [.command, .option, .control, .shift]
        HyperKeyService.shared.actions = Dictionary(
            wanted.values.filter { $0.shortcut.modifierSet == hyperModifiers }.map { (UInt16($0.shortcut.keyCode), $0.action) },
            uniquingKeysWith: { first, _ in first }
        )
        // Drop what is gone or changed (the old key must be released before its replacement is taken).
        for (id, live) in hotKeys where wanted[id]?.shortcut != live.shortcut { hotKeys[id] = nil }
        var needsRetry = false
        for (id, target) in wanted where hotKeys[id] == nil {
            if let key = GlobalHotKey(shortcut: target.shortcut, action: target.action) {
                hotKeys[id] = (target.shortcut, key)
                store.failures[id] = nil
            } else {
                store.failures[id] = "Another app is using \(target.shortcut.display)."
                needsRetry = true
            }
        }
        guard needsRetry, attempt < 15 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            syncHotKeys(attempt: attempt + 1)
        }
    }

    /// Opens a tool's screen directly, as its global shortcut does. Pressing it again while it is showing hides the panel.
    func openTool(_ id: String) {
        if let action = ToolRegistry.tool(id: id)?.directAction {
            // A screenshot shortcut leaves the launcher alone, so the launcher itself can be captured.
            if !id.hasPrefix("screenshot") { hideLauncher() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { action() } }
            return
        }
        guard let panel else { return }
        if panel.isVisible, navigation.path == [.tool(id)] { hideLauncher(); return }
        showLauncher()
        navigation.path.append(.tool(id))
    }

    /// Releases the shortcut, starts a fresh copy of the app, then quits this one.
    func restart() {
        hotKeys.removeAll()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--show-launcher" }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if error == nil { NSApp.terminate(nil) } else { AppDelegate.shared?.syncHotKeys() }
            }
        }
    }

    /// The launcher is an accessory app that never activates, so windows it opens
    /// (About, Settings) must explicitly take the front or they appear behind
    /// whatever app is in use.
    static func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
    }

    func showAbout() {
        Self.bringToFront()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "A fast command palette for macOS, built with Liquid Glass.")
        ])
    }

    /// Opens the Settings window, from places outside SwiftUI such as the menu bar icon.
    func openSettings() {
        Self.bringToFront()
        openSettingsHandler?()
    }

    func toggleLauncher() {
        guard let panel else { return }
        if panel.isVisible { hideLauncher() } else { showLauncher() }
    }

    func showLauncher() {
        guard let panel else { return }
        navigation.reset()
        panel.positionOnActiveScreen()
        // Pick up newly installed apps; a no-op refresh changes nothing.
        Task { await appIndex.reload() }
        // The panel is non-activating, so the frontmost app keeps its focus
        // while the search field receives key events.
        panel.makeKeyAndOrderFront(nil)
        navigation.requestFocus()
    }

    /// Hides the panel without forgetting where the user was (for tools that hand the screen to a system picker).
    func suspendLauncher() { panel?.orderOut(nil) }

    /// Brings the panel back exactly as it was, with the keyboard in it.
    func resumeLauncher() {
        guard let panel else { return }
        panel.makeKeyAndOrderFront(nil)
        navigation.requestFocus()
    }

    /// Opens the launcher on a new chat that starts with `text`.
    func askAI(about text: String) {
        showLauncher()
        navigation.path.append(.chat(ChatLaunch(prompt: "Help me with this text:\n\n" + text)))
    }

    func hideLauncher() {
        panel?.orderOut(nil)
        navigation.panelDidHide()
        MemoryRelief.schedule()
    }

    /// Escape walks back up the navigation stack before closing the panel.
    private func handleEscape() {
        if navigation.dismissOverlay() { return }
        if navigation.path.isEmpty {
            hideLauncher()
        } else {
            navigation.path.removeLast()
        }
    }
}

extension ExtensionHost {
    /// Bridges extensions to the real pasteboard and the unified log.
    static let system = ExtensionHost(
        readClipboard: { NSPasteboard.general.string(forType: .string) },
        writeClipboard: { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        log: { entry in
            NSLog("[extension %@] %@: %@", entry.extensionID, entry.level.rawValue, entry.message)
        },
        grants: { id in ExtensionPermissionStore.grants(for: id) },
        storageDirectory: ExtensionPaths.data
    )
}

extension ExtensionManager {
    /// Extensions shipped in the app bundle, then the ones the user installed.
    static var searchDirectories: [URL] {
        var directories: [URL] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Extensions") {
            directories.append(bundled)
        }
        directories.append(ExtensionPaths.user)
        return directories
    }
}
