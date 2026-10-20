import AppKit
import CoreGraphics
import Observation

/// One day of desk wellness.
struct WellnessDay: Codable, Equatable, Sendable {
    var water = 0
    var mindfulSeconds: Double = 0
    var breaks = 0
    var eyeBreaksTaken = 0
    var eyeBreaksSkipped = 0
}

/// The desk wellness rings (breaks, water, mindful minutes) and the 20-20-20 eye break: every twenty minutes at the
/// keyboard, look at something twenty feet away for twenty seconds. Breaks are counted from real time away from the
/// keyboard, the same idle signal Focus Ledger uses. Kept on this Mac for two weeks.
@MainActor
@Observable
final class WellnessStore {
    static let shared = WellnessStore()
    private static let storageKey = "notchWellnessDays"
    static let keepDays = 14

    private(set) var days: [String: WellnessDay] = [:]
    /// Seconds at the keyboard since the last eye break.
    private(set) var activeSinceEyeBreak: Double = 0
    private(set) var mindfulEndsAt: Date?
    private(set) var mindfulLength: TimeInterval = 0
    @ObservationIgnored private var eyeSnoozedUntil: Date?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var breakCountedForIdle = false
    @ObservationIgnored private var mindfulTask: Task<Void, Never>?

    private var prefs: NotchSettingsData { NotchPreferences.shared.data }

    private init() {
        days = UserDefaults.standard.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([String: WellnessDay].self, from: $0) } ?? [:]
    }

    var today: WellnessDay { days[FocusLedger.key(for: Date())] ?? WellnessDay() }

    var waterProgress: Double { Double(today.water) / Double(max(prefs.waterGoal, 1)) }
    var breakProgress: Double { Double(today.breaks) / Double(max(prefs.breakGoal, 1)) }
    var mindfulProgress: Double { today.mindfulSeconds / Double(max(prefs.mindfulGoalMinutes * 60, 60)) }
    var nextEyeBreak: TimeInterval { max(Double(prefs.eyeBreakIntervalMinutes * 60) - activeSinceEyeBreak, 0) }

    func start() {
        guard timer == nil else { return }
        lastTick = Date()
        let timer = Timer(timeInterval: 10, repeats: true) { _ in
            FeatureMeter.shared.time(.notchWellness) { MainActor.assumeIsolated { WellnessStore.shared.tick() } }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if CommandLine.arguments.contains("--notch-eye-break-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { EyeBreakOverlay.shared.show(seconds: 8) } }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func change(_ edit: (inout WellnessDay) -> Void) {
        let key = FocusLedger.key(for: Date())
        var day = days[key] ?? WellnessDay()
        edit(&day)
        days[key] = day
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.keepDays, to: Date()).map(FocusLedger.key(for:)) ?? ""
        days = days.filter { $0.key >= cutoff }
        if let data = try? JSONEncoder().encode(days) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }

    // MARK: Logging

    func addWater(_ glasses: Int = 1) { change { $0.water = min(max($0.water + glasses, 0), 40) } }
    func addBreak() { change { $0.breaks = min($0.breaks + 1, 60) } }

    func resetToday() { change { $0 = WellnessDay() } }

    // MARK: Mindful minutes

    var isMindful: Bool { mindfulEndsAt != nil }

    func startMindful(minutes: Int) {
        mindfulTask?.cancel()
        mindfulLength = TimeInterval(minutes * 60)
        let ends = Date().addingTimeInterval(mindfulLength)
        mindfulEndsAt = ends
        mindfulTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ends.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            self?.endMindful(completed: true)
        }
    }

    /// Stops a breathing session. Time already spent still counts.
    func endMindful(completed: Bool) {
        mindfulTask?.cancel()
        guard let ends = mindfulEndsAt else { return }
        let spent = completed ? mindfulLength : max(mindfulLength - ends.timeIntervalSinceNow, 0)
        mindfulEndsAt = nil
        if spent >= 30 { change { $0.mindfulSeconds += spent } }
        if completed { NSSound(named: "Purr")?.play() }
    }

    // MARK: Breaks and eye breaks

    private var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        let now = Date()
        let elapsed = min(max(now.timeIntervalSince(lastTick), 0), 30)
        lastTick = now
        let idle = idleSeconds
        let breakLength = Double(prefs.breakMinimumMinutes * 60)
        if idle >= breakLength {
            if !breakCountedForIdle {
                breakCountedForIdle = true
                addBreak()
            }
            // A real break rests the eyes too.
            activeSinceEyeBreak = 0
            return
        }
        breakCountedForIdle = false
        guard idle < 60, !isMindful else { return }
        activeSinceEyeBreak += elapsed
        guard prefs.eyeBreaksEnabled, activeSinceEyeBreak >= Double(prefs.eyeBreakIntervalMinutes * 60) else { return }
        if let eyeSnoozedUntil, eyeSnoozedUntil > now { return }
        // Not during a Pomodoro break (they're already away) or while something is shown full screen with sound.
        if PomodoroEngine.shared.isRunning, PomodoroEngine.shared.phase != .work { activeSinceEyeBreak = 0; return }
        guard !EyeBreakOverlay.shared.isShowing else { return }
        EyeBreakOverlay.shared.show(seconds: prefs.eyeBreakSeconds)
    }

    func eyeBreakFinished(taken: Bool) {
        activeSinceEyeBreak = 0
        change { if taken { $0.eyeBreaksTaken += 1 } else { $0.eyeBreaksSkipped += 1 } }
    }

    func snoozeEyeBreak(minutes: Int) {
        eyeSnoozedUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        activeSinceEyeBreak = max(Double(prefs.eyeBreakIntervalMinutes * 60) - TimeInterval(minutes * 60), 0)
    }
}
