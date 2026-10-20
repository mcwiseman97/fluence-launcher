import AppKit
import FluenceTools
import Observation
import SwiftUI

/// How much of the notch is showing.
enum NotchPresentation: Equatable {
    /// Turned off: no window at all.
    case hidden
    /// The resting strip: just the notch, plus wings when something is live.
    case collapsed
    /// The pointer rests on the strip: it drops a little to show transport controls or a summary.
    case peek
    /// The dashboard.
    case expanded
}

/// Runs Fluence Notch: the window, what size it is, which module shows, the pointer and keyboard, snoozing, and
/// the global shortcuts. Everything the views draw comes from here or from the module services.
@MainActor
@Observable
final class NotchController {
    static let shared = NotchController()

    static let toggleShortcutID = "notch:toggle"
    static let snoozeShortcutID = "notch:snooze"
    static let nextShortcutID = "notch:next"
    static let previousShortcutID = "notch:previous"
    static var shortcutTitles: [String: String] {
        [toggleShortcutID: String(localized: "Notch: Open or close"), snoozeShortcutID: String(localized: "Notch: Snooze"),
         nextShortcutID: String(localized: "Notch: Next module"), previousShortcutID: String(localized: "Notch: Previous module")]
    }

    private(set) var presentation = NotchPresentation.hidden
    private(set) var module = NotchModuleID.dashboard
    private(set) var metrics: NotchMetrics?
    private(set) var snoozedUntil: Date?
    /// A Dock widget opened from a dashboard slot, shown in place of the module until closed.
    var openWidgetID: String?
    /// Keeps the dashboard open when the pointer leaves.
    var pinned = false {
        didSet { if pinned != oldValue { panel?.sharingType = NotchPreferences.shared.excludesFromCapture ? .none : .readOnly } }
    }
    /// Open while a file picker or similar sheet is up, without touching the user's own Keep Open choice.
    var holdCount = 0
    /// Whether the dashboard must stay open however the pointer or clicks move.
    var keepsOpen: Bool { pinned || holdCount > 0 }
    /// True while an alignment slider in Settings is being moved: the resting notch shows its outline to line up by.
    var alignmentPreview = false
    /// True while a text field in the notch is being typed in, so the dashboard doesn't close under the cursor.
    var isEditing = false

    @ObservationIgnored let services = NotchServices.live
    @ObservationIgnored private(set) var panel: NotchPanel?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var moveMonitors: [Any] = []
    @ObservationIgnored private var edgeTrigger: EdgeTrigger?
    /// Off falls back to watching every mouse move on the Mac, as before.
    static let edgeTriggerKey = "notchEdgeTrigger"
    private var usesEdgeTrigger: Bool { UserDefaults.standard.object(forKey: Self.edgeTriggerKey) as? Bool ?? true }
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private var leaveTask: Task<Void, Never>?
    @ObservationIgnored private var snoozeTask: Task<Void, Never>?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastModuleByProfile: [UUID: NotchModuleID] = {
        let raw = UserDefaults.standard.dictionary(forKey: "notchLastModuleByProfile") as? [String: String] ?? [:]
        return raw.reduce(into: [:]) { result, pair in
            if let id = UUID(uuidString: pair.key), let module = NotchModuleID(rawValue: pair.value) { result[id] = module }
        }
    }()
    /// The pointer has been over the open dashboard since it opened. Until then, moving it elsewhere doesn't close a
    /// dashboard opened from the keyboard.
    @ObservationIgnored private var pointerVisitedDashboard = false
    /// A menu from the notch (the profile menu, a picker) is open.
    @ObservationIgnored private var menuOpen = false
    @ObservationIgnored private var menuObservers: [NSObjectProtocol] = []
    /// The two-finger trackpad swipe in progress over the open dashboard.
    @ObservationIgnored private var swipe = NotchSwipe()

    private var prefs: NotchSettingsData { NotchPreferences.shared.data }
    private var profile: NotchProfile { NotchProfileStore.shared.active }

    var isEnabled: Bool { prefs.enabled }
    var isSnoozed: Bool { snoozedUntil.map { $0 > Date() } ?? false }
    var visibleModules: [NotchModuleID] { profile.visibleModules }

    // MARK: Lifecycle

