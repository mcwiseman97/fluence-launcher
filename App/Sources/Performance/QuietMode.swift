import AppKit
import Observation

/// One switch that quiets Fluence's background work: the notch's pollers (messages, banner scan, AI usage, weather),
/// slower widget refreshes. It turns on by itself in Low Power Mode, while the screen is asleep or locked, and
/// whenever it is switched on by hand. Everything resumes the moment none of those apply.
@MainActor
@Observable
final class QuietMode {
    static let shared = QuietMode()

    static let manualKey = "quietModeManual"
    static let autoKey = "quietModeAuto"

    private(set) var isQuiet = false
    private(set) var reason: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var screenAsleep = false
    @ObservationIgnored private var locked = false

    var manual: Bool {
        get { UserDefaults.standard.bool(forKey: Self.manualKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.manualKey); evaluate() }
    }

    var automatic: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoKey); evaluate() }
    }

    func start() {
        guard !started else { return }
        started = true
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                               (NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { QuietMode.shared.screenAsleep = asleep; QuietMode.shared.evaluate() }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { QuietMode.shared.locked = true; QuietMode.shared.evaluate() }
        }
        distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { QuietMode.shared.locked = false; QuietMode.shared.evaluate() }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { QuietMode.shared.evaluate() }
        }
        evaluate()
    }

    private func evaluate() {
        var why: String?
        if manual { why = String(localized: "Switched on") }
        else if automatic {
            if ProcessInfo.processInfo.isLowPowerModeEnabled { why = String(localized: "Low Power Mode") }
            else if screenAsleep { why = String(localized: "Display asleep") }
            else if locked { why = String(localized: "Screen locked") }
        }
        let quiet = why != nil
        reason = why
        guard quiet != isQuiet else { return }
        isQuiet = quiet
        NotchServicesHub.shared.quietChanged(quiet)
    }
}
