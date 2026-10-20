import AppKit
import EventKit
import Observation

/// Starts and stops what the notch runs in the background, and keeps the few values several modules share (today's
/// events, the Focus state) fresh once a minute instead of in every view.
@MainActor
@Observable
final class NotchServicesHub {
    static let shared = NotchServicesHub()

    /// Today's events and the next two days', from the calendars switched on in Fluence.
    private(set) var todayEvents: [CalendarEvent] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var minuteTimer: Timer?
    @ObservationIgnored private var calendarObserver: NSObjectProtocol?

    private var services: NotchServices { NotchController.shared.services }

    func start() {
        guard !running else { return }
        running = true
        QuietMode.shared.start()
        let prefs = NotchPreferences.shared.data
        NotchActivityCenter.shared.start()
        NowPlayingService.shared.start()
        NotchLiveMonitor.shared.start()
        if prefs.showAIUsageWhileBuilding { AIUsageMonitor.shared.start() }
        WellnessStore.shared.start()
        services.usage.notchStart()
        if prefs.captureSystemNotifications { NotificationHub.shared.start() }
        if prefs.messagesEnabled { MessagesService.shared.start() }
        if WeatherService.shared.hasPlace { WeatherService.shared.start() }
        NotchTodoTrash.shared.purge()
        BluetoothPower.shared.refresh()
        refreshMinute()
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchServicesHub.shared.refreshMinute() } }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        minuteTimer = timer
        calendarObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NotchServicesHub.shared.refreshEvents() }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        minuteTimer?.invalidate()
        minuteTimer = nil
        if let calendarObserver { NotificationCenter.default.removeObserver(calendarObserver) }
        calendarObserver = nil
        NotchActivityCenter.shared.stop()
        NowPlayingService.shared.stop()
        NotchLiveMonitor.shared.stop()
        AIUsageMonitor.shared.stop()
        DirectPlayerService.shared.detach()
        WellnessStore.shared.stop()
        NotificationHub.shared.stop()
        MessagesService.shared.stop()
        WeatherService.shared.stop()
        FocusBridge.shared.setFocus(false, reason: .event)
    }

    /// Quiet mode (Low Power, locked or asleep display, or switched on): the pollers that only feed the screen rest
    /// and pick up again on the way out.
    func quietChanged(_ quiet: Bool) {
        guard running else { return }
        let prefs = NotchPreferences.shared.data
        if quiet {
            AIUsageMonitor.shared.stop()
            NotificationHub.shared.stop()
            MessagesService.shared.stop()
            WeatherService.shared.stop()
            minuteTimer?.invalidate()
            minuteTimer = nil
        } else {
            if prefs.showAIUsageWhileBuilding { AIUsageMonitor.shared.start() }
            if prefs.captureSystemNotifications { NotificationHub.shared.start() }
            if prefs.messagesEnabled { MessagesService.shared.start() }
            if WeatherService.shared.hasPlace { WeatherService.shared.start() }
            refreshMinute()
            let timer = Timer(timeInterval: 60, repeats: true) { _ in
                FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchServicesHub.shared.refreshMinute() } }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            minuteTimer = timer
        }
    }

    func preferencesChanged(from old: NotchSettingsData, to new: NotchSettingsData) {
        guard running else { return }
        if new.showAIUsageWhileBuilding != old.showAIUsageWhileBuilding {
            if new.showAIUsageWhileBuilding { AIUsageMonitor.shared.start() } else { AIUsageMonitor.shared.stop() }
        }
        if new.mediaSource != old.mediaSource { NowPlayingService.shared.applySource() }
        if new.captureSystemNotifications != old.captureSystemNotifications {
            if new.captureSystemNotifications { NotificationHub.shared.start() } else { NotificationHub.shared.stop() }
        }
        if new.messagesEnabled != old.messagesEnabled {
            if new.messagesEnabled { MessagesService.shared.start() } else { MessagesService.shared.stop() }
        }
        if new.weatherLatitude != old.weatherLatitude || new.weatherLongitude != old.weatherLongitude
            || new.weatherUsesCurrentLocation != old.weatherUsesCurrentLocation || new.temperatureUnit != old.temperatureUnit {
            if WeatherService.shared.hasPlace { WeatherService.shared.start(); WeatherService.shared.refresh() } else { WeatherService.shared.stop() }
        }
        if new.pomodoroWorkMinutes != old.pomodoroWorkMinutes || new.pomodoroShortBreakMinutes != old.pomodoroShortBreakMinutes
            || new.pomodoroLongBreakMinutes != old.pomodoroLongBreakMinutes {
            PomodoroEngine.shared.preferencesChanged()
        }
        if new.todoTrashDays != old.todoTrashDays { NotchTodoTrash.shared.purge() }
        if new.liveAudioVisualizer != old.liveAudioVisualizer { AudioSpectrum.shared.retry() }
        if new.focusDuringEvents != old.focusDuringEvents { applyEventFocus() }
    }

    private func refreshMinute() {
        refreshEvents()
        FocusBridge.shared.refreshSystemFocus()
        applyEventFocus()
    }

    func refreshEvents() {
        guard services.calendar.notchAccess == .granted else { todayEvents = []; return }
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 3, to: start) ?? start.addingTimeInterval(3 * 86_400)
        let events = services.calendar.notchEvents(from: start, to: end)
        if events != todayEvents { todayEvents = events }
    }

    /// Keeps a Focus on while a timed (not all-day) event is under way, when that is switched on.
    private func applyEventFocus() {
        let now = Date()
        let busy = NotchPreferences.shared.data.focusDuringEvents && todayEvents.contains { !$0.isAllDay && $0.start <= now && $0.end > now }
        if busy != FocusBridge.shared.reasons.contains(.event) { FocusBridge.shared.setFocus(busy, reason: .event) }
    }
}
