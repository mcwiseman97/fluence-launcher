import AppKit
import Observation
import SwiftUI

/// Something live the collapsed strip shows on either side of the notch.
struct NotchActivity: Identifiable, Equatable {
    enum Leading: Equatable {
        case symbol(String)
        case artwork
        case ring(progress: Double, symbol: String)
        case image(NSImage)
        /// A phone ringing: the glyph with rings pulsing out of it.
        case ringing(String)
        /// Usage: the ring is the week's share used, the number inside is the share of the current window used.
    }

    enum Trailing: Equatable {
        case text(String)
        case countdown(Date)
        case visualizer
        /// A 0…1 level, drawn as a short bar (volume, brightness, battery).
        case level(Double)
        case none
    }

    let id: String
    var leading: Leading
    var trailing: Trailing
    var tint: Color
    /// What the module button in the peek row opens.
    var module: NotchModuleID?
    var accessibilityText: String
}

/// Decides what the resting strip shows: a short flash (a profile switch, a notification), else the most important
/// live thing (a Pomodoro, a timer, a meeting about to start, music).
@MainActor
@Observable
final class NotchActivityCenter {
    static let shared = NotchActivityCenter()

    private(set) var flashActivity: NotchActivity?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    /// Ticks on each minute boundary so the clock and "in 5 min" labels move. Only runs while the notch is on.
    /// Countdowns that need seconds use their own self-updating text.
    private(set) var clock = Date()
    @ObservationIgnored private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        clock = Date()
        scheduleTick()
    }

    private func scheduleTick() {
        let now = Date()
        let next = Calendar.current.nextDate(after: now, matching: DateComponents(second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(60)
        let timer = Timer(fire: next, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                let center = NotchActivityCenter.shared
                guard center.timer != nil else { return }
                center.clock = Date()
                center.scheduleTick()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// An incoming call seen in a notification banner. While set, it outranks everything else.
    private(set) var call: NotchCall?

    func flash(symbol: String, text: String, tint: Color, duration: Double = 2.4, icon: NSImage? = nil) {
        show(NotchActivity(id: "flash-" + UUID().uuidString, leading: icon.map(NotchActivity.Leading.image) ?? .symbol(symbol),
                           trailing: .text(text), tint: tint, module: nil, accessibilityText: text), for: duration)
    }

    /// A level that just changed (volume, brightness). Repeated changes update the same activity in place, so dragging
    /// a slider doesn't restart the animation each step.
    func level(_ kind: String, symbol: String, value: Double, tint: Color, label: String) {
        let activity = NotchActivity(id: "level-" + kind, leading: .symbol(symbol), trailing: .level(min(max(value, 0), 1)),
                                     tint: tint, module: nil, accessibilityText: label + " \(Int((value * 100).rounded()))%")
        show(activity, for: 1.6, animated: flashActivity?.id != activity.id)
    }

    func show(_ activity: NotchActivity, for duration: Double, animated: Bool = true) {
        flashTask?.cancel()
        if animated {
            withAnimation(FluenceMotion.pop) { flashActivity = activity }
        } else {
            flashActivity = activity
        }
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            withAnimation(FluenceMotion.close) { self?.flashActivity = nil }
        }
    }

    func setCall(_ new: NotchCall?) {
        guard new != call else { return }
        withAnimation(FluenceMotion.pop) { call = new }
        NotchDisplays.callChanged()
    }

    /// The upcoming event that starts within the next 15 minutes or is under way, for the countdown.
    var imminentEvent: CalendarEvent? {
        _ = clock
        let now = Date()
        guard isPageEnabled(.calendar) else { return nil }
        return NotchServicesHub.shared.todayEvents.first { event in
            !event.isAllDay && ((event.start > now && event.start.timeIntervalSince(now) <= 15 * 60) || (event.start <= now && event.end > now && now.timeIntervalSince(event.start) < 5 * 60))
        }
    }

    /// Whether a page is switched on in the active profile. A live activity belongs to its page, so it only shows while
    /// that page does.
    func isPageEnabled(_ module: NotchModuleID) -> Bool {
        NotchProfileStore.shared.active.visibleModules.contains(module)
    }

    /// Everything live, most important first.
    var activities: [NotchActivity] {
        _ = clock
        var result: [NotchActivity] = []
        if let call {
            result.append(NotchActivity(id: "call-" + call.id, leading: .ringing("phone.fill"), trailing: .text(call.caller),
                                        tint: .green, module: nil, accessibilityText: String(localized: "Incoming call from \(call.caller)")))
        }
        if let claude = ClaudeAgentCenter.shared.activity(), claude.id == "claude-wait" { result.append(claude) }
        if let flashActivity { result.append(flashActivity) }
        let pomodoro = PomodoroEngine.shared
        if isPageEnabled(.pomodoro), pomodoro.isRunning || pomodoro.isPaused {
            result.append(NotchActivity(id: "pomodoro", leading: .ring(progress: pomodoro.progress, symbol: pomodoro.phase.symbol),
                                        trailing: pomodoro.isRunning ? .countdown(pomodoro.endsAt ?? Date()) : .text(NotchFormat.clock(pomodoro.remaining)),
                                        tint: pomodoro.phase == .work ? .tomato : .green, module: .pomodoro,
                                        accessibilityText: pomodoro.phase.title + " " + NotchFormat.clock(pomodoro.remaining)))
        }
        if isPageEnabled(.health), WellnessStore.shared.isMindful, let ends = WellnessStore.shared.mindfulEndsAt {
            result.append(NotchActivity(id: "mindful", leading: .symbol("wind"), trailing: .countdown(ends), tint: .mint, module: .health,
                                        accessibilityText: String(localized: "Breathing")))
        }
        if let timer = TimerService.shared.timers.min(by: { $0.end < $1.end }) {
            result.append(NotchActivity(id: "timer-\(timer.id)", leading: .symbol(timer.isFocus ? "brain.head.profile" : "timer"),
                                        trailing: .countdown(timer.end), tint: .orange, module: nil, accessibilityText: timer.label))
        }
        if let event = imminentEvent {
            let tint = event.colorHex.flatMap(Color.init(notchHex:)) ?? .red
            let text = event.start > Date() ? NotchFormat.relativeShort(to: event.start) : String(localized: "Now")
            result.append(NotchActivity(id: "event-" + event.id, leading: .symbol("calendar"), trailing: .text(text), tint: tint,
                                        module: .calendar, accessibilityText: event.title + " " + text))
        }
        if let claude = ClaudeAgentCenter.shared.activity(), claude.id == "claude-work" { result.append(claude) }
        if isPageEnabled(.canvas), let canvas = CanvasNotchSummary.activity() { result.append(canvas) }
        let media = NowPlayingService.shared
        if media.isPlaying, isPageEnabled(.media) {
            result.append(NotchActivity(id: "media", leading: .artwork, trailing: NotchPreferences.shared.data.visualizer == .off ? .none : .visualizer,
                                        tint: media.palette.accent, module: .media, accessibilityText: media.track?.title ?? ""))
        }
        // Keep Awake has no live activity: the menu bar icon already shows it. Its toggle stays on the dashboard.
        return result
    }

    var primary: NotchActivity? { activities.first }
}

enum NotchFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.up)), 0)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// "in 8m", "in 1h 5m".
    static func relativeShort(to date: Date) -> String {
        let minutes = max(Int((date.timeIntervalSinceNow / 60).rounded(.up)), 0)
        if minutes < 60 { return String(localized: "in \(minutes)m") }
        return String(localized: "in \(minutes / 60)h \(minutes % 60)m")
    }

    /// "2h 14m" or "9m": time left in a window.
    static func durationShort(_ seconds: TimeInterval) -> String {
        let minutes = max(Int((seconds / 60).rounded(.up)), 0)
        return minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "\(minutes)m"
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds < 10 ? "0m" : "<1m" }
        return minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "\(minutes)m"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}

extension Color {
    /// "#RRGGBB" from the calendar and reminder stores.
    init?(notchHex hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// A call ringing on this Mac (FaceTime, iPhone calls through Continuity, WhatsApp, Zoom…), read from its banner.
struct NotchCall: Equatable {
    var id: String
    var caller: String
    var app: String
}
