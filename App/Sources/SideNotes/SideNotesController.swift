import AppKit
import FluenceTools
import SwiftUI

/// The panel at the screen edge: borderless, floating over every desktop, and able to take typing without bringing
/// Fluence to the front of the app you were in.
final class SideNotesPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        title = "Side Notes"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated {
            let ui = SideNotesUI.shared
            if ui.ask != nil { ui.ask = nil }
            else if ui.searching { SideNotesActions.endSearch() }
            else if ui.showingTrash { ui.showingTrash = false }
            else { SideNotesController.shared.hide() }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let handled: Bool = MainActor.assumeIsolated {
            switch (flags, key) {
            case ([.command], "n"): SideNotesActions.newNote()
            case ([.command], "f"): SideNotesActions.startSearch()
            case ([.command], "w"): SideNotesController.shared.hide()
            case ([.command, .shift], "n"): SideNotesActions.newFolder()
            case ([.command, .option], "v"): SideNotesActions.newFromClipboard()
            case ([.command, .shift], "m"): SideNotesActions.showMoveMenu()
            case ([.command], ","): SideNotesController.shared.openSettings()
            default:
                guard flags == [.command], key.count == 1, let number = Int(key) else { return false }
                SideNotesActions.switchFolder(number)
            }
            return true
        }
        return handled || super.performKeyEquivalent(with: event)
    }
}

private final class SideContainerView: NSView {}

/// The hosting view takes the first click, so a click lands even when another app is in front.
private final class SideHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows and hides the panel, and owns everything that opens it: the Open Bar, the hot side, the ⌃⌥⌘ tap and the menu
/// bar icon. With the tool switched off none of these exist.
@MainActor
final class SideNotesController: NSObject {
    static let shared = SideNotesController()

    enum Reason { case user, hover }

    private var panel: SideNotesPanel?
    private var shownScreen: NSScreen?
    private var openedByHover = false
    private var bars: [SideOpenBar] = []
    private var hotSides: [EdgeTrigger] = []
    private var statusItem: NSStatusItem?
    private var outsideMonitors: [Any] = []
    private var tapMonitors: [Any] = []
    private var tap = SideModifierTap()
    private var leaveTimer: Timer?
    private var releaseTask: Task<Void, Never>?
    private var screensObserver: NSObjectProtocol?
    private var resizeStartX: CGFloat = 0
    private var inModal = false
    private(set) var isShown = false
    /// Test copies: show without taking the keyboard or the front.
    private let quiet = ProcessInfo.processInfo.environment["FLUENCE_TEST_BACKGROUND"] == "1"

    var enabled: Bool { ToolSettings.shared.isEnabled(.sideNotes) }
    private var config: SideNotesConfig { SideNotesSettingsStore.shared.config }

    // MARK: Setting up

