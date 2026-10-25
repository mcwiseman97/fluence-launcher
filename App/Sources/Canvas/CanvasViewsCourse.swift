import AppKit
import SwiftUI

// MARK: - Write actions (each behind its own switch in Settings, each confirmed)

@MainActor
enum CanvasWrites {
    static func enabled(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    /// Marks a to-do as done in the Canvas planner (reversible in Canvas).
    static func markComplete(assignment: Int, complete: Bool) async -> String? {
        do {
            _ = try await CanvasClient.shared.writeForm("POST", "/api/v1/planner/overrides", fields: [
                ("plannable_type", "assignment"), ("plannable_id", String(assignment)), ("marked_complete", complete ? "true" : "false")])
            return nil
        } catch { return (error as? CanvasError)?.errorDescription ?? error.localizedDescription }
    }

    static func reply(conversation: Int, body: String) async -> String? {
        do {
            _ = try await CanvasClient.shared.writeForm("POST", "/api/v1/conversations/\(conversation)/add_message", fields: [("body", body)])
            return nil
        } catch { return (error as? CanvasError)?.errorDescription ?? error.localizedDescription }
    }

    static func submitText(course: Int, assignment: Int, body: String) async -> String? {
        do {
            _ = try await CanvasClient.shared.writeForm("POST", "/api/v1/courses/\(course)/assignments/\(assignment)/submissions", fields: [
                ("submission[submission_type]", "online_text_entry"), ("submission[body]", body)])
            return nil
        } catch { return (error as? CanvasError)?.errorDescription ?? error.localizedDescription }
    }

    static func submitURL(course: Int, assignment: Int, url: String) async -> String? {
        do {
            _ = try await CanvasClient.shared.writeForm("POST", "/api/v1/courses/\(course)/assignments/\(assignment)/submissions", fields: [
                ("submission[submission_type]", "online_url"), ("submission[url]", url)])
            return nil
        } catch { return (error as? CanvasError)?.errorDescription ?? error.localizedDescription }
    }
}

// MARK: - One class

struct CanvasCourseView: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav

    private var data: CanvasCourseData { store.detail(courseId) }

    var body: some View {
        @Bindable var nav = nav
        let course = store.course(courseId)
        let tint = CanvasFormat.color(for: courseId)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    CanvasGradeRing(percent: course?.currentScore, size: 50)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course?.title ?? "Class").font(.system(size: 17, weight: .bold, design: .rounded)).lineLimit(2)
                        Text([course?.term?.name, course?.teachers?.first?.label].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    WDButton(title: "Open in Canvas", symbol: "safari", id: "canvas-course-open") { wdOpen(CanvasConfig.baseURL.appending(path: "courses/\(courseId)")) }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(tabs) { tab in
                            let selected = nav.courseTab == tab
                            Button { withAnimation(.smooth(duration: 0.18)) { nav.courseTab = tab; nav.path.removeAll() } } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: tab.symbol).font(.system(size: 11, weight: .semibold))
                                    Text(tab.title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                                .background(Capsule().fill(selected ? tint : Color.primary.opacity(0.07)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("canvas-coursetab-" + tab.rawValue)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            .padding(12)
            .background(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 0.9))

            Group {
                switch nav.courseTab {
                case .home: CanvasCourseHome(courseId: courseId)
                case .assignments: CanvasCourseAssignments(courseId: courseId)
                case .grades: CanvasCourseGrades(courseId: courseId)
                case .modules: CanvasModulesView(courseId: courseId)
                case .announcements: CanvasAnnouncementsView(courseId: courseId)
                case .discussions: CanvasDiscussionsView(courseId: courseId)
                case .pages: CanvasPagesView(courseId: courseId)
                case .files: CanvasFilesView(courseId: courseId)
                case .quizzes: CanvasQuizzesView(courseId: courseId)
                case .people: CanvasPeopleView(courseId: courseId)
                case .groups: CanvasGroupsView(courseId: courseId)
                case .syllabus: CanvasSyllabusView(courseId: courseId)
                }
            }
            .id(nav.courseTab)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(.smooth(duration: 0.18), value: nav.courseTab)
        .task { await data.load(.tabs) }
    }

    private var tabs: [CanvasCourseTab] { data.availableTabs }
}

struct CanvasCourseHome: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @Environment(CanvasNav.self) private var nav

    var body: some View {
        let course = store.course(courseId)
        let upcoming = store.dueSoon(within: 21).filter { $0.courseId == courseId }
        let missing = store.missing.filter { $0.courseId == courseId }
        let news = store.announcements.filter { $0.courseID == courseId }
        let graded = store.recentlyGraded.filter { $0.courseId == courseId }
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CanvasStatTile(value: CanvasGradeCalc.percentText(course?.currentScore).replacingOccurrences(of: ".0%", with: "%"), label: course?.currentScore == nil ? "Grade not shown" : (course?.currentGrade.map { "Grade · \($0)" } ?? "Current grade"),
                                   tint: CanvasFormat.gradeColor(course?.currentScore), symbol: "chart.bar") { withAnimation { nav.courseTab = .grades } }
                    CanvasStatTile(value: "\(upcoming.count)", label: "Due in 3 weeks", symbol: "calendar") { withAnimation { nav.courseTab = .assignments } }
                    CanvasStatTile(value: "\(missing.count)", label: "Missing", tint: missing.isEmpty ? .primary : WDStyle.danger, symbol: "exclamationmark.triangle") { withAnimation { nav.courseTab = .assignments } }
                    CanvasStatTile(value: "\(news.filter(\.isUnread).count)", label: "Unread news", symbol: "megaphone") { withAnimation { nav.courseTab = .announcements } }
                }
                if !missing.isEmpty {
                    CanvasSectionTitle(text: "Missing", count: missing.count)
                    ForEach(missing.prefix(4)) { CanvasAssignmentRow(item: $0, showCourse: false) }
                }
                CanvasSectionTitle(text: "Next up", count: upcoming.count)
                if upcoming.isEmpty { Text("Nothing due in the next three weeks.").font(.callout).foregroundStyle(WDStyle.secondary).padding(.vertical, 8) }
                ForEach(upcoming.prefix(6)) { CanvasAssignmentRow(item: $0, showCourse: false) }
                if !news.isEmpty {
                    CanvasSectionTitle(text: "Announcements")
                    ForEach(news.prefix(2)) { CanvasAnnouncementRow(topic: $0) }
                }
                if !graded.isEmpty {
                    CanvasSectionTitle(text: "Recently graded")
                    ForEach(graded.prefix(3)) { CanvasAssignmentRow(item: $0, showCourse: false) }
                }
                CanvasSectionTitle(text: "Explore")
                VStack(spacing: 8) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        ForEach(store.detail(courseId).availableTabs.filter { ![.home, .assignments, .grades, .announcements].contains($0) }, id: \.self) { tab in
                            Button { withAnimation(.smooth(duration: 0.18)) { nav.courseTab = tab } } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: tab.symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(CanvasFormat.color(for: courseId))
                                    Text(tab.title).font(.system(size: 12, weight: .medium))
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).canvasHover(12)
                            .accessibilityIdentifier("canvas-explore-" + tab.rawValue)
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }
}

