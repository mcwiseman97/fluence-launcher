import AppKit
import EventKit
import Foundation
import UserNotifications

/// Local alerts only: nothing is pushed from a server. Deadline reminders are scheduled with macOS ahead of time, so
/// they fire even when Fluence isn't busy, and re-planned after each refresh.
@MainActor
enum CanvasNotifier {
    private static let prefix = "fluence.canvas."
    private static var allowed: Bool { !CommandLine.arguments.contains("--skip-notification-prompt") }
    private static var asked = false

    private static func authorize(_ then: @escaping @Sendable () -> Void) {
        guard allowed else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: then()
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in if granted { then() } }
            default: break
            }
        }
    }

    private static func deliver(id: String, title: String, body: String, at date: Date? = nil) {
        authorize {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = "fluence.canvas"
            let trigger: UNNotificationTrigger? = date.map { when in
                let interval = max(1, when.timeIntervalSinceNow)
                return UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    static func postExpired() {
        deliver(id: prefix + "expired", title: "Your Canvas token expired",
                body: "Open Fluence and paste a new Canvas access token to keep your classes up to date.")
        NotificationHub.shared.post(app: "Canvas", title: "Canvas token expired", body: "Paste a new access token in Fluence to resume.", symbol: "key.slash")
    }

    static func post(_ change: CanvasStore.Change) {
        let title: String
        let symbol: String
        switch change.kind {
        case .grade: title = "New grade: " + change.title; symbol = "checkmark.seal"
        case .announcement: title = "Announcement: " + change.title; symbol = "megaphone"
        case .assignment: title = "New assignment: " + change.title; symbol = "doc.badge.plus"
        case .dueMoved: title = "Due date changed: " + change.title; symbol = "calendar.badge.exclamationmark"
        case .missing: title = "Missing: " + change.title; symbol = "exclamationmark.triangle"
        case .message: title = "Canvas message: " + change.title; symbol = "envelope"
        }
        deliver(id: prefix + "change." + change.id.uuidString, title: title, body: change.detail)
        NotificationHub.shared.post(app: "Canvas", title: title, body: change.detail, symbol: symbol)
    }

    static func clearScheduled() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("fluence.canvas.") }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    /// Hours before a due date to remind, from Settings ("24, 2" by default).
    static var offsets: [Double] {
        let text = UserDefaults.standard.string(forKey: CanvasStore.Key.deadlineHours) ?? "24, 2"
        let values = text.split(whereSeparator: { ", ;".contains($0) }).compactMap { Double($0) }.filter { $0 > 0 && $0 <= 24 * 14 }
        return values.isEmpty ? [24, 2] : Array(Set(values)).sorted(by: >)
    }

    static func scheduleDeadlines(for store: CanvasStore) {
        guard allowed else { return }
        clearScheduled()
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: CanvasStore.Key.notifyDeadlines) == nil || defaults.bool(forKey: CanvasStore.Key.notifyDeadlines) else { return }
        let now = Date()
        var plan: [(Date, String, String, String)] = []
        for item in store.dueSoon(within: 14) {
            let name = item.assignment.title, course = store.shortName(item.courseId)
            for hours in offsets {
                let fire = item.due.addingTimeInterval(-hours * 3600)
                guard fire > now.addingTimeInterval(30) else { continue }
                let lead = hours >= 24 ? "tomorrow" : "in \(Int(hours)) hour\(hours == 1 ? "" : "s")"
                plan.append((fire, prefix + "due.\(item.id).\(Int(hours * 60))", "\(name) is due \(lead)",
                             "\(course) · " + item.due.formatted(date: .abbreviated, time: .shortened)))
            }
        }
        // macOS keeps at most 64 pending requests per app; the nearest deadlines matter most.
        for (date, id, title, body) in plan.sorted(by: { $0.0 < $1.0 }).prefix(48) { deliver(id: id, title: title, body: body, at: date) }
    }
}

// MARK: - Calendar sync (optional)

/// Mirrors assignment due dates and Canvas events into a calendar named "Canvas". Off by default; it only ever
/// creates, updates or removes events inside that one calendar.
@MainActor
final class CanvasCalendarSync {
    static let shared = CanvasCalendarSync()
    private let store = EKEventStore()
    private let calendarName = "Canvas"
    private var running = false

    func syncIfEnabled(store canvas: CanvasStore) {
        guard UserDefaults.standard.bool(forKey: CanvasStore.Key.calendarSync), !running else { return }
        running = true
        Task {
            defer { running = false }
            await sync(canvas)
        }
    }

