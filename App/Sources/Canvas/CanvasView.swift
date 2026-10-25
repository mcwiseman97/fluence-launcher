import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let canvas = LauncherTool(
        id: "canvas", title: "Canvas",
        summary: "Your Canvas classes in the launcher: a dashboard for today and what's coming, then a view for each class with assignments, grades and a what-if calculator, modules, announcements, files and more, with deadline alerts",
        symbol: "graduationcap", tint: .orange,
        keywords: ["canvas", "lms", "school", "class", "classes", "course", "courses", "assignment", "assignments", "homework", "due", "deadline",
                   "grades", "gpa", "byu", "byu-idaho", "instructure", "syllabus", "announcements", "missing", "quiz", "professor", "teacher", "student"],
        screen: { dismiss in AnyView(CanvasLMSView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(CanvasOptions()) },
        jarvis: [.canvasDue, .canvasGrades, .canvasMissing, .canvasAnnouncements, .canvasSearch, .canvasRefresh]
    )
}

@MainActor
enum CanvasWindow {
    private static let window = ToolWindow(
        title: "Canvas", size: NSSize(width: 1180, height: 780), minSize: NSSize(width: 860, height: 520),
        autosaveName: "FluenceCanvasWindow"
    ) { close in AnyView(CanvasLMSView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

// MARK: - Navigation

/// The few things that span every class. Each class has its own view (`CanvasNav.courseId`).
enum CanvasSection: String, CaseIterable, Identifiable, Hashable {
    case dashboard, calendar, inbox, search, activity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .calendar: "Calendar"
        case .inbox: "Inbox"
        case .search: "Search"
        case .activity: "Activity"
        }
    }
    var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .calendar: "calendar"
        case .inbox: "tray"
        case .search: "magnifyingglass"
        case .activity: "bell"
        }
    }
    /// A letter that jumps straight there when no text field has the keyboard.
    var key: Character {
        switch self { case .dashboard: "d"; case .calendar: "c"; case .inbox: "i"; case .search: "s"; case .activity: "a" }
    }
}

enum CanvasCourseTab: String, CaseIterable, Identifiable, Hashable {
    case home, assignments, grades, modules, announcements, discussions, pages, files, quizzes, people, groups, syllabus
    var id: String { rawValue }
    var title: String { self == .home ? "Overview" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .home: "rectangle.grid.2x2"
        case .assignments: "doc.text"
        case .grades: "chart.bar.xaxis"
        case .modules: "square.stack.3d.up"
        case .announcements: "megaphone"
        case .discussions: "bubble.left.and.bubble.right"
        case .pages: "doc.plaintext"
        case .files: "folder"
        case .quizzes: "questionmark.circle"
        case .people: "person.2"
        case .groups: "person.3"
        case .syllabus: "list.bullet.rectangle"
        }
    }
}

enum CanvasRoute: Hashable {
    case course(Int, CanvasCourseTab)
    case assignment(Int, Int)
    case announcement(Int)
    case conversation(Int)
    case topic(Int, Int)
    case page(Int, String)
    case dueList
    case missingList
}

@MainActor
@Observable
final class CanvasNav {
    var section: CanvasSection = .dashboard
    /// The class being looked at, or nil for the dashboard and the global pages.
    var courseId: Int?
    var courseTab: CanvasCourseTab = .home
    var path: [CanvasRoute] = []
    var query = ""

    /// Test runs: `FLUENCE_CANVAS_START=course:0:grades` (or `inbox`, `calendar`…) opens a screen at launch.
    init() {
        guard let start = ProcessInfo.processInfo.environment["FLUENCE_CANVAS_START"] else { return }
        let parts = start.split(separator: ":").map(String.init)
        if parts.first == "course", parts.count >= 2, let index = Int(parts[1]) {
            let courses = CanvasStore.shared.visibleCourses
            CanvasStore.shared.loadIfNeeded()
            let list = CanvasStore.shared.visibleCourses
            if list.indices.contains(index) {
                courseId = list[index].id.value
                courseTab = parts.count > 2 ? (CanvasCourseTab(rawValue: parts[2]) ?? .home) : .home
            }
            _ = courses
        } else if let section = CanvasSection(rawValue: start) { self.section = section }
    }