struct CanvasCourseAssignments: View {
    let courseId: Int
    @State private var store = CanvasStore.shared
    @State private var filter = Filter.upcoming
    enum Filter: Hashable { case upcoming, todo, graded, all }

    var body: some View {
        let all = (store.assignments[courseId] ?? []).map { CanvasStore.DueItem(assignment: $0, courseId: courseId) }
        let items: [CanvasStore.DueItem] = {
            switch filter {
            case .upcoming: all.filter { ($0.assignment.dueAt ?? .distantPast) >= Date() }.sorted { $0.due < $1.due }
            case .todo: all.filter { $0.assignment.isOutstanding }.sorted { ($0.assignment.dueAt ?? .distantFuture) < ($1.assignment.dueAt ?? .distantFuture) }
            case .graded: all.filter { $0.assignment.submission?.score != nil }.sorted { ($0.assignment.submission?.gradedAt ?? .distantPast) > ($1.assignment.submission?.gradedAt ?? .distantPast) }
            case .all: all.sorted { ($0.assignment.dueAt ?? .distantFuture) < ($1.assignment.dueAt ?? .distantFuture) }
            }
        }()
        VStack(spacing: 8) {
            WDSegmented(options: [(Filter.upcoming, "Upcoming"), (.todo, "To do"), (.graded, "Graded"), (.all, "All")], selection: $filter, identifier: "canvas-afilter")
                .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                LazyVStack(spacing: 6) {
                    if items.isEmpty { Text("Nothing here.").font(.callout).foregroundStyle(WDStyle.secondary).padding(.vertical, 30) }
                    ForEach(items) { CanvasAssignmentRow(item: $0, showCourse: false) }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
        }
    }
}

// MARK: - Assignment

struct CanvasAssignmentView: View {
    let courseId: Int
    let assignmentId: Int
    @State private var store = CanvasStore.shared
    @State private var detail: CanvasAssignment?
    @State private var submission: CanvasSubmission?
    @State private var error: String?
    @State private var loading = true
    @State private var status: String?
    @State private var showSubmit = false
    @Environment(\.wdWindowed) private var windowed
    @Environment(LauncherNavigation.self) private var navigation

