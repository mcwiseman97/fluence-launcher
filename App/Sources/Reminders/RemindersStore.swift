import AppKit
import EventKit
import Observation

/// A reminder as the launcher shows it: a plain copy, so views never hold EventKit objects.
struct ReminderItem: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var notes: String
    var due: Date?
    /// False for a reminder due on a day with no time.
    var dueHasTime: Bool
    /// EventKit's scale: 0 none, 1 high, 5 medium, 9 low.
    var priority: Int
    var listID: String
    var listTitle: String
    var listColor: String?
    var url: URL?
    var isCompleted: Bool
    var repeatSummary: String?
    var alerts: [String]
    /// When it was finished; nil for an open reminder.
    var completedAt: Date? = nil

    var priorityLabel: String? {
        switch priority {
        case 1...4: "High"
        case 5: "Medium"
        case 6...9: "Low"
        default: nil
        }
    }

    /// Overdue, or due within the next 24 hours.
    var isDueSoon: Bool {
        guard let due, !isCompleted else { return false }
        let horizon = Date().addingTimeInterval(24 * 3600)
        let end = dueHasTime ? due : (Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: due)) ?? due)
        return end <= horizon || due <= horizon
    }

    /// A few words for a badge: "Overdue", "in 25 min", "in 3 h", "Today".
    var dueBadge: String {
        guard let due else { return "" }
        if isOverdue { return "Overdue" }
        guard dueHasTime else { return Calendar.current.isDateInToday(due) ? "Today" : "Tomorrow" }
        let minutes = Int((due.timeIntervalSinceNow / 60).rounded(.up))
        if minutes <= 1 { return "Now" }
        if minutes < 60 { return "in \(minutes) min" }
        let hours = Int((Double(minutes) / 60).rounded())
        return "in \(hours) h"
    }

    var isOverdue: Bool {
        guard let due, !isCompleted else { return false }
        return dueHasTime ? due < Date() : Calendar.current.startOfDay(for: due) < Calendar.current.startOfDay(for: Date())
    }

    /// "Today 3:00 PM", "Tomorrow", "Mon, Oct 14 9:00 AM".
    var dueText: String? {
        guard let due else { return nil }
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(due) { day = "Today" }
        else if calendar.isDateInTomorrow(due) { day = "Tomorrow" }
        else if calendar.isDateInYesterday(due) { day = "Yesterday" }
        else {
            let formatter = DateFormatter()
            let sameYear = calendar.isDate(due, equalTo: Date(), toGranularity: .year)
            formatter.dateFormat = sameYear ? "EEE, MMM d" : "EEE, MMM d, yyyy"
            day = formatter.string(from: due)
        }
        guard dueHasTime else { return day }
        let time = DateFormatter()
        time.timeStyle = .short
        time.dateStyle = .none
        return day + " " + time.string(from: due)
    }

    /// One line of the details a row shows: when, how important, which list.
    var summary: String {
        var parts: [String] = []
        if let dueText { parts.append((isOverdue ? "Overdue · " : "") + dueText) }
        if let priorityLabel { parts.append(priorityLabel + " priority") }
        if let repeatSummary { parts.append(repeatSummary) }
        parts.append(listTitle)
        return parts.joined(separator: " · ")
    }
}

struct ReminderList: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var color: String?
    var allowsModifications: Bool
}

/// The fields of Apple's reminder form that EventKit lets other apps set.
struct ReminderDraft: Equatable {
    enum Repeat: String, CaseIterable, Identifiable {
        case never = "Never", daily = "Every day", weekdays = "Every weekday", weekly = "Every week", biweekly = "Every 2 weeks"
        case monthly = "Every month", yearly = "Every year"
        var id: String { rawValue }
    }
    enum Alert: String, CaseIterable, Identifiable {
        case none = "None", atTime = "At time of reminder", fiveMinutes = "5 minutes before", fifteenMinutes = "15 minutes before"
        case thirtyMinutes = "30 minutes before", oneHour = "1 hour before", oneDay = "1 day before", twoDays = "2 days before"
        var id: String { rawValue }
        var seconds: TimeInterval {
            switch self {
            case .none, .atTime: 0
            case .fiveMinutes: 300
            case .fifteenMinutes: 900
            case .thirtyMinutes: 1800
            case .oneHour: 3600
            case .oneDay: 86_400
            case .twoDays: 172_800
            }
        }
    }

