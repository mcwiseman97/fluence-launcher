import AppKit
import SwiftUI

/// Your Apple Calendar in the Dock bar: today's date and what is next on the tile, and a month with that day's
/// agenda in the popup. Events come from the Calendar app, so iCloud and Google calendars show up as they are there.
extension BuiltInDockWidgets {
    static let calendar = DockWidget(
        id: "calendar", title: "Calendar", symbol: "calendar",
        tile: { AnyView(CalendarTile()) },
        detail: { AnyView(CalendarPopup()) },
        detailSize: CGSize(width: 400, height: 620),
        inline: { AnyView(CalendarInline()) },
        inlineWidth: 220
    )
}

private func eventColor(_ hex: String?) -> Color {
    guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return .secondary }
    return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

private func untilText(_ date: Date) -> String {
    let minutes = Int((date.timeIntervalSinceNow / 60).rounded(.up))
    if minutes <= 0 { return "now" }
    if minutes < 60 { return "in \(minutes) min" }
    if minutes < 24 * 60 {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }
    return "tomorrow"
}

private struct CalendarTile: View {
    @State private var store = CalendarStore.shared
    @State private var now = Date()
    private let timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        let next = store.upcoming.first
        VStack(spacing: 3) {
            // A small calendar page: a red band with the month, and the day in large, plain type.
            VStack(spacing: 0) {
                Text(now.formatted(.dateTime.month(.abbreviated)).uppercased())
                    .font(.system(size: 7, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 10)
                    .background(Color(red: 0.93, green: 0.26, blue: 0.24))
                Text("\(Calendar.current.component(.day, from: now))")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white)
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
            Text(next.map { untilText($0.start) } ?? (store.access == .granted ? "free" : "calendar"))
                .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(4)
        .onReceive(timer) { now = $0 }
        .onAppear { store.refreshUpcoming() }
    }
}

private struct CalendarInline: View {
    @State private var store = CalendarStore.shared

    var body: some View {
        let next = store.upcoming.first
        HStack(spacing: 9) {
            Image(systemName: "calendar").font(.system(size: 20, weight: .medium))
            VStack(alignment: .leading, spacing: 1) {
                Text(next?.title ?? (store.access == .granted ? "Nothing coming up" : "Calendar"))
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(next.map { untilText($0.start) } ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .onAppear { store.refreshUpcoming() }
    }
}

private struct CalendarPopup: View {
    @State private var store = CalendarStore.shared
    @State private var month = Calendar.current.startOfDay(for: Date())
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var expanded: String?
    @State private var choosing = false
    private let calendar = Calendar.current

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.access != .granted {
                accessCard
            } else {
                header
                if choosing {
                    calendarChooser
                } else {
                    monthGrid
                    Divider().opacity(0.4)
                    agenda
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if await store.ensureAccess() { store.load(month: month) }
        }
    }

    private var accessCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "calendar.badge.clock").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(store.access == .denied ? "Calendar access is off" : "Fluence needs access to your calendars").font(.headline)
            Text("Events stay in the Calendar app and iCloud. Fluence only reads them to show your day.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if store.access == .denied {
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                }
            } else {
                Button("Allow Access") { Task { await store.ensureAccess() } }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(month.formatted(.dateTime.month(.wide))).font(.system(size: 22, weight: .semibold, design: .rounded))
                Text(month.formatted(.dateTime.year())).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            nav(choosing ? "checkmark" : "line.3.horizontal.decrease.circle", choosing ? "Done choosing calendars" : "Choose calendars") {
                choosing.toggle()
            }
            .accessibilityIdentifier("calendar-choose")
            nav("chevron.left", "Previous month") { shift(-1) }
            Button("Today") {
                month = calendar.startOfDay(for: Date()); selected = month; store.load(month: month)
            }
            .controlSize(.small)
            .accessibilityIdentifier("calendar-today")
            nav("chevron.right", "Next month") { shift(1) }
        }
    }

