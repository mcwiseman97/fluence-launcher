import AppKit
import SwiftUI

// MARK: - Token prompt

/// Shown when no token is saved or Canvas has rejected the saved one (BYU tokens can be short-lived).
struct CanvasTokenPrompt: View {
    let expired: Bool
    var note: String?
    @State private var store = CanvasStore.shared
    @State private var token = ""
    @State private var host = CanvasConfig.host
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        WDCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: expired ? "key.slash" : "key.horizontal").font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(expired ? WDStyle.warn : WDStyle.accent)
                    Text(expired ? "Your Canvas token expired" : "Connect Canvas").font(.system(size: 15, weight: .semibold))
                }
                Text(expired
                     ? "Canvas stopped accepting the saved token, so Fluence paused its requests. Create a new one in Canvas under Account → Settings → New Access Token, then paste it here."
                     : "Create an access token in Canvas under Account → Settings → New Access Token, then paste it here. It is kept in your Mac's Keychain and only ever sent to your school's Canvas.")
                    .font(.system(size: 12)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
                if let note { Text(note).font(.system(size: 12)).foregroundStyle(WDStyle.warn).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 6) {
                    Text("School").font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    WDField(prompt: "school.instructure.com", text: $host, mono: true, identifier: "canvas-host")
                }
                HStack(spacing: 6) {
                    SecureField("Paste access token", text: $token)
                        .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                        .onSubmit { save() }
                        .accessibilityIdentifier("canvas-token-field")
                    WDButton(title: working ? "Checking…" : "Save & Test", symbol: "checkmark.shield", prominent: true, id: "canvas-token-save") { save() }
                        .disabled(working || token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack(spacing: 8) {
                    WDButton(title: "Open Canvas Settings", symbol: "safari", id: "canvas-token-open") {
                        if let normalized = CanvasConfig.normalize(host) { CanvasConfig.host = normalized }
                        wdOpen(CanvasConfig.tokenSettingsURL)
                    }
                    if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(WDStyle.danger).fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 0)
                }
            }
        }
        .accessibilityIdentifier("canvas-token-prompt")
    }

    private func save() {
        guard let normalized = CanvasConfig.normalize(host) else { problem = "That doesn't look like a Canvas address (for example school.instructure.com)."; return }
        problem = nil; working = true
        let previousHost = CanvasConfig.host
        CanvasConfig.host = normalized
        let pasted = token
        Task {
            let error = await store.connect(token: pasted)
            working = false
            if let error { problem = error; CanvasConfig.host = previousHost; host = previousHost }
            else { token = "" }
        }
    }
}

// MARK: - Shared rows

struct CanvasCourseDot: View {
    let courseId: Int
    var body: some View { Circle().fill(CanvasFormat.color(for: courseId)).frame(width: 9, height: 9) }
}

/// One piece of work: course colour, name, course and due date, and its state.
struct CanvasAssignmentRow: View {
    let item: CanvasStore.DueItem
    var showCourse = true
    @Environment(CanvasNav.self) private var nav
    @State private var store = CanvasStore.shared

