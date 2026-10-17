import AppKit
import Observation
import os
import SwiftUI

/// The radial menu: a three- or four-finger click on the trackpad opens a ring of actions at the pointer. Move onto a slice
/// and let go (or click it) to run it. Clicking the hub, outside the ring, or pressing Esc closes it.
///
/// A multi-finger click isn't something macOS reports, so the finger count comes from the trackpad's touch feed
/// (`TrackpadTouches`). With Accessibility allowed the opening click is swallowed, so it doesn't also land on
/// whatever is under the pointer; without it the menu still opens, and the click goes through.
@MainActor
final class RadialMenuController {
    static let shared = RadialMenuController()

    /// Leaving the ring open and untouched this long closes it, so a stray ring never swallows clicks for long.
    private static let idleLimit: TimeInterval = 12
    /// How long after the opening click is released before a slice will accept a click.
    private static let armingDelay: TimeInterval = 0.3

    private let model = RadialModel.shared
    private let hoverState = RadialHoverState()
    private var panel: RadialPanel?
    private var center = NSPoint.zero
    private var poller: Timer?
    private var openedAt = Date()
    private var lastActivity = Date()
    private var swallowingClick = false
    private var swallowedOtherButton: Int?
    private var openingClickHeld = false
    private var armedAt = Date.distantPast
    private var openOrigin = NSPoint.zero
    /// The text that was selected when the menu opened, for the slices that act on it. Cleared on close.
    private var contextSelection: String?
    private var lastLiveRefresh = Date.distantPast
    /// When a sub-ring that was only opened by hovering closes if the pointer hasn't come back to it.
    private var groupCloseAt: Date?

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var routed = false

    /// What the input router's thread needs to know to decide whether a click or button press is the radial menu's.
    private struct Routing: Sendable {
        var enabled = false, open = false, swallowing = false
        var otherSwallowed: Int?
        var assigned: Int?
        var learning = false
        var fourFinger = false
        var gestureCount = 4
    }
    private let routing = OSAllocatedUnfairLock(initialState: Routing())

    private func publishRouting() {
        let state = Routing(enabled: model.isEnabled, open: panel != nil, swallowing: swallowingClick, otherSwallowed: swallowedOtherButton,
                            assigned: model.mouseButton, learning: model.learningMouseButton, fourFinger: model.fourFingerClick,
                            gestureCount: model.fingerCount)
        routing.withLock { $0 = state }
    }
    private var monitors: [Any] = []
    private var running = false
    private(set) var swallowsClicks = false

    var isOpen: Bool { panel != nil }

    // MARK: Lifecycle

    /// Brings the menu in line with the settings. Safe to call whenever they change.
    func sync() {
        let wanted = model.isEnabled && (model.fourFingerClick || model.mouseButton != nil || model.learningMouseButton)
        if wanted, !running { start() } else if !wanted, running { stop() }
        publishRouting()
    }

    private func start() {
        running = true
        TrackpadTouches.shared.start()
        if !startTap() { startMonitors() }
        publishRouting()
    }

    func stop() {
        running = false
        close()
        if routed { InputRouter.shared.unregister("radial"); routed = false }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tapSource = nil
        tap = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        TrackpadTouches.shared.stop()
        swallowsClicks = false
    }

    // MARK: Event sources