    var title = ""
    var notes = ""
    var urlText = ""
    var listID = ""
    var hasDate = false
    var hasTime = false
    var date = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    var priority = 0
    var repeatRule = Repeat.never
    var alert = Alert.none
}

@MainActor
@Observable
final class RemindersStore {
    static let shared = RemindersStore()

    enum Access { case unknown, granted, denied }

    private let store = EKEventStore()
    private(set) var access: Access
    private(set) var incomplete: [ReminderItem] = []
    private(set) var lists: [ReminderList] = []
    /// Reminders finished in the last week, newest first. The notch board's Done column shows these.
    private(set) var recentlyCompleted: [ReminderItem] = []
    private(set) var loaded = false
    @ObservationIgnored private var refreshing = false
    /// Set when a change arrives while a fetch is running, so that fetch is followed by another instead of the change being lost.
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Test runs: `--reminders-fake` fills the store with sample reminders and never touches EventKit.
    @ObservationIgnored private let fake = CommandLine.arguments.contains("--reminders-fake")

    init() {
        access = Self.currentAccess()
        if fake {
            access = .granted
            lists = [ReminderList(id: "work", title: "Work", color: "#FF9500", allowsModifications: true),
                     ReminderList(id: "home", title: "Home", color: "#34C759", allowsModifications: true),
                     ReminderList(id: "groceries", title: "Groceries", color: "#007AFF", allowsModifications: true),
                     ReminderList(id: "board-backlog", title: "Board · Website · Backlog", color: "#8E8E93", allowsModifications: true),
                     ReminderList(id: "board-doing", title: "Board · Website · Doing", color: "#FF9F0A", allowsModifications: true)]
            let now = Date()
            func item(_ id: String, _ title: String, _ list: Int, due: TimeInterval?, time: Bool = true, priority: Int = 0, notes: String = "", url: String? = nil, repeats: String? = nil) -> ReminderItem {
                ReminderItem(id: id, title: title, notes: notes, due: due.map { now.addingTimeInterval($0) }, dueHasTime: time, priority: priority,
                             listID: lists[list].id, listTitle: lists[list].title, listColor: lists[list].color, url: url.flatMap(URL.init(string:)),
                             isCompleted: false, repeatSummary: repeats, alerts: due == nil ? [] : ["15 minutes before"])
            }
            incomplete = [
                item("f1", "Send the quarterly report", 0, due: -3600 * 2, priority: 1, notes: "Include the revenue chart.\nDraft: https://example.com/report\nCheck with Sam first."),
                item("f2", "Call the dentist", 1, due: 3600 * 3, priority: 5, url: "https://example.com/dentist"),
                item("f3", "Pick up dry cleaning", 1, due: 3600 * 20, repeats: "Every week"),
                item("f4", "Buy milk and eggs", 2, due: 3600 * 30),
                item("f5", "Plan the offsite", 0, due: 86_400 * 6, time: false, priority: 9, notes: "Venue shortlist in Notes."),
                item("f6", "Renew passport", 1, due: nil),
                item("b1", "Pick a type scale", 3, due: 86_400 * 2, time: false),
                item("b2", "Audit old landing pages", 3, due: nil, priority: 9),
                item("b3", "Build the pricing page", 4, due: 3600 * 26, priority: 5),
                item("b4", "Write hero copy", 4, due: 3600 * 4),
            ]
            var shipped = item("b5", "Choose the CMS", 4, due: nil)
            shipped.isCompleted = true
            shipped.completedAt = now.addingTimeInterval(-1800)
            recentlyCompleted = [shipped]
            if let index = CommandLine.arguments.firstIndex(of: "--reminders-fake-count"), CommandLine.arguments.indices.contains(index + 1),
               let extra = Int(CommandLine.arguments[index + 1]) {
                for n in 0..<extra {
                    incomplete.append(item("x\(n)", "Sample reminder number \(n) with a fairly long title to measure layout", n % 3,
                                           due: n % 4 == 0 ? nil : Double(n) * 3600, notes: "Some notes for \(n)"))
                }
            }
            loaded = true
        }

        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in
            MainActor.assumeIsolated { Task { await RemindersStore.shared.refresh() } }
        }
    }

    private static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .unknown
        default: .denied
        }
    }

    /// Asks macOS for permission the first time; afterwards just reports it.
    @discardableResult
    func ensureAccess() async -> Bool {
        if access == .granted { return true }
        if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
            NSApp.activate(ignoringOtherApps: true)
            _ = try? await store.requestFullAccessToReminders()
        }
        access = Self.currentAccess()
        if access == .granted { await refresh() }
        return access == .granted
    }

    // MARK: Reading

    /// Reminders due within the next 24 hours, plus anything overdue, soonest first.
    var upcoming: [ReminderItem] {
        incomplete
            .filter(\.isDueSoon)
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    func item(id: String) -> ReminderItem? { incomplete.first { $0.id == id } }

    /// Reloads the lists and every incomplete reminder.
    func refresh() async {
        if fake { return }
        if CommandLine.arguments.contains("--reminders-log") {
            let line = "refresh \(Date().timeIntervalSince1970)\n"
            // Per-user temp folder, not a predictable shared /tmp path another process could pre-create as a symlink.
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("rem.log")
            if let handle = try? FileHandle(forWritingTo: log) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
            else { try? line.write(to: log, atomically: true, encoding: .utf8) }
        }
        access = Self.currentAccess()
        guard access == .granted else { return }
        // A fetch already in flight may have started before this change was committed, so ask it to run once more.
        if refreshing { refreshQueued = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshQueued = false
            let calendars = store.calendars(for: .reminder)
            lists = calendars.map {
                ReminderList(id: $0.calendarIdentifier, title: $0.title, color: Self.hex($0.cgColor), allowsModifications: $0.allowsContentModifications)
            }
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
            let items: [ReminderItem] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { reminders in
                    let mapped = (reminders ?? []).map(Self.snapshot)
                    continuation.resume(returning: mapped)
                }
            }
            incomplete = items
            let since = Calendar.current.date(byAdding: .day, value: -7, to: Date())
            let donePredicate = store.predicateForCompletedReminders(withCompletionDateStarting: since, ending: nil, calendars: calendars)
            recentlyCompleted = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: donePredicate) { reminders in
                    continuation.resume(returning: Self.newestFirst(reminders ?? []))
                }
            }
            loaded = true
        } while refreshQueued
    }

    /// Runs on EventKit's queue, so it must not inherit the store's main-actor isolation.
    nonisolated private static func newestFirst(_ reminders: [EKReminder]) -> [ReminderItem] {
        reminders.sorted(by: completedLater).map(snapshot)
    }

    nonisolated private static func completedLater(_ a: EKReminder, _ b: EKReminder) -> Bool {
        (a.completionDate ?? .distantPast) > (b.completionDate ?? .distantPast)
    }

    nonisolated private static func hex(_ color: CGColor?) -> String? {
        guard let color, let converted = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 3 else { return nil }
        return String(format: "#%02X%02X%02X", Int(c[0] * 255), Int(c[1] * 255), Int(c[2] * 255))
    }

    nonisolated private static func snapshot(_ r: EKReminder) -> ReminderItem {
        var due: Date?
        var hasTime = false
        if let components = r.dueDateComponents {
            var calendar = Calendar.current
            if let zone = components.timeZone { calendar.timeZone = zone }
            due = calendar.date(from: components)
            hasTime = components.hour != nil
        }
        return ReminderItem(
            id: r.calendarItemIdentifier,
            title: r.title ?? "Untitled",
            notes: r.notes ?? "",
            due: due, dueHasTime: hasTime,
            priority: r.priority,
            listID: r.calendar?.calendarIdentifier ?? "",
            listTitle: r.calendar?.title ?? "Reminders",
            listColor: hex(r.calendar?.cgColor),
            url: r.url,
            isCompleted: r.isCompleted,
            repeatSummary: r.recurrenceRules?.first.map(Self.describe),
            alerts: (r.alarms ?? []).compactMap(Self.describe),
            completedAt: r.completionDate
        )
    }

    nonisolated private static func describe(_ rule: EKRecurrenceRule) -> String {
        let unit: String
        switch rule.frequency {
        case .daily: unit = rule.interval == 1 ? "Every day" : "Every \(rule.interval) days"
        case .weekly: unit = rule.interval == 1 ? "Every week" : "Every \(rule.interval) weeks"
        case .monthly: unit = rule.interval == 1 ? "Every month" : "Every \(rule.interval) months"
        case .yearly: unit = rule.interval == 1 ? "Every year" : "Every \(rule.interval) years"
        @unknown default: unit = "Repeats"
        }
        return unit
    }

    nonisolated private static func describe(_ alarm: EKAlarm) -> String? {
        if let date = alarm.absoluteDate {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        let offset = -alarm.relativeOffset
        if offset == 0 { return "At time of reminder" }
        let minutes = Int(offset / 60)
        if minutes < 60 { return "\(minutes) minutes before" }
        if minutes < 1440 { return "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s") before" }
        return "\(minutes / 1440) day\(minutes / 1440 == 1 ? "" : "s") before"
    }

    // MARK: Changing

    func setCompleted(_ id: String, _ done: Bool) async {
        if fake { _ = await move(id, toListID: nil, completed: done); return }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        reminder.isCompleted = done
        try? store.save(reminder, commit: true)
        await refresh()
    }

    /// Puts a reminder in another list and/or finishes or reopens it, in one save. `listID` nil keeps its list.
    /// Returns a message when it could not be saved.
    func move(_ id: String, toListID listID: String?, completed: Bool) async -> String? {
        if fake {
            let all = incomplete + recentlyCompleted
            guard var item = all.first(where: { $0.id == id }) else { return "That reminder is gone." }
            if let listID, let list = lists.first(where: { $0.id == listID }) { item.listID = list.id; item.listTitle = list.title; item.listColor = list.color }
            item.isCompleted = completed
            incomplete.removeAll { $0.id == id }
            recentlyCompleted.removeAll { $0.id == id }
            if completed { recentlyCompleted.insert(item, at: 0) } else { incomplete.append(item) }
            return nil
        }
        guard await ensureAccess() else { return "Fluence needs access to Reminders." }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return "That reminder is gone." }
        if let listID {
            guard let calendar = store.calendar(withIdentifier: listID) else { return "That column's list is gone." }
            guard calendar.allowsContentModifications else { return "That list can't be changed." }
            reminder.calendar = calendar
        }
        reminder.isCompleted = completed
        do { try store.save(reminder, commit: true) } catch { return "Couldn't move: " + error.localizedDescription }
        await refresh()
        return nil
    }

    /// Creates empty Reminders lists with these titles, next to the ones in the default account.
    func createLists(_ titles: [String], colors: [String?]) async -> String? {
        if fake {
            for (index, title) in titles.enumerated() {
                lists.append(ReminderList(id: UUID().uuidString, title: title, color: colors[index], allowsModifications: true))
            }
            return nil
        }
        guard await ensureAccess() else { return "Fluence needs access to Reminders." }
        guard let source = store.defaultCalendarForNewReminders()?.source else { return "Reminders has no account to put the lists in." }
        for (index, title) in titles.enumerated() {
            guard !lists.contains(where: { $0.title == title }) else { continue }
            let calendar = EKCalendar(for: .reminder, eventStore: store)
            calendar.title = title
            calendar.source = source
            if let hex = colors[index], let value = UInt32(hex.dropFirst(), radix: 16) {
                calendar.cgColor = CGColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                                           blue: CGFloat(value & 255) / 255, alpha: 1)
            }
            do { try store.saveCalendar(calendar, commit: true) } catch { return "Couldn't create the list: " + error.localizedDescription }
        }
        await refresh()
        return nil
    }

    func delete(_ id: String) async {
        if fake { incomplete.removeAll { $0.id == id }; return }
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        try? store.remove(reminder, commit: true)
        await refresh()
    }

    /// The editable fields of an existing reminder.
    func draft(for id: String) -> ReminderDraft? {
        guard let item = incomplete.first(where: { $0.id == id }) else { return nil }
        var draft = ReminderDraft()
        draft.title = item.title
        draft.notes = item.notes
        draft.urlText = item.url?.absoluteString ?? ""
        draft.listID = item.listID
        draft.priority = item.priority
        if let due = item.due { draft.hasDate = true; draft.hasTime = item.dueHasTime; draft.date = due }
        if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder {
            if let rule = reminder.recurrenceRules?.first {
                switch (rule.frequency, rule.interval) {
                case (.daily, _): draft.repeatRule = .daily
                case (.weekly, 1): draft.repeatRule = rule.daysOfTheWeek?.count == 5 ? .weekdays : .weekly
                case (.weekly, 2): draft.repeatRule = .biweekly
                case (.monthly, _): draft.repeatRule = .monthly
                case (.yearly, _): draft.repeatRule = .yearly
                default: break
                }
            }
            if let alarm = reminder.alarms?.first {
                let offset = -alarm.relativeOffset
                draft.alert = ReminderDraft.Alert.allCases.first { $0 != .none && abs($0.seconds - offset) < 1 } ?? (alarm.absoluteDate == nil ? .atTime : .none)
            }
        }
        return draft
    }

    var defaultListID: String {
        store.defaultCalendarForNewReminders()?.calendarIdentifier ?? lists.first?.id ?? ""
    }

    /// Creates a reminder, or updates `editing`. Returns an error message when it could not be saved.
    func save(_ draft: ReminderDraft, editing id: String? = nil) async -> String? {
        if fake {
            let list = lists.first { $0.id == draft.listID } ?? lists[0]
            let item = ReminderItem(id: id ?? UUID().uuidString, title: draft.title, notes: draft.notes, due: draft.hasDate ? draft.date : nil,
                                    dueHasTime: draft.hasTime, priority: draft.priority, listID: list.id, listTitle: list.title,
                                    listColor: list.color, url: URL(string: draft.urlText), isCompleted: false,
                                    repeatSummary: draft.repeatRule == .never ? nil : draft.repeatRule.rawValue, alerts: [])
            if let id, let index = incomplete.firstIndex(where: { $0.id == id }) { incomplete[index] = item } else { incomplete.append(item) }
            return nil
        }
        guard await ensureAccess() else { return "Fluence needs access to Reminders." }
        let reminder: EKReminder
        if let id, let existing = store.calendarItem(withIdentifier: id) as? EKReminder { reminder = existing }
        else { reminder = EKReminder(eventStore: store) }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "Give the reminder a title." }
        reminder.title = title
        reminder.notes = draft.notes.isEmpty ? nil : draft.notes
        let urlText = draft.urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        if urlText.isEmpty { reminder.url = nil }
        else if let url = URL(string: urlText.contains("://") ? urlText : "https://" + urlText) { reminder.url = url }
        else { return "That link doesn't look right." }
        if let calendar = store.calendar(withIdentifier: draft.listID) ?? store.defaultCalendarForNewReminders() { reminder.calendar = calendar }
        reminder.priority = draft.priority

        // Due date.
        if draft.hasDate {
            let units: Set<Calendar.Component> = draft.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            var components = Calendar.current.dateComponents(units, from: draft.date)
            components.timeZone = draft.hasTime ? nil : nil
            reminder.dueDateComponents = components
        } else {
            reminder.dueDateComponents = nil
        }

        // Repeat.
        reminder.recurrenceRules?.forEach { reminder.removeRecurrenceRule($0) }
        if draft.hasDate {
            switch draft.repeatRule {
            case .never: break
            case .daily: reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil))
            case .weekdays:
                let days = [EKWeekday.monday, .tuesday, .wednesday, .thursday, .friday].map { EKRecurrenceDayOfWeek($0) }
                reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, daysOfTheWeek: days, daysOfTheMonth: nil,
                                                            monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil))
            case .weekly: reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
            case .biweekly: reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 2, end: nil))
            case .monthly: reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil))
            case .yearly: reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil))
            }
        }

        // Early reminder.
        reminder.alarms?.forEach { reminder.removeAlarm($0) }
        if draft.hasDate, draft.alert != .none {
            if draft.hasTime {
                reminder.addAlarm(EKAlarm(relativeOffset: -draft.alert.seconds))
            } else {
                // A day with no time: alert relative to 9:00 that morning, as Reminders does.
                var calendar = Calendar.current
                calendar.timeZone = .current
                if let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: draft.date) {
                    reminder.addAlarm(EKAlarm(absoluteDate: nine.addingTimeInterval(-draft.alert.seconds)))
                }
            }
        }

        do {
            try store.save(reminder, commit: true)
        } catch {
            return "Couldn't save: " + error.localizedDescription
        }
        await refresh()
        return nil
    }
}
