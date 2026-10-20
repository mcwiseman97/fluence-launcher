import AppKit
import FluenceTools
import Observation

/// Owns the notch on every display. Without the pill setting there is one `NotchController`, on the display the
/// settings choose, exactly as before. With it on, each display gets its own: a notch over a camera housing, a pill
/// everywhere else. What the pointer is over is the display that shortcuts, calls and the global toggle act on.
@MainActor
enum NotchDisplays {
    private(set) static var controllers: [NotchController] = []
    private static var started = false
    private static var screenObserver: NSObjectProtocol?

    private static var prefs: NotchSettingsData { NotchPreferences.shared.data }
    private static var profile: NotchProfile { NotchProfileStore.shared.active }

    /// The controller for the display under the pointer, else the one with an open dashboard, else the first.
    static var active: NotchController {
        if controllers.isEmpty { controllers = [NotchController()] }
        if controllers.count > 1 {
            let point = NSEvent.mouseLocation
            if let under = controllers.first(where: { $0.metrics?.screenFrame.contains(point) == true }) { return under }
            if let open = controllers.first(where: { $0.presentation != .hidden && $0.presentation != .collapsed }) { return open }
        }
        return controllers[0]
    }

    static var anyPinned: Bool { controllers.contains { $0.pinned } }
    static var panels: [NotchPanel] { controllers.compactMap(\.panel) }
    static var isEnabled: Bool { prefs.enabled }

    /// Whether any display is showing `module` in its open dashboard.
    static func isShowing(module: NotchModuleID) -> Bool {
        NotchShared.shared.module == module && controllers.contains { $0.presentation == .expanded }
    }

    /// The metrics of the display with this key, for Settings.
    static func metrics(forDisplay key: String) -> NotchMetrics? {
        controllers.compactMap(\.metrics).first { $0.displayKey == key }
    }

    // MARK: Lifecycle