    /// A stable name for what is on screen, so transitions play when it changes.
    var screenKey: String {
        let base = courseId.map { "course-\($0)-\(courseTab.rawValue)" } ?? section.rawValue
        return base + (path.last.map { "/\($0.hashValue)" } ?? "")
    }

    func go(_ route: CanvasRoute) {
        if case .course(let id, let tab) = route { openCourse(id, tab); return }
        path.append(route)
    }
    func back() { if !path.isEmpty { path.removeLast() } }
    func select(_ section: CanvasSection) { self.section = section; courseId = nil; path.removeAll() }
    func openCourse(_ id: Int, _ tab: CanvasCourseTab = .home) { courseId = id; courseTab = tab; path.removeAll() }
}

// MARK: - Root

struct CanvasLMSView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var store = CanvasStore.shared
    @State private var nav = CanvasNav()
    @Environment(\.wdWindowed) private var windowed
    @Namespace private var selection
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            header
            if store.needsToken {
                CanvasTokenPrompt(expired: store.connection == .expired, note: store.tokenProblemNote).padding(.bottom, 4)
            }
            if !(store.needsToken && store.courses.isEmpty) {
                if embedded { compact } else { wide }
            } else {
                Spacer(minLength: 0)
            }
        }
        .environment(nav)
        .wdRoot()
        .toolbar(.hidden)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .onAppear {
            store.loadIfNeeded()
            store.refreshIfStale()
            focused = true
            consumePendingRoute()
        }
        .onChange(of: nav.section) { _, section in if section == .inbox { store.refreshIfStale(maxAge: 120) } }
        .onChange(of: store.pendingRoute) { _, _ in consumePendingRoute() }
    }

    /// Opens what the notch (or anything else) asked for.
    private func consumePendingRoute() {
        guard let route = store.pendingRoute else { return }
        store.pendingRoute = nil
        withAnimation(.smooth(duration: 0.2)) {
            if case .assignment(let course, _) = route { nav.openCourse(course, .assignments) }
            nav.go(route)
        }
    }

    // MARK: Keyboard (only when no text field has the keys)

    private var order: [Int?] { [nil] + store.visibleCourses.map { Optional($0.id.value) } }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !press.modifiers.contains(.command), !press.modifiers.contains(.control) else { return .ignored }
        switch press.key {
        case .escape:
            if !nav.path.isEmpty { withAnimation(.smooth(duration: 0.18)) { nav.back() }; return .handled }
            return .ignored
        case .leftArrow, .rightArrow:
            let step = press.key == .rightArrow ? 1 : -1
            if press.modifiers.contains(.shift), nav.courseId != nil {
                let tabs = CanvasCourseTab.allCases
                if let i = tabs.firstIndex(of: nav.courseTab) { withAnimation(.smooth(duration: 0.18)) { nav.courseTab = tabs[(i + step + tabs.count) % tabs.count]; nav.path.removeAll() } }
                return .handled
            }
            let index = order.firstIndex(of: nav.courseId) ?? 0
            let target = order[(index + step + order.count) % order.count]
            withAnimation(.smooth(duration: 0.18)) { if let target { nav.openCourse(target) } else { nav.select(.dashboard) } }
            return .handled
        default: break
        }
        let char = press.characters.lowercased()
        if let digit = Int(char), digit >= 1, digit <= 9 {
            let courses = store.visibleCourses
            withAnimation(.smooth(duration: 0.18)) {
                if digit == 1 { nav.select(.dashboard) } else if courses.indices.contains(digit - 2) { nav.openCourse(courses[digit - 2].id.value) }
            }
            return .handled
        }
        if let section = CanvasSection.allCases.first(where: { String($0.key) == char }) {
            withAnimation(.smooth(duration: 0.18)) { nav.select(section) }
            return .handled
        }
        if char == "r" { Task { await store.refresh(force: true) }; return .handled }
        return .ignored
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if !nav.path.isEmpty {
                WDIconButton(symbol: "chevron.left", label: "Back") { withAnimation(.smooth(duration: 0.18)) { nav.back() } }
            } else if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(store.connection == .expired ? WDStyle.warn : WDStyle.secondary).lineLimit(1)
                    .accessibilityIdentifier("canvas-subtitle")
            }
            Spacer(minLength: 6)
            if store.isConfigured && store.connection != .expired {
                if embedded { OpenInWindowButton(title: "Open Canvas", identifier: "canvas-open-window") { CanvasWindow.show() } }
                if store.refreshing { ProgressView().controlSize(.small) }
                WDIconButton(symbol: "arrow.clockwise", label: "Refresh") { Task { await store.refresh(force: true) } }
            }
        }
    }

    private var title: String {
        if let id = nav.courseId, let course = store.course(id) { return CanvasStore.shortName(course) }
        return nav.section == .dashboard ? "Canvas" : nav.section.title
    }

    private var subtitle: String {
        if !store.isConfigured { return "Add your access token to connect" }
        if let id = nav.courseId, let course = store.course(id) { return course.title }
        var parts: [String] = []
        if let name = store.profile?.shortName ?? store.profile?.name, nav.section == .dashboard { parts.append(name) }
        parts.append(store.statusLine)
        return parts.joined(separator: " · ")
    }

    // MARK: Glance (inside the launcher panel)

    private var compact: some View {
        VStack(spacing: 8) {
            if nav.path.isEmpty { chipStrip }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.bottom, windowed ? 0 : 40)
        }
    }

    private var chipStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                CanvasChip(title: "Dashboard", symbol: "square.grid.2x2", selected: nav.courseId == nil && nav.section == .dashboard, namespace: selection, id: "canvas-chip-dashboard") { go { nav.select(.dashboard) } }
                ForEach(Array(store.visibleCourses.enumerated()), id: \.element.id) { index, course in
                    let missing = store.missing.filter { $0.courseId == course.id.value }.count
                    CanvasChip(title: CanvasStore.shortName(course), dotColor: CanvasFormat.color(for: course.id.value), tint: CanvasFormat.color(for: course.id.value),
                               badge: missing > 0 ? "\(missing)" : nil, badgeTint: WDStyle.danger, selected: nav.courseId == course.id.value, namespace: selection,
                               id: "canvas-chip-course-\(course.id.value)") { go { nav.openCourse(course.id.value) } }
                        .help("\(course.title) — press \(index + 2)")
                }
                Rectangle().fill(WDStyle.cardStroke).frame(width: 1, height: 18).padding(.horizontal, 2)
                ForEach([CanvasSection.calendar, .inbox, .search, .activity]) { section in
                    CanvasChip(title: nil, symbol: section.symbol, badge: badge(section)?.0, badgeTint: badge(section)?.1 ?? WDStyle.accent,
                               selected: nav.courseId == nil && nav.section == section, namespace: selection, id: "canvas-chip-\(section.rawValue)") { go { nav.select(section) } }
                        .help(section.title + " — press " + String(section.key).uppercased())
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
    }

    private func go(_ change: () -> Void) { withAnimation(.smooth(duration: 0.2)) { change() } }

    // MARK: Window

    private var wide: some View {
        HStack(alignment: .top, spacing: 12) {
            sidebar.frame(width: 210)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach([CanvasSection.dashboard, .calendar, .inbox, .search, .activity]) { section in
                    let selected = nav.courseId == nil && nav.section == section
                    Button { go { nav.select(section) } } label: {
                        HStack(spacing: 9) {
                            Image(systemName: section.symbol).frame(width: 18).foregroundStyle(selected ? WDStyle.accent : WDStyle.secondary)
                            Text(section.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                            Spacer(minLength: 2)
                            if let badge = badge(section) { WDBadge(text: badge.0, tint: badge.1) }
                            Text(String(section.key).uppercased()).font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(WDStyle.tertiary)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background { if selected { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(WDStyle.accent.opacity(0.18)).matchedGeometryEffect(id: "side-selection", in: selection) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("canvas-side-" + section.rawValue)
                    .canvasHover(9)
                }
                Text("CLASSES").font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(WDStyle.tertiary).padding(.horizontal, 9).padding(.top, 12).padding(.bottom, 2)
                ForEach(Array(store.visibleCourses.enumerated()), id: \.element.id) { index, course in
                    let selected = nav.courseId == course.id.value
                    let tint = CanvasFormat.color(for: course.id.value)
                    let missing = store.missing.filter { $0.courseId == course.id.value }.count
                    let next = store.dueSoon(within: 30).first { $0.courseId == course.id.value }
                    Button { go { nav.openCourse(course.id.value) } } label: {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 4, height: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(CanvasStore.shortName(course)).font(.system(size: 13, weight: selected ? .semibold : .medium)).lineLimit(1)
                                Text(next.map { "Next: " + CanvasFormat.short($0.due) + " · " + $0.assignment.title } ?? "Nothing due soon")
                                    .font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if missing > 0 { WDBadge(text: "\(missing)", tint: WDStyle.danger) }
                            else if index < 8 { Text("\(index + 2)").font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(WDStyle.tertiary) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background { if selected { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.16)).matchedGeometryEffect(id: "side-selection", in: selection) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("canvas-side-course-\(course.id.value)")
                    .canvasHover(9)
                }
                if store.visibleCourses.isEmpty { Text("Classes appear after the first refresh.").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).padding(.horizontal, 9) }
            }
            .padding(4)
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func badge(_ section: CanvasSection) -> (String, Color)? {
        switch section {
        case .inbox: store.unreadMessages > 0 ? ("\(store.unreadMessages)", WDStyle.accent) : nil
        case .activity: store.changes.isEmpty ? nil : ("\(min(store.changes.count, 99))", WDStyle.secondary)
        default: nil
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        ZStack(alignment: .top) {
            Group {
                if let route = nav.path.last { routeView(route) }
                else if let id = nav.courseId { CanvasCourseView(courseId: id) }
                else { sectionView(nav.section) }
            }
            .id(nav.screenKey)
            .transition(.opacity.combined(with: .scale(scale: 0.992, anchor: .top)))
        }
        .animation(.smooth(duration: 0.2), value: nav.screenKey)
    }

    @ViewBuilder private func sectionView(_ section: CanvasSection) -> some View {
        switch section {
        case .dashboard: CanvasDashboard()
        case .calendar: CanvasCalendarView()
        case .inbox: CanvasInboxView()
        case .search: CanvasSearchView()
        case .activity: CanvasActivityView()
        }
    }

    @ViewBuilder private func routeView(_ route: CanvasRoute) -> some View {
        switch route {
        case .course(let id, _): CanvasCourseView(courseId: id)
        case .assignment(let course, let id): CanvasAssignmentView(courseId: course, assignmentId: id)
        case .announcement(let id): CanvasAnnouncementDetail(topicId: id)
        case .conversation(let id): CanvasConversationView(conversationId: id)
        case .topic(let course, let id): CanvasTopicView(courseId: course, topicId: id)
        case .page(let course, let url): CanvasPageView(courseId: course, pageURL: url)
        case .dueList: CanvasDueList()
        case .missingList: CanvasMissingList()
        }
    }
}

// MARK: - Chips and hover

/// One choice in the class switcher: a pill that the selection glides between.
struct CanvasChip: View {
    var title: String?
    var symbol: String?
    var dotColor: Color?
    var tint: Color = WDStyle.accent
    var badge: String?
    var badgeTint: Color = WDStyle.accent
    let selected: Bool
    let namespace: Namespace.ID
    let id: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dotColor { Circle().fill(selected ? Color.white : dotColor).frame(width: 8, height: 8) }
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
                if let title { Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).lineLimit(1).fixedSize() }
                if let badge { WDBadge(text: badge, tint: selected ? .white : badgeTint) }
            }
            .padding(.horizontal, title == nil ? 9 : 12).padding(.vertical, 6)
            .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.85))
            .background {
                if selected { Capsule().fill(tint).matchedGeometryEffect(id: "chip-selection", in: namespace) }
                else { Capsule().fill(Color.primary.opacity(hovering ? 0.13 : 0.07)) }
            }
            .overlay(Capsule().strokeBorder(selected ? Color.clear : WDStyle.cardStroke, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.12), value: hovering)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CanvasHoverModifier: ViewModifier {
    let radius: CGFloat
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
            .onHover { hovering = $0 }
            .animation(.smooth(duration: 0.12), value: hovering)
    }
}

extension View {
    /// A soft highlight while the pointer is over a row.
    func canvasHover(_ radius: CGFloat = 11) -> some View { modifier(CanvasHoverModifier(radius: radius)) }
}