    /// Makes the Open Bar, hot side, key tap and menu bar icon match Settings.
    func apply() {
        if screensObserver == nil {
            screensObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SideNotesController.shared.apply() }
            }
        }
        guard enabled else {
            hide(animated: false)
            releaseContent()
            bars.forEach { $0.close() }
            bars = []
            hotSides.forEach { $0.hide() }
            hotSides = []
            setStatusItem(false)
            setModifierTap(false)
            return
        }
        placeBars()
        placeHotSides()
        setStatusItem(config.menuBarIcon)
        setModifierTap(config.modifierTap)
        if let panel {
            panel.appearance = SideTheme.resolve(config).scheme
            if isShown, let screen = shownScreen ?? NSScreen.main {
                panel.setFrame(frame(on: screen), display: true)
                watchOutside()
            }
        }
    }

    /// The default global shortcuts, added once. A combination something else owns is simply left off.
    func seedShortcuts() {
        let key = "sidenotesShortcutsSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let store = ShortcutStore.shared
        for (tool, code) in [(LauncherTool.sideNotes, UInt32(1)), (.sideNoteNew, 45), (.sideNoteClipboard, 9)] {
            let id = ShortcutStore.toolKey(tool.id)
            if store.map.bindings[id] == nil { store.set(Shortcut(keyCode: code, modifiers: [.control, .option, .command]), for: id) }
        }
    }

    /// The screens whose chosen edge is not shared with another screen, so the bar sits at a true edge.
    private func edgeScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        let free = screens.filter { screen in
            let x = config.edge == .right ? screen.frame.maxX + 1 : screen.frame.minX - 1
            return !screens.contains { $0 !== screen && $0.frame.minX <= x && x <= $0.frame.maxX
                && $0.frame.minY < screen.frame.maxY && $0.frame.maxY > screen.frame.minY }
        }
        let usable = free.isEmpty ? Array(screens.prefix(1)) : free
        return config.openBarOnAllScreens ? usable : Array(usable.prefix(1))
    }

    private func placeBars() {
        let screens = config.showOpenBar ? edgeScreens() : []
        while bars.count > screens.count { bars.removeLast().close() }
        while bars.count < screens.count { bars.append(SideOpenBar()) }
        for (bar, screen) in zip(bars, screens) {
            bar.place(on: screen, edge: config.edge, position: config.openBarPosition)
            if isShown, shownScreen == screen { bar.orderOut() } else { bar.orderIn() }
        }
    }

    private func placeHotSides() {
        hotSides.forEach { $0.hide() }
        hotSides = []
        guard config.hotSide else { return }
        for screen in edgeScreens() {
            let trigger = EdgeTrigger(onEnter: { [weak self] in self?.pointerReachedEdge(screen) })
            let visible = screen.visibleFrame
            let x = config.edge == .right ? screen.frame.maxX - 1 : screen.frame.minX
            // The corners stay free for macOS and Trackpad Edges.
            trigger.show(over: CGRect(x: x, y: visible.minY + 60, width: 1, height: max(visible.height - 120, 40)), level: .floating)
            hotSides.append(trigger)
        }
    }

    private var hotPending = false
    private func pointerReachedEdge(_ screen: NSScreen) {
        guard !isShown, !hotPending else { return }
        hotPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + config.hotSideDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hotPending = false
                let mouse = NSEvent.mouseLocation
                let atEdge = self.config.edge == .right ? mouse.x >= screen.frame.maxX - 2 : mouse.x <= screen.frame.minX + 2
                // A held button means something is being dragged past, not a visit.
                if atEdge, screen.frame.insetBy(dx: -2, dy: 0).contains(mouse), NSEvent.pressedMouseButtons == 0 { self.show(.hover, on: screen) }
            }
        }
    }

    private func setStatusItem(_ on: Bool) {
        if !on {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Side Notes")
        item.button?.toolTip = "Side Notes"
        item.button?.target = self
        item.button?.action = #selector(statusClicked)
        statusItem = item
    }

    @objc private func statusClicked() { toggle() }

    /// ⌃⌥⌘ pressed and released on its own. Modifier changes are all this listens to; whether a key or click happened in
    /// between is asked of the system afterwards, so typing is never observed.
    private func setModifierTap(_ on: Bool) {
        tapMonitors.forEach(NSEvent.removeMonitor)
        tapMonitors = []
        tap = SideModifierTap()
        guard on else { return }
        let handle: (NSEvent) -> Void = { [weak self] event in MainActor.assumeIsolated { self?.modifiersChanged(event.modifierFlags) } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handle) { tapMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { handle($0); return $0 }) { tapMonitors.append(local) }
    }

    private func modifiersChanged(_ raw: NSEvent.ModifierFlags) {
        let flags = raw.intersection([.command, .option, .control, .shift, .function])
        guard let held = tap.change(threeDown: flags == [.command, .option, .control], extra: flags.contains(.shift) || flags.contains(.function),
                                    none: flags.isEmpty, time: ProcessInfo.processInfo.systemUptime) else { return }
        let used = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < held + 0.1
        }
        if !used { toggle() }
    }

    // MARK: Showing and hiding

    func toggle(on screen: NSScreen? = nil) {
        if isShown { hide() } else { show(.user, on: screen) }
    }

    private func pointerScreen() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private func frame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let width = min(CGFloat(config.width), visible.width - 40)
        let x = config.edge == .right ? visible.maxX - width - 8 : visible.minX + 8
        return NSRect(x: x, y: visible.minY + 8, width: width, height: visible.height - 16)
    }

    func show(_ reason: Reason = .user, on screen: NSScreen? = nil) {
        guard enabled, let screen = screen ?? pointerScreen() else { return }
        releaseTask?.cancel()
        releaseTask = nil
        let panel = self.panel ?? SideNotesPanel()
        self.panel = panel
        if !(panel.contentView is SideContainerView) {
            // The editor's floating toolbar sits beside the hosting view, not inside it.
            let container = SideContainerView(frame: NSRect(origin: .zero, size: panel.frame.size))
            let host = SideHostingView(rootView: SideNotesPanelView())
            host.sizingOptions = []
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            panel.contentView = container
        }
        panel.appearance = SideTheme.resolve(config).scheme
        let wasShown = isShown
        isShown = true
        shownScreen = screen
        openedByHover = reason == .hover
        let target = frame(on: screen)
        if !wasShown {
            var start = target
            start.origin.x += config.edge == .right ? 36 : -36
            panel.setFrame(start, display: true)
            panel.alphaValue = 0
        }
        if quiet { panel.level = .normal; panel.orderBack(nil) } else if reason == .hover { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated { panel.invalidateShadow() }
        }
        for bar in bars where bar.screen == screen { bar.orderOut() }
        watchOutside()
        watchPointer()
    }

    func hide(animated: Bool = true) {
        guard isShown, let panel else { return }
        isShown = false
        SideNotesStore.shared.flush()
        outsideMonitors.forEach(NSEvent.removeMonitor)
        outsideMonitors = []
        leaveTimer?.invalidate()
        leaveTimer = nil
        SideNotesUI.shared.ask = nil
        for bar in bars { bar.orderIn() }
        var end = panel.frame
        end.origin.x += config.edge == .right ? 30 : -30
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, !self.isShown else { return }
            panel.orderOut(nil)
            self.scheduleRelease()
        }
        guard animated else { finish(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(end, display: true)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { finish() }
        }
        // With the screen locked or asleep an animation may never report back; the window still has to go.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated { if self?.isShown == false, panel.isVisible { finish() } }
        }
    }

    /// A hidden panel lets go of its views and pictures after a while.
    private func scheduleRelease() {
        releaseTask?.cancel()
        releaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, !self.isShown else { return }
            self.releaseContent()
        }
    }

    private func releaseContent() {
        releaseTask?.cancel()
        releaseTask = nil
        guard let panel, !isShown else { return }
        panel.contentView = NSView()
        self.panel = nil
        SideNotesUI.shared.reset()
        MemoryRelief.schedule()
    }

    /// A click elsewhere closes the panel. It acts on the release of a plain click, so dragging a file in from another
    /// app doesn't close it first.
    private func watchOutside() {
        outsideMonitors.forEach(NSEvent.removeMonitor)
        outsideMonitors = []
        guard config.hideOnOutsideClick else { return }
        var down: NSPoint?
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isShown, !self.config.keepOpen, !self.inModal, let panel = self.panel else { return }
                let mouse = NSEvent.mouseLocation
                switch event.type {
                case .leftMouseDown: down = mouse
                case .rightMouseDown:
                    if !panel.frame.contains(mouse) { self.hide() }
                default:
                    guard let start = down else { return }
                    down = nil
                    if !panel.frame.contains(start), !panel.frame.contains(mouse), hypot(mouse.x - start.x, mouse.y - start.y) < 6 { self.hide() }
                }
            }
        }) { outsideMonitors.append(monitor) }
    }

    /// A panel that opened because the pointer touched the edge leaves again when the pointer does, unless it is in use.
    private func watchPointer() {
        leaveTimer?.invalidate()
        leaveTimer = nil
        guard openedByHover else { return }
        var away = 0
        leaveTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShown, let panel = self.panel else { return }
                // Typing or clicking in the panel makes it a normal one.
                if panel.isKeyWindow || self.config.keepOpen { self.leaveTimer?.invalidate(); return }
                let inside = panel.frame.insetBy(dx: -24, dy: -24).contains(NSEvent.mouseLocation)
                away = inside || NSEvent.pressedMouseButtons != 0 || self.inModal ? 0 : away + 1
                if away >= 3 { self.hide() }
            }
        }
    }

    // MARK: Resizing

    func beginResize() { resizeStartX = NSEvent.mouseLocation.x }

    func resize(from width: Double) {
        let delta = NSEvent.mouseLocation.x - resizeStartX
        let new = width + Double(config.edge == .right ? -delta : delta)
        SideNotesSettingsStore.shared.config.width = min(max(new, 280), 680)
        if let panel, let screen = shownScreen { panel.setFrame(frame(on: screen), display: true) }
    }

    // MARK: Helpers

    /// Open and save panels need the app in front; the notes panel stays where it is meanwhile.
    func runModal(_ work: () -> Void) {
        inModal = true
        let level = panel?.level
        panel?.level = .normal
        NSApp.activate(ignoringOtherApps: true)
        work()
        if let level { panel?.level = level }
        inModal = false
        if isShown, !quiet { panel?.makeKeyAndOrderFront(nil) }
    }

    var contentView: NSView? { panel?.contentView }

    func openSettings() {
        if !config.keepOpen { hide() }
        SettingsNavigator.shared.request = "tool-side-notes"
        AppDelegate.shared?.openSettings()
    }

    /// Shows the panel (if needed) and then does something in it.
    func showThen(_ work: @escaping @MainActor () -> Void) {
        if !isShown { show() } else if !quiet { panel?.makeKeyAndOrderFront(nil) }
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }
}

