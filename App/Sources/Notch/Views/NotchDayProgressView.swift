import SwiftUI

/// The day on one line, from waking to bedtime: events, timed reminders, focus sessions, sunrise and sunset, and now.
struct NotchDayProgressView: View {
    private let hub = NotchServicesHub.shared
    private let prefs = NotchPreferences.shared
    private let reminders = NotchController.shared.services.reminders
    private let weather = WeatherService.shared
    private let pomodoro = PomodoroEngine.shared

    private var dayStart: Date { minutes(prefs.data.wakeMinutes) }
    private var dayEnd: Date {
        let end = minutes(prefs.data.bedtimeMinutes)
        return end > dayStart ? end : end.addingTimeInterval(86_400)
    }

    private func minutes(_ value: Int) -> Date {
        Calendar.current.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: Date()) ?? Date()
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let span = dayEnd.timeIntervalSince(dayStart)
            let fraction = min(max(now.timeIntervalSince(dayStart) / span, 0), 1)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(Int((fraction * 100).rounded()))%").font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(LinearGradient(colors: [.indigo, .purple, .pink], startPoint: .leading, endPoint: .trailing))
                        .accessibilityIdentifier("notch-day-percent")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("of your day is done").font(.system(size: 13, weight: .medium))
                        Text(bedtimeText(now: now)).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.55))
                    }
                    Spacer()
                    summaryChips
                }
                timeline(now: now)
                    .frame(height: 112)
                legend
                tasksRow
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .task { await reminders.notchRefresh() }
    }

    private func bedtimeText(now: Date) -> String {
        if now >= dayEnd { return String(localized: "Past bedtime. Time to wind down.") }
        if now < dayStart { return String(localized: "Your day starts at \(NotchFormat.time(dayStart)).") }
        return String(localized: "Bedtime \(NotchFormat.time(dayEnd)), \(NotchFormat.duration(dayEnd.timeIntervalSince(now))) from now")
    }

    private var todayEvents: [CalendarEvent] {
        let calendar = Calendar.current
        return hub.todayEvents.filter { !$0.isAllDay && calendar.isDateInToday($0.start) }
    }

    private var timedReminders: [ReminderItem] {
        reminders.notchItems.filter { item in
            guard let due = item.due, item.dueHasTime else { return false }
            return Calendar.current.isDateInToday(due)
        }
    }

    private var untimedTasks: [ReminderItem] {
        reminders.notchItems.filter { item in
            guard let due = item.due else { return false }
            return !item.dueHasTime && (Calendar.current.isDateInToday(due) || item.isOverdue)
        }
    }

    private var summaryChips: some View {
        HStack(spacing: 6) {
            chip("\(todayEvents.count)", symbol: "calendar", tint: .red)
            chip("\(timedReminders.count + untimedTasks.count)", symbol: "checklist", tint: .orange)
            chip("\(pomodoro.todayFocusCount)", symbol: "timer", tint: .tomato)
        }
    }

    private func chip(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 8).frame(height: 22).background(Capsule().fill(tint.opacity(0.14)))
    }

    private func timeline(now: Date) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let span = dayEnd.timeIntervalSince(dayStart)
            let x: (Date) -> CGFloat = { date in CGFloat(min(max(date.timeIntervalSince(dayStart) / span, 0), 1)) * width }
            ZStack(alignment: .topLeading) {
                // Sky band: dawn to dusk colors, darker outside daylight.
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [.indigo.opacity(0.5), .orange.opacity(0.45), .cyan.opacity(0.35), .orange.opacity(0.45), .purple.opacity(0.5)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                    .offset(y: 4)
                RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.85))
                    .frame(width: x(now), height: 8).offset(y: 4)
                    .blendMode(.overlay)
                // Events lane.
                ForEach(todayEvents) { event in
                    let start = x(event.start), end = x(event.end)
                    RoundedRectangle(cornerRadius: 4)
                        .fill((event.colorHex.flatMap(Color.init(notchHex:)) ?? .red).opacity(event.end < now ? 0.35 : 0.85))
                        .frame(width: max(end - start, 4), height: 18)
                        .overlay(alignment: .leading) {
                            if end - start > 50 { Text(event.title).font(.system(size: 9, weight: .semibold)).lineLimit(1).padding(.leading, 4) }
                        }
                        .offset(x: start, y: 22)
                        .help(event.title + " · " + event.timeText)
                }
                // Reminders lane.
                ForEach(timedReminders) { item in
                    if let due = item.due {
                        Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.orange)
                            .offset(x: x(due) - 4, y: 50)
                            .help(item.title)
                    }
                }
                // Focus sessions lane.
                ForEach(Array(pomodoro.history.filter { Calendar.current.isDateInToday($0.end) }.enumerated()), id: \.offset) { _, session in
                    Capsule().fill(Color.tomato.opacity(0.8)).frame(width: max(x(session.end) - x(session.start), 3), height: 5)
                        .offset(x: x(session.start), y: 66)
                }
                // Markers.
                marker(at: x(now), label: NotchFormat.time(now), tint: .primary, top: 0, height: 80, bold: true)
                if let report = weather.report, let today = report.days.first(where: { report.placeCalendar.isDateInToday($0.date) }) {
                    if let sunrise = today.sunrise, sunrise > dayStart, sunrise < dayEnd { icon("sunrise.fill", at: x(sunrise)) }
                    if let sunset = today.sunset, sunset > dayStart, sunset < dayEnd { icon("sunset.fill", at: x(sunset)) }
                }
                HStack {
                    Label(NotchFormat.time(dayStart), systemImage: "alarm").foregroundStyle(.primary.opacity(0.6))
                    Spacer()
                    Label(NotchFormat.time(dayEnd), systemImage: "bed.double.fill").foregroundStyle(.indigo)
                        .accessibilityIdentifier("notch-day-bedtime")
                }
                .font(.system(size: 10, weight: .medium))
                .offset(y: 92)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-day-timeline")
    }

    private func marker(at x: CGFloat, label: String, tint: Color, top: CGFloat, height: CGFloat, bold: Bool) -> some View {
        Rectangle().fill(tint).frame(width: bold ? 2 : 1, height: height).offset(x: x - 1, y: top)
            .shadow(color: tint.opacity(0.6), radius: 3)
    }

    private func icon(_ symbol: String, at x: CGFloat) -> some View {
        Image(systemName: symbol).symbolRenderingMode(.multicolor).font(.system(size: 10)).offset(x: x - 6, y: 74)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            Label(String(localized: "Events"), systemImage: "rectangle.fill").foregroundStyle(.red)
            Label(String(localized: "Timed reminders"), systemImage: "circle.fill").foregroundStyle(.orange)
            Label(String(localized: "Focus sessions"), systemImage: "capsule.fill").foregroundStyle(Color.tomato)
        }
        .font(.system(size: 9.5, weight: .medium))
        .labelStyle(NotchLegendLabelStyle())
    }

    private var tasksRow: some View {
        HStack(spacing: 6) {
            Text("Tasks").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.5))
            if untimedTasks.isEmpty {
                Text("No undated tasks for today.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.45))
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(untimedTasks) { item in
                        Button {
                            Task { await reminders.notchSetCompleted(item.id, true) }
                        } label: {
                            Label(item.title, systemImage: "circle").font(.system(size: 11)).lineLimit(1)
                                .padding(.horizontal, 8).frame(height: 22)
                                .background(Capsule().fill(item.isOverdue ? Color.red.opacity(0.18) : Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(NotchPressStyle())
                        .help(String(localized: "Mark done"))
                        .accessibilityIdentifier("notch-day-task-" + item.title)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

private struct NotchLegendLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 7))
            configuration.title.foregroundStyle(.primary.opacity(0.55))
        }
    }
}
