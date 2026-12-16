import AppKit
import FluenceApps
import FluenceData
import FluenceExtensions
import FluenceTools
import SwiftData
import SwiftUI
import WebKit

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
    private var vitals: VitalsController?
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

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL { openMarkdownFile(url) } else { FluenceActions.handle(url) }
        }
    }

    /// A file handed to the app (Open With, or Fluence chosen as the default for .md): shown in the Markdown tool.
    private func openMarkdownFile(_ url: URL) {
        let delay = panel == nil ? 1.2 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated {
            self.openTool("markdown", immediately: true)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                await MarkdownController.shared.open(url)
            }
        } }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let log = CrashLogger.shared
        if !log.quitConfirmed, log.isCommandQ {
            // ⌘Q sits next to the keys used for typing and is easy to hit by mistake, so it always asks. Quitting from
            // the menu bar, the launcher menu or Restart doesn't.
            let editing = editorHasFocus
            log.noteGuard("⌘Q pressed; waiting for an answer (\(editing ? "a text editor had focus" : "no editor"), focus: \(focusDescription))")
            askToQuit(editing: editing)
            return .terminateCancel
        }
        log.noteQuit(log.describeQuit() + ", focus: \(focusDescription)")
        return .terminateNow
    }

    /// True while the window receiving keys is typing into a text or code editor (not a one-line field).
    /// Fluence is an accessory app, so `NSApp.keyWindow` is often nil even while a panel or window takes keys;
    /// the key press's own window, or any window that is key, is used instead.
    private var editorHasFocus: Bool {
        let event = NSApp.currentEvent
        let window = (event?.type == .keyDown ? event?.window : nil) ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isKeyWindow }
        return Self.isEditor(window?.firstResponder)
    }

    /// What had the keyboard when a quit came in, for the quit log.
    private var focusDescription: String {
        let event = NSApp.currentEvent
        let window = (event?.type == .keyDown ? event?.window : nil) ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isKeyWindow }
        guard let window else { return "no key window" }
        return "\(type(of: window)) / \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")"
    }

    static func isEditor(_ responder: NSResponder?) -> Bool {
        switch responder {
        case let text as NSTextView: !text.isFieldEditor
        case is WKWebView: true
        default: false
        }
    }

    /// `--quit-guard-selftest`: checks the editor detection against a real, non-active panel and exits.
    static func quitGuardSelfTest() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let field = NSTextField(frame: NSRect(x: 0, y: 110, width: 200, height: 24))
        let panel = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 200, height: 140), styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
        panel.contentView?.addSubview(text)
        panel.contentView?.addSubview(field)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(text)
        let editor = shared?.editorHasFocus ?? false
        let appKeyWindowNil = NSApp.keyWindow == nil
        panel.makeFirstResponder(field)
        let fieldResult = shared?.editorHasFocus ?? true
        print("QUITGUARD selftest: editor=\(editor) (want true), oneLineField=\(fieldResult) (want false), NSApp.keyWindow nil=\(appKeyWindowNil)")
        exit(editor && !fieldResult ? 0 : 1)
    }

    /// Asks "Quit Fluence?", with Cancel as the default so a held or stray key can't confirm it.
    private func askToQuit(editing: Bool) {
        let title = "Quit Fluence?"
        let message = editing ? "You were typing in an editor. Quitting closes everything open in Fluence."
            : "You pressed ⌘Q. To quit without this question, use the menu bar icon."
        let quit = {
            CrashLogger.shared.quitConfirmed = true
            NSApp.terminate(nil)
        }
        if let panel, panel.isKeyWindow {
            navigation.confirmation = PendingConfirmation(title: title, message: message, confirmTitle: "Quit", action: { quit() }, cancelsOnReturn: true)
        } else {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit")
            alert.buttons[0].keyEquivalent = "\r"
            alert.buttons[1].keyEquivalent = ""
            if alert.runModal() == .alertSecondButtonReturn { quit() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClaudeHookServer.shared.stop()
        WatchEngine.shared.saveNow()
        FRStore.shared.stop()
        SideNotesStore.flushIfLoaded()
        if CanvasStore.shared.loaded { CanvasStore.shared.saveNow() }
        if JournalController.isLoaded { JournalController.shared.flush() }
        ReaderController.shared.library.saveNow()
        guard MarkdownController.isLoaded else { return }
        MarkdownController.shared.saveIfNeeded()
        MarkdownController.shared.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MemoryRelief.capGlyphCache()
        // Caches that only exist to be quick next time are let go after a minute without use.
        let offloader = IdleOffloader.shared
        offloader.register("searchIcons") { MainActor.assumeIsolated { FileIconCache.clear() } }
        offloader.register("radialIcons") { MainActor.assumeIsolated { RadialIcons.clear() } }
        offloader.register("wallhavenImages") { MainActor.assumeIsolated { WallhavenThumbnails.shared.clear() } }
        offloader.register("captureThumbs") { MainActor.assumeIsolated { HistoryThumbnails.clear() } }
        offloader.register("gifPreviews") { MainActor.assumeIsolated { GifImageCache.clear() } }
        offloader.register("clipboardThumbs") { MainActor.assumeIsolated { Thumbnails.releaseAll() } }
        // One-time setup: `open -n App --env FLUENCE_CANVAS_SEED_TOKEN=… --args --canvas-seed-token` saves the Canvas token to
        // this app's own Keychain item (so it can read it back without a prompt) and quits before anything else starts.
        if CommandLine.arguments.contains("--canvas-seed-token") {
            let token = ProcessInfo.processInfo.environment["FLUENCE_CANVAS_SEED_TOKEN"] ?? ""
            exit(CanvasKeychain.setToken(token) ? 0 : 1)
        }
        CrashLogger.shared.start()
        if CommandLine.arguments.contains("--quit-guard-selftest") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { Self.quitGuardSelfTest() } } }
        UpdateService.shared.start()
        AppUpdater.shared.start()
        AppearanceMode.migrateLegacy()
        if CommandLine.arguments.contains("--chain-selftest") { CommandChain.selfTest() }
        if CommandLine.arguments.contains("--webdev-selftest") { WDSelfTest.run() }
        if CommandLine.arguments.contains("--jsexamples-selftest") { WDDemoSelfTest.start() }
        if CommandLine.arguments.contains("--connections-selftest") { ConnectionSelfTest.run() }
        if CommandLine.arguments.contains("--keys-selftest") { KeysSelfTest.run() }
        if CommandLine.arguments.contains("--journal-selftest") { JournalSelfTest.run() }
        if CommandLine.arguments.contains("--canvas-selftest") { CanvasSelfTest.run(live: CommandLine.arguments.contains("--canvas-live")) }
        // Test runs: `--reader-add <file>` (repeatable) adds books to the Reader library at launch.
        do {
            let args = CommandLine.arguments
            let files = args.indices.filter { args[$0] == "--reader-add" && args.indices.contains($0 + 1) }.map { URL(fileURLWithPath: args[$0 + 1]) }
            if !files.isEmpty { Task { @MainActor in ReaderLibrary.shared.load(); await ReaderLibrary.shared.add(files) } }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--reader-selftest"), CommandLine.arguments.indices.contains(i + 1) { ReaderSelfTest.run(folder: CommandLine.arguments[i + 1]) }
        if let i = CommandLine.arguments.firstIndex(of: "--webwatch-selftest") {
            WatchSelfTest.run(server: CommandLine.arguments.indices.contains(i + 1) ? CommandLine.arguments[i + 1] : nil)
        }
        if CommandLine.arguments.contains("--jarvis-tools-selftest") { JarvisToolsSelfTest.run() }
        if CommandLine.arguments.contains("--radial-selftest") { RadialModel.shared.selfTest() }
        let panel = LauncherPanel(
            rootView: { [unowned self] in
                LauncherView(dismiss: { [weak self] in self?.hideLauncher() })
                    .environment(navigation)
                    .environment(extensions)
                    .environment(appIndex)
                    .environment(usage)
                    .modelContainer(dataContainer)
            }
        )
        panel.sizing = navigation.sizing
        navigation.resizePanel = { [weak panel] size in panel?.resize(to: size) }
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onResignKey = { [weak self] in
            // Choosing a screenshot area takes the keys for a moment; the launcher stays so it can be captured.
            if ScreenshotService.shared.holdsWindowsOpen { return }
            self?.hideLauncher()
        }
        self.panel = panel
        OpenSettingsBridge.install()

        ShortcutStore.shared.onChange = { [weak self] in self?.syncHotKeys() }
        ToolSettings.shared.onChange = { [weak self] id, enabled in
            if id == LauncherTool.clipboard.id {
                if enabled { ClipboardMonitor.shared.start() } else { ClipboardMonitor.shared.stop() }
            }
            if id == LauncherTool.hop.id { HopChord.shared.apply() }
            if id == LauncherTool.sideNotes.id { SideNotesController.shared.apply() }
            if id == LauncherTool.webWatcher.id { if enabled { WatchEngine.shared.start() } else { WatchEngine.shared.stop() } }
            if id == LauncherTool.folderRules.id { if enabled { FRStore.shared.start() } else { FRStore.shared.stop() } }
            if id == LauncherTool.canvas.id { if enabled { CanvasStore.shared.applyBackgroundSetting() } else { CanvasNotifier.clearScheduled() } }
            self?.syncHotKeys()
        }
        statusItem = StatusItemController(appDelegate: self)
        vitals = VitalsController(appDelegate: self)
        syncHotKeys()
        HyperKeyService.shared.apply()
        FluenceMemory.shared.startRecording()
        // Freed memory is only handed back to macOS when asked (and only the launcher panel asked). Leaving the app
        // after using Settings, the menu bar panel or any other window now does the same.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MemoryRelief.scheduleIdleTrim() }
        }
        if ToolSettings.shared.isEnabled(.webWatcher) { WatchEngine.shared.start() }
        // Folder Rules watches only once there are folders; with none it costs nothing but this check.
        if ToolSettings.shared.isEnabled(.folderRules), !CommandLine.arguments.contains("--folderrules-selftest") { FRStore.shared.start() }
        if ToolSettings.shared.isEnabled(.canvas), CanvasKeychain.hasToken { CanvasStore.shared.applyBackgroundSetting() }
        if ToolSettings.shared.isEnabled(.volumeMixer) {
            // Later, so a slow audio-permission check can never hold up the launch.
            Task { try? await Task.sleep(for: .seconds(4)); AudioMatrixModel.shared.resumeIfEnabled() }
        }
        CommandTabService.shared.apply()
        GestureService.shared.apply()
        HopChord.shared.apply()
        BatteryModel.shared.startIfAlertsWanted()
        EdgeSliderService.shared.apply()
        SwipePadService.shared.seedShortcut()
        CheatsheetController.shared.seedShortcut()
        SideNotesController.shared.seedShortcuts()
        SideNotesController.shared.apply()
        // Test runs: `--sidenotes-selftest <folder>` checks the panel, editor, export and automation on scratch notes (set
        // FLUENCE_SIDENOTES_DIR to a folder inside it), writes a report and quits.
        if let index = CommandLine.arguments.firstIndex(of: "--sidenotes-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            SideNotesSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--show-sidenotes` opens the panel after launch.
        if CommandLine.arguments.contains("--show-sidenotes") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { SideNotesController.shared.show() } }
        }
        // Test runs: `--show-cheatsheet` opens the Cheatsheet once launch has finished.
        if CommandLine.arguments.contains("--show-cheatsheet") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { CheatsheetController.shared.show() } }
        }
        if CommandLine.arguments.contains("--swipepad-sim") { SwipePadSim.run() }
        if CommandLine.arguments.contains("--swipepad-selftest") { DispatchQueue.global().async { SwipeDecoderSelfTest.run() } }
        if CommandLine.arguments.contains("--edge-selftest") { EdgeSelfTest.run() }
        // Test runs: `--edge-sim` plays a short slide along the top edge, then puts the level back where it was.
        if CommandLine.arguments.contains("--edge-sim") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    let service = EdgeSliderService.shared
                    let action = service.topAction
                    let before = SystemLevels.level(for: action)
                    service.handle(.began(.top))
                    for step in 1...6 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.25) {
                            MainActor.assumeIsolated { service.handle(.moved(-Double(step) * 0.02)) }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                        MainActor.assumeIsolated {
                            let during = SystemLevels.level(for: action)
                            service.handle(.ended)
                            if let before { SystemLevels.set(before, for: action) }
                            NSLog("edge-sim: %@ before %.3f during %.3f restored %.3f", action.rawValue, before ?? -1, during ?? -1, SystemLevels.level(for: action) ?? -1)
                        }
                    }
                }
            }
        }
        // Test runs: `--edge-hardware-check` slides the left edge and runs the top-left corner twice, restoring both.
        if CommandLine.arguments.contains("--edge-hardware-check") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated {
                    let service = EdgeSliderService.shared
                    let before = SystemLevels.keyboardBacklight ?? -1
                    service.handle(.began(.left))
                    service.handle(.moved(before > 0.5 ? -0.3 : 0.3))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        MainActor.assumeIsolated {
                            let during = SystemLevels.keyboardBacklight ?? -1
                            service.handle(.ended)
                            SystemLevels.set(before, for: .keyboardBacklight)
                            let muted = HAL.isOutputMuted()
                            service.run(.topLeft)
                            let flipped = HAL.isOutputMuted()
                            service.run(.topLeft)
                            NSLog("edge-hardware: running %d backlight %.2f -> %.2f; muted %@ -> %@ -> %@", service.isRunning ? 1 : 0, before, during, "\(String(describing: muted))", "\(String(describing: flipped))", "\(String(describing: HAL.isOutputMuted()))")
                        }
                    }
                }
            }
        }
        if CommandLine.arguments.contains("--gesture-selftest") { GestureSelfTest.run() }
        if CommandLine.arguments.contains("--gesture-eval") { GestureSelfTest.evaluate() }
        ExternalDockWidgetHost.shared.reload()
        ShelfShake.shared.start()
        RadialMenuController.shared.sync()
        FinderCutPaste.shared.sync()
        TitleBarSwipe.shared.sync()
        QuitOnLastWindow.shared.sync()
        DMGAutoInstall.shared.sync()
        GreenButtonMaximize.shared.sync()
        RedButtonQuit.shared.sync()
        TypingAssist.shared.sync()
        SmoothScroll.shared.sync()
        KeySounds.shared.sync()
        LiveRates.shared.start()
        DragSnap.shared.sync()
        DisplayLayouts.shared.sync()
        AppearanceSchedule.shared.sync()
        DisplayControls.shared.reapplySoftware()
        JarvisCharacter.shared.sync()
        _ = JarvisAgent.shared   // starts the scheduler for scheduled asks
        TimerHUD.shared.start()
        JarvisListeningHUD.shared.start()
        JarvisBubbleHUD.shared.start()
        JarvisMini.shared.sync()
        SettingsBackup.shared.startICloud()
        TextActionsController.shared.sync()
        CaffeineService.shared.launch()
        BarberService.shared.launch()
        NotchDisplays.start()
        if ClaudeAgentSettings.shared.enabled { try? ClaudeHooksInstaller.install() }
        ClaudeAgentCenter.shared.apply()
        // Paper's color scheme is applied once launch has finished: forcing an appearance earlier makes the Bluetooth
        // permission check inside the notch's start-up abort the app.
        DispatchQueue.main.async { MainActor.assumeIsolated { ThemeAppearance.apply() } }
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
        // Test runs: `--keysounds-selftest <file>` checks every key-sound profile and the engine, and writes what it found.
        if let index = CommandLine.arguments.firstIndex(of: "--keysounds-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            let report = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { KeySounds.shared.selfTest(report: report) } }
        }
        // Test runs: `--capture-probe` takes each kind of picture and logs its size, without saving or copying anything.
        if CommandLine.arguments.contains("--capture-probe") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                Task { @MainActor in
                    func describe(_ name: String, _ image: NSImage?, points: CGSize) {
                        guard let image else { NSLog("capture-probe: %@ failed", name); return }
                        let rep = image.representations.first
                        let png = ScreenshotSettings.encode(image, as: .png).flatMap { NSBitmapImageRep(data: $0) }
                        NSLog("capture-probe: %@ asked %.0fx%.0f pt, got %dx%d px, png %dx%d px", name, points.width, points.height,
                              rep?.pixelsWide ?? 0, rep?.pixelsHigh ?? 0, png?.pixelsWide ?? 0, png?.pixelsHigh ?? 0)
                    }
                    for screen in NSScreen.screens {
                        NSLog("capture-probe: screen %@ %.0fx%.0f pt scale %.1f", screen.localizedName, screen.frame.width, screen.frame.height, screen.backingScaleFactor)
                        let rect = CGRect(x: screen.frame.minX + 200, y: screen.frame.minY + 200, width: 400, height: 260)
                        describe("area", await ScreenGrabber.capture(rect: rect, on: screen), points: rect.size)
                        describe("full screen", await ScreenGrabber.captureFullScreen(screen), points: screen.frame.size)
                    }
                    // A selection that falls between pixels: is the picture still the screen's own pixels, one for one?
                    if let screen = NSScreen.main {
                      for (name, loose) in [("whole-point selection", CGRect(x: screen.frame.minX + 200, y: screen.frame.minY + 300, width: 617, height: 368)),
                                            ("loose selection", CGRect(x: screen.frame.minX + 200.37, y: screen.frame.minY + 300.61, width: 616.9, height: 368.4))] {
                        let exact = ScreenGrabber.pixelAligned(loose, on: screen)
                        let scale = screen.backingScaleFactor
                        if let area = await ScreenGrabber.capture(rect: loose, on: screen)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                           let full = await ScreenGrabber.captureFullScreen(screen)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                           let crop = full.cropping(to: CGRect(x: (exact.minX - screen.frame.minX) * scale, y: (screen.frame.maxY - exact.maxY) * scale,
                                                               width: exact.width * scale, height: exact.height * scale)),
                           let a = area.dataProvider?.data, let b = crop.dataProvider?.data, area.width == crop.width, area.height == crop.height {
                            let pa = CFDataGetBytePtr(a)!, pb = CFDataGetBytePtr(b)!
                            var total = 0, differing = 0
                            for y in 0..<area.height {
                                for x in 0..<area.width * 4 {
                                    let d = abs(Int(pa[y * area.bytesPerRow + x]) - Int(pb[y * crop.bytesPerRow + x]))
                                    total += d
                                    if d > 8 { differing += 1 }
                                }
                            }
                            NSLog("capture-probe: %@ %dx%d px, mean difference from the screen's own pixels %.3f, values off by more than 8: %.2f%%",
                                  name, area.width, area.height, Double(total) / Double(area.width * area.height * 4), Double(differing) * 100 / Double(area.width * area.height * 4))
                        } else {
                            NSLog("capture-probe: %@ could not be compared", name)
                        }
                      }
                    }
                    if let window = WindowCatalog.windows().first {
                        describe("window (\(window.owner))", await ScreenGrabber.capture(windowID: window.id), points: window.frame.size)
                    }
                }
            }
        }
        // Test runs: `--screenshot-test fullscreen|annotate|area|window|phone|cards|text|scroll` takes a picture (or opens the editor on one) after launch.
        if let index = CommandLine.arguments.firstIndex(of: "--screenshot-test"), CommandLine.arguments.indices.contains(index + 1) {
            let mode = CommandLine.arguments[index + 1]
            NSLog("screenshot-test: permission=%@", ScreenGrabber.hasPermission ? "yes" : "no")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    if mode == "fullscreen" { ScreenshotService.shared.captureFullscreen() }
                    if mode == "annotate" { ScreenshotService.shared.annotateLast() }
                    if mode == "area" { ScreenshotService.shared.captureArea() }
                    if mode == "window" { ScreenshotService.shared.captureWindow() }
                    if mode == "phone" { self.openTool("screenshot-phone") }
                    if mode == "cards" {
                        ScreenshotService.shared.deliver(CaptureSelfTest.sample(width: 900, height: 500, text: "First card"), from: nil, context: .init())
                        ScreenshotService.shared.deliver(CaptureSelfTest.sample(width: 500, height: 700, text: "Second"), from: nil, context: .init())
                    }
                    if mode == "text" { ScreenshotService.shared.captureText() }
                    if mode == "scroll" { ScreenshotService.shared.startScrollingCapture() }
                }
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--open-tool"), CommandLine.arguments.indices.contains(index + 1) {
            let id = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { self.openTool(id) } }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--folderrules-snapshot"), CommandLine.arguments.indices.contains(i + 1) {
            let dir = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { FRSelfTest.snapshot(into: dir) } }
        }
        // Test runs: `--folderrules-window` opens Folder Rules in its own window.
        if CommandLine.arguments.contains("--folderrules-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { FolderRulesWindow.show() } }
        }
        // Test runs: `--canvas-window` opens Canvas in its own window.
        if CommandLine.arguments.contains("--canvas-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { CanvasWindow.show() } }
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
                RedButtonQuit.shared.sync()
                TypingAssist.shared.sync()
                TextActionsController.shared.sync()
                DragSnap.shared.sync()
            }
        }
        FluenceDockController.shared.apply()
        FDController.shared.apply()
        if CommandLine.arguments.contains("--dock-hider-selftest") { AppleDockHider.selfTest() }
        if let index = CommandLine.arguments.firstIndex(of: "--clipboard-soak"), CommandLine.arguments.indices.contains(index + 1),
           let count = Int(CommandLine.arguments[index + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { ClipboardMonitor.shared.soak(count: min(count, 200)) } }
        }
        // Test runs: `--clipboard-seed <folder>` fills the history with samples; `--clipboard-window` opens the window.
        if let index = CommandLine.arguments.firstIndex(of: "--clipboard-seed"), CommandLine.arguments.indices.contains(index + 1) {
            let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { ClipboardMonitor.shared.seedSamples(in: folder) } }
        }
        if CommandLine.arguments.contains("--clipboard-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { ClipboardWindow.show() } }
        }
        // Test runs: `--shelf-add <file>` puts a file on the Shelf, so its actions can be tried on scratch files.
        if let index = CommandLine.arguments.firstIndex(of: "--shelf-add"), CommandLine.arguments.indices.contains(index + 1) {
            ShelfModel.shared.add(CommandLine.arguments[(index + 1)...].prefix { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) })
        }
        // Test runs: `--capture-selftest <folder>` checks the screenshot pipeline without touching the screen or input.
        if let index = CommandLine.arguments.firstIndex(of: "--capture-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            CaptureSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--file-actions-selftest <folder>` runs every file action on sample files made in that folder.
        if let index = CommandLine.arguments.firstIndex(of: "--file-actions-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            FileActionsSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--folderrules-selftest <folder>` builds a fake folder tree there, runs Folder Rules end to end (helper,
        // AI ladder with a stand-in answer, executor, undo, loop guard, iCloud-style paths), writes a report and quits.
        if let index = CommandLine.arguments.firstIndex(of: "--folderrules-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            FRSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--smart-rename-selftest <folder>` exercises Smart Rename's engine, file operations and undo in that
        // folder (with its own journal there), then quits.
        if let index = CommandLine.arguments.firstIndex(of: "--smart-rename-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            SmartRenameSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--whiteboard-selftest <folder>` exercises the Whiteboard's geometry, gestures, undo, clipboard and saving
        // on scratch boards in that folder, then quits.
        if let index = CommandLine.arguments.firstIndex(of: "--whiteboard-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            WhiteboardSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--markdown-selftest <folder>` exercises the Markdown engine, its safety rules, files and drafts in that
        // folder (with its own draft store there), then quits.
        if let index = CommandLine.arguments.firstIndex(of: "--markdown-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            MarkdownSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--markdown-inline-test` opens the Markdown window on the preview, changes the page as typing would, and
        // logs what reached the document.
        if CommandLine.arguments.contains("--markdown-inline-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { MarkdownInlineTest.run() } }
        }
        // Test runs: `--disk-explorer-selftest <folder>` exercises Disk Explorer's scanner, safety rules, moves and undo on
        // scratch files in that folder (with its own journal there), then quits.
        if let index = CommandLine.arguments.firstIndex(of: "--disk-explorer-selftest"), CommandLine.arguments.indices.contains(index + 1) {
            DiskExplorerSelfTest.run(in: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        // Test runs: `--disk-explorer-window <journal-file> [folder]` shows Disk Explorer in an ordinary window with a throw-away
        // journal, scanning the folder if one is given.
        if let index = CommandLine.arguments.firstIndex(of: "--disk-explorer-window"), CommandLine.arguments.indices.contains(index + 1) {
            let journal = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            let folder = CommandLine.arguments.indices.contains(index + 2) && !CommandLine.arguments[index + 2].hasPrefix("-") ? CommandLine.arguments[index + 2] : nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { DiskExplorerTestWindow.show(scan: folder, journal: journal, navigation: self.navigation)
                if let script = CommandLine.arguments.firstIndex(of: "--disk-explorer-script"), CommandLine.arguments.indices.contains(script + 1) { DiskExplorerTestWindow.script(into: URL(fileURLWithPath: CommandLine.arguments[script + 1])) } } }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--smart-rename-window") {
            let paths = Array(CommandLine.arguments[(index + 1)...].prefix { !$0.hasPrefix("-") })
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { SmartRenameTestWindow.show(paths: paths, navigation: self.navigation)
                if let script = CommandLine.arguments.firstIndex(of: "--smart-rename-script"), CommandLine.arguments.indices.contains(script + 1) { SmartRenameTestWindow.script(into: URL(fileURLWithPath: CommandLine.arguments[script + 1])) } } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HyperKeyService.shared.shutdown(); CommandTabService.shared.shutdown(); EdgeSliderService.shared.shutdown(); SwipePadService.shared.shutdown(); DockBarController.shared.shutdown(); FluenceDockController.shared.shutdown(); FDController.shared.shutdown(); ExternalDockWidgetHost.shared.shutdown(); CaffeineService.shared.shutdown(); NowPlayingService.shared.stop(); SideNotesStore.flushIfLoaded() }
        }
        // A plain `kill` would otherwise leave Caps Lock remapped, so release it on SIGTERM and SIGINT too.
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { CrashLogger.shared.noteQuit(signalNumber == SIGTERM ? "SIGTERM (kill)" : "SIGINT (interrupt)"); HyperKeyService.shared.shutdown(); CommandTabService.shared.shutdown(); EdgeSliderService.shared.shutdown(); SwipePadService.shared.shutdown(); DockBarController.shared.shutdown(); FluenceDockController.shared.shutdown(); FDController.shared.shutdown(); ExternalDockWidgetHost.shared.shutdown(); CaffeineService.shared.shutdown(); NowPlayingService.shared.stop(); SideNotesStore.flushIfLoaded() }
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
        ClipboardMonitor.shared.migrateHistory()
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
            // Fluence Notch: open, snooze and move between modules.
            for (id, action) in NotchDisplays.shortcutActions() {
                if let shortcut = store.map.bindings[id] { wanted[id] = (shortcut, action) }
            }
            // Fluence Dock: control it with the keyboard (only while the dock is on).
            if FluenceDockController.shared.isEnabled {
                for (id, action) in FluenceDockController.shared.shortcutActions() {
                    if let shortcut = store.map.bindings[id] { wanted[id] = (shortcut, action) }
                }
            }
            // Swipe Pad: enter or leave swipe mode (only while it is switched on in Settings).
            if SwipePadService.shared.isEnabled {
                for (id, action) in SwipePadService.shared.shortcutActions() {
                    if let shortcut = store.map.bindings[id] { wanted[id] = (shortcut, action) }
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
    /// `immediately` skips the short pause that lets a key press finish first; a gesture has no key to wait for.
    func openTool(_ id: String, immediately: Bool = false) {
        if let action = ToolRegistry.tool(id: id)?.directAction {
            // A screenshot shortcut leaves the launcher alone, so the launcher itself can be captured. Its overlay
            // doesn't take the app's focus, so it can appear at once instead of after the key press settles.
            if !id.hasPrefix("screenshot") { hideLauncher() }
            if immediately || id.hasPrefix("screenshot") { action() } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { action() } }
            }
            return
        }
        guard let panel else { return }
        if panel.isVisible, navigation.path == [.tool(id)] { hideLauncher(); return }
        showLauncher()
        navigation.path.append(.tool(id))
    }

    /// Shows a tool's screen without the toggle in `openTool`: one that is already showing is left as it is.
    func ensureToolOpen(_ id: String) {
        if let panel, panel.isVisible, navigation.path.last == .tool(id) { return }
        openTool(id, immediately: true)
    }

    /// Releases the shortcut, starts a fresh copy of the app, then quits this one.
    func restart() {
        hotKeys.removeAll()
        CrashLogger.shared.restarting = true
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--show-launcher" }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if error == nil { NSApp.terminate(nil) } else { CrashLogger.shared.restarting = false; AppDelegate.shared?.syncHotKeys() }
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
        if let openSettingsHandler { openSettingsHandler(); return }
        // The action isn't there yet (very early after launch): make sure the bridge exists and try again.
        OpenSettingsBridge.install()
        for delay in [0.15, 0.5, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let handler = self.openSettingsHandler, !self.settingsOpenedByRetry else { return }
                self.settingsOpenedByRetry = true
                handler()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.settingsOpenedByRetry = false }
    }
    private var settingsOpenedByRetry = false

    func toggleLauncher() {
        guard let panel else { return }
        if panel.isVisible { hideLauncher() } else { showLauncher() }
    }

    func showLauncher() {
        guard let panel else { return }
        navigation.reset()
        let rebuilt = panel.installContent()
        panel.positionOnActiveScreen()
        // Pick up newly installed apps; a no-op refresh changes nothing.
        Task { await appIndex.reload() }
        // The panel is non-activating, so the frontmost app keeps its focus
        // while the search field receives key events.
        panel.makeKeyAndOrderFront(nil)
        navigation.requestFocus()
        if rebuilt { refocusAfterRebuild() }
    }

    /// A launcher whose content was just rebuilt asks for the keyboard before its search field exists in a key window,
    /// so the request is repeated for a moment until the field has taken it.
    private func refocusAfterRebuild() {
        for delay in [0.05, 0.15, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, panel.isVisible else { return }
                    if !panel.isKeyWindow { panel.makeKey() }
                    self.navigation.requestFocus()
                }
            }
        }
    }

    /// Hides the panel without forgetting where the user was (for tools that hand the screen to a system picker).
    func suspendLauncher() { panel?.orderOut(nil) }

    /// Brings the panel back exactly as it was, with the keyboard in it.
    func resumeLauncher() {
        guard let panel else { return }
        let rebuilt = panel.installContent()
        panel.makeKeyAndOrderFront(nil)
        navigation.requestFocus()
        if rebuilt { refocusAfterRebuild() }
    }

    /// Opens the launcher on a new chat that starts with `text`.
    func askAI(about text: String) {
        showLauncher()
        navigation.path.append(.chat(ChatLaunch(prompt: "Help me with this text:\n\n" + text)))
    }

    func hideLauncher() {
        panel?.orderOut(nil)
        panel?.restoreStandardSize()
        navigation.panelDidHide()
        panel?.scheduleContentRelease()
        MemoryRelief.schedule()
        MemoryRelief.scheduleIdleTrim()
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
