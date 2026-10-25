import SwiftUI

/// The home screen: what matters today and next, across every class, with a card for each class to dive into.
struct CanvasDashboard: View {
    @State private var store = CanvasStore.shared
    @State private var showAllUpcoming = false
    @Environment(CanvasNav.self) private var nav
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        ScrollView {
            if windowed {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) { greeting; stats; attention; upcoming }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: 12) { classes(vertical: true); CanvasWorkloadChart(); news; graded }
                        .frame(width: 330, alignment: .topLeading)
                }
                .padding(.bottom, 24)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    greeting; stats; classes(vertical: false); attention; upcoming; news; graded
                }
                .padding(.bottom, 24)
            }
        }
        .scrollIndicators(.never)
    }

    // MARK: Greeting and numbers

    private var greeting: some View {
        let today = store.todayItems.filter { !$0.assignment.isSubmitted }
        let missing = store.missing.count
        return VStack(alignment: .leading, spacing: 3) {
            Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.system(size: windowed ? 24 : 20, weight: .bold, design: .rounded))
            Text(summary(today: today.count, missing: missing)).font(.system(size: 13)).foregroundStyle(WDStyle.secondary)
        }
        .padding(.top, 2)
    }

    private func summary(today: Int, missing: Int) -> String {
        var parts: [String] = []
        if today > 0 { parts.append("\(today) due today") }
        let week = store.dueSoon(within: 7).count - today
        if week > 0 { parts.append("\(week) more this week") }
        if missing > 0 { parts.append("\(missing) missing") }
        if parts.isEmpty { return store.courses.isEmpty ? "Loading your classes…" : "You're all caught up. Nothing is due in the next week." }
        return parts.joined(separator: " · ")
    }

    private var stats: some View {
        HStack(spacing: 8) {
            CanvasStatTile(value: "\(store.todayItems.filter { !$0.assignment.isSubmitted }.count)", label: "Due today", tint: WDStyle.accent, symbol: "sun.max") { nav.go(.dueList) }
            CanvasStatTile(value: "\(store.dueSoon(within: 7).count)", label: "This week", symbol: "calendar") { nav.go(.dueList) }
            CanvasStatTile(value: "\(store.missing.count)", label: "Missing", tint: store.missing.isEmpty ? .primary : WDStyle.danger, symbol: "exclamationmark.triangle") { nav.go(.missingList) }
            CanvasStatTile(value: "\(store.unreadMessages + store.unreadAnnouncements.count)", label: "Unread", tint: store.unreadMessages + store.unreadAnnouncements.count > 0 ? WDStyle.accent : .primary, symbol: "tray") { nav.select(.inbox) }
        }
    }

    // MARK: Classes

    @ViewBuilder private func classes(vertical: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CanvasSectionTitle(text: "Your classes")
            if store.visibleCourses.isEmpty {
                Text(store.refreshing ? "Loading…" : "No classes to show.").font(.callout).foregroundStyle(WDStyle.secondary)
            } else if vertical {
                VStack(spacing: 8) { ForEach(store.visibleCourses) { CanvasClassCard(course: $0, wide: true) } }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) { ForEach(store.visibleCourses) { CanvasClassCard(course: $0, wide: false) } }
                        .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
            }
        }
    }

    // MARK: Needs attention

    @ViewBuilder private var attention: some View {
        let missing = store.missing
        let today = store.todayItems.filter { !$0.assignment.isSubmitted }
        if !missing.isEmpty || !today.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !today.isEmpty {
                    CanvasSectionTitle(text: "Due today", count: today.count)
                    ForEach(today) { CanvasAssignmentRow(item: $0) }
                }
                if !missing.isEmpty {
                    CanvasSectionTitle(text: "Missing", count: missing.count)
                    ForEach(missing.prefix(3)) { CanvasAssignmentRow(item: $0) }
                    if missing.count > 3 { WDButton(title: "See all \(missing.count) missing", symbol: "arrow.right", id: "canvas-all-missing") { nav.go(.missingList) } }
                }
            }
        }
    }

    // MARK: Coming up, grouped by day

    @ViewBuilder private var upcoming: some View {
        let todayIDs = Set(store.todayItems.map(\.id))
        let items = store.dueSoon(within: showAllUpcoming ? 30 : 10).filter { !todayIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: 6) {
            CanvasSectionTitle(text: showAllUpcoming ? "Next 30 days" : "Coming up", count: items.count)
            if items.isEmpty {
                WDEmpty(symbol: "party.popper", title: "Nothing coming up", message: "Enjoy the quiet. Fluence will tell you when something new shows up.").frame(height: 150)
            }
            ForEach(groups(items), id: \.day) { group in
                Text(label(for: group.day)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WDStyle.secondary).padding(.top, 4)
                ForEach(group.items) { CanvasAssignmentRow(item: $0) }
            }
            HStack(spacing: 8) {
                if !items.isEmpty || !showAllUpcoming {
                    WDButton(title: showAllUpcoming ? "Show less" : "Show the next 30 days", symbol: showAllUpcoming ? "chevron.up" : "chevron.down", id: "canvas-toggle-upcoming") {
                        withAnimation(.smooth(duration: 0.2)) { showAllUpcoming.toggle() }
                    }
                }
                WDButton(title: "Filter by class", symbol: "line.3.horizontal.decrease", id: "canvas-all-due") { nav.go(.dueList) }
            }
            .padding(.top, 4)
        }
    }

    private func groups(_ items: [CanvasStore.DueItem]) -> [(day: Date, items: [CanvasStore.DueItem])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.due) }
        return grouped.keys.sorted().map { ($0, grouped[$0]!) }
    }

    private func label(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    // MARK: Side sections

    @ViewBuilder private var news: some View {
        let latest = store.announcements.prefix(3)
        if !latest.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                CanvasSectionTitle(text: "Latest announcements", count: store.unreadAnnouncements.count)
                ForEach(Array(latest)) { CanvasAnnouncementRow(topic: $0) }
            }
        }
    }

    @ViewBuilder private var graded: some View {
        let recent = store.recentlyGraded.prefix(3)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                CanvasSectionTitle(text: "Recently graded")
                ForEach(Array(recent)) { CanvasAssignmentRow(item: $0) }
            }
        }
    }
}