    /// Called once at launch. Starts the services the strip needs and shows the notch if it is switched on.
    static func start() {
        guard !started else { return }
        started = true
        seedShortcuts()
        NotchProfileStore.shared.start()
        let shared = NotchShared.shared
        shared.module = profile.rememberLastModule ? (shared.lastModuleByProfile[profile.id] ?? profile.defaultModule) : profile.defaultModule
        if !profile.visibleModules.contains(shared.module) { shared.module = profile.visibleModules.first ?? .dashboard }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NotchDisplays.screensChanged() }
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
                MainActor.assumeIsolated { NotchDisplays.active.expand(to: target, takeKeyboard: false) }
            }
        }
        // Test runs: `--notch-open-all <module>` opens the dashboard on every display.
        if let index = CommandLine.arguments.firstIndex(of: "--notch-open-all"), CommandLine.arguments.indices.contains(index + 1) {
            let target = NotchModuleID(rawValue: CommandLine.arguments[index + 1]) ?? .dashboard
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { controllers.forEach { $0.expand(to: target, takeKeyboard: false) } }
            }
        }
    }

    /// The screens that get a notch. One, as before, unless the pill setting is on and the choice is Automatic.
    private static func targets() -> [CGDirectDisplayID?] {
        guard prefs.enabled else { return [] }
        if prefs.display == .pointer { return [nil] }
        if prefs.pillOnFlatDisplays, prefs.display == .automatic {
            let ids = NSScreen.screens.compactMap { ScreenGrabber.displayID(of: $0) }
            return ids.isEmpty ? [nil] : ids
        }
        return [NotchMetrics.screen(for: prefs.display).flatMap { ScreenGrabber.displayID(of: $0) }]
    }

    /// Shows, hides and starts services to match the settings, creating and removing a controller per display.
    static func apply() {
        let wanted = targets()
        for controller in controllers where !wanted.contains(where: { $0 == controller.assignedDisplay }) { controller.tearDown() }
        controllers.removeAll { controller in !wanted.contains { $0 == controller.assignedDisplay } }
        for id in wanted where !controllers.contains(where: { $0.assignedDisplay == id }) {
            controllers.append(NotchController(assignedDisplay: id))
        }
        if controllers.isEmpty { controllers = [NotchController()] }
        for controller in controllers { controller.apply() }
        if !prefs.enabled { NotchServicesHub.shared.stop() }
    }

    static func reposition() { controllers.forEach { $0.reposition() } }

    /// A display was plugged in, removed or rearranged: follow it.
    private static func screensChanged() {
        let before = controllers.map(\.assignedDisplay)
        if targets() != before { apply() } else { reposition() }
    }

    static func preferencesChanged(from old: NotchSettingsData) {
        let new = prefs
        if new.theme != old.theme { controllers.forEach { $0.updateAppearance() } }
        if new.notchWidthAdjust != old.notchWidthAdjust || new.notchHeightAdjust != old.notchHeightAdjust
            || new.notchCenterOffset != old.notchCenterOffset || new.displayAlignments != old.displayAlignments { reposition() }
        if new.enabled != old.enabled || new.display != old.display || new.hideFromScreenCapture != old.hideFromScreenCapture
            || new.idlePillOnFlatDisplays != old.idlePillOnFlatDisplays || new.pillOnFlatDisplays != old.pillOnFlatDisplays {
            apply()
        }
        NotchServicesHub.shared.preferencesChanged(from: old, to: new)
    }

    static func profileDidChange() {
        let shared = NotchShared.shared
        shared.openWidgetID = nil
        let target = profile.rememberLastModule ? (shared.lastModuleByProfile[profile.id] ?? profile.defaultModule) : profile.defaultModule
        shared.module = profile.visibleModules.contains(target) ? target : (profile.visibleModules.first ?? .dashboard)
    }

    /// A call starts or ends: every display's strip reacts, so the call is seen wherever you are looking.
    static func callChanged() { controllers.forEach { $0.callChanged() } }

    // MARK: Snooze

    static func snooze(minutes: Int? = nil) {
        let shared = NotchShared.shared
        let length = minutes ?? prefs.snoozeMinutes
        shared.snoozedUntil = Date().addingTimeInterval(TimeInterval(length * 60))
        controllers.forEach { $0.quietForSnooze() }
        apply()
        shared.snoozeTask?.cancel()
        shared.snoozeTask = Task {
            try? await Task.sleep(for: .seconds(length * 60))
            guard !Task.isCancelled else { return }
            unsnooze()
        }
    }

    static func unsnooze() {
        NotchShared.shared.snoozeTask?.cancel()
        NotchShared.shared.snoozedUntil = nil
        apply()
    }

    // MARK: Shortcuts

    /// The shortcuts registered in AppDelegate's hot key sync. They act on the display the pointer is on.
    static func shortcutActions() -> [String: () -> Void] {
        [NotchController.toggleShortcutID: { NotchDisplays.active.toggle() },
         NotchController.snoozeShortcutID: { NotchDisplays.active.toggleSnooze() },
         NotchController.nextShortcutID: { NotchDisplays.active.step(1) },
         NotchController.previousShortcutID: { NotchDisplays.active.step(-1) }]
    }

    /// Gives the toggle and snooze shortcuts a starting combination the first time, when nothing else uses it.
    private static func seedShortcuts() {
        let key = "notchShortcutsSeeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let store = ShortcutStore.shared
        if store.map.bindings[NotchController.toggleShortcutID] == nil {
            store.set(Shortcut(keyCode: 45, modifiers: [.control, .option]), for: NotchController.toggleShortcutID)    // ⌃⌥N
        }
        if store.map.bindings[NotchController.snoozeShortcutID] == nil {
            store.set(Shortcut(keyCode: 46, modifiers: [.control, .option]), for: NotchController.snoozeShortcutID)    // ⌃⌥M
        }
    }
}
