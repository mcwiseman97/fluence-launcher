import AppKit
import AVFoundation
import Observation

/// The Daily Report: a morning briefing (the weather, the day's events, what is due) or, later in the day, a recap
/// (what happened, what got finished, what carries over). It is built on this Mac from the same calendar, Reminders
/// and weather data the rest of the notch shows; no text is sent to any model or service.
struct DailyReport: Equatable {
    enum Period: String { case morning, evening }

    var period: Period
    /// The start of the day it describes.
    var day: Date
    var headline: String
    /// What is read aloud: a few plain sentences.
    var spoken: String
    var weather: WeatherReport?
    /// Today's events, all-day first, then by start.
    var events: [CalendarEvent]
    var tomorrowEvents: [CalendarEvent]
    /// Open reminders that are overdue, soonest first.
    var overdue: [ReminderItem]
    /// Open reminders due later today, soonest first.
    var dueToday: [ReminderItem]
    var completedToday: [ReminderItem]
    var focusSessions: Int

    /// What is still open and moves to another day.
    var openItems: [ReminderItem] { overdue + dueToday }
    /// Timed events that have ended, as of the moment the report was built.
    var pastEvents: [CalendarEvent]
}

@MainActor
@Observable
final class DailyReportService: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = DailyReportService()
    private static let spokenKey = "notchDailyReportSpoken"

    private(set) var speakingWithSystemVoice = false

    /// The report for the current day and period. It is rebuilt only when something it is made from has changed, and
    /// nothing here runs on a timer: the page asks when it opens and when the data under it changes.
    @ObservationIgnored private var cached: (key: String, report: DailyReport)?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    private var services: NotchServices { NotchController.shared.services }

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: Period

    /// Morning until the switch time (4 PM unless changed in Settings), evening after it.
    func period(at date: Date = Date()) -> DailyReport.Period {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0) < NotchPreferences.shared.data.reportEveningMinutes ? .morning : .evening
    }

    // MARK: Building

    func report(now: Date = Date()) -> DailyReport {
        let built = build(now: now)
        let key = "\(Int(built.day.timeIntervalSince1970))-\(built.period.rawValue)"
        if let cached, cached.key == key, cached.report == built { return cached.report }
        cached = (key, built)
        return built
    }

    private func build(now: Date) -> DailyReport {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let afterTomorrow = calendar.date(byAdding: .day, value: 1, to: tomorrow) ?? tomorrow.addingTimeInterval(86_400)
        let period = period(at: now)

        // The hub keeps today and the next two days fresh and refreshes them when the calendar changes.
        let upcoming = services.calendar.notchAccess == .granted ? NotchServicesHub.shared.todayEvents : []
        let events = Self.ordered(upcoming.filter { $0.start < tomorrow && $0.end > today })
        let tomorrowEvents = Self.ordered(upcoming.filter { $0.start < afterTomorrow && $0.end > tomorrow })

        var overdue: [ReminderItem] = [], dueToday: [ReminderItem] = [], completed: [ReminderItem] = []
        if services.reminders.notchAccess == .granted {
            for item in services.reminders.notchItems {
                guard let due = item.due else { continue }
                if item.isOverdue { overdue.append(item) } else if calendar.isDate(due, inSameDayAs: now) { dueToday.append(item) }
            }
            completed = services.reminders.notchRecentlyDone.filter { ($0.completedAt ?? .distantPast) >= today }
        }
        let byDue: (ReminderItem, ReminderItem) -> Bool = { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
        overdue.sort(by: byDue)
        dueToday.sort(by: byDue)

        let weather = WeatherService.shared.hasPlace ? WeatherService.shared.report : nil
        var report = DailyReport(period: period, day: today, headline: "", spoken: "", weather: weather, events: events,
                                 tomorrowEvents: tomorrowEvents, overdue: overdue, dueToday: dueToday, completedToday: completed,
                                 focusSessions: PomodoroEngine.shared.todayFocusCount,
                                 pastEvents: events.filter { !$0.isAllDay && $0.end <= now })
        let words = Self.words(for: report, now: now)
        report.headline = words.headline
        report.spoken = words.spoken
        return report
    }

    private static func ordered(_ events: [CalendarEvent]) -> [CalendarEvent] {
        events.sorted { a, b in
            if a.isAllDay != b.isAllDay { return a.isAllDay }
            return (a.start, a.title) < (b.start, b.title)
        }
    }

    // MARK: Wording

    static func greeting(for period: DailyReport.Period, at date: Date = Date()) -> String {
        switch period {
        case .morning: String(localized: "Good morning")
        case .evening: Calendar.current.component(.hour, from: date) >= 21 ? String(localized: "Good night") : String(localized: "Good evening")
        }
    }

    /// A one-line summary and the sentences read aloud, both from the data alone.
    private static func words(for report: DailyReport, now: Date) -> (headline: String, spoken: String) {
        let timed = report.events.filter { !$0.isAllDay }
        let weatherLine = weatherSentence(report)
        var spoken: [String] = [greeting(for: report.period, at: now) + "."]
        let headline: String
        switch report.period {
        case .morning:
            var parts: [String] = []
            if report.events.isEmpty {
                parts.append(String(localized: "Nothing on your calendar"))
            } else if let first = timed.first {
                parts.append(String(localized: "\(count(report.events.count, "event", "events")), the first at \(NotchFormat.time(first.start))"))
            } else {
                parts.append(count(report.events.count, "event", "events"))
            }
            let due = report.openItems.count
            if due == 0 {
                parts.append(String(localized: "nothing due"))
            } else if report.overdue.isEmpty {
                parts.append(String(localized: "\(count(due, "reminder", "reminders")) due"))
            } else {
                parts.append(String(localized: "\(count(due, "reminder", "reminders")) to do, \(report.overdue.count) overdue"))
            }
            headline = parts.joined(separator: " · ")
            spoken.append(report.events.isEmpty ? String(localized: "Your calendar is clear today.")
                          : String(localized: "You have \(count(report.events.count, "event", "events")) today."))
            if let first = timed.first(where: { $0.end > now }) { spoken.append(String(localized: "Next is \(first.title) at \(NotchFormat.time(first.start)).")) }
            spoken.append(due == 0 ? String(localized: "No reminders are due.")
                          : String(localized: "\(count(due, "reminder is", "reminders are")) due\(report.overdue.isEmpty ? "" : ", \(report.overdue.count) of them overdue")."))
            if let weatherLine { spoken.append(weatherLine) }
        case .evening:
            let done = report.completedToday.count, open = report.openItems.count
            var parts: [String] = []
            parts.append(done == 0 ? String(localized: "No reminders finished") : String(localized: "\(count(done, "reminder", "reminders")) finished"))
            parts.append(open == 0 ? String(localized: "nothing carries over") : String(localized: "\(open) carry over"))
            if !report.pastEvents.isEmpty { parts.append(count(report.pastEvents.count, "event", "events")) }
            headline = parts.joined(separator: " · ")
            spoken.append(done == 0 ? String(localized: "You haven't finished any reminders today.")
                          : String(localized: "You finished \(count(done, "reminder", "reminders")) today."))
            if !report.pastEvents.isEmpty { spoken.append(String(localized: "You had \(count(report.pastEvents.count, "event", "events")).")) }
            spoken.append(open == 0 ? String(localized: "Nothing is left open.")
                          : String(localized: "\(count(open, "item is", "items are")) still open and carry over."))
            if let first = report.tomorrowEvents.first(where: { !$0.isAllDay }) {
                spoken.append(String(localized: "Tomorrow starts with \(first.title) at \(NotchFormat.time(first.start))."))
            }
            if let weatherLine { spoken.append(weatherLine) }
        }
        return (headline, spoken.joined(separator: " "))
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String {
        n == 1 ? "1 \(one)" : "\(n) \(many)"
    }

    /// The weather in a sentence: now and the day's range in the morning, tomorrow's in the evening.
    private static func weatherSentence(_ report: DailyReport) -> String? {
        guard let weather = report.weather else { return nil }
        let service = WeatherService.shared
        let calendar = weather.placeCalendar
        switch report.period {
        case .morning:
            guard let day = weather.days.first(where: { calendar.isDateInToday($0.date) }) ?? weather.days.first else { return nil }
            var sentence = String(localized: "It's \(service.temperature(weather.temperature)) and \(weather.condition.title.lowercased()), with a high of \(service.temperature(day.high)) and a low of \(service.temperature(day.low)).")
            if let wet = weather.upcomingHours.first(where: { $0.precipitationChance >= 50 }) {
                sentence += " " + String(localized: "Rain is likely around \(wet.time.formatted(.dateTime.hour())).")
            }
            return sentence
        case .evening:
            guard let day = weather.days.first(where: { calendar.isDateInTomorrow($0.date) }) else { return nil }
            return String(localized: "Tomorrow: \(SkyCondition(code: day.code).title.lowercased()), \(service.temperature(day.high)) over \(service.temperature(day.low)).")
        }
    }

    // MARK: Reading aloud

    var isSpeaking: Bool { speakingWithSystemVoice || JarvisAgent.shared.state == .speaking }

    /// Reads the summary aloud. With Jarvis's local voice installed it uses Jarvis; otherwise the Mac's own voice. The
    /// online voices Jarvis can fall back to are not used, so nothing in the report leaves this Mac.
    func speak(_ report: DailyReport) {
        stopSpeaking()
        if JarvisVoice.kokoroInstalled {
            Task { _ = await JarvisAgent.shared.readAloud(report.spoken) }
        } else {
            let utterance = AVSpeechUtterance(string: report.spoken)
            utterance.rate = 0.5
            utterance.voice = JarvisVoice.systemVoice()
            speakingWithSystemVoice = true
            synthesizer.speak(utterance)
        }
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        speakingWithSystemVoice = false
        if JarvisAgent.shared.state == .speaking { JarvisAgent.shared.stop() }
    }

    /// Called when the page opens: with "Read aloud when opened" on, reads each morning's and evening's report once.
    func pageOpened(_ report: DailyReport) {
        guard NotchPreferences.shared.data.reportReadAloud else { return }
        let key = "\(Int(report.day.timeIntervalSince1970))-\(report.period.rawValue)"
        guard UserDefaults.standard.string(forKey: Self.spokenKey) != key else { return }
        UserDefaults.standard.set(key, forKey: Self.spokenKey)
        speak(report)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { DailyReportService.shared.speakingWithSystemVoice = false }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { DailyReportService.shared.speakingWithSystemVoice = false }
    }
}
