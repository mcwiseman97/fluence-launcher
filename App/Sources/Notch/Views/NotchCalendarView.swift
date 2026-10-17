import SwiftUI

/// Upcoming events from the calendars switched on in Fluence, a countdown to the next one, search by title or
/// location, and Focus while meetings run.
struct NotchCalendarView: View {
    private let services = NotchController.shared.services
    private let hub = NotchServicesHub.shared
    private let prefs = NotchPreferences.shared
    @State private var query = ""
    @State private var results: [CalendarEvent] = []
    @State private var upcoming: [CalendarEvent] = []

    var body: some View {
        switch services.calendar.notchAccess {
        case .granted: content
        case .unknown:
            NotchEmptyState(symbol: "calendar", title: "See your schedule here",
                            message: "Fluence reads the calendars in the Calendar app. Nothing leaves this Mac.",
                            actionTitle: String(localized: "Allow Calendar Access")) {
                Task { if await services.calendar.notchRequestAccess() { load() } }
            }
        case .denied:
            NotchEmptyState(symbol: "calendar.badge.exclamationmark", title: "Calendar access is off",
                            message: "Turn on Fluence Launcher in System Settings › Privacy & Security › Calendars.",
                            actionTitle: String(localized: "Open Privacy Settings")) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            }
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            NextEventCard(event: upcoming.first { !$0.isAllDay && $0.end > Date() })
                .frame(width: 250)
            NotchCard() {
                VStack(alignment: .leading, spacing: 8) {
                    NotchTextField(prompt: String(localized: "Search by title or location"), text: $query, identifier: "notch-calendar-search")
                    let shown = query.isEmpty ? upcoming : results
                    if shown.isEmpty {
                        Text(query.isEmpty ? "Nothing in the next two weeks." : "No events match.")
                            .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                                ForEach(groupedByDay(shown), id: \.day) { group in
                                    Section {
                                        ForEach(group.events) { event in EventRow(event: event) }
                                    } header: {
                                        Text(dayTitle(group.day)).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.5))
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).background(Color.black.opacity(0.001))
                                    }
                                }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                    HStack(spacing: 6) {
                        Toggle(isOn: Binding(get: { prefs.data.focusDuringEvents }, set: { prefs.data.focusDuringEvents = $0 })) {
                            Text("Focus during events").font(.system(size: 11))
                        }
                        .toggleStyle(.switch).controlSize(.mini)
                        .accessibilityIdentifier("notch-calendar-focus")
                        Spacer()
                        if let name = FocusBridge.shared.systemFocusName {
                            Label(name, systemImage: "moon.fill").font(.system(size: 10.5)).foregroundStyle(.indigo)
                        }
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: hub.todayEvents) { _, _ in load() }
        .task(id: query) {
            guard !query.isEmpty else { results = []; return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            search()
        }
    }

    private func load() {
        let now = Date()
        upcoming = services.calendar.notchEvents(from: Calendar.current.startOfDay(for: now), to: now.addingTimeInterval(14 * 86_400))
            .filter { $0.end > now }
    }

    private func search() {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let now = Date()
        results = services.calendar.notchEvents(from: now.addingTimeInterval(-30 * 86_400), to: now.addingTimeInterval(120 * 86_400))
            .filter { $0.title.localizedCaseInsensitiveContains(needle) || ($0.location ?? "").localizedCaseInsensitiveContains(needle) }
    }

    private func groupedByDay(_ events: [CalendarEvent]) -> [(day: Date, events: [CalendarEvent])] {
        let calendar = Calendar.current
        var seen = Set<String>()
        let unique = events.filter { seen.insert($0.id).inserted }
        let today = calendar.startOfDay(for: Date())
        // An event that began on an earlier day and is still going shows under today.
        let groups = Dictionary(grouping: unique) { query.isEmpty ? max(calendar.startOfDay(for: $0.start), today) : calendar.startOfDay(for: $0.start) }
        return groups.keys.sorted().map { ($0, groups[$0]!.sorted { ($0.isAllDay ? 0 : 1, $0.start) < ($1.isAllDay ? 0 : 1, $1.start) }) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInTomorrow(day) { return String(localized: "Tomorrow") }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }
}

private struct NextEventCard: View {
    let event: CalendarEvent?

    var body: some View {
        let tint = event?.colorHex.flatMap(Color.init(notchHex:)) ?? .red
        NotchCard(tint: event == nil ? nil : tint) {
            if let event {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let now = context.date
                    let started = event.start <= now
                    VStack(alignment: .leading, spacing: 8) {
                        NotchHeading(started ? "Happening now" : "Next up")
                        Text(event.title).font(.system(size: 17, weight: .bold)).lineLimit(2)
                            .accessibilityIdentifier("notch-next-event")
                        Label(event.timeText, systemImage: "clock").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.7))
                        if let location = event.location, !location.isEmpty {
                            Label(location, systemImage: "mappin.and.ellipse").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        HStack(alignment: .lastTextBaseline) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(started ? "ends in" : "starts in").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.55))
                                Text(countdown(to: started ? event.end : event.start, now: now))
                                    .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                                    .foregroundStyle(tint)
                                    .contentTransition(.numericText(countsDown: true))
                            }
                            Spacer()
                            if let join = event.joinURL {
                                NotchPillButton(title: String(localized: "Join"), symbol: "video.fill", tint: .green, prominent: true, identifier: "notch-event-join") {
                                    NSWorkspace.shared.open(join)
                                    NotchController.shared.collapse()
                                }
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle").font(.system(size: 26)).foregroundStyle(.green)
                    Text("Nothing else today").font(.system(size: 13, weight: .semibold))
                    Text(Date(), format: .dateTime.weekday(.wide).month().day()).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func countdown(to date: Date, now: Date) -> String {
        let seconds = max(date.timeIntervalSince(now), 0)
        if seconds >= 86_400 { return String(localized: "\(Int(seconds / 86_400))d \(Int(seconds.truncatingRemainder(dividingBy: 86_400) / 3600))h") }
        return NotchFormat.clock(seconds)
    }
}

private struct EventRow: View {
    let event: CalendarEvent

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(event.colorHex.flatMap(Color.init(notchHex:)) ?? .red).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(event.timeText)
                    if let location = event.location, !location.isEmpty { Text("· " + location).lineLimit(1) }
                }
                .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.55))
            }
            Spacer(minLength: 4)
            if let join = event.joinURL {
                Button { NSWorkspace.shared.open(join) } label: { Image(systemName: "video.fill").font(.system(size: 10)) }
                    .buttonStyle(.plain).foregroundStyle(.green).accessibilityLabel(String(localized: "Join \(event.title)"))
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notch-event-" + event.title)
    }
}