// MARK: - Open Bar

/// The small glass tab at the screen edge: click to open, drag to move it, drop things on it to keep them.
@MainActor
final class SideOpenBar {
    private final class BarPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private static let size = NSSize(width: 16, height: 76)
    private let panel: BarPanel
    private let view = BarView(frame: NSRect(origin: .zero, size: SideOpenBar.size))
    private(set) var screen: NSScreen?

    init() {
        panel = BarPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.contentView = view
        view.owner = self
    }

    func place(on screen: NSScreen, edge: SideEdge, position: Double) {
        self.screen = screen
        view.edge = edge
        let visible = screen.visibleFrame
        let travel = max(visible.height - Self.size.height - 16, 0)
        let y = visible.maxY - 8 - Self.size.height - travel * CGFloat(min(max(position, 0), 1))
        let x = edge == .right ? visible.maxX - Self.size.width : visible.minX
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: Self.size), display: true)
    }

    func orderIn() {
        view.resting()
        panel.orderFrontRegardless()
        if ProcessInfo.processInfo.environment["FLUENCE_TEST_BACKGROUND"] == "1" { panel.level = .normal; panel.orderBack(nil) }
    }
    func orderOut() { panel.orderOut(nil) }
    func close() { panel.orderOut(nil); panel.contentView = nil }

    private final class BarView: NSView {
        weak var owner: SideOpenBar?
        var edge: SideEdge = .right { didSet { layoutTab() } }
        private let glass = NSGlassEffectView()
        private let grip = NSView()
        private var hovering = false { didSet { layoutTab() } }
        private var dragStart: NSPoint?
        private var dragged = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            glass.cornerRadius = 7
            addSubview(glass)
            grip.wantsLayer = true
            grip.layer?.cornerRadius = 1.5
            addSubview(grip)
            registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff])
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("Open Side Notes")
            toolTip = "Side Notes. Drag to move, right-click for options, drop things to keep them."
            layoutTab()
        }

        required init?(coder: NSCoder) { fatalError() }

        func resting() { hovering = false }

        /// Slim at rest, wider under the pointer; always flush with the screen edge.
        private func layoutTab() {
            let width: CGFloat = hovering ? 15 : 9
            let x = edge == .right ? bounds.width - width : 0
            // Overhanging the edge squares off the corners against it.
            glass.frame = NSRect(x: edge == .right ? x : x - 7, y: 0, width: width + 7, height: bounds.height)
            grip.frame = NSRect(x: x + (width - 3) / 2, y: bounds.midY - 14, width: 3, height: 28)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                grip.layer?.backgroundColor = (hovering ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.4)).cgColor
            }
        }

        override func viewDidChangeEffectiveAppearance() { layoutTab() }

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

        override func mouseDown(with event: NSEvent) {
            dragStart = NSEvent.mouseLocation
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStart, let screen = owner?.screen else { return }
            let mouse = NSEvent.mouseLocation
            if !dragged, abs(mouse.y - start.y) < 4 { return }
            dragged = true
            let visible = screen.visibleFrame
            let travel = max(visible.height - SideOpenBar.size.height - 16, 1)
            let position = (visible.maxY - 8 - SideOpenBar.size.height / 2 - mouse.y) / travel
            owner?.place(on: screen, edge: edge, position: Double(position))
        }

        override func mouseUp(with event: NSEvent) {
            guard let screen = owner?.screen else { return }
            if dragged {
                let visible = screen.visibleFrame
                let travel = max(visible.height - SideOpenBar.size.height - 16, 1)
                let y = window?.frame.midY ?? 0
                SideNotesSettingsStore.shared.config.openBarPosition = Double(min(max((visible.maxY - 8 - SideOpenBar.size.height / 2 - y) / travel, 0), 1))
            } else {
                SideNotesController.shared.toggle(on: screen)
            }
        }

        override func accessibilityPerformPress() -> Bool {
            SideNotesController.shared.toggle(on: owner?.screen)
            return true
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let settings = SideNotesSettingsStore.shared
            for edge in SideEdge.allCases {
                let item = SideMenuItem(title: "\(edge.title) Side") { settings.config.edge = edge }
                item.state = settings.config.edge == edge ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(SideMenuItem(title: "New Note") { SideNotesController.shared.showThen { SideNotesActions.newNote() } })
            menu.addItem(SideMenuItem(title: "New Note from Clipboard") { SideNotesController.shared.showThen { SideNotesActions.newFromClipboard() } })
            menu.addItem(.separator())
            menu.addItem(SideMenuItem(title: "Hide the Open Bar") { settings.config.showOpenBar = false })
            menu.addItem(SideMenuItem(title: "Side Notes Settings…") { SideNotesController.shared.openSettings() })
            return menu
        }

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            hovering = true
            return .copy
        }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { hovering = false }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            hovering = false
            let store = SideNotesStore.shared
            let ids = store.addNotes(from: sender.draggingPasteboard, in: SideNotesActions.folder)
            guard let first = ids.last else { return false }
            let screen = owner?.screen
            // Next turn of the run loop: the bar goes away when the panel shows, which mustn't happen mid-drop.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SideNotesController.shared.show(.hover, on: screen)
                    SideNotesUI.shared.scrollTarget = first
                    SideNotesUI.shared.flash("Kept in Side Notes")
                }
            }
            return true
        }
    }
}