    /// Which calendars show on the widget, grouped by account.
    private var calendarChooser: some View {
        let groups = Dictionary(grouping: store.calendars, by: \.account).sorted { $0.key < $1.key }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Show these calendars").font(.system(size: 13, weight: .semibold))
                ForEach(groups, id: \.key) { account, items in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(items) { item in
                            Button { store.setShown(item.id, !store.isShown(item.id)) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: store.isShown(item.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(eventColor(item.colorHex))
                                        .font(.system(size: 16))
                                    Text(item.title).font(.system(size: 13)).lineLimit(1)
                                    Spacer()
                                }
                                .padding(.vertical, 5).padding(.horizontal, 8)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("calendar-toggle-" + item.title)
                        }
                    }
                }
                if store.calendars.isEmpty { Text("No calendars found.").foregroundStyle(.secondary) }
            }
        }
        .scrollIndicators(.never)
    }

    private func nav(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 26).contentShape(Circle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func shift(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: month) else { return }
        month = next
        store.load(month: next)
    }

    private var monthGrid: some View {
        let days = gridDays()
        let symbols = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let ordered = Array(symbols[first...] + symbols[..<first])
        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<(days.count / 7), id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in dayCell(days[row * 7 + column]) }
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let isToday = calendar.isDateInToday(day)
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
        let events = store.events(on: day)
        return Button {
            selected = day
            expanded = nil
        } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 13, weight: isToday ? .bold : .regular, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : (isToday ? Color.accentColor : (inMonth ? Color.primary : Color.secondary.opacity(0.5))))
                    .frame(width: 28, height: 28)
                    .background {
                        if isSelected { Circle().fill(Color.accentColor.opacity(0.9)) }
                        else if isToday { Circle().strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.2) }
                    }
                HStack(spacing: 2) {
                    ForEach(Array(Set(events.compactMap(\.colorHex)).sorted().prefix(3)), id: \.self) { hex in
                        Circle().fill(eventColor(hex)).frame(width: 4, height: 4)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted) + (events.isEmpty ? "" : ", \(events.count) events"))
        .accessibilityIdentifier("calendar-day-" + day.formatted(.iso8601.year().month().day()))
    }

    private func gridDays() -> [Date] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let weekday = calendar.component(.weekday, from: interval.start)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        let start = calendar.date(byAdding: .day, value: -lead, to: interval.start) ?? interval.start
        let monthDays = calendar.dateComponents([.day], from: interval.start, to: interval.end).day ?? 30
        let rows = Int((Double(lead + monthDays) / 7).rounded(.up))
        return (0..<(rows * 7)).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private var agenda: some View {
        let events = store.events(on: selected)
        return VStack(alignment: .leading, spacing: 8) {
            Text(calendar.isDateInToday(selected) ? "Today" : selected.formatted(.dateTime.weekday(.wide).month().day()))
                .font(.system(size: 13, weight: .semibold))
            if events.isEmpty {
                Text("Nothing scheduled").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) { ForEach(events) { eventRow($0) } }
                }
                .scrollIndicators(.never)
            }
            HStack {
                Spacer()
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")) } label: {
                    Label("Open Calendar", systemImage: "arrow.up.forward.app").font(.caption)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }

    private func eventRow(_ event: CalendarEvent) -> some View {
        let isOpen = expanded == event.id
        return VStack(alignment: .leading, spacing: 6) {
            Button { expanded = isOpen ? nil : event.id } label: {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(eventColor(event.colorHex)).frame(width: 4, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).font(.system(size: 13, weight: .medium)).lineLimit(isOpen ? 3 : 1)
                        Text(event.timeText + (event.location.map { " · " + $0 } ?? ""))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if let join = event.joinURL {
                        Button { NSWorkspace.shared.open(join) } label: {
                            Label("Join", systemImage: "video.fill").font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9).frame(height: 24)
                                .background(Color.accentColor, in: Capsule()).foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("calendar-join")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.calendarTitle).font(.caption).foregroundStyle(.secondary)
                    if let notes = event.notes, !notes.isEmpty {
                        Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(6)
                    }
                }
                .padding(.leading, 14)
            }
        }
        .padding(8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
