import AppKit
import Observation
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

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var monitors: [Any] = []
    private var running = false
    private(set) var swallowsClicks = false

    var isOpen: Bool { panel != nil }

    // MARK: Lifecycle

    /// Brings the menu in line with the settings. Safe to call whenever they change.
    func sync() {
        let wanted = model.isEnabled && (model.fourFingerClick || model.mouseButton != nil || model.learningMouseButton)
        if wanted, !running { start() } else if !wanted, running { stop() }
    }

    private func start() {
        running = true
        TrackpadTouches.shared.start()
        if !startTap() { startMonitors() }
    }

    func stop() {
        running = false
        close()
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
            // Letting go of the click that opened the menu never chooses anything, wherever the pointer ended up
            // (near a screen edge the ring is moved, so the pointer can be over a slice). Slices become
            // clickable a moment after that release.
            armedAt = Date().addingTimeInterval(Self.armingDelay)
            lastActivity = Date()
            return
        }
        // A click that lands before the menu is armed is ignored rather than acted on.
        guard Date() >= armedAt else { return }
        updateHover()
        if let hit = hoverState.hit, let id = actionID(for: hit) {
            close()
            model.perform(id)
        } else {
            close()
        }
    }

    // MARK: Showing

    /// Opens the ring at the pointer; also used by Settings to try it out.
    func open(at point: NSPoint) {
        close()
        let size = RadialGeometry.canvas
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
        panel.onCancel = { [weak self] in self?.close() }
        let root = RadialPanelContent(model: model, hover: hoverState)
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
        swallowingClick = false
        openingClickHeld = false
    }

    private func tick() {
        updateHover()
        if Date().timeIntervalSince(lastActivity) > Self.idleLimit { close() }
    }

    private func updateHover() {
        let mouse = NSEvent.mouseLocation
        let hit = RadialGeometry.hit(dx: mouse.x - center.x, dy: mouse.y - center.y,
                                     innerCount: model.resolved(model.inner).count,
                                     outerCount: model.resolved(model.outer).count)
        if hit != hoverState.hit {
            hoverState.hit = hit
            lastActivity = Date()
        }
    }

    private func actionID(for hit: RadialHit) -> String? {
        let actions = model.resolved(hit.ring == 0 ? model.inner : model.outer)
        return actions.indices.contains(hit.index) ? actions[hit.index].id : nil
    }
}

@MainActor
@Observable
final class RadialHoverState {
    var hit: RadialHit?
}

private struct RadialPanelContent: View {
    let model: RadialModel
    let hover: RadialHoverState

    var body: some View {
        RadialMenuView(inner: model.resolved(model.inner), outer: model.resolved(model.outer), hover: hover.hit)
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
