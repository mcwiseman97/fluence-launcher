import AppKit
import Observation
import SwiftUI

/// The dock's window: borderless, never key, above ordinary windows like the macOS Dock.
final class FDPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        setAccessibilityLabel("Fluence Dock")
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
final class FDController {
    static let shared = FDController()

    let store = FDStore.shared
    let apps = FDApps.shared
    let model = FDDockModel()
    let features = FDFeatures()
    var panel: FDPanel?
    var started = false
    var monitors: [Any] = []
    var observers: [NSObjectProtocol] = []
    var collapseWork: DispatchWorkItem?
    var hideWork: DispatchWorkItem?
    var hidden = false
    var menuTracking = false
    var holdTask: Task<Void, Never>?
    var lastMove = Date.distantPast
    var lastAlong: CGFloat = -1
    // The magnified layout follows a smoothed pointer: the raw position (irregular event timing) sets a target and a
    // display-linked ease moves the layout toward it once per screen refresh, so motion is even at any refresh rate.
    /// Profile icons and backgrounds are decoded once per file change, not on every rebuild of the dock.
    var imageCache: [String: (modified: Date, image: NSImage)] = [:]
    var pointerTarget: CGFloat?
    var pointerLink: CADisplayLink?
    var moveFlush: DispatchWorkItem?

    func setPointer(_ a: CGFloat?) {
        guard let a else {
            pointerTarget = nil; pointerLink?.isPaused = true
            if model.pointer != nil { model.pointer = nil }
            return
        }
        pointerTarget = a
        if model.pointer == nil || store.s.magnification == .bounce { model.pointer = a; pointerLink?.isPaused = true; return }
        pointerLink?.isPaused = false
    }

    @objc private func pointerTick(_ link: CADisplayLink) {
        guard let t = pointerTarget, let cur = model.pointer else { link.isPaused = true; return }
        let dt = max(0.001, link.targetTimestamp - link.timestamp)
        let next = cur + (t - cur) * CGFloat(1 - exp(-dt / 0.04))
        if abs(t - next) < 0.2 { model.pointer = t; link.isPaused = true } else { model.pointer = next }
    }
    var countsAt = Date.distantPast
    var shelfByDrag = false
    /// True from the moment a dock icon starts being dragged until the mouse button comes up: nothing may open the shelf.
    var internalDrag = false
    /// While icons are being reordered the tile list is moved directly; the full rebuild (window counts, images,
    /// Accessibility) waits until the drag is over.
    var reordering = false
    var internalDragActive: Bool {
        if internalDrag, NSEvent.pressedMouseButtons & 1 == 0 { scrollLog("drag flag cleared by button poll"); internalDragEnded() }
        return internalDrag
    }
    var shelfShrink: DispatchWorkItem?
    var minimizedWindows: [UInt32: FDWindow] = [:]
    var lastHoverID: String?
    var suppressClick = false
    private(set) var nativeDockProblem: String?
    /// `--keep-apple-dock` leaves the macOS Dock alone so a test copy never changes system settings.
    var managesNativeDock: Bool { !CommandLine.arguments.contains("--keep-apple-dock") }

    var isEnabled: Bool { store.s.enabled }

    // MARK: Lifecycle

