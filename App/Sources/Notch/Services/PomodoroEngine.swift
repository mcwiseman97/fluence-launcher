import AppKit
import Observation
import UserNotifications

/// Work and break cycles. The running session survives a relaunch, and finishing one shows an overlay, plays a
/// sound and, if wanted, starts the next.
@MainActor
@Observable
final class PomodoroEngine {
    static let shared = PomodoroEngine()
    private static let stateKey = "notchPomodoroState"
    private static let historyKey = "notchPomodoroHistory"

    enum Phase: String, Codable, Sendable {
        case work, shortBreak, longBreak

        var title: String {
            switch self {
            case .work: String(localized: "Focus")
            case .shortBreak: String(localized: "Short Break")
            case .longBreak: String(localized: "Long Break")
            }
        }

        var symbol: String {
            switch self {
            case .work: "brain.head.profile"
            case .shortBreak: "cup.and.saucer.fill"
            case .longBreak: "figure.walk"
            }
        }
    }

    /// One finished focus session, for today's count and the day timeline.
    struct Session: Codable, Equatable, Sendable {
        var start: Date
        var end: Date
    }

    private struct Saved: Codable {
        var phase: Phase
        var length: TimeInterval
        var endsAt: Date?
        var remainingWhenPaused: TimeInterval?
        var completedWork: Int
        var startedAt: Date?
    }

    private(set) var phase = Phase.work
    private(set) var length: TimeInterval = 25 * 60
    private(set) var endsAt: Date?
    private(set) var remainingWhenPaused: TimeInterval?
    /// Work sessions finished in the current cycle.
    private(set) var completedWork = 0
    private(set) var history: [Session] = []
    /// Set when a phase ends, for the completion overlay. Cleared when dismissed.
    var justFinished: Phase?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var tick: Task<Void, Never>?

    var isRunning: Bool { endsAt != nil }
    var isPaused: Bool { remainingWhenPaused != nil }
    var isIdle: Bool { !isRunning && !isPaused }

    var remaining: TimeInterval {
        if let endsAt { return max(endsAt.timeIntervalSinceNow, 0) }
        return remainingWhenPaused ?? length
    }

    var progress: Double { length > 0 ? 1 - remaining / length : 0 }

    var todayFocusCount: Int {
        let start = Calendar.current.startOfDay(for: Date())
        return history.filter { $0.end >= start }.count
    }

    private var prefs: NotchSettingsData { NotchPreferences.shared.data }

    private init() {
        history = UserDefaults.standard.data(forKey: Self.historyKey).flatMap { try? JSONDecoder().decode([Session].self, from: $0) } ?? []
        if let saved = UserDefaults.standard.data(forKey: Self.stateKey).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) {
            phase = saved.phase
            length = saved.length
            completedWork = saved.completedWork
            startedAt = saved.startedAt
            remainingWhenPaused = saved.remainingWhenPaused
            if let end = saved.endsAt {
                if end > Date() { endsAt = end; schedule() } else { length = duration(of: phase) }
            }
        } else {
            length = duration(of: .work)
        }
    }

    func duration(of phase: Phase) -> TimeInterval {
        switch phase {
        case .work: TimeInterval(prefs.pomodoroWorkMinutes * 60)
        case .shortBreak: TimeInterval(prefs.pomodoroShortBreakMinutes * 60)
        case .longBreak: TimeInterval(prefs.pomodoroLongBreakMinutes * 60)
        }
    }

    // MARK: Control

    func start(_ phase: Phase? = nil) {
        if let phase { self.phase = phase; length = duration(of: phase) }
        else if isIdle { length = duration(of: self.phase) }
        let seconds = remainingWhenPaused ?? length
        remainingWhenPaused = nil
        endsAt = Date().addingTimeInterval(seconds)
        if startedAt == nil || phase != nil { startedAt = Date() }
        if self.phase == .work, prefs.focusDuringPomodoro { FocusBridge.shared.setFocus(true, reason: .pomodoro) }
        schedule()
        save()
    }

    func pause() {
        guard let endsAt else { return }
        remainingWhenPaused = max(endsAt.timeIntervalSinceNow, 0)
        self.endsAt = nil
        tick?.cancel()
        save()
    }

    func toggle() { isRunning ? pause() : start() }

    /// Stops and returns to the start of a work session.
    func reset() {
        tick?.cancel()
        endsAt = nil
        remainingWhenPaused = nil
        startedAt = nil
        phase = .work
        completedWork = 0
        length = duration(of: .work)
        FocusBridge.shared.setFocus(false, reason: .pomodoro)
        save()
    }

    /// Ends the current phase now, as if its time were up.
    func skip() {
        guard !isIdle else { start(nextPhase(after: phase)); return }
        finish(early: true)
    }

    /// Settings changed: an idle timer picks up the new length.
    func preferencesChanged() {
        if isIdle { length = duration(of: phase) }
    }

    private func schedule() {
        tick?.cancel()
        guard let endsAt else { return }
        tick = Task { [weak self] in
            let wait = endsAt.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            self?.finish(early: false)
        }
    }

    private func nextPhase(after phase: Phase) -> Phase {
        switch phase {
        case .work: completedWork + 1 >= prefs.pomodoroCyclesBeforeLongBreak ? .longBreak : .shortBreak
        case .shortBreak, .longBreak: .work
        }
    }

    private func finish(early: Bool) {
        tick?.cancel()
        let ended = phase
        let next = nextPhase(after: ended)
        if ended == .work {
            if !early || (startedAt.map { Date().timeIntervalSince($0) > 60 } ?? false) {
                history.append(Session(start: startedAt ?? Date().addingTimeInterval(-length), end: Date()))
                let cutoff = Date().addingTimeInterval(-14 * 86_400)
                history.removeAll { $0.end < cutoff }
                if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.historyKey) }
            }
            completedWork += 1
            FocusBridge.shared.setFocus(false, reason: .pomodoro)
        }
        // A long break closes the cycle.
        if ended == .longBreak { completedWork = 0 }
        endsAt = nil
        remainingWhenPaused = nil
        startedAt = nil
        phase = next
        length = duration(of: next)
        save()
        if !early {
            justFinished = ended
            if prefs.pomodoroSound { NSSound(named: ended == .work ? "Glass" : "Hero")?.play() }
            notify(ended)
            if prefs.pomodoroFullScreenOverlay { PomodoroOverlay.shared.show(finished: ended, next: next) }
            NotchActivityCenter.shared.flash(symbol: ended.symbol, text: ended == .work ? String(localized: "Focus done") : String(localized: "Break over"),
                                             tint: .tomato, duration: 4)
            let autoStart = next == .work ? prefs.pomodoroAutoStartWork : prefs.pomodoroAutoStartBreaks
            if autoStart { start(next) }
        }
    }

    private func notify(_ ended: Phase) {
        guard !CommandLine.arguments.contains("--skip-notification-prompt") else { return }
        let content = UNMutableNotificationContent()
        content.title = ended == .work ? String(localized: "Focus session complete") : String(localized: "Break's over")
        content.body = ended == .work ? String(localized: "Time for a break.") : String(localized: "Ready for the next focus session?")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "notch-pomodoro-" + UUID().uuidString, content: content, trigger: nil))
    }

    private func save() {
        let saved = Saved(phase: phase, length: length, endsAt: endsAt, remainingWhenPaused: remainingWhenPaused,
                          completedWork: completedWork, startedAt: startedAt)
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.stateKey) }
    }
}