    var body: some View {
        let a = item.assignment
        Button { nav.go(.assignment(item.courseId, a.id.value)) } label: {
            HStack(spacing: 10) {
                CanvasCourseDot(courseId: item.courseId)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    HStack(spacing: 5) {
                        if showCourse { Text(store.shortName(item.courseId)).foregroundStyle(CanvasFormat.color(for: item.courseId)) }
                        Text(CanvasFormat.due(a.dueAt)).foregroundStyle(WDStyle.secondary)
                        if let pts = a.pointsPossible, pts > 0 { Text("· " + CanvasFormat.points(pts)).foregroundStyle(WDStyle.tertiary) }
                    }
                    .font(.system(size: 11.5)).lineLimit(1)
                }
                Spacer(minLength: 6)
                stateBadge(a)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(WDStyle.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .canvasHover(11)
        .accessibilityIdentifier("canvas-assignment-\(a.id.value)")
    }

    @ViewBuilder private func stateBadge(_ a: CanvasAssignment) -> some View {
        if a.isExcused { WDBadge(text: "Excused", tint: .secondary) }
        else if let score = a.submission?.score, a.submission?.workflowState == "graded" {
            WDBadge(text: CanvasStore.number(score) + (a.pointsPossible.map { "/" + CanvasStore.number($0) } ?? ""), tint: WDStyle.good)
        }
        else if a.isSubmitted { WDBadge(text: a.submission?.late == true ? "Submitted late" : "Submitted", tint: WDStyle.good) }
        else if a.isMissing { WDBadge(text: "Missing", tint: WDStyle.danger) }
        else if let due = a.dueAt, due.timeIntervalSinceNow < 86_400 { WDBadge(text: CanvasFormat.short(due), tint: WDStyle.warn) }
        else if let due = a.dueAt { WDBadge(text: CanvasFormat.short(due), tint: .secondary) }
    }
}

struct CanvasSectionTitle: View {
    let text: String
    var count: Int?
    var body: some View {
        HStack(spacing: 6) {
            WDLabel(text)
            if let count, count > 0 { WDBadge(text: "\(count)") }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }
}

struct CanvasStatTile: View {
    let value: String
    let label: String
    var tint: Color = .primary
    var symbol: String?
    var action: (() -> Void)?
    var body: some View {
        Button { action?() } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint) }
                    Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(tint)
                }
                Text(label).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("canvas-stat-" + label.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
}

struct CanvasLoadingNote: View {
    let phase: CanvasCourseData.Phase
    let empty: String
    let isEmpty: Bool
    var body: some View {
        switch phase {
        case .idle, .loading: HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Loading…").font(.callout).foregroundStyle(WDStyle.secondary) }.padding(.vertical, 20).frame(maxWidth: .infinity)
        case .forbidden(let why): Label(why, systemImage: "lock").font(.callout).foregroundStyle(WDStyle.secondary).padding(.vertical, 20).frame(maxWidth: .infinity)
        case .failed(let why): Label(why, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(WDStyle.warn).padding(.vertical, 20).frame(maxWidth: .infinity)
        case .loaded: if isEmpty { Text(empty).font(.callout).foregroundStyle(WDStyle.secondary).padding(.vertical, 20).frame(maxWidth: .infinity) }
        }
    }
}

/// Points due per day over the next two weeks, so a heavy week is visible before it arrives.
struct CanvasWorkloadChart: View {
    @State private var store = CanvasStore.shared
    var body: some View {
        let days = store.workload()
        let peak = max(days.map(\.points).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 6) {
            CanvasSectionTitle(text: "Workload · next 14 days")
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    VStack(spacing: 3) {
                        Text(day.count > 0 ? "\(day.count)" : " ").font(.system(size: 9, weight: .semibold)).foregroundStyle(WDStyle.secondary)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(day.count == 0 ? Color.primary.opacity(0.08) : (day.points / peak > 0.66 ? WDStyle.warn : WDStyle.accent))
                            .frame(height: max(4, 54 * day.points / peak))
                        Text(day.day.formatted(.dateTime.weekday(.narrow))).font(.system(size: 9)).foregroundStyle(WDStyle.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .help("\(day.day.formatted(date: .abbreviated, time: .omitted)): \(day.count) due, \(CanvasStore.number(day.points)) points")
                }
            }
            .frame(height: 86, alignment: .bottom)
            .padding(10)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        }
    }
}

// MARK: - Due soon

struct CanvasDueList: View {
    @State private var store = CanvasStore.shared
    @State private var range = 14
    @State private var course: Int?
    @State private var includeDone = false

    var body: some View {
        let items = store.dueSoon(within: range == 0 ? nil : range, includeSubmitted: includeDone).filter { course == nil || $0.courseId == course }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDSegmented(options: [(3, "3 days"), (7, "Week"), (14, "2 weeks"), (30, "Month"), (0, "All")], selection: $range, identifier: "canvas-range")
                Menu {
                    Button("All classes") { course = nil }
                    ForEach(store.visibleCourses) { c in Button(CanvasStore.shortName(c)) { course = c.id.value } }
                } label: { Label(course.map { store.shortName($0) } ?? "All classes", systemImage: "line.3.horizontal.decrease") }
                    .menuStyle(.button).buttonStyle(WDChipStyle()).menuIndicator(.hidden).fixedSize()
                Toggle("Include submitted", isOn: $includeDone).toggleStyle(.checkbox).font(.system(size: 12)).accessibilityIdentifier("canvas-include-done")
                Spacer(minLength: 0)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    if items.isEmpty {
                        WDEmpty(symbol: "checkmark.circle", title: "Nothing due", message: "No outstanding work in this range.").frame(height: 220)
                    }
                    ForEach(groupedDays(items), id: \.day) { group in
                        CanvasSectionTitle(text: group.day.formatted(.dateTime.weekday(.wide).month().day()), count: group.items.count)
                        ForEach(group.items) { CanvasAssignmentRow(item: $0) }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
    }

    private func groupedDays(_ items: [CanvasStore.DueItem]) -> [(day: Date, items: [CanvasStore.DueItem])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.due) }
        return grouped.keys.sorted().map { ($0, grouped[$0]!) }
    }
}

// MARK: - Missing

struct CanvasMissingList: View {
    @State private var store = CanvasStore.shared
    var body: some View {
        let items = store.missing
        ScrollView {
            LazyVStack(spacing: 6) {
                if items.isEmpty {
                    WDEmpty(symbol: "checkmark.seal", title: "Nothing missing", message: "You're caught up in every class.").frame(height: 240)
                } else {
                    WDCard {
                        Label("\(items.count) past due and not turned in. Open one to see what's needed; your teacher may still accept late work.", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    }
                }
                ForEach(items) { CanvasAssignmentRow(item: $0) }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

// MARK: - Activity (change detector)

struct CanvasActivityView: View {
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if store.changes.isEmpty {
                    WDEmpty(symbol: "bell", title: "No changes yet", message: "New grades, announcements, assignments and moved due dates show up here after each refresh.").frame(height: 240)
                }
                ForEach(store.changes) { change in
                    Button {
                        if let link = change.link, let url = URL(string: link), url.host == CanvasConfig.host { wdOpen(url) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: symbol(change.kind)).frame(width: 22).foregroundStyle(tint(change.kind))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(change.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(change.detail).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(change.date.formatted(.relative(presentation: .named))).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }

    private func symbol(_ kind: CanvasStore.Change.Kind) -> String {
        switch kind {
        case .grade: "checkmark.seal.fill"
        case .announcement: "megaphone.fill"
        case .assignment: "doc.badge.plus"
        case .dueMoved: "calendar.badge.exclamationmark"
        case .missing: "exclamationmark.triangle.fill"
        case .message: "envelope.fill"
        }
    }
    private func tint(_ kind: CanvasStore.Change.Kind) -> Color {
        switch kind {
        case .grade: WDStyle.good
        case .missing: WDStyle.danger
        case .dueMoved: WDStyle.warn
        default: WDStyle.accent
        }
    }
}