    private func startTap() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if InputRouter.isEnabled {
            let state = routing
            let client = InputRouter.Client(
                id: "radial", priority: 50,
                wants: { type, event in
                    let r = state.withLock { $0 }
                    guard r.enabled else { return false }
                    switch type {
                    case .leftMouseDown:
                        if r.open { return true }
                        let fingers = TrackpadTouches.shared.fingers
                        return r.fourFinger && (r.gestureCount == 3 ? fingers == 3 : (4...5).contains(fingers))
                    case .leftMouseUp: return r.swallowing
                    case .otherMouseDown:
                        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
                        return r.learning || r.assigned == button
                    case .otherMouseUp:
                        return r.otherSwallowed == Int(event.getIntegerValueField(.mouseEventButtonNumber))
                    default: return false
                    }
                },
                handle: { type, event in
                    let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
                    return FeatureMeter.shared.time(.radial) { RadialMenuController.shared.handle(type: type, button: button) }
                },
                tapWasDisabled: { FeatureMeter.shared.noteTapDisabled(.radial) })
            guard InputRouter.shared.register(client) else { return false }
            routed = true
            swallowsClicks = true
            return true
        }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseDown.rawValue) | CGEventMask(1 << CGEventType.otherMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<RadialMenuController>.fromOpaque(info).takeUnretainedValue()
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            let pass = FeatureMeter.shared.time(.radial) { MainActor.assumeIsolated { controller.handle(type: type, button: button) } }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        swallowsClicks = true
        return true
    }

    /// Without Accessibility there is no tap; watch clicks passively instead. The click isn't swallowed.
    private func startMonitors() {
        swallowsClicks = false
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .leftMouseDown, button: 0) }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .leftMouseUp, button: 0) }
        }
        let localDown = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .leftMouseDown, button: 0) }
            return event
        }
        let localUp = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .leftMouseUp, button: 0) }
            return event
        }
        let otherDown = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { event in
            let button = event.buttonNumber
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .otherMouseDown, button: button) }
        }
        let otherUp = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseUp) { event in
            let button = event.buttonNumber
            MainActor.assumeIsolated { _ = RadialMenuController.shared.handle(type: .otherMouseUp, button: button) }
        }
        monitors = [down, up, localDown, localUp, otherDown, otherUp].compactMap { $0 }
    }

    /// Returns true to let the event through, false to swallow it.
    private func handle(type: CGEventType, button: Int) -> Bool {
        let verdict = handleEvent(type: type, button: button)
        publishRouting()
        return verdict
    }

    private func handleEvent(type: CGEventType, button: Int) -> Bool {
        switch type {
        case .otherMouseDown:
            // Learning: the next extra button pressed is the one that toggles the menu.
            if model.learningMouseButton, button >= 2 {
                model.mouseButton = button
                model.learningMouseButton = false
                swallowedOtherButton = button
                sync()
                return false
            }
            guard model.isEnabled, let assigned = model.mouseButton, assigned == button else { return true }
            swallowedOtherButton = button
            if isOpen { close() } else {
                open(at: NSEvent.mouseLocation)
                armedAt = Date().addingTimeInterval(Self.armingDelay + 0.2)
            }
            return false
        case .otherMouseUp:
            guard swallowedOtherButton == button else { return true }
            swallowedOtherButton = nil
            return false
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.radial)
            return true
        case .leftMouseDown:
            if isOpen {
                swallowingClick = true
                return false
            }
            let fingers = TrackpadTouches.shared.fingers
            guard model.isEnabled, model.fourFingerClick, model.matchesGesture(fingers: fingers) else { return true }
            open(at: NSEvent.mouseLocation)
            swallowingClick = true
            openingClickHeld = true
            // Not clickable at all until that opening click has been let go (see `finishClick`).
            armedAt = .distantFuture
            return false
        case .leftMouseUp:
            guard swallowingClick else { return true }
            swallowingClick = false
            finishClick()
            return false
        default:
            return true
        }
    }

    /// The click that was swallowed has ended: run the slice under the pointer, or decide whether to stay open.
    private func finishClick() {
        let heldFromOpen = openingClickHeld
        openingClickHeld = false
        if heldFromOpen {
            // Flick to choose: letting go of the opening click on a slice, after moving well away from where it
            // began, picks that slice. Otherwise letting go never chooses anything, wherever the pointer ended up
            // (near a screen edge the ring is moved, so the pointer can be over a slice).
            if model.flickToChoose {
                updateHover()
                let mouse = NSEvent.mouseLocation
                if hypot(mouse.x - openOrigin.x, mouse.y - openOrigin.y) >= 45, Date().timeIntervalSince(openedAt) < 3,
                   let hit = hoverState.hit, let action = action(for: hit), !action.isGroup {
                    run(action)
                    return
                }
            }
            // Slices become clickable a moment after that release.
            armedAt = Date().addingTimeInterval(Self.armingDelay)
            lastActivity = Date()
            return
        }
        // A click that lands before the menu is armed is ignored rather than acted on.
        guard Date() >= armedAt else { return }
        updateHover()
        if let hit = hoverState.hit, let action = action(for: hit) {
            // Clicking a slice that holds a sub-ring pins that ring open; clicking it again lets go.
            if action.isGroup {
                if hoverState.pinnedGroup == action.id {
                    hoverState.pinnedGroup = nil
                    hoverState.openGroup = action.id
                    groupCloseAt = nil
                } else {
                    hoverState.pinnedGroup = action.id
                    hoverState.openGroup = action.id
                }
                lastActivity = Date()
                return
            }
            run(action)
        } else {
            close()
        }
    }

    // MARK: Showing

    /// Opens the ring at the pointer; also used by Settings to try it out.
    func open(at point: NSPoint) {
        close()
        // What is in front, and what is selected there, is read now, before this menu is on screen: only at the moment
        // it opens, only through Accessibility, and only kept until it closes.
        let own = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == own ? nil : $0 }
        let selection = SelectionReader.readNow()
        contextSelection = selection?.text
        let rings = model.rings(for: front?.bundleIdentifier)
        hoverState.inner = model.resolved(rings.inner)
        hoverState.outer = model.resolved(rings.outer)
        let context = model.contextChildren(hasSelection: selection != nil, canReplaceSelection: selection?.canReplace ?? false,
                                            bundleID: front?.bundleIdentifier)
        var groups: [String: [RadialAction]] = [:]
        for action in hoverState.outer where action.isGroup { groups[action.id] = model.children(of: action.id, context: context) }
        hoverState.groups = groups
        hoverState.openGroup = nil
        hoverState.pinnedGroup = nil
        groupCloseAt = nil
        hoverState.extent = groups.isEmpty ? RadialGeometry.canvas : RadialGeometry.extendedCanvas
        refreshLive()
        let size = hoverState.extent
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var origin = point
        if let visible = screen?.visibleFrame {
            let margin = size / 2 + 4
            origin.x = min(max(point.x, visible.minX + margin), visible.maxX - margin)
            origin.y = min(max(point.y, visible.minY + margin), visible.maxY - margin)
        }
        center = origin
        openOrigin = point
        openedAt = Date()
        lastActivity = Date()
        // Nothing can be chosen for a moment after it appears.
        armedAt = Date().addingTimeInterval(Self.armingDelay)
        hoverState.hit = nil

        let panel = RadialPanel(size: CGSize(width: size, height: size))
        panel.onCancel = { [weak self] in
            guard let self else { return }
            // Escape lets go of a pinned sub-ring first, and closes the menu the second time.
            if self.hoverState.pinnedGroup != nil { self.hoverState.pinnedGroup = nil; self.hoverState.openGroup = nil } else { self.close() }
        }
        let root = RadialPanelContent(hover: hoverState)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(NSRect(x: origin.x - size / 2, y: origin.y - size / 2, width: size, height: size), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 1
        }
        self.panel = panel
        publishRouting()
        poller = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            FeatureMeter.shared.time(.radial) { MainActor.assumeIsolated { RadialMenuController.shared.tick() } }
        }
    }

    func close() {
        poller?.invalidate()
        poller = nil
        panel?.orderOut(nil)
        panel = nil
        hoverState.hit = nil
        hoverState.openGroup = nil
        hoverState.pinnedGroup = nil
        groupCloseAt = nil
        hoverState.groups = [:]
        contextSelection = nil
        swallowingClick = false
        openingClickHeld = false
        publishRouting()
    }

    private func tick() {
        updateHover()
        if Date().timeIntervalSince(lastLiveRefresh) > 0.5 { refreshLive() }
        if Date().timeIntervalSince(lastActivity) > Self.idleLimit { close() }
    }

    /// Switch states and counts for the slices that are showing, a couple of times a second while the menu is open.
    private func refreshLive() {
        lastLiveRefresh = Date()
        var states: [String: RadialLive] = [:]
        let shown = hoverState.inner + hoverState.outer + hoverState.child
        for action in shown { if let state = model.live(action.id) { states[action.id] = state } }
        if states != hoverState.live { hoverState.live = states }
    }

    private func updateHover() {
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - center.x, dy = mouse.y - center.y
        let parentAngle = hoverState.openParent.map { Double($0) * 360 / Double(max(hoverState.outer.count, 1)) } ?? 0
        let hit = RadialGeometry.hit(dx: dx, dy: dy, innerCount: hoverState.inner.count, outerCount: hoverState.outer.count,
                                     childCount: hoverState.child.count, parentAngle: parentAngle)
        if let pinned = hoverState.pinnedGroup {
            // Pinned: the sub-ring stays however the pointer moves, until a slice is chosen or it is unpinned.
            if hoverState.openGroup != pinned { hoverState.openGroup = pinned }
            groupCloseAt = nil
        } else if let hit {
            if hit.ring == 1, hoverState.outer.indices.contains(hit.index) {
                let action = hoverState.outer[hit.index]
                if action.isGroup {
                    // Pointing at a slice with a sub-ring opens it at once.
                    if hoverState.openGroup != action.id { hoverState.openGroup = action.id; refreshLive() }
                    groupCloseAt = nil
                } else if hoverState.openGroup != nil, groupCloseAt == nil {
                    // Crossing another slice on the way out doesn't close it straight away.
                    groupCloseAt = Date().addingTimeInterval(0.4)
                }
            } else if hit.ring == 2 {
                groupCloseAt = nil
            } else if hit.ring == 0, hoverState.openGroup != nil, groupCloseAt == nil {
                groupCloseAt = Date().addingTimeInterval(0.4)
            }
        } else if hoverState.openGroup != nil {
            // Off the rings (between the ring and the fan, or outside): a short grace before it closes.
            if hypot(dx, dy) < RadialGeometry.hole { hoverState.openGroup = nil; groupCloseAt = nil }
            else if groupCloseAt == nil { groupCloseAt = Date().addingTimeInterval(0.6) }
        }
        if let due = groupCloseAt, Date() >= due, hoverState.pinnedGroup == nil {
            hoverState.openGroup = nil
            groupCloseAt = nil
        }
        if hit != hoverState.hit {
            hoverState.hit = hit
            lastActivity = Date()
        }
    }

    private func action(for hit: RadialHit) -> RadialAction? {
        let list: [RadialAction]
        switch hit.ring {
        case 0: list = hoverState.inner
        case 1: list = hoverState.outer
        default: list = hoverState.child
        }
        return list.indices.contains(hit.index) ? list[hit.index] : nil
    }

    /// Runs a slice, including the ones that act on what was selected when the menu opened.
    private func run(_ action: RadialAction) {
        let text = contextSelection
        close()
        switch action.id {
        case "selection:ask":
            if let text { AppDelegate.shared?.askAI(about: text) }
        case "selection:search":
            if let text, let url = WebSearchSettings.engine.url(for: String(text.prefix(300))) { WebOpener.open(url) }
        default:
            model.perform(action.id)
        }
    }
}

@MainActor
@Observable
final class RadialHoverState {
    var hit: RadialHit?
    /// The rings for the app in front when the menu opened.
    var inner: [RadialAction] = []
    var outer: [RadialAction] = []
    /// What each sub-ring slice in the outer ring opens, and which one is open now.
    var groups: [String: [RadialAction]] = [:]
    var openGroup: String?
    /// A click on a sub-ring slice pins its ring open, wherever the pointer then goes.
    var pinnedGroup: String?
    var live: [String: RadialLive] = [:]
    var extent: CGFloat = RadialGeometry.canvas

    var child: [RadialAction] { openGroup.flatMap { groups[$0] } ?? [] }
    var openParent: Int? { openGroup.flatMap { id in outer.firstIndex { $0.id == id } } }
}

private struct RadialPanelContent: View {
    let hover: RadialHoverState

    var body: some View {
        RadialMenuView(inner: hover.inner, outer: hover.outer, child: hover.child, openParent: hover.openParent,
                       pinned: hover.pinnedGroup != nil, hover: hover.hit, live: hover.live, size: hover.extent, extent: hover.extent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A see-through, borderless panel that never takes the app in front out of focus.
private final class RadialPanel: NSPanel {
    var onCancel: (() -> Void)?

    init(size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