    func apply() {
        NSLog("FDD apply enabled=%d started=%d", store.s.enabled ? 1 : 0, started ? 1 : 0)
        // Test copies: `--fluence-dock-on` shows the dock without saving the setting, `--fluence-dock-settings` opens its window.
        let args = CommandLine.arguments
        if args.contains("--fluence-dock-on") { store.s.enabled = true }
        if args.contains("--fdd-test-pomodoro") { FDTimerModel.pomodoro.start() }
        if let i = args.firstIndex(of: "--fdd-test-widget"), args.indices.contains(i + 2) {   // test copies only: S/M/L stacks of one widget
            let ids = args[i + 1].split(separator: ",").map(String.init)
            store.s.widgetLook = args[i + 2] == "art" ? .art : .glass
            store.stacks = [FDStack(name: "S", size: .small, widgetIDs: ids), FDStack(name: "M", size: .medium, widgetIDs: ids), FDStack(name: "L", size: .large, widgetIDs: ids)]
        }
        if let i = args.firstIndex(of: "--fdd-preview-demo"), args.indices.contains(i + 1), let kind = Int(args[i + 1]) {   // test copies only
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let tile = self.model.tiles.first(where: { $0.kind == .app && $0.running != nil }), let rect = self.tileRect(tile) else { return }
                    FDController.shared.features.previews.showDemo(kind, anchor: rect, edge: self.store.s.edge, settings: self.store.s)
                }
            }
        }
        if let i = args.firstIndex(of: "--fdd-open-widget"), args.indices.contains(i + 1) {   // test copies only: open a widget's panel
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let st = self.store.stacks.first else { return }
                    FDController.shared.features.widgets.toggle(st, model: self.model)
                }
            }
        }
        if args.contains("--fdd-test-stacks") {   // test copies only: one Pomodoro/Timer stack per size
            store.stacks = [FDStack(name: "S", size: .small, widgetIDs: ["fd-pomodoro", "fd-timer"]),
                            FDStack(name: "M", size: .medium, widgetIDs: ["fd-pomodoro", "fd-timer"]),
                            FDStack(name: "L", size: .large, widgetIDs: ["fd-pomodoro", "fd-timer"])]
        }
        if args.contains("--fluence-dock-settings") {
            let page = args.firstIndex(of: "--fluence-dock-page").flatMap { args.indices.contains($0 + 1) ? FDPageID(rawValue: args[$0 + 1]) : nil }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { FDController.shared.features.settingsWindow.show(page: page) } }
        }
        if store.s.enabled { start() } else { stop() }
    }

    func setEnabled(_ on: Bool) {
        if on {
            // Only one dock at a time: the earlier Fluence Dock steps aside and gives the macOS Dock back first.
            let legacy = FluenceDockController.shared
            if legacy.isEnabled {
                UserDefaults.standard.set(false, forKey: FluenceDockController.enabledKey)
                legacy.apply()
            }
        }
        store.s.enabled = on
        apply()
    }

    func shutdown() {
        store.saveNow()
        if managesNativeDock, store.s.restoreNativeOnQuit, FDNativeDock.isHidden { FDNativeDock.restore() }
    }

    func start() {
        guard !started else { relayout(); syncNativeDock(); return }
        started = true
        NSLog("FDD start")
        store.onSettings = { [weak self] in self?.settingsChanged() }
        store.onProfiles = { [weak self] in if self?.reordering != true { self?.rebuildTiles() } }
        apps.onChange = { [weak self] in self?.rebuildTiles() }
        apps.start()
        let panel = FDPanel()
        self.panel = panel
        let host = FDHostView(rootView: FDDockView(model: model))
        host.sizingOptions = []
        FDController.shared.features.previews.onVisibilityChange = { [weak self] open in self?.model.hoverPanelOpen = open }
        host.onMove = { [weak self] in self?.pointerMoved() }
        pointerLink?.invalidate()
        let link = host.displayLink(target: self, selector: #selector(pointerTick(_:)))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        pointerLink = link
        host.onGesture = { [weak self] kind in self?.gesture(kind) }
        host.onScrollStack = { [weak self] dy in self?.scrollStack(dy) }
        panel.contentView = host
        model.onOpen = { [weak self] tile in self?.activate(tile) }
        model.onProfileMenu = { [weak self] in
            guard let self else { return }
            FDController.shared.features.controlCenter.toggle(anchoredTo: self.profileAnchor())
        }
        rebuildTiles()
        relayout()
        panel.orderFrontRegardless()
        NSLog("FDD panel shown %@", NSStringFromRect(panel.frame))
        installMonitors()
        FDKeys.shared.start()
        FDOverlap.shared.start()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        })
        observers.append(nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuTracking = true }
        })
        observers.append(nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuTracking = false; self?.pointerMoved() }
        })
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.relayout() }
            })
        }
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.appSense(id)
                let app = NSWorkspace.shared.frontmostApplication
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { self?.avoidOverlap(app) } }
            }
        })
        syncNativeDock()
    }

    /// AppSense: a profile with the focused app linked to it takes over the dock.
    func appSense(_ bundleID: String?) {
        guard store.s.appSense, let bundleID else { return }
        if let match = store.profiles.first(where: { $0.enabled && $0.linkedApps.contains(bundleID) }), match.id != store.activeProfileID {
            store.activeProfileID = match.id
        }
    }

    func stop() {
        guard started else { return }
        started = false
        FDKeys.shared.stop()
        FDOverlap.shared.stop()
        FDController.shared.features.previews.hide()
        FDController.shared.features.widgets.close()
        FDController.shared.features.tray.close()
        badgeTimer?.invalidate(); badgeTimer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let nc = NotificationCenter.default
        observers.forEach { nc.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        collapseWork?.cancel(); collapseWork = nil; hideWork?.cancel(); hideWork = nil
        apps.onChange = nil
        apps.stop()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        model.tiles = []
        model.expanded = false
        setPointer(nil)
        pointerLink?.invalidate(); pointerLink = nil
        hidden = false
        if managesNativeDock, FDNativeDock.isHidden { FDNativeDock.restore() }
    }

    func syncNativeDock() {
        guard managesNativeDock else { return }
        if store.s.hideNativeDock {
            if !FDNativeDock.isHidden { nativeDockProblem = FDNativeDock.hide() ? nil : "The macOS Dock's settings couldn't be changed, so it is still showing." }
        } else if FDNativeDock.isHidden {
            nativeDockProblem = FDNativeDock.restore() ? nil : "The macOS Dock's settings couldn't be put back."
        }
    }

    func settingsChanged() {
        guard started else { return }
        model.settings = store.s
        FDKeys.shared.stop(); FDKeys.shared.start()
        FDOverlap.shared.stop(); FDOverlap.shared.start()
        FDController.shared.features.statusItem.sync(store.s.menuBarIcon)
        if !store.s.hideNativeDock, managesNativeDock { FDNativeDock.setOrientation(store.s.nativeDockPosition) }
        panel?.collectionBehavior = store.s.hideInFullscreen ? [.canJoinAllSpaces, .transient, .ignoresCycle] : [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        syncNativeDock()
        rebuildTiles()
        relayout()
    }

    // MARK: Tiles


    // MARK: Frames

    var screen: NSScreen? { FDScreens.dock }

    func frame(expanded: Bool, hidden: Bool) -> NSRect {
        guard let screen else { return .zero }
        let s = store.s
        let sf = screen.frame
        let margin: CGFloat = s.dockStyle == .taskbar ? 0 : CGFloat(s.screenMargin)
        let base = model.baseBarLength
        let limit = (s.edge.vertical ? sf.height : sf.width) - margin * 2
        var length = expanded ? base + model.maxGrowth : base
        if s.dockStyle == .taskbar { length = s.edge.vertical ? sf.height : sf.width }
        length = min(length, limit)
        let extra = expanded ? model.headroom + (s.edge.vertical ? 170 : FDDockModel.tooltipRoom) : 0
        let cross = model.baseCross + (model.shelfFrame ? FDDockModel.shelfHeight : 0) + extra
        let hideShift = hidden ? cross + margin + 4 : 0
        switch s.edge {
        case .bottom:
            return NSRect(x: sf.midX - length / 2, y: sf.minY + margin - hideShift, width: length, height: cross)
        case .left:
            return NSRect(x: sf.minX + margin - hideShift, y: sf.midY - length / 2, width: cross, height: length)
        case .right:
            return NSRect(x: sf.maxX - margin - cross + hideShift, y: sf.midY - length / 2, width: cross, height: length)
        }
    }

    func relayout() {
        guard started, let panel else { return }
        let f = frame(expanded: model.expanded, hidden: hidden)
        model.panelLength = store.s.edge.vertical ? f.height : f.width
        model.panelCross = store.s.edge.vertical ? f.width : f.height
        if panel.frame != f { panel.setFrame(f, display: true); FDOverlap.shared.dockChanged() }
    }

    func setExpanded(_ on: Bool) {
        guard model.expanded != on else { return }
        if on, store.active.enhancedIndicators { refreshCounts() }
        model.expanded = on
        relayout()
    }

    // MARK: Pointer


    /// Distance along the dock axis from the panel's start, for a screen point.
    func along(_ p: NSPoint, in f: NSRect) -> CGFloat {
        store.s.edge.vertical ? f.maxY - p.y : p.x - f.minX
    }




    func conceal(force: Bool = false) {
        guard force || store.s.autoHide, !hidden, let panel else { return }
        hidden = true
        setPointer(nil)
        collapseWork?.cancel(); collapseWork = nil
        model.expanded = false
        model.panelLength = store.s.edge.vertical ? frame(expanded: false, hidden: true).height : frame(expanded: false, hidden: true).width
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25 / max(0.4, store.s.animationSpeed)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(frame(expanded: false, hidden: true), display: true)
        }
    }

    func reveal() {
        guard hidden, let panel else { return }
        hidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22 / max(0.4, store.s.animationSpeed)
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame(expanded: false, hidden: false), display: true)
        }
    }

    // MARK: Actions

    func tileAtPointer() -> FDTile? {
        guard let panel, model.expanded, let p = model.pointer else { return nil }
        _ = panel
        let (slots, _, _) = model.layout()
        _ = p
        return model.hovered(in: slots)?.tile
    }

    /// A tile's rectangle in screen coordinates.
    func tileRect(_ tile: FDTile) -> NSRect? {
        guard let panel, let slot = model.layout().slots.first(where: { $0.id == tile.id }) else { return nil }
        let f = panel.frame
        let pad = model.pad
        switch store.s.edge {
        case .bottom: return NSRect(x: f.minX + slot.along, y: f.minY + pad + model.shelfOffset, width: slot.length, height: slot.length)
        case .left: return NSRect(x: f.minX + pad, y: f.maxY - slot.along - slot.length, width: slot.length, height: slot.length)
        case .right: return NSRect(x: f.maxX - pad - slot.length, y: f.maxY - slot.along - slot.length, width: slot.length, height: slot.length)
        }
    }



    /// Panels that open from hovering the dock (window previews, widget popups) share one hover-intent policy.
    let hoverIntent = FDHoverIntent()






    /// Where an app's icon is on screen, for windows flying into it.
    func iconRect(forPID pid: pid_t) -> NSRect? {
        guard started, let tile = model.tiles.first(where: { $0.running?.processIdentifier == pid }) else { return nil }
        return tileRect(tile)
    }

    var stackScroll: CGFloat = 0
    var pinchAcc: CGFloat = 0
    var pinchFired = false
    /// Pinch over an app icon: accumulate, act once per gesture.
    func magnify(_ e: NSEvent) {
        if e.phase == .began { pinchAcc = 0; pinchFired = false }
        defer { if e.phase == .ended || e.phase == .cancelled { pinchAcc = 0; pinchFired = false } }
        guard !pinchFired, store.s.gesturesEnabled, tileAtPointer()?.kind == .app else { return }
        pinchAcc += e.magnification
        if abs(pinchAcc) > 0.3 { pinchFired = true; gesture(pinchAcc > 0 ? .pinchOut : .pinchIn) }
    }

    func scrollStack(_ dir: CGFloat) {
        guard let tile = tileAtPointer(), tile.kind == .stack, let id = tile.stackID, let st = store.stacks.first(where: { $0.id == id }) else { return }
        FDController.shared.features.stackState.scroll(st, by: dir > 0 ? 1 : -1, autoReturn: store.s.autoReturnDelay)
    }

    /// The home button when the dock has one, otherwise the dock's left end, in screen coordinates.
    func profileAnchor() -> NSRect {
        let bar = frame(expanded: false, hidden: false)
        guard let tile = model.tiles.first(where: { $0.kind == .profile }), let r = tileRect(tile) else { return bar }
        return NSRect(x: r.minX, y: bar.minY, width: r.width, height: bar.height)
    }

    func dockFrame() -> NSRect { frame(expanded: false, hidden: false) }

    var badgeTimer: Timer?
    func updateBadgeTimer() {
        let want = store.active.notificationBadges && AXIsProcessTrusted()
        if !want { badgeTimer?.invalidate(); badgeTimer = nil; if !model.badges.isEmpty { model.badges = [:] }; return }
        guard badgeTimer == nil else { return }
        refreshBadges()
        let t = Timer(timeInterval: max(2, store.s.badgeInterval), repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refreshBadges() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        badgeTimer = t
    }

    /// Reads the badges the (hidden) macOS Dock still keeps for every app.
    func refreshBadges() {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
        let el = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.5)
        var kids: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kids) == .success, let list = (kids as? [AXUIElement])?.first else { return }
        var items: CFTypeRef?
        guard AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &items) == .success, let dockItems = items as? [AXUIElement] else { return }
        var out: [String: String] = [:]
        for item in dockItems {
            var title: CFTypeRef?, label: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &title)
            AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &label)
            if let t = title as? String, let l = label as? String, !l.isEmpty { out[t] = l }
        }
        if out != model.badges { model.badges = out }
    }

    /// Avoid Dock Overlap: a window that reaches under the dock is trimmed to end above it.
    /// The dock bar (without the shelf) in top-left screen coordinates, or nil while it is tucked away.
    func dockRectTopLeft() -> CGRect? {
        guard started, !hidden else { return nil }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let d = frame(expanded: false, hidden: false)
        // Only the single app row at rest counts: never the shelf, the window's headroom or magnification growth.
        let rowCross = model.baseCross
        switch store.s.edge {
        case .bottom: return CGRect(x: d.minX, y: primaryH - d.minY - rowCross, width: d.width, height: rowCross)
        case .left: return CGRect(x: d.minX, y: primaryH - d.maxY, width: rowCross, height: d.height)
        case .right: return CGRect(x: d.maxX - rowCross, y: primaryH - d.maxY, width: rowCross, height: d.height)
        }
    }

    func avoidOverlap(_ app: NSRunningApplication?) { FDOverlap.shared.schedule() }






    var lastWheelToggle = Date.distantPast
    var shelfScroll: CGFloat = 0
    var shelfFiredThisGesture = false
    var lastShelfEvent = Date.distantPast
    var dragCountAtDown = NSPasteboard(name: .drag).changeCount
    /// A press that began on the dock itself can only be a reorder, never a file coming in from outside.
    var pressBeganInDock = false

    // MARK: Window extras (read off the main thread)

    /// What the dock needs to know about other apps' windows. Reading it means Accessibility and window-list calls, which
    /// can take tens of milliseconds, so it is gathered on a background task and the dock is rebuilt only when it changed.
    struct WindowExtras {
        var counts: [pid_t: Int] = [:]
        var windows: [pid_t: [FDWindow]] = [:]
        var minimized: [FDWindow] = []
        var signature: String {
            let c = counts.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
            let w = windows.sorted { $0.key < $1.key }.map { "\($0.key):" + $0.value.map { "\($0.id)\($0.title)" }.joined(separator: "|") }.joined(separator: ",")
            return c + "#" + w + "#" + minimized.map { "\($0.id)\($0.title)" }.joined(separator: ",")
        }
    }
    var extras = WindowExtras()
    var extrasTask: Task<Void, Never>?
    var extrasAt = Date.distantPast




    func toggleControlCenter() {
        FDController.shared.features.controlCenter.toggle(anchoredTo: profileAnchor())
    }

    func toggleHiddenManually() {
        if hidden { reveal() } else { conceal(force: true) }
    }


    // MARK: Icon gestures

    enum GestureKind { case pinchIn, pinchOut, swipeToward }




}