    func syncNow(store canvas: CanvasStore) async -> String {
        await sync(canvas)
    }

    @discardableResult
    private func sync(_ canvas: CanvasStore) async -> String {
        do {
            guard try await store.requestFullAccessToEvents() else { return "Calendar access was not allowed." }
        } catch { return "Calendar access failed: \(error.localizedDescription)" }
        guard let calendar = findOrCreateCalendar() else { return "Couldn't create a “Canvas” calendar." }

        struct Wanted { var key: String; var title: String; var start: Date; var end: Date; var notes: String; var url: URL?; var allDay: Bool }
        var wanted: [String: Wanted] = [:]
        for item in canvas.dueSoon(within: 60, includeSubmitted: true) {
            let key = "assignment-\(item.id)"
            let a = item.assignment
            wanted[key] = Wanted(key: key, title: "Due: " + a.title, start: item.due.addingTimeInterval(-1800), end: item.due,
                                 notes: canvas.shortName(item.courseId) + (a.pointsPossible.map { " · \(CanvasStore.number($0)) pts" } ?? ""),
                                 url: a.htmlUrl.flatMap(URL.init), allDay: false)
        }
        for e in canvas.events {
            guard let start = e.startAt else { continue }
            let key = "event-\(e.id.value)"
            wanted[key] = Wanted(key: key, title: e.title ?? "Canvas event", start: start, end: e.endAt ?? start.addingTimeInterval(3600),
                                 notes: canvas.shortName(e.courseID), url: e.htmlUrl.flatMap(URL.init), allDay: e.allDay ?? false)
        }

        let from = Date().addingTimeInterval(-86_400), to = Date().addingTimeInterval(90 * 86_400)
        let existing = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: [calendar]))
        var seen = Set<String>()
        func key(of event: EKEvent) -> String? {
            guard let notes = event.notes, let r = notes.range(of: "[canvas:") else { return nil }
            let tail = notes[r.upperBound...]
            return tail.firstIndex(of: "]").map { String(tail[..<$0]) }
        }
        for event in existing {
            guard let k = key(of: event) else { continue }
            if let w = wanted[k], seen.insert(k).inserted { apply(w.title, w.start, w.end, w.notes, w.url, w.allDay, to: event, key: k); try? store.save(event, span: .thisEvent, commit: false) }
            else { try? store.remove(event, span: .thisEvent, commit: false) }
        }
        for (k, w) in wanted where !seen.contains(k) {
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            apply(w.title, w.start, w.end, w.notes, w.url, w.allDay, to: event, key: k)
            try? store.save(event, span: .thisEvent, commit: false)
        }
        do { try store.commit() } catch { return "Saving to Calendar failed: \(error.localizedDescription)" }
        return "Synced \(wanted.count) items to the “Canvas” calendar."
    }

    private func apply(_ title: String, _ start: Date, _ end: Date, _ notes: String, _ url: URL?, _ allDay: Bool, to event: EKEvent, key: String) {
        event.title = title
        event.startDate = start
        event.endDate = max(end, start.addingTimeInterval(60))
        event.isAllDay = allDay
        event.url = url
        event.notes = (notes.isEmpty ? "" : notes + "\n") + "[canvas:\(key)]"
        if event.alarms?.isEmpty ?? true { event.addAlarm(EKAlarm(relativeOffset: -3600)) }
    }

    private func findOrCreateCalendar() -> EKCalendar? {
        if let existing = store.calendars(for: .event).first(where: { $0.title == calendarName && $0.allowsContentModifications }) { return existing }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = calendarName
        calendar.cgColor = NSColor.systemOrange.cgColor
        let sources = store.sources
        calendar.source = store.defaultCalendarForNewEvents?.source
            ?? sources.first(where: { $0.sourceType == .local })
            ?? sources.first(where: { $0.sourceType == .calDAV })
        guard calendar.source != nil else { return nil }
        do { try store.saveCalendar(calendar, commit: true); return calendar } catch { return nil }
    }

    func removeCalendar() -> String {
        guard let calendar = store.calendars(for: .event).first(where: { $0.title == calendarName }) else { return "There is no “Canvas” calendar." }
        do { try store.removeCalendar(calendar, commit: true); return "Removed the “Canvas” calendar." } catch { return error.localizedDescription }
    }
}