    /// Called once at launch. Starts the services the strip needs and shows the notch if it is switched on.
    func start() {
        guard !started else { return }
        started = true
        seedShortcuts()
        NotchProfileStore.shared.start()
        module = profile.rememberLastModule ? (lastModuleByProfile[profile.id] ?? profile.defaultModule) : profile.defaultModule
        if !profile.visibleModules.contains(module) { module = profile.visibleModules.first ?? .dashboard }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NotchController.shared.reposition() }
        }
        apply()
        // Test runs: `--notch-call-test` rings a made-up FaceTime call for a few seconds.
        if CommandLine.arguments.contains("--notch-call-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { NotchActivityCenter.shared.setCall(NotchCall(id: "test-call", caller: "Alex Rivera", app: "FaceTime")) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                MainActor.assumeIsolated { NotchActivityCenter.shared.setCall(nil) }
            }
        }
        // Test runs: `--notch-pomodoro-overlay-test` shows the end-of-session overlay a moment after launch.
        if CommandLine.arguments.contains("--notch-pomodoro-overlay-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { PomodoroOverlay.shared.show(finished: .work, next: .shortBreak) }
            }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--notch-open"), CommandLine.arguments.indices.contains(index + 1) {
            let target = NotchModuleID(rawValue: CommandLine.arguments[index + 1]) ?? .dashboard
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { NotchController.shared.expand(to: target, takeKeyboard: false) }
            }
        }
    }

    /// Shows, hides and starts services to match the settings.
    func apply() {
        let wanted = prefs.enabled  // Snoozing quiets the notch; it never removes it.
        if wanted {
            NotchServicesHub.shared.start()
            if panel == nil { buildPanel() }
            installMonitors()
            reposition()
            if presentation == .hidden { setPresentation(.collapsed, animated: false) }
            panel?.sharingType = NotchPreferences.shared.excludesFromCapture ? .none : .readOnly
            updateAppearance()
            panel?.orderFrontRegardless()
        } else {
            removeMonitors()
            presentation = .hidden
            panel?.orderOut(nil)
            if !prefs.enabled { NotchServicesHub.shared.stop() }
        }
    }

    /// Widgets and system controls inside the notch resolve their colors from the window's appearance, so it follows the
    /// theme's content scheme (the black band draws in fixed white).
    func updateAppearance() {
        let scheme = prefs.theme.contentScheme(system: NotchSystemAppearance.shared.scheme)
        let name: NSAppearance.Name = scheme == .light ? .aqua : .darkAqua
        if panel?.appearance?.name != name { panel?.appearance = NSAppearance(named: name) }
    }

    func preferencesChanged(from old: NotchSettingsData) {
        let new = prefs
        if new.theme != old.theme { updateAppearance() }
        if new.notchWidthAdjust != old.notchWidthAdjust || new.notchHeightAdjust != old.notchHeightAdjust
            || new.notchCenterOffset != old.notchCenterOffset { reposition() }
        if new.enabled != old.enabled || new.display != old.display || new.hideFromScreenCapture != old.hideFromScreenCapture
            || new.idlePillOnFlatDisplays != old.idlePillOnFlatDisplays {
            apply()
        }
        NotchServicesHub.shared.preferencesChanged(from: old, to: new)
    }

    func profileDidChange() {
        openWidgetID = nil
        let target = profile.rememberLastModule ? (lastModuleByProfile[profile.id] ?? profile.defaultModule) : profile.defaultModule
        module = profile.visibleModules.contains(target) ? target : (profile.visibleModules.first ?? .dashboard)
    }

    private func buildPanel() {
        let panel = NotchPanel(rootView: NotchRootView().environment(\.colorScheme, .dark))
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        self.panel = panel
    }

    /// Puts the window over the notch of the chosen screen.
    func reposition() {
        guard let panel, let screen = NotchMetrics.screen(for: prefs.display) else { return }
        let measured = NotchMetrics.measure(screen)
        if measured != metrics { metrics = measured }
        if panel.frame != measured.canvasFrame { panel.setFrame(measured.canvasFrame, display: true) }
        updateMoveTracking()
    }

    // MARK: Shape

    /// The size of the black shape for a presentation, which is also the area that answers the pointer.
    func shapeSize(for presentation: NotchPresentation) -> CGSize {
        guard let metrics else { return .zero }
        let base = metrics.notchSize
        switch presentation {
        case .hidden:
            return .zero
        case .collapsed:
            if isSnoozed || (prefs.showActivitiesInStrip && NotchActivityCenter.shared.primary != nil) {
                return CGSize(width: base.width + NotchMetrics.wingWidth * 2, height: base.height)
            }
            return base
        case .peek:
            return CGSize(width: max(base.width + NotchMetrics.wingWidth * 2, 360), height: base.height + NotchMetrics.peekHeight)
        case .expanded:
            return NotchMetrics.expandedSize
        }
    }

    /// Whether the resting strip draws anything. Over a camera housing the black blends in; on a flat display the
    /// drawn notch shows only when there is something live, unless the idle pill is switched on.
    var collapsedShapeVisible: Bool {
        guard let metrics else { return false }
        if metrics.hasHardwareNotch || alignmentPreview || isSnoozed { return true }
        return prefs.idlePillOnFlatDisplays || (prefs.showActivitiesInStrip && NotchActivityCenter.shared.primary != nil)
    }

    // MARK: Presentation

    private func setPresentation(_ new: NotchPresentation, animated: Bool = true) {
        guard new != presentation else { return }
        let opening = new == .expanded && presentation != .expanded
        if animated {
            withAnimation(new == .expanded ? FluenceMotion.open : FluenceMotion.close) {
                presentation = new
            }
        } else {
            presentation = new
        }
        if opening, prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        updateMouseHandling()
        updateMoveTracking()
        if new != .expanded {
            isEditing = false
            // Hand the keyboard back to the app that had it. A window can't give up key status by itself, so the
            // panel steps out and straight back in, which doesn't make it key again.
            if let panel, panel.isKeyWindow {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
            }
        }
    }

    private func updateMouseHandling() {
        guard let panel else { return }
        switch presentation {
        case .hidden, .collapsed: panel.ignoresMouseEvents = true
        case .peek, .expanded: panel.ignoresMouseEvents = false
        }
    }

    func expand(to target: NotchModuleID? = nil, takeKeyboard: Bool = true) {
        guard prefs.enabled else { return }
        if isSnoozed { unsnooze() }
        if panel == nil || presentation == .hidden { apply() }
        if let target { select(target) }
        if presentation != .expanded {
            pointerVisitedDashboard = activeRect(for: .expanded, margin: 28)?.contains(NSEvent.mouseLocation) ?? false
        }
        setPresentation(.expanded)
        if takeKeyboard { panel?.makeKey() }
    }

    /// Closes the dashboard. With Keep Open on, only an explicit close (`force`: the shortcut, Escape, snooze) does it;
    /// actions inside the notch, like opening an app, leave it up.
    func collapse(force: Bool = false) {
        guard presentation != .hidden else { return }
        if !force, presentation == .expanded, keepsOpen { return }
        hoverTask?.cancel()
        leaveTask?.cancel()
        pinned = false
        openWidgetID = nil
        setPresentation(.collapsed)
    }

    func toggle() {
        if presentation == .expanded { collapse(force: true) } else { expand() }
    }

    func select(_ target: NotchModuleID) {
        guard visibleModules.contains(target) else { return }
        openWidgetID = nil
        withAnimation(FluenceMotion.swap) { module = target }
        lastModuleByProfile[profile.id] = target
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: lastModuleByProfile.map { ($0.key.uuidString, $0.value.rawValue) }), forKey: "notchLastModuleByProfile")
    }

    func step(_ offset: Int) {
        let modules = visibleModules
        guard !modules.isEmpty else { return }
        let index = modules.firstIndex(of: module) ?? 0
        let next = modules[(index + offset + modules.count) % modules.count]
        if presentation != .expanded { expand(to: next) } else { select(next) }
    }

    /// A call starts: drop the strip down so Accept and Decline are one click away. It ends: fold back up.
    func callChanged() {
        if NotchActivityCenter.shared.call != nil {
            if presentation == .collapsed { setPresentation(.peek) }
        } else if presentation == .peek, activeRect(for: .peek, margin: 10)?.contains(NSEvent.mouseLocation) != true {
            setPresentation(.collapsed)
        }
    }

    // MARK: Snooze

    func snooze(minutes: Int? = nil) {
        let length = minutes ?? prefs.snoozeMinutes
        snoozedUntil = Date().addingTimeInterval(TimeInterval(length * 60))
        collapse(force: true)
        setPresentation(.collapsed)
        apply()
        snoozeTask?.cancel()
        snoozeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(length * 60))
            guard !Task.isCancelled else { return }
            self?.unsnooze()
        }
    }

    func unsnooze() {
        snoozeTask?.cancel()
        snoozedUntil = nil
        apply()
    }

    func toggleSnooze() { if isSnoozed { unsnooze() } else { snooze() } }

    // MARK: Pointer

    private func installMonitors() {
        guard monitors.isEmpty else { updateMoveTracking(); return }
        if let clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { _ in
            FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchController.shared.clickedElsewhere() } }
        }) { monitors.append(clicks) }
        if let localClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { event in
            MainActor.assumeIsolated {
                if event.window !== NotchController.shared.panel, event.window?.level ?? .normal < NSWindow.Level.popUpMenu {
                    NotchController.shared.clickedElsewhere()
                }
            }
            return event
        }) { monitors.append(localClicks) }
        if let scroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { event in
            nonisolated(unsafe) let captured = event
            let consumed = MainActor.assumeIsolated { NotchController.shared.handleScroll(captured) == nil }
            return consumed ? nil : event
        }) { monitors.append(scroll) }
        updateMoveTracking()
    }

    // MARK: Pointer tracking

    private func installMoveMonitors() {
        guard moveMonitors.isEmpty else { return }
        let moved: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moved, handler: { _ in
            FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchController.shared.pointerMoved() } }
        }) { moveMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moved, handler: { event in
            FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchController.shared.pointerMoved() } }
            return event
        }) { moveMonitors.append(local) }
    }

    private func removeMoveMonitors() {
        moveMonitors.forEach(NSEvent.removeMonitor)
        moveMonitors.removeAll()
    }

    /// Mouse moves anywhere on the Mac are only watched while the notch is open, the pointer is over it, or it follows
    /// the pointer between screens. While it rests, a thin tracking window over its strip wakes the app instead, and
    /// nothing is delivered when the pointer is elsewhere.
    private func updateMoveTracking() {
        guard panel != nil, presentation != .hidden, let metrics else {
            removeMoveMonitors()
            edgeTrigger?.hide()
            return
        }
        let overStrip = activeRect(for: .collapsed, margin: 4)?.contains(NSEvent.mouseLocation) ?? false
        let needsMoves = !usesEdgeTrigger || presentation != .collapsed || prefs.display == .pointer || overStrip
        if needsMoves {
            installMoveMonitors()
            edgeTrigger?.hide()
        } else {
            removeMoveMonitors()
            if edgeTrigger == nil {
                edgeTrigger = EdgeTrigger(onEnter: { [weak self] in self?.edgeTriggered() }, onClick: { NotchController.shared.edgeClicked() })
            }
            let widest = CGSize(width: metrics.notchSize.width + NotchMetrics.wingWidth * 2, height: metrics.notchSize.height)
            edgeTrigger?.show(over: metrics.topCenteredRect(widest).insetBy(dx: -4, dy: -4), level: panel?.level ?? .statusBar)
        }
    }

    /// The pointer reached the strip: start watching moves and act on this one.
    fileprivate func edgeTriggered() {
        guard presentation == .collapsed, activeRect(for: .collapsed, margin: 4)?.contains(NSEvent.mouseLocation) == true else { return }
        edgeTrigger?.hide()
        installMoveMonitors()
        pointerMoved()
    }

    fileprivate func edgeClicked() {
        edgeTrigger?.hide()
        installMoveMonitors()
        panel?.ignoresMouseEvents = false
        expand(takeKeyboard: true)
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        removeMoveMonitors()
        edgeTrigger?.hide()
        hoverTask?.cancel()
        leaveTask?.cancel()
    }

    /// The area that answers the pointer for the current presentation, in screen coordinates.
    private func activeRect(for presentation: NotchPresentation, margin: CGFloat) -> CGRect? {
        guard let metrics else { return nil }
        var size = shapeSize(for: presentation)
        if presentation == .collapsed { size.width = max(size.width, metrics.notchSize.width) }
        // The open notch's navigation pill floats below it and belongs to it.
        if presentation == .expanded { size.height += NotchMetrics.pillGap + NotchMetrics.pillHeight }
        return metrics.topCenteredRect(size).insetBy(dx: -margin, dy: -margin)
    }

    private func pointerMoved() {
        guard presentation != .hidden, let metrics else { return }
        let point = NSEvent.mouseLocation
        // Cheap early exit: the pointer is nowhere near the top of the notch's screen.
        if presentation == .collapsed, point.y < metrics.screenFrame.maxY - 60 || !metrics.screenFrame.insetBy(dx: 0, dy: -2).contains(point) {
            hoverTask?.cancel()
            if panel?.ignoresMouseEvents == false { panel?.ignoresMouseEvents = true }
            if prefs.display == .pointer { reposition() } else { updateMoveTracking() }
            return
        }
        switch presentation {
        case .collapsed:
            guard let zone = activeRect(for: .collapsed, margin: 4), zone.contains(point) else {
                hoverTask?.cancel()
                panel?.ignoresMouseEvents = true
                updateMoveTracking()
                return
            }
            // Take clicks the moment the pointer is over the strip, so a quick click opens the notch instead of
            // falling through to whatever is underneath.
            panel?.ignoresMouseEvents = false
            beginHover()
        case .peek:
            guard let zone = activeRect(for: .peek, margin: 10) else { return }
            if !zone.contains(point), NotchActivityCenter.shared.call == nil { hoverTask?.cancel(); setPresentation(.collapsed) }
        case .expanded:
            guard prefs.collapseWhenPointerLeaves, !keepsOpen, !isEditing, !menuOpen, let zone = activeRect(for: .expanded, margin: 28) else { return }
            if zone.contains(point) { pointerVisitedDashboard = true; leaveTask?.cancel(); leaveTask = nil; return }
            guard pointerVisitedDashboard else { return }
            guard leaveTask == nil else { return }
            leaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                self.leaveTask = nil
                let still = self.activeRect(for: .expanded, margin: 28)?.contains(NSEvent.mouseLocation) ?? false
                if !still, !self.keepsOpen, !self.isEditing, !self.menuOpen, NSApp.modalWindow == nil, self.panel?.attachedSheet == nil {
                    self.collapse()
                }
            }
        case .hidden:
            break
        }
    }

    private func beginHover() {
        guard hoverTask == nil || hoverTask?.isCancelled == true else { return }
        // Snoozed: quiet. No peek and no open-on-hover; a click or the shortcut wakes it.
        guard !isSnoozed else { return }
        hoverTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(min(self.prefs.hoverDelay, 0.25)))
            guard !Task.isCancelled, self.presentation == .collapsed else { self.hoverTask = nil; return }
            if self.prefs.peekTransportOnHover || !self.prefs.openOnHover { self.setPresentation(.peek) }
            if self.prefs.openOnHover {
                try? await Task.sleep(for: .seconds(max(self.prefs.hoverDelay, 0.15) + 0.35))
                if !Task.isCancelled, self.presentation == .peek || self.presentation == .collapsed,
                   self.activeRect(for: .peek, margin: 10)?.contains(NSEvent.mouseLocation) == true {
                    self.expand(takeKeyboard: false)
                }
            }
            self.hoverTask = nil
        }
    }

    private func clickedElsewhere() {
        guard presentation == .expanded || presentation == .peek else { return }
        // Keep Open: clicking another app or the desktop leaves the dashboard where it is.
        if presentation == .expanded, keepsOpen { return }
        if let zone = activeRect(for: presentation, margin: 0), zone.contains(NSEvent.mouseLocation) { return }
        collapse()
    }

    // MARK: Trackpad swipe

    /// A two-finger horizontal swipe over the open dashboard turns the page, like the arrows in the navigation pill.
    /// One swipe is one page however far or fast it goes; its momentum is swallowed so it can't turn a second one.
    /// Swipes that start over a row that scrolls sideways are left to that row.
    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        guard presentation == .expanded, event.window === panel, event.hasPreciseScrollingDeltas else { return event }
        // The coasting after the fingers lift.
        if !event.momentumPhase.isEmpty { return swipe.turned ? nil : event }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            swipe = NotchSwipe()
            swipe.yields = isEditing || scrollsSideways(at: event)
            return event
        }
        if event.phase.contains(.changed) {
            guard !swipe.yields else { return event }
            if swipe.turned { return nil }
            swipe.dx += event.scrollingDeltaX
            swipe.dy += event.scrollingDeltaY
            // A gesture that starts out vertical stays a scroll.
            if !swipe.horizontal, abs(swipe.dy) > 10, abs(swipe.dy) >= abs(swipe.dx) { swipe.yields = true; return event }
            if abs(swipe.dx) > 6, abs(swipe.dx) > abs(swipe.dy) * 1.5 { swipe.horizontal = true }
            guard swipe.horizontal else { return event }
            if abs(swipe.dx) >= NotchSwipe.threshold {
                swipe.turned = true
                // Follow the fingers whichever way scrolling is set: fingers moving left bring the next page in.
                let fingers = event.isDirectionInvertedFromDevice ? swipe.dx : -swipe.dx
                turnPage(fingers < 0 ? 1 : -1)
            }
            return nil
        }
        // Ended or cancelled.
        return swipe.horizontal && !swipe.yields ? nil : event
    }

    /// Steps to the neighbouring module, stopping at either end rather than wrapping around.
    private func turnPage(_ offset: Int) {
        let modules = visibleModules
        guard let index = modules.firstIndex(of: module) ?? modules.indices.first else { return }
        let target = index + offset
        guard modules.indices.contains(target) else {
            if prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
            return
        }
        withAnimation(FluenceMotion.open) { select(modules[target]) }
        if modules[target] == .notifications { NotificationHub.shared.markRead() }
        if prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    /// Whether the pointer is over a scroll view whose content is wider than it, which should get sideways swipes.
    private func scrollsSideways(at event: NSEvent) -> Bool {
        guard let content = panel?.contentView else { return false }
        var view = content.hitTest(content.convert(event.locationInWindow, from: nil))
        while let current = view {
            if let scroll = current as? NSScrollView, let document = scroll.documentView,
               document.frame.width > scroll.contentView.bounds.width + 1 { return true }
            view = current.superview
        }
        return false
    }

    // MARK: Keyboard

    private func handleEscape() {
        if openWidgetID != nil { openWidgetID = nil; return }
        collapse(force: true)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard presentation == .expanded else { return false }
        if panel?.firstResponder is NSTextView { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let characters = event.charactersIgnoringModifiers, let digit = Int(characters), (1...9).contains(digit) {
            let modules = visibleModules
            if modules.indices.contains(digit - 1) { select(modules[digit - 1]) }
            return true
        }
        guard flags.subtracting([.numericPad, .function]).isEmpty else { return false }
        switch event.keyCode {
        case 123: step(-1); return true   // ←
        case 124: step(1); return true    // →
        default: return false
        }
    }

    // MARK: Shortcuts

    /// The shortcuts registered in AppDelegate's hot key sync.
    func shortcutActions() -> [String: () -> Void] {
        [Self.toggleShortcutID: { NotchController.shared.toggle() },
         Self.snoozeShortcutID: { NotchController.shared.toggleSnooze() },
         Self.nextShortcutID: { NotchController.shared.step(1) },
         Self.previousShortcutID: { NotchController.shared.step(-1) }]
    }

    /// Gives the toggle and snooze shortcuts a starting combination the first time, when nothing else uses it.
    private func seedShortcuts() {
        let key = "notchShortcutsSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let store = ShortcutStore.shared
        if store.map.bindings[Self.toggleShortcutID] == nil {
            store.set(Shortcut(keyCode: 45, modifiers: [.control, .option]), for: Self.toggleShortcutID)    // ⌃⌥N
        }
        if store.map.bindings[Self.snoozeShortcutID] == nil {
            store.set(Shortcut(keyCode: 46, modifiers: [.control, .option]), for: Self.snoozeShortcutID)    // ⌃⌥M
        }
    }
}

/// The running totals of one two-finger swipe over the open notch.
private struct NotchSwipe {
    /// How far the fingers travel sideways before the page turns.
    static let threshold: CGFloat = 46
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    /// The gesture has been read as sideways.
    var horizontal = false
    /// The page already turned for this gesture.
    var turned = false
    /// The gesture belongs to something else (a vertical scroll, a sideways-scrolling row, a text field).
    var yields = false
}