@MainActor
final class ProfileMenuTarget: NSObject {
    @objc func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { FDStore.shared.activeProfileID = id }
    }
    @objc func openSettings() { FDController.shared.features.settingsWindow.show() }
}

/// Hosts the dock view and reports pointer moves, which a non-active app's windows otherwise never get.
final class FDHostView: NSHostingView<FDDockView> {
    var onMove: (@MainActor () -> Void)?

    required init(rootView: FDDockView) {
        super.init(rootView: rootView)
    }
    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil))
    }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMove?() }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onMove?() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onMove?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var onGesture: (@MainActor (FDController.GestureKind) -> Void)?
    var onScrollStack: (@MainActor (CGFloat) -> Void)?
    var onShelfScroll: (@MainActor (CGFloat) -> Void)?
    private var pinch: CGFloat = 0
    private var scroll: CGFloat = 0
    private var scrollFired = false

    // Pinch is read by the controller's own event monitors; a non-active app's window doesn't get gesture events.

    private var stackAcc: CGFloat = 0
    private var stackLocked = false
    private var lastWheel = Date.distantPast

    /// Scrolling over a stack pages it exactly once per swipe: accumulate until a threshold, fire, then ignore the
    /// rest of that gesture (and its momentum) until it ends plus a short cooldown. A plain wheel steps once per notch.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if event.momentumPhase != [] { return }
        let hasPhase = event.phase != []
        if !hasPhase {
            // Mouse wheel: one step per notch, debounced.
            let now = Date()
            guard abs(event.deltaY) >= 0.5 || abs(event.scrollingDeltaY) >= 0.5, now.timeIntervalSince(lastWheel) > 0.14 else { return }
            lastWheel = now
            onScrollStack?((event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY) > 0 ? 1 : -1)
            return
        }
        if event.phase == .began || event.phase == .mayBegin { stackAcc = 0; stackLocked = false }
        if event.phase == .ended || event.phase == .cancelled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.stackLocked = false; self?.stackAcc = 0 }
        }
        guard !stackLocked, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return }
        stackAcc += event.scrollingDeltaY
        if abs(stackAcc) > 22 {
            stackLocked = true
            onScrollStack?(stackAcc > 0 ? 1 : -1)
        }
    }
}
