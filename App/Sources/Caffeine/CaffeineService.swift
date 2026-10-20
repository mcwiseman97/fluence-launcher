import AppKit
import CoreGraphics
import IOKit.ps
import IOKit.pwr_mgt
import Observation

/// Keeps the Mac awake: for a chosen time or until stopped, started by hand or by a condition (an external display,
/// the power adapter, chosen apps), optionally pausing while the Mac is locked.
@MainActor
@Observable
final class CaffeineService {
    static let shared = CaffeineService()

    enum IconColor: String, CaseIterable, Identifiable {
        case orange, green, blue, purple, red, none
        var id: String { rawValue }
        var nsColor: NSColor? {
            switch self {
            case .orange: .systemOrange
            case .green: .systemGreen
            case .blue: .systemBlue
            case .purple: .systemPurple
            case .red: .systemRed
            case .none: nil
            }
        }
    }

    static let icons: [(id: String, symbol: String, title: String)] = [
        ("cup", "cup.and.saucer.fill", "Cup"),
        ("eye", "eye.fill", "Eye"),
        ("moon", "moon.fill", "Moon"),
        ("bulb", "lightbulb.fill", "Light bulb"),
        ("bolt", "bolt.fill", "Bolt"),
    ]

    /// The durations offered as chips, in seconds (nil means until stopped).
    static let durations: [(label: String, short: String, seconds: TimeInterval?)] = [
        ("15 minutes", "15m", 900), ("30 minutes", "30m", 1800), ("1 hour", "1h", 3600), ("2 hours", "2h", 7200),
        ("4 hours", "4h", 14_400), ("8 hours", "8h", 28_800), ("Indefinite", "∞", nil),
    ]

    // MARK: Session state

    private(set) var isActive = false
    private(set) var until: Date?
    /// The length the running session was started with (nil: until stopped).
    private(set) var sessionSeconds: TimeInterval?
    private(set) var startedAutomatically = false
    private(set) var pausedForLock = false
    private(set) var lidMessage: String?

    // MARK: Settings (kept in UserDefaults, stored here so views update)

    /// False lets the display sleep while the system stays awake.
    var keepDisplayAwake: Bool { didSet { defaults.set(keepDisplayAwake, forKey: "caffeineDisplay"); reassert() } }
    /// Seconds the main switch and the menu bar click start for; 0 means indefinite.
    var defaultSeconds: Double { didSet { defaults.set(defaultSeconds, forKey: "caffeineDefaultSeconds") } }
    var autoExternalDisplay: Bool { didSet { defaults.set(autoExternalDisplay, forKey: "caffeineAutoDisplay"); syncAutomation() } }
    var autoPower: Bool { didSet { defaults.set(autoPower, forKey: "caffeineAutoPower"); syncAutomation() } }
    var autoApps: [String] { didSet { defaults.set(autoApps, forKey: "caffeineAutoApps"); syncAutomation() } }
    var pauseWhenLocked: Bool { didSet { defaults.set(pauseWhenLocked, forKey: "caffeinePauseLocked") } }
    var startOnLaunch: Bool { didSet { defaults.set(startOnLaunch, forKey: "caffeineStartOnLaunch") } }
    var movePointer: Bool { didSet { defaults.set(movePointer, forKey: "caffeineMovePointer"); syncNudge() } }
    var lidClosed: Bool { didSet { defaults.set(lidClosed, forKey: "caffeineLidClosed"); applyLid() } }
    var iconID: String { didSet { defaults.set(iconID, forKey: "caffeineIcon") } }
    var iconColor: IconColor { didSet { defaults.set(iconColor.rawValue, forKey: "caffeineIconColor") } }

    var iconSymbol: String { Self.icons.first { $0.id == iconID }?.symbol ?? "cup.and.saucer.fill" }
    var defaultDuration: TimeInterval? { defaultSeconds > 0 ? defaultSeconds : nil }
    var automationEnabled: Bool { autoExternalDisplay || autoPower || !autoApps.isEmpty }

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var automationTimer: Timer?
    @ObservationIgnored private var nudgeTimer: Timer?
    @ObservationIgnored private var remainingWhenPaused: TimeInterval?
    @ObservationIgnored private var lidEngaged = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var heartbeat: Timer?

    /// A session that was running when the app last quit is picked up again if the app comes back within this long.
    private static let resumeWindow: TimeInterval = 15 * 60