    private var cached: CanvasAssignment? { store.assignments[courseId]?.first { $0.id.value == assignmentId } }
    private var assignment: CanvasAssignment? { detail ?? cached }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let a = assignment {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(a.title).font(.system(size: 18, weight: .semibold)).textSelection(.enabled)
                        HStack(spacing: 8) {
                            CanvasCourseDot(courseId: courseId)
                            Text(store.shortName(courseId)).foregroundStyle(CanvasFormat.color(for: courseId))
                            if a.dueAt != nil {
                                Text("Due " + CanvasFormat.due(a.dueAt))
                                if let due = a.dueAt, !a.isSubmitted { Text("(\(CanvasFormat.countdown(due)))").foregroundStyle(WDStyle.tertiary) }
                            } else { Text("No due date") }
                            if let pts = a.pointsPossible { Text("· " + CanvasFormat.points(pts)).foregroundStyle(WDStyle.tertiary) }
                        }
                        .font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    }
                    statusCard(a)
                    actions(a)
                    if let status { Text(status).font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
                    if !a.types.isEmpty && a.needsSubmission {
                        Label("Submit via: " + a.types.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", "), systemImage: "tray.and.arrow.up")
                            .font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
                    }
                    CanvasSectionTitle(text: "Instructions")
                    WDCard { CanvasRichText(html: a.description, empty: loading ? "Loading…" : "No instructions were posted.") }
                    if let rubric = a.rubric, !rubric.isEmpty { rubricView(rubric, a) }
                    comments
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                } else {
                    WDEmpty(symbol: "doc", title: "Couldn't load this assignment", message: error ?? "It may have been removed.")
                }
                if let error, assignment != nil { Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(WDStyle.warn) }
            }
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        .task { await load() }
        .sheet(isPresented: $showSubmit) {
            if let a = assignment { CanvasSubmitSheet(courseId: courseId, assignment: a) { message in status = message; Task { await load(); await store.refresh(force: true) } } }
        }
    }

    private func load() async {
        loading = true
        do {
            detail = try await store.detail(courseId).assignmentDetail(assignmentId)
            detail?.courseId = CanvasID(courseId)
            submission = detail?.submission
        } catch {
            if let canvas = error as? CanvasError { store.handle(canvas); self.error = canvas.errorDescription }
            else if !(error is CancellationError) { self.error = error.localizedDescription }
        }
        loading = false
    }

    @ViewBuilder private func statusCard(_ a: CanvasAssignment) -> some View {
        let s = submission ?? a.submission
        WDCard {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("STATUS").font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary)
                    if a.isExcused { Text("Excused").font(.system(size: 14, weight: .semibold)) }
                    else if s?.workflowState == "graded", s?.score != nil { Text("Graded").font(.system(size: 14, weight: .semibold)).foregroundStyle(WDStyle.good) }
                    else if a.isSubmitted { Text(s?.late == true ? "Submitted late" : "Submitted").font(.system(size: 14, weight: .semibold)).foregroundStyle(WDStyle.good) }
                    else if a.isMissing { Text("Missing").font(.system(size: 14, weight: .semibold)).foregroundStyle(WDStyle.danger) }
                    else if !a.needsSubmission { Text("Nothing to submit").font(.system(size: 14, weight: .semibold)) }
                    else { Text("Not submitted").font(.system(size: 14, weight: .semibold)) }
                    if let at = s?.submittedAt { Text("on " + at.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
                }
                Spacer(minLength: 0)
                if let score = s?.score {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("SCORE").font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary)
                        Text(CanvasStore.number(score) + (a.pointsPossible.map { " / " + CanvasStore.number($0) } ?? ""))
                            .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                        if let pts = a.pointsPossible, pts > 0 { Text(String(format: "%.0f%%", score / pts * 100)).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func actions(_ a: CanvasAssignment) -> some View {
        HStack(spacing: 8) {
            if let link = a.htmlUrl, let url = URL(string: link) { WDButton(title: "Open in Canvas", symbol: "safari", prominent: true, id: "canvas-assignment-open") { wdOpen(url) } }
            if CanvasWrites.enabled(CanvasStore.Key.writeComplete), !a.isSubmitted {
                WDButton(title: "Mark Done", symbol: "checkmark.circle", id: "canvas-mark-done") {
                    wdConfirm(navigation, windowed: windowed, title: "Mark “\(a.title)” as done?", message: "This ticks it off in your Canvas to-do list. Nothing is submitted to your teacher, and you can undo it in Canvas.", confirmTitle: "Mark Done") {
                        Task { status = await CanvasWrites.markComplete(assignment: assignmentId, complete: true) ?? "Marked done in your Canvas to-do list." }
                    }
                }
            }
            if CanvasWrites.enabled(CanvasStore.Key.writeSubmit), a.needsSubmission, !a.isExcused, a.types.contains(where: { $0 == "online_text_entry" || $0 == "online_url" }) {
                WDButton(title: a.isSubmitted ? "Resubmit" : "Submit", symbol: "tray.and.arrow.up", id: "canvas-submit") { showSubmit = true }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func rubricView(_ rubric: [CanvasRubricCriterion], _ a: CanvasAssignment) -> some View {
        let assessment = (submission ?? a.submission)?.rubricAssessment ?? [:]
        CanvasSectionTitle(text: "Rubric")
        VStack(spacing: 6) {
            ForEach(rubric) { criterion in
                let entry = criterion.id.flatMap { assessment[$0] }
                WDCard {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(criterion.description ?? "Criterion").font(.system(size: 13, weight: .semibold))
                            Spacer()
                            if let points = entry?.points { Text(CanvasStore.number(points) + " / " + CanvasStore.number(criterion.points ?? 0)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(WDStyle.good) }
                            else if let max = criterion.points { Text("\(CanvasStore.number(max)) pts").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
                        }
                        if let long = criterion.longDescription, !long.isEmpty { Text(long).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                        HStack(spacing: 5) {
                            ForEach(criterion.ratings ?? []) { rating in
                                let chosen = entry?.ratingId == rating.id || (entry?.ratingId == nil && entry?.points != nil && entry?.points == rating.points)
                                VStack(spacing: 1) {
                                    Text(rating.description ?? "").font(.system(size: 10.5)).lineLimit(2).multilineTextAlignment(.center)
                                    Text(CanvasStore.number(rating.points ?? 0)).font(.system(size: 10.5, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 4).padding(.horizontal, 3)
                                .background(RoundedRectangle(cornerRadius: 7).fill(chosen ? WDStyle.accent.opacity(0.22) : Color.primary.opacity(0.05)))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(chosen ? WDStyle.accent : .clear, lineWidth: 1.2))
                            }
                        }
                        if let comment = entry?.comments, !comment.isEmpty { Label(comment, systemImage: "text.bubble").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var comments: some View {
        let list = (submission ?? assignment?.submission)?.submissionComments ?? []
        if !list.isEmpty {
            CanvasSectionTitle(text: "Feedback", count: list.count)
            ForEach(list, id: \.stableID) { comment in
                WDCard {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(comment.authorName ?? comment.author?.label ?? "Teacher").font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if let at = comment.createdAt { Text(at.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary) }
                        }
                        Text(comment.comment ?? "").font(.system(size: 12.5)).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

/// Submitting is a one-way action, so it has its own sheet and a final confirmation naming the assignment.
struct CanvasSubmitSheet: View {
    let courseId: Int
    let assignment: CanvasAssignment
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "online_text_entry"
    @State private var text = ""
    @State private var link = ""
    @State private var confirming = false
    @State private var working = false
    @State private var problem: String?

    private var modes: [(String, String)] {
        var list: [(String, String)] = []
        if assignment.types.contains("online_text_entry") { list.append(("online_text_entry", "Text")) }
        if assignment.types.contains("online_url") { list.append(("online_url", "Website URL")) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Submit “\(assignment.title)”").font(.title3.weight(.semibold))
            if modes.count > 1 { WDSegmented(options: modes, selection: $mode, identifier: "canvas-submit-mode") }
            if mode == "online_text_entry" {
                TextEditor(text: $text).font(.system(size: 13)).frame(minHeight: 180)
                    .padding(6).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("canvas-submit-text")
            } else {
                WDField(prompt: "https://", text: $link, mono: true, identifier: "canvas-submit-url")
            }
            Text("This sends your work to your teacher through Canvas. Check it over first: you may not be able to take it back.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(working ? "Submitting…" : "Submit…") { confirming = true }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(working || (mode == "online_text_entry" ? text.wdTrimmed.isEmpty : URL(string: link.wdTrimmed)?.scheme?.hasPrefix("http") != true))
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { mode = modes.first?.0 ?? "online_text_entry" }
        .confirmationDialog("Submit to \(assignment.title)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Submit Now", role: .destructive) { submit() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your teacher will see this submission.") }
    }

    private func submit() {
        working = true; problem = nil
        Task {
            let error = mode == "online_text_entry"
                ? await CanvasWrites.submitText(course: courseId, assignment: assignment.id.value, body: text)
                : await CanvasWrites.submitURL(course: courseId, assignment: assignment.id.value, url: link.wdTrimmed)
            working = false
            if let error { problem = error } else { done("Submitted."); dismiss() }
        }
    }
}
