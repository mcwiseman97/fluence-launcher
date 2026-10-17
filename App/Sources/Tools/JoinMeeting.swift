import AppKit
import SwiftUI

/// Opens the video-call link of the meeting that is on now or starts next, in whatever app handles it (Zoom, Meet,
/// Teams, Webex). The links come from the calendars switched on for Fluence's calendar widget.
@MainActor
enum MeetingJoiner {
    /// Meetings with a link that are under way or start within the next day, soonest first.
    static func meetings(now: Date = Date()) -> [CalendarEvent] {
        let store = CalendarStore.shared
        guard store.access == .granted else { return [] }
        let events = store.events(from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(86_400))
        return events.filter { !$0.isAllDay && $0.joinURL != nil && $0.end > now }.sorted { $0.start < $1.start }
    }

    /// The meeting a single key press should join: the one under way (or about to start within 10 minutes), else the next.
    static func next(now: Date = Date()) -> CalendarEvent? {
        let all = meetings(now: now)
        return all.first { $0.start <= now.addingTimeInterval(600) } ?? all.first
    }

    static func join(_ event: CalendarEvent) {
        guard let url = event.joinURL, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
        NotchActivityCenter.shared.flash(symbol: "video.fill", text: event.title, tint: .green, duration: 2.4)
    }

    /// Joins the next meeting, or says there is none.
    static func joinNext() {
        Task {
            guard await CalendarStore.shared.ensureAccess() else {
                NotchActivityCenter.shared.flash(symbol: "calendar.badge.exclamationmark", text: String(localized: "Calendar access is off"), tint: .orange)
                return
            }
            if let event = next() { join(event) } else {
                NotchActivityCenter.shared.flash(symbol: "video.slash", text: String(localized: "No meeting with a link"), tint: .gray)
            }
        }
    }
}

struct JoinMeetingScreen: View {
    let dismiss: () -> Void

    var body: some View {
        ItemListScreen(prompt: "Meetings with a call link", empty: "No meeting with a link in the next day", leading: "Join on ↩") { query in
            MeetingJoiner.meetings().filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }.map { event in
                let now = Date()
                let when = event.start <= now ? String(localized: "Now") : event.start.formatted(date: .omitted, time: .shortened)
                return ToolItem(id: event.id, title: event.title, subtitle: when + " · " + event.calendarTitle,
                                icon: .symbol("video.fill")) {
                    MeetingJoiner.join(event)
                    dismiss()
                }
            }
        }
        .task { await CalendarStore.shared.ensureAccess() }
    }
}

extension LauncherTool {
    @MainActor static let joinMeeting = LauncherTool(
        id: "join-meeting", title: "Join Next Meeting", summary: "Open the call link of the meeting that is on now or next",
        symbol: "video.fill", tint: .green, keywords: ["meeting", "zoom", "meet", "teams", "call", "join", "webex", "calendar"],
        screen: { dismiss in AnyView(JoinMeetingScreen(dismiss: dismiss)) },
        directAction: { MeetingJoiner.joinNext() }
    )
}
