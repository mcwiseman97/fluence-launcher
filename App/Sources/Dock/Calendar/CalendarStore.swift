import AppKit
import EventKit
import Observation

struct CalendarEvent: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarTitle: String
    var colorHex: String?
    var location: String?
    var notes: String?
    var url: URL?
    /// A Zoom, Meet, Teams or Webex address found in the location, notes or URL.
    var joinURL: URL?

    var timeText: String {
        if isAllDay { return "All day" }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: start) + " – " + formatter.string(from: end)
    }
}

/// Events from the Calendar app (iCloud, Google and anything else added to it), read through EventKit.
struct CalendarInfo: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var account: String
    var colorHex: String?
}

@MainActor
@Observable
final class CalendarStore {
    static let hiddenKey = "calendarWidgetHidden"

    static let shared = CalendarStore()

    enum Access { case unknown, granted, denied }

    private let store = EKEventStore()
    private(set) var access: Access
    /// Events keyed by the start of their day, for the month on screen plus a week either side.
    private(set) var byDay: [Date: [CalendarEvent]] = [:]
    private(set) var upcoming: [CalendarEvent] = []
    /// Every calendar on this Mac, and the ones switched off for the widget.
    private(set) var calendars: [CalendarInfo] = []
    private(set) var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: CalendarStore.hiddenKey) ?? [])
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var loadedMonth: Date?
    @ObservationIgnored private let fake = CommandLine.arguments.contains("--calendar-fake")
    @ObservationIgnored private let calendar = Calendar.current

    init() {
        access = Self.current()
        if fake { access = .granted }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { CalendarStore.shared.reload() }
        }
    }

    private static func current() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    @discardableResult
    func ensureAccess() async -> Bool {
        if fake { return true }
        if access == .granted { return true }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            // The system's permission question only appears for an app that is in front.
            NSApp.activate(ignoringOtherApps: true)
            _ = try? await store.requestFullAccessToEvents()
        }
        access = Self.current()
        if access == .granted { reload() }
        return access == .granted
    }

    func isShown(_ id: String) -> Bool { !hidden.contains(id) }

    func setShown(_ id: String, _ shown: Bool) {
        if shown { hidden.remove(id) } else { hidden.insert(id) }
        UserDefaults.standard.set(Array(hidden), forKey: Self.hiddenKey)
        reload()
    }

    private func refreshCalendars() {
        if fake {
            calendars = [CalendarInfo(id: "w", title: "Work", account: "iCloud", colorHex: "#FF9500"),
                         CalendarInfo(id: "p", title: "Personal", account: "iCloud", colorHex: "#34C759"),
                         CalendarInfo(id: "f", title: "Family", account: "iCloud", colorHex: "#FF2D55"),
                         CalendarInfo(id: "h", title: "US Holidays", account: "Other", colorHex: "#A2845E")]
            return
        }
        calendars = store.calendars(for: .event).map { c in
            var hex: String?
            if let cg = c.cgColor, let converted = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
               let comps = converted.components, comps.count >= 3 {
                hex = String(format: "#%02X%02X%02X", Int(comps[0] * 255), Int(comps[1] * 255), Int(comps[2] * 255))
            }
            return CalendarInfo(id: c.calendarIdentifier, title: c.title, account: c.source?.title ?? "Other", colorHex: hex)
        }.sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    /// The calendars to read: every one that isn't switched off, or nil when none is.
    private var shownCalendars: [EKCalendar]? {
        guard !hidden.isEmpty else { return nil }
        return store.calendars(for: .event).filter { !hidden.contains($0.calendarIdentifier) }
    }

    func events(on day: Date) -> [CalendarEvent] {
        byDay[calendar.startOfDay(for: day)] ?? []
    }

    /// Loads the month containing `date` (and a week either side), and what is coming up in the next two days.
    func load(month date: Date) {
        loadedMonth = date
        guard access == .granted else { return }
        refreshCalendars()
        if fake { loadFake(month: date); return }
        guard let interval = calendar.dateInterval(of: .month, for: date),
              let start = calendar.date(byAdding: .day, value: -7, to: interval.start),
              let end = calendar.date(byAdding: .day, value: 7, to: interval.end) else { return }
        // With every calendar hidden nothing is read at all.
        if let shown = shownCalendars, shown.isEmpty { byDay = [:]; upcoming = []; return }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: shownCalendars)
        var grouped: [Date: [CalendarEvent]] = [:]
        for event in store.events(matching: predicate) {
            let item = Self.snapshot(event)
            // A multi-day event shows on every day it covers.
            var day = calendar.startOfDay(for: item.start)
            let last = calendar.startOfDay(for: item.isAllDay ? item.end.addingTimeInterval(-1) : item.end.addingTimeInterval(-1))
            var guardCount = 0
            while day <= max(last, calendar.startOfDay(for: item.start)), guardCount < 40 {
                grouped[day, default: []].append(item)
                day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
                guardCount += 1
            }
        }
        for key in grouped.keys { grouped[key]?.sort { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) } }
        byDay = grouped
        updateUpcoming()
    }

    func reload() { load(month: loadedMonth ?? Date()) }

    /// The next events from now, soonest first, for the tile and the launcher.
    private func updateUpcoming() {
        guard access == .granted else { upcoming = []; return }
        let now = Date()
        if fake {
            upcoming = byDay.values.flatMap { $0 }.filter { !$0.isAllDay && $0.end > now }.sorted { $0.start < $1.start }
            return
        }
        let end = calendar.date(byAdding: .day, value: 2, to: now) ?? now.addingTimeInterval(172_800)
        if let shown = shownCalendars, shown.isEmpty { upcoming = []; return }
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: shownCalendars)
        upcoming = store.events(matching: predicate)
            .map(Self.snapshot)
            .filter { !$0.isAllDay && $0.end > now }
            .sorted { $0.start < $1.start }
    }

    func refreshUpcoming() {
        if access == .granted, byDay.isEmpty, loadedMonth == nil { load(month: Date()) } else { updateUpcoming() }
    }

    /// Every event overlapping `start…end` in the calendars that are switched on, soonest first. Used by the notch,
    /// which looks further ahead than the month on screen.
    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        guard access == .granted, end > start else { return [] }
        if fake {
            if byDay.isEmpty { loadFake(month: Date()) }
            return byDay.values.flatMap { $0 }.filter { $0.end > start && $0.start < end }.sorted { $0.start < $1.start }
        }
        if let shown = shownCalendars, shown.isEmpty { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: shownCalendars)
        return store.events(matching: predicate).map(Self.snapshot).sorted { $0.start < $1.start }
    }

    private static let joinPattern = try? NSRegularExpression(
        pattern: #"https?://[^\s<>"']*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|around\.co|gotomeet|facetime\.apple\.com)[^\s<>"']*"#,
        options: .caseInsensitive)

    private static func joinURL(in texts: [String?]) -> URL? {
        for text in texts.compactMap({ $0 }) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            if let match = joinPattern?.firstMatch(in: text, range: range) {
                return URL(string: (text as NSString).substring(with: match.range))
            }
        }
        return nil
    }

    private static func snapshot(_ e: EKEvent) -> CalendarEvent {
        var hex: String?
        if let cg = e.calendar?.cgColor, let converted = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
           let c = converted.components, c.count >= 3 {
            hex = String(format: "#%02X%02X%02X", Int(c[0] * 255), Int(c[1] * 255), Int(c[2] * 255))
        }
        return CalendarEvent(
            id: (e.eventIdentifier ?? UUID().uuidString) + "@\(e.startDate.timeIntervalSince1970)",
            title: e.title ?? "Untitled", start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
            calendarTitle: e.calendar?.title ?? "", colorHex: hex,
            location: e.location, notes: e.notes, url: e.url,
            joinURL: joinURL(in: [e.url?.absoluteString, e.location, e.notes])
        )
    }

    private func loadFake(month date: Date) {
        let today = calendar.startOfDay(for: Date())
        func at(_ day: Int, _ hour: Int, _ minutes: Int = 0, length: Int = 60, title: String, color: String, location: String? = nil,
                join: String? = nil, allDay: Bool = false, calendarTitle: String = "Work") -> CalendarEvent {
            let base = calendar.date(byAdding: .day, value: day, to: today) ?? today
            let start = allDay ? base : (calendar.date(bySettingHour: hour, minute: minutes, second: 0, of: base) ?? base)
            return CalendarEvent(id: "f\(day)\(hour)\(title)", title: title, start: start,
                                 end: allDay ? start.addingTimeInterval(86_400) : start.addingTimeInterval(Double(length) * 60),
                                 isAllDay: allDay, calendarTitle: calendarTitle, colorHex: color, location: location, notes: nil, url: nil,
                                 joinURL: join.flatMap(URL.init(string:)))
        }
        let items = [
            at(0, 9, title: "Standup", color: "#FF9500", join: "https://meet.google.com/abc-defg-hij"),
            at(0, 13, 30, length: 45, title: "Design review", color: "#FF9500", location: "Room 4B"),
            at(0, 17, title: "Gym", color: "#34C759", calendarTitle: "Personal"),
            at(0, 0, title: "Mom's birthday", color: "#FF2D55", allDay: true, calendarTitle: "Family"),
            at(1, 10, length: 30, title: "1:1 with Sam", color: "#FF9500", join: "https://zoom.us/j/123456789"),
            at(1, 19, title: "Dinner with Alex", color: "#34C759", location: "Nopa", calendarTitle: "Personal"),
            at(3, 11, length: 90, title: "Planning", color: "#007AFF", calendarTitle: "Team"),
            at(5, 15, title: "Dentist", color: "#34C759", location: "Main St", calendarTitle: "Personal"),
            at(8, 9, title: "Quarterly review", color: "#FF9500"),
        ]
        var grouped: [Date: [CalendarEvent]] = [:]
        let hiddenTitles = Set(calendars.filter { hidden.contains($0.id) }.map(\.title))
        for item in items where !hiddenTitles.contains(item.calendarTitle) {
            grouped[calendar.startOfDay(for: item.start), default: []].append(item)
        }
        byDay = grouped
        updateUpcoming()
    }
}