/// A class at a glance: its colour, grade ring, next deadline and anything missing. Click to open the class.
struct CanvasClassCard: View {
    let course: CanvasCourse
    let wide: Bool
    @State private var store = CanvasStore.shared
    @State private var hovering = false
    @Environment(CanvasNav.self) private var nav

    var body: some View {
        let id = course.id.value
        let tint = CanvasFormat.color(for: id)
        let missing = store.missing.filter { $0.courseId == id }.count
        let next = store.dueSoon(within: 30).first { $0.courseId == id }
        Button { withAnimation(.smooth(duration: 0.2)) { nav.openCourse(id) } } label: {
            HStack(spacing: 11) {
                CanvasGradeRing(percent: course.currentScore, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(CanvasStore.shortName(course)).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        if missing > 0 { WDBadge(text: "\(missing) missing", tint: WDStyle.danger) }
                    }
                    Text(next.map { "Next: \($0.assignment.title)" } ?? "Nothing due soon").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                    Text(next.map { CanvasFormat.due($0.due) } ?? (course.currentScore == nil ? "Grade not shown" : (course.currentGrade ?? "")))
                        .font(.system(size: 11)).foregroundStyle(tint).lineLimit(1)
                }
                if wide { Spacer(minLength: 2) }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(width: wide ? nil : 250, alignment: .leading)
            .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
            .background(tint.opacity(hovering ? 0.2 : 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4).padding(.vertical, 12).padding(.leading, 3) }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(hovering ? 0.55 : 0.28), lineWidth: 0.9))
            .scaleEffect(hovering ? 1.012 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .accessibilityIdentifier("canvas-class-card-\(id)")
    }
}