    private init() {
        let d = UserDefaults.standard
        keepDisplayAwake = d.object(forKey: "caffeineDisplay") as? Bool ?? true
        defaultSeconds = d.double(forKey: "caffeineDefaultSeconds")
        autoExternalDisplay = d.bool(forKey: "caffeineAutoDisplay")
        autoPower = d.bool(forKey: "caffeineAutoPower")
        autoApps = d.stringArray(forKey: "caffeineAutoApps") ?? []
        pauseWhenLocked = d.bool(forKey: "caffeinePauseLocked")
        startOnLaunch = d.bool(forKey: "caffeineStartOnLaunch")
        movePointer = d.bool(forKey: "caffeineMovePointer")
        lidClosed = d.bool(forKey: "caffeineLidClosed")
        iconID = d.string(forKey: "caffeineIcon") ?? "cup"
        iconColor = IconColor(rawValue: d.string(forKey: "caffeineIconColor") ?? "") ?? .orange
    }

    // MARK: Lifecycle

    /// Called once at launch: starts if asked to, sets up lock and condition watching, and undoes a lid setting a
    /// previous run left behind.
    func launch() {
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CaffeineService.shared.screenLocked() }
        })
        observers.append(center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CaffeineService.shared.screenUnlocked() }
        })
        if defaults.bool(forKey: "caffeineLidEngaged") {
            // A previous run left "stay awake with the lid closed" switched on; put it back.
            Task { _ = await Self.setLidSleepDisabled(false); defaults.set(false, forKey: "caffeineLidEngaged") }
        }
        syncAutomation()
        resumeSavedSession()
        if startOnLaunch, !isActive { start(for: defaultDuration) }
    }

    // MARK: Surviving a restart

    private func saveSession() {
        guard isActive, !startedAutomatically else { defaults.removeObject(forKey: "caffeineSession"); return }
        var session: [String: Any] = ["savedAt": Date().timeIntervalSince1970]
        if let until { session["until"] = until.timeIntervalSince1970 }
        if let sessionSeconds { session["seconds"] = sessionSeconds }
        defaults.set(session, forKey: "caffeineSession")
    }

    private func clearSavedSession() {
        defaults.removeObject(forKey: "caffeineSession")
        heartbeat?.invalidate()
        heartbeat = nil
    }

    /// Picks a running session back up after the app was restarted (an update, or a crash), so the Mac, and the
    /// display if that is how it was set, stays awake through it.
    private func resumeSavedSession() {
        guard !isActive, let saved = defaults.dictionary(forKey: "caffeineSession"),
              let savedAt = saved["savedAt"] as? TimeInterval,
              Date().timeIntervalSince1970 - savedAt < Self.resumeWindow else {
            defaults.removeObject(forKey: "caffeineSession")
            return
        }
        if let untilStamp = saved["until"] as? TimeInterval {
            let remaining = untilStamp - Date().timeIntervalSince1970
            guard remaining > 5 else { defaults.removeObject(forKey: "caffeineSession"); return }
            start(for: remaining)
            sessionSeconds = saved["seconds"] as? TimeInterval
        } else {
            start(for: nil)
        }
    }

    /// Releases everything; called when the app quits.
    func shutdown() {
        saveSession()
        if lidEngaged { _ = Self.runPrivileged("/usr/bin/pmset -a disablesleep 0"); defaults.set(false, forKey: "caffeineLidEngaged") }
        if isActive { IOPMAssertionRelease(assertion) }
    }

    // MARK: Starting and stopping

    /// Starts a session. `nil` keeps going until stopped.
    func start(for duration: TimeInterval?, automatic: Bool = false) {
        releaseAssertion()
        timer?.cancel()
        guard createAssertion() else { return }
        isActive = true
        startedAutomatically = automatic
        pausedForLock = false
        remainingWhenPaused = nil
        sessionSeconds = duration
        until = duration.map { Date().addingTimeInterval($0) }
        scheduleEnd(after: duration)
        syncNudge()
        applyLid()
        saveSession()
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            FeatureMeter.shared.time(.caffeine) { MainActor.assumeIsolated { CaffeineService.shared.saveSession() } }
        }
        heartbeat?.tolerance = 6
    }

    func stop() {
        timer?.cancel()
        timer = nil
        releaseAssertion()
        isActive = false
        until = nil
        sessionSeconds = nil
        startedAutomatically = false
        pausedForLock = false
        remainingWhenPaused = nil
        syncNudge()
        applyLid()
        clearSavedSession()
    }

    /// Starts with the default duration, or stops if already running.
    func toggle() {
        if isActive { stop() } else { start(for: defaultDuration) }
    }

    /// Starts for the length of the chip, or stops if that chip is the running session.
    func chip(_ seconds: TimeInterval?) {
        if isActive, sessionSeconds == seconds { stop() } else { start(for: seconds) }
    }

    /// Keeps the Mac awake until the next time the clock reads `time`.
    func start(until time: Date) {
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        guard let next = calendar.nextDate(after: Date(), matching: parts, matchingPolicy: .nextTime) else { return }
        start(for: max(60, next.timeIntervalSinceNow))
    }

    private func scheduleEnd(after duration: TimeInterval?) {
        guard let duration else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled { self?.stop() }
        }
    }

    private func createAssertion() -> Bool {
        let type = keepDisplayAwake ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        return IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Fluence Launcher: Keep awake" as CFString, &assertion) == kIOReturnSuccess
    }

    private func releaseAssertion() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }

    /// Switching the display option mid-session swaps the assertion.
    private func reassert() {
        guard isActive, !pausedForLock else { return }
        releaseAssertion()
        _ = createAssertion()
    }

    // MARK: Pausing while locked

    private func screenLocked() {
        guard isActive, pauseWhenLocked, !pausedForLock else { return }
        pausedForLock = true
        remainingWhenPaused = until.map { max(0, $0.timeIntervalSinceNow) }
        timer?.cancel()
        timer = nil
        releaseAssertion()
    }

    private func screenUnlocked() {
        guard isActive, pausedForLock else { return }
        pausedForLock = false
        if let remaining = remainingWhenPaused {
            guard remaining > 1 else { stop(); return }
            until = Date().addingTimeInterval(remaining)
            scheduleEnd(after: remaining)
        }
        remainingWhenPaused = nil
        _ = createAssertion()
    }

    // MARK: Automation

    func syncAutomation() {
        if automationEnabled {
            if automationTimer == nil {
                automationTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
                    FeatureMeter.shared.time(.caffeine) { MainActor.assumeIsolated { CaffeineService.shared.evaluateAutomation() } }
                }
                automationTimer?.tolerance = 0.6
            }
            evaluateAutomation()
        } else {
            automationTimer?.invalidate()
            automationTimer = nil
            if isActive, startedAutomatically { stop() }
        }
    }

    private func evaluateAutomation() {
        var wanted = false
        if autoExternalDisplay {
            wanted = NSScreen.screens.contains { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
                return CGDisplayIsBuiltin(id) == 0
            }
        }
        if !wanted, autoPower, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            wanted = type == kIOPSACPowerValue
        }
        if !wanted, !autoApps.isEmpty {
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            wanted = !running.isDisjoint(with: autoApps)
        }
        if wanted, !isActive {
            start(for: nil, automatic: true)
        } else if !wanted, isActive, startedAutomatically {
            stop()
        }
    }

    // MARK: Pointer nudge

    private func syncNudge() {
        let wanted = isActive && movePointer
        if wanted, nudgeTimer == nil {
            nudgeTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: true) { _ in
                FeatureMeter.shared.time(.caffeine) { MainActor.assumeIsolated { CaffeineService.shared.nudge() } }
            }
            nudgeTimer?.tolerance = 10
        } else if !wanted {
            nudgeTimer?.invalidate()
            nudgeTimer = nil
        }
    }

    /// A one-pixel move and back, plus a note to the system that someone is there.
    private func nudge() {
        guard isActive, !pausedForLock, let here = CGEvent(source: nil)?.location else { return }
        var idle: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Fluence Launcher: Keep awake" as CFString, kIOPMUserActiveLocal, &idle)
        CGWarpMouseCursorPosition(CGPoint(x: here.x + 1, y: here.y))
        CGWarpMouseCursorPosition(here)
    }

    // MARK: Lid closed

    /// Keeps the Mac running with the lid closed, for as long as a session is. Needs an administrator password,
    /// and is always undone when the session ends.
    private func applyLid() {
        let wanted = isActive && lidClosed
        guard wanted != lidEngaged else { return }
        Task {
            let ok = await Self.setLidSleepDisabled(wanted)
            if ok {
                lidEngaged = wanted
                defaults.set(wanted, forKey: "caffeineLidEngaged")
                lidMessage = nil
            } else if wanted {
                lidClosed = false   // refused or failed; the switch goes back off
                lidMessage = "Keeping the Mac awake with the lid closed needs the administrator password."
            }
        }
    }

    nonisolated static func setLidSleepDisabled(_ disabled: Bool) async -> Bool {
        await Task.detached { runPrivileged("/usr/bin/pmset -a disablesleep \(disabled ? 1 : 0)") }.value
    }

    /// Runs a fixed command with an administrator password prompt (through `osascript`, so macOS shows its own
    /// dialog). Only ever called with literal commands from this file.
    nonisolated static func runPrivileged(_ command: String) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"\(command)\" with administrator privileges"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
