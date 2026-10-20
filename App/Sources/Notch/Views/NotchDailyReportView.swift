import SwiftUI

/// The Daily Report page: a briefing for the day in the morning, a recap in the evening. Everything on it comes from
/// the calendar, Reminders and weather the notch already reads, and it updates as they change.
struct NotchDailyReportView: View {
    private let service = DailyReportService.shared
    private let services = NotchController.shared.services
    private let weather = WeatherService.shared

    var body: some View {
        // The clock only matters for the switch between briefing and recap and for events ending; the page redraws once
        // a minute while it is on screen, and otherwise only when its data changes.
        TimelineView(.everyMinute) { context in
            let report = service.report(now: context.date)
            HStack(alignment: .top, spacing: NotchLayout.gap) {
                summary(report, now: context.date)
                    .frame(width: 238)
                VStack(spacing: NotchLayout.gap) {
                    switch report.period {
                    case .morning:
                        scheduleCard(report, now: context.date)
                        tasksCard(title: "To do today", items: report.openItems, empty: String(localized: "Nothing is due today."), report: report)
                    case .evening:
                        happenedCard(report)
                        tasksCard(title: "Carries over", items: report.openItems, empty: String(localized: "Nothing is left open. Enjoy the evening."), report: report)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("notch-report")
            .task(id: report.period.rawValue + "\(Int(report.day.timeIntervalSince1970))") { service.pageOpened(report) }
        }
        .task { await refreshOnOpen() }
        .onDisappear { if service.isSpeaking { service.stopSpeaking() } }
    }

    /// One refresh when the page opens, never a timer.
    private func refreshOnOpen() async {
        NotchServicesHub.shared.refreshEvents()
        await services.reminders.notchRefresh()
        if weather.hasPlace, weather.report.map({ Date().timeIntervalSince($0.fetched) > 20 * 60 }) ?? true { weather.refresh() }
    }

    // MARK: Summary

    private func summary(_ report: DailyReport, now: Date) -> some View {
        NotchCard(tint: report.period == .morning ? .orange : .indigo) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: report.period == .morning ? "sun.max.fill" : "moon.stars.fill")
                        .symbolRenderingMode(.multicolor).font(.system(size: 20))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(DailyReportService.greeting(for: report.period, at: now)).font(.system(size: 15, weight: .bold))
                            .accessibilityIdentifier("notch-report-greeting")
                        Text(now.formatted(.dateTime.weekday(.wide).month().day())).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                    }
                    Spacer(minLength: 0)
                }
                Text(report.headline).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("notch-report-headline")
                if report.period == .evening, report.focusSessions > 0 {
                    Label(report.focusSessions == 1 ? String(localized: "1 focus session") : String(localized: "\(report.focusSessions) focus sessions"),
                          systemImage: "timer").font(.system(size: 11)).foregroundStyle(Color.tomato)
                }
                weatherBlock(report)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    NotchPillButton(title: service.isSpeaking ? String(localized: "Stop") : String(localized: "Read aloud"),
                                    symbol: service.isSpeaking ? "stop.fill" : "speaker.wave.2.fill", tint: .primary,
                                    identifier: "notch-report-read-aloud") {
                        if service.isSpeaking { service.stopSpeaking() } else { service.speak(report) }
                    }
                    Spacer(minLength: 0)
                    Text(report.period == .morning ? "Briefing" : "Recap").font(.system(size: 9.5, weight: .semibold)).textCase(.uppercase)
                        .tracking(0.6).foregroundStyle(.primary.opacity(0.4))
                        .accessibilityIdentifier("notch-report-period")
                }
            }
        }
    }

    @ViewBuilder
    private func weatherBlock(_ report: DailyReport) -> some View {
        if let weatherReport = report.weather {
            let calendar = weatherReport.placeCalendar
            let showing = report.period == .morning
                ? weatherReport.days.first(where: { calendar.isDateInToday($0.date) }) ?? weatherReport.days.first
                : weatherReport.days.first(where: { calendar.isDateInTomorrow($0.date) })
            VStack(alignment: .leading, spacing: 3) {
                if report.period == .morning {
                    HStack(spacing: 6) {
                        Image(systemName: weatherReport.condition.symbol(isDay: weatherReport.isDay)).symbolRenderingMode(.multicolor).font(.system(size: 18))
                        Text(weather.temperature(weatherReport.temperature)).font(.system(size: 22, weight: .light, design: .rounded))
                        Text(weatherReport.condition.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.7))
                    }
                    if let showing {
                        Text("High \(weather.temperature(showing.high)) · Low \(weather.temperature(showing.low))" + (showing.precipitationChance >= 20 ? " · \(showing.precipitationChance)% rain" : ""))
                            .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                    }
                    if let wet = weatherReport.upcomingHours.first(where: { $0.precipitationChance >= 50 }) {
                        Label("Rain likely around \(wet.time.formatted(.dateTime.hour()))", systemImage: "umbrella.fill")
                            .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.cyan)
                    }
                } else if let showing {
                    HStack(spacing: 6) {
                        Image(systemName: SkyCondition(code: showing.code).symbol(isDay: true)).symbolRenderingMode(.multicolor).font(.system(size: 18))
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Tomorrow · \(SkyCondition(code: showing.code).title)").font(.system(size: 11.5, weight: .medium))
                            Text("High \(weather.temperature(showing.high)) · Low \(weather.temperature(showing.low))").font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                        }
                    }
                    if let first = report.tomorrowEvents.first(where: { !$0.isAllDay }) {
                        Label("\(NotchFormat.time(first.start)) · \(first.title)", systemImage: "calendar").font(.system(size: 10.5)).lineLimit(1)
                            .foregroundStyle(.primary.opacity(0.7))
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("notch-report-weather")
        } else if !weather.hasPlace {
            Button { NotchController.shared.select(.weather) } label: {
                Label("Add a place for the weather", systemImage: "cloud.sun.fill").font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain).foregroundStyle(.cyan)
            .accessibilityIdentifier("notch-report-weather-setup")
        } else {
            Label(weather.problem ?? String(localized: "Loading the weather…"), systemImage: "cloud.sun.fill")
                .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.55)).lineLimit(2)
        }
    }

    // MARK: Cards

    private func scheduleCard(_ report: DailyReport, now: Date) -> some View {
        NotchCard {
            VStack(alignment: .leading, spacing: 6) {
                NotchHeading("Schedule")
                switch services.calendar.notchAccess {
                case .granted:
                    if report.events.isEmpty {
                        placeholder(String(localized: "Nothing on your calendar today."))
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(report.events) { event in eventRow(event, now: now, dimmed: !event.isAllDay && event.end <= now) }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                case .unknown:
                    access(String(localized: "Allow Calendar Access"), symbol: "calendar", id: "notch-report-calendar-allow") {
                        Task { _ = await services.calendar.notchRequestAccess() }
                    }
                case .denied:
                    access(String(localized: "Calendar access is off. Open Privacy Settings"), symbol: "calendar.badge.exclamationmark", id: "notch-report-calendar-denied") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                }
            }
        }
        .accessibilityIdentifier("notch-report-schedule")
    }

    private func happenedCard(_ report: DailyReport) -> some View {
        NotchCard {
            VStack(alignment: .leading, spacing: 6) {
                NotchHeading("What happened")
                let calendarOn = services.calendar.notchAccess == .granted, remindersOn = services.reminders.notchAccess == .granted
                if !calendarOn && !remindersOn {
                    placeholder(String(localized: "Allow Calendar and Reminders access to see your day."))
                } else if report.pastEvents.isEmpty && report.completedToday.isEmpty {
                    placeholder(String(localized: "Nothing finished yet today."))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(report.completedToday) { item in
                                row(symbol: "checkmark.circle.fill", tint: .green, title: item.title,
                                    detail: item.completedAt.map { NotchFormat.time($0) } ?? "")
                            }
                            ForEach(report.pastEvents) { event in
                                row(symbol: "calendar", tint: event.colorHex.flatMap(Color.init(notchHex:)) ?? .red, title: event.title,
                                    detail: NotchFormat.time(event.start))
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
                if !calendarOn && services.calendar.notchAccess == .unknown {
                    access(String(localized: "Allow Calendar Access"), symbol: "calendar", id: "notch-report-calendar-allow") {
                        Task { _ = await services.calendar.notchRequestAccess() }
                    }
                }
            }
        }
        .accessibilityIdentifier("notch-report-happened")
    }

    private func tasksCard(title: LocalizedStringKey, items: [ReminderItem], empty: String, report: DailyReport) -> some View {
        NotchCard {
            VStack(alignment: .leading, spacing: 6) {
                NotchHeading(title)
                switch services.reminders.notchAccess {
                case .granted:
                    if items.isEmpty {
                        placeholder(empty)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(items) { item in taskRow(item) }
                            }
                        }
                        .scrollIndicators(.never)
                    }
                case .unknown:
                    access(String(localized: "Allow Reminders Access"), symbol: "checklist", id: "notch-report-reminders-allow") {
                        Task { _ = await services.reminders.notchRequestAccess() }
                    }
                case .denied:
                    access(String(localized: "Reminders access is off. Open Privacy Settings"), symbol: "exclamationmark.triangle", id: "notch-report-reminders-denied") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                    }
                }
            }
        }
        .accessibilityIdentifier("notch-report-tasks")
    }

    // MARK: Rows

    private func eventRow(_ event: CalendarEvent, now: Date, dimmed: Bool) -> some View {
        let tint = event.colorHex.flatMap(Color.init(notchHex:)) ?? .red
        let live = !event.isAllDay && event.start <= now && event.end > now
        return HStack(spacing: 8) {
            Capsule().fill(tint).frame(width: 3, height: 22)
            Text(event.isAllDay ? String(localized: "All day") : NotchFormat.time(event.start))
                .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.6)).frame(width: 62, alignment: .leading)
            Text(event.title).font(.system(size: 12, weight: live ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 4)
            if live { Text("Now").font(.system(size: 9.5, weight: .bold)).foregroundStyle(tint) }
        }
        .opacity(dimmed ? 0.45 : 1)
        .frame(height: 26)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notch-report-event-" + event.title)
    }

    private func taskRow(_ item: ReminderItem) -> some View {
        HStack(spacing: 8) {
            Button {
                Task { await services.reminders.notchSetCompleted(item.id, true) }
            } label: {
                Image(systemName: "circle").font(.system(size: 14)).foregroundStyle(item.isOverdue ? Color.red : Color.primary.opacity(0.6))
            }
            .buttonStyle(NotchPressStyle())
            .help(String(localized: "Mark done"))
            .accessibilityLabel(String(localized: "Mark \(item.title) done"))
            .accessibilityIdentifier("notch-report-done-" + item.title)
            Text(item.title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            Text(item.isOverdue ? String(localized: "Overdue") : (item.dueHasTime ? item.due.map { NotchFormat.time($0) } ?? "" : String(localized: "Today")))
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(item.isOverdue ? Color.red : Color.primary.opacity(0.5))
        }
        .frame(height: 26)
    }

    private func row(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint).frame(width: 18)
            Text(title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            Text(detail).font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(.primary.opacity(0.5))
        }
        .frame(height: 26)
        .accessibilityElement(children: .combine)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func access(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        VStack {
            NotchPillButton(title: title, symbol: symbol, tint: .primary, prominent: true, identifier: id, action: action)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
