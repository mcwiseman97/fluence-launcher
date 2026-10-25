import AppKit
import Foundation
import Observation

/// What Canvas looks like to the rest of Fluence: connection state, the cached picture of the student's classes, and
/// the changes found since the last look. Nothing here polls: it refreshes when the tool is opened (showing the saved
/// copy at once), when asked, and, only if switched on in Settings, from a slow background activity.
@MainActor
@Observable
final class CanvasStore {
    static let shared = CanvasStore()

    // MARK: Settings keys (none of them secret)

    enum Key {
        static let notifyDeadlines = "canvasNotifyDeadlines"
        static let deadlineHours = "canvasDeadlineHours"
        static let notifyGrades = "canvasNotifyGrades"
        static let notifyAnnouncements = "canvasNotifyAnnouncements"
        static let notifyMissing = "canvasNotifyMissing"
        static let notifyInbox = "canvasNotifyInbox"
        static let hiddenCourses = "canvasHiddenCourses"
        static let showPastTerms = "canvasShowPastTerms"
        static let background = "canvasBackgroundRefresh"
        static let backgroundMinutes = "canvasBackgroundMinutes"
        static let writeComplete = "canvasWriteComplete"
        static let writeReply = "canvasWriteReply"
        static let writeSubmit = "canvasWriteSubmit"
        static let calendarSync = "canvasCalendarSync"
        static let downloadFolder = "canvasDownloadFolder"
    }

    enum Connection: Equatable {
        case notConfigured, connecting, connected, expired
        case offline(String)
        case failed(String)
    }

    struct Change: Codable, Identifiable, Hashable {
        enum Kind: String, Codable { case grade, announcement, assignment, dueMoved, missing, message }
        var id = UUID()
        var kind: Kind
        var title: String
        var detail: String
        var courseId: Int?
        var link: String?
        var date = Date()
    }

    struct GradePoint: Codable, Hashable {
        var date: Date
        var courseId: Int
        var score: Double
    }

    /// Everything kept on disk so the next open is instant and works offline.
    struct Snapshot: Codable {
        var profile: CanvasProfile?
        var courses: [CanvasCourse] = []
        var assignments: [String: [CanvasAssignment]] = [:]
        var announcements: [CanvasTopic] = []
        var missing: [CanvasAssignment] = []
        var planner: [CanvasPlannerItem] = []
        var conversations: [CanvasConversation] = []
        var events: [CanvasCalendarEvent] = []
        var unread = 0
        var lastRefresh: Date?
        var gradeHistory: [GradePoint] = []
        var changes: [Change] = []
        var host: String?
    }

    // MARK: State

    private(set) var connection: Connection = .notConfigured
    private(set) var profile: CanvasProfile?
    private(set) var courses: [CanvasCourse] = []
    private(set) var assignments: [Int: [CanvasAssignment]] = [:]
    private(set) var announcements: [CanvasTopic] = []
    private(set) var missingRaw: [CanvasAssignment] = []
    private(set) var planner: [CanvasPlannerItem] = []
    private(set) var conversations: [CanvasConversation] = []
    private(set) var events: [CanvasCalendarEvent] = []
    private(set) var unreadMessages = 0
    private(set) var lastRefresh: Date?
    private(set) var gradeHistory: [GradePoint] = []
    private(set) var changes: [Change] = []
    private(set) var refreshing = false
    private(set) var loaded = false
    /// Parts Canvas wouldn't share with this token (so the screens can say so instead of looking empty).
    private(set) var unavailable: Set<String> = []
    private(set) var detailCache: [Int: CanvasCourseData] = [:]
    /// Where the Canvas window should go the next time it looks (set by the notch when one of its rows is clicked).
    var pendingRoute: CanvasRoute?

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var expiredNotified = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundActivity: NSBackgroundActivityScheduler?
    private static let file = "cache.json"
    private static let tool = "Canvas"

    // MARK: Loading

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let snapshot = ToolStorage.load(Snapshot.self, tool: Self.tool, file: Self.file), snapshot.host == nil || snapshot.host == CanvasConfig.host {
            apply(snapshot)
        }
        connection = CanvasKeychain.hasToken ? .connected : .notConfigured
        if connection == .connected, lastRefresh == nil { connection = .connecting }
    }

    private func apply(_ s: Snapshot) {
        profile = s.profile; courses = s.courses
        assignments = Dictionary(uniqueKeysWithValues: s.assignments.compactMap { key, value in Int(key).map { ($0, value) } })
        announcements = s.announcements; missingRaw = s.missing; planner = s.planner
        conversations = s.conversations; events = s.events; unreadMessages = s.unread
        lastRefresh = s.lastRefresh; gradeHistory = s.gradeHistory; changes = s.changes
    }

    private func snapshot() -> Snapshot {
        Snapshot(profile: profile, courses: courses,
                 assignments: Dictionary(uniqueKeysWithValues: assignments.map { (String($0.key), $0.value) }),
                 announcements: announcements, missing: missingRaw, planner: planner, conversations: conversations,
                 events: events, unread: unreadMessages, lastRefresh: lastRefresh, gradeHistory: gradeHistory,
                 changes: changes, host: CanvasConfig.host)
    }

    func saveNow() {
        saveTask?.cancel()
        // The cache holds the student's own class data, so it is written readable by the user only (ToolStorage).
        let snapshot = snapshot()
        ToolStorage.save(snapshot, tool: Self.tool, file: Self.file)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    // MARK: Connection

    var isConfigured: Bool { CanvasKeychain.hasToken }

    /// No token, an expired one, or one Canvas has never accepted (a malformed token can come back as a server error
    /// rather than a 401): in each case the person is asked for a token.
    var needsToken: Bool {
        if !isConfigured || connection == .expired { return true }
        if case .failed = connection, lastRefresh == nil { return true }
        return false
    }

    var tokenProblemNote: String? {
        if case .failed(let why) = connection, lastRefresh == nil { return "Canvas couldn't use the saved token (\(why)). If it was copied wrongly or revoked, paste a new one." }
        return nil
    }

    var statusLine: String {
        switch connection {
        case .notConfigured: return "Not connected"
        case .connecting: return "Connecting…"
        case .connected:
            if refreshing { return "Updating…" }
            guard let lastRefresh else { return "Connected" }
            return "Updated " + lastRefresh.formatted(.relative(presentation: .named))
        case .expired: return "Your Canvas token expired"
        case .offline: return "Offline — showing saved data"
        case .failed(let why): return why
        }
    }

    /// Saves a pasted token, checks it with Canvas, and resumes if it works. The token never leaves the Keychain and Canvas.
    @discardableResult
    func connect(token: String) async -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 20, !trimmed.contains(" "), !trimmed.contains("\n") else { return "That doesn't look like a Canvas access token." }
        let previous = CanvasKeychain.token()
        guard CanvasKeychain.setToken(trimmed) else { return "The Keychain wouldn't save the token." }
        await CanvasClient.shared.setSuspended(false)
        connection = .connecting
        do {
            let me = try await CanvasClient.shared.get(CanvasProfile.self, "/api/v1/users/self/profile")
            profile = me
            expiredNotified = false
            connection = .connected
            Task { await refresh(force: true) }
            return nil
        } catch {
            if let previous { CanvasKeychain.setToken(previous) } else { CanvasKeychain.deleteToken() }
            let message = (error as? CanvasError)?.errorDescription ?? error.localizedDescription
            connection = previous == nil ? .notConfigured : .expired
            if (error as? CanvasError)?.isAuth == true { return "Canvas rejected that token. Make sure you copied all of it, and that it was created on \(CanvasConfig.host)." }
            return message
        }
    }

    func disconnect() {
        CanvasKeychain.deleteToken()
        Task { await CanvasClient.shared.setSuspended(true) }
        profile = nil; courses = []; assignments = [:]; announcements = []; missingRaw = []; planner = []
        conversations = []; events = []; unreadMessages = 0; lastRefresh = nil; changes = []; gradeHistory = []; detailCache = [:]
        connection = .notConfigured
        CanvasNotifier.clearScheduled()
        saveNow()
    }

    /// The saved token worked again (it was re-enabled in Canvas, say): carry on.
    func resumeAfterTest() {
        connection = .connected
        expiredNotified = false
        Task { await refresh(force: true) }
    }

    /// A 401 anywhere lands here: stop all requests and ask for a new token.
    func tokenExpired() {
        guard connection != .expired else { return }
        connection = .expired
        Task { await CanvasClient.shared.setSuspended(true) }
        if !expiredNotified {
            expiredNotified = true
            CanvasNotifier.postExpired()
        }
    }

    // MARK: Refresh

    /// Refreshes when the saved copy is older than `maxAge` (stale-while-revalidate). The screens show the saved copy meanwhile.
    func refreshIfStale(maxAge: TimeInterval = 300) {
        loadIfNeeded()
        guard isConfigured, connection != .expired else { return }
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < maxAge, !courses.isEmpty { return }
        Task { await refresh() }
    }

    func refresh(force: Bool = false) async {
        loadIfNeeded()
        guard isConfigured else { connection = .notConfigured; return }
        if connection == .expired && !force { return }
        if let task = refreshTask { await task.value; return }
        let task = Task { await self.performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private func performRefresh() async {
        refreshing = true
        defer { refreshing = false }
        let client = CanvasClient.shared
        let previous = snapshot()
        let first = previous.lastRefresh == nil
        var unavailable = Set<String>()
        do {
            if profile == nil { profile = try? await client.get(CanvasProfile.self, "/api/v1/users/self/profile") }
            var fetched = try await client.list(CanvasCourse.self, "/api/v1/courses", [
                .init(name: "enrollment_state", value: "active"),
                .init(name: "include[]", value: "term"), .init(name: "include[]", value: "total_scores"),
                .init(name: "include[]", value: "teachers"), .init(name: "include[]", value: "favorites"),
            ])
            fetched = fetched.filter { $0.name != nil && $0.accessRestrictedByDate != true }
            if !UserDefaults.standard.bool(forKey: Key.showPastTerms) {
                fetched = fetched.filter { course in
                    guard let end = course.term?.endAt ?? course.endAt else { return true }
                    return end > Date().addingTimeInterval(-14 * 86_400)
                }
            }
            courses = fetched
            connection = .connected

            let visible = visibleCourses
            var byCourse: [Int: [CanvasAssignment]] = [:]
            await withTaskGroup(of: (Int, [CanvasAssignment]?).self) { group in
                for course in visible {
                    group.addTask {
                        let list = try? await client.list(CanvasAssignment.self, "/api/v1/courses/\(course.id.value)/assignments", [
                            .init(name: "include[]", value: "submission"), .init(name: "order_by", value: "due_at"),
                        ])
                        return (course.id.value, list)
                    }
                }
                for await (id, list) in group {
                    // Instructions are fetched when an assignment is opened, so the saved copy stays small.
                    if let list { byCourse[id] = list.map { var a = $0; a.courseId = a.courseId ?? CanvasID(id); a.description = nil; return a } }
                    else if let old = assignments[id] { byCourse[id] = old; unavailable.insert("assignments") }
                }
            }
            assignments = byCourse

            let codes = visible.map { URLQueryItem(name: "context_codes[]", value: "course_\($0.id.value)") }
            let start = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
            let end = Calendar.current.date(byAdding: .day, value: 75, to: Date())!
            let stamp = ISO8601DateFormatter()
            let startText = stamp.string(from: start), endText = stamp.string(from: end)
            let newsStart = stamp.string(from: Date().addingTimeInterval(-60 * 86_400)), newsEnd = stamp.string(from: Date().addingTimeInterval(86_400))
            async let missingList: [CanvasAssignment]? = try? await client.list(CanvasAssignment.self, "/api/v1/users/self/missing_submissions", [.init(name: "include[]", value: "course"), .init(name: "filter[]", value: "submittable")])
            async let news: [CanvasTopic]? = codes.isEmpty ? [] : try? await client.list(CanvasTopic.self, "/api/v1/announcements", codes + [
                .init(name: "start_date", value: newsStart), .init(name: "end_date", value: newsEnd), .init(name: "active_only", value: "true")], maxPages: 3)
            async let plan: [CanvasPlannerItem]? = try? await client.list(CanvasPlannerItem.self, "/api/v1/planner/items", [
                .init(name: "start_date", value: startText), .init(name: "end_date", value: endText)], maxPages: 5)
            async let inbox: [CanvasConversation]? = try? await client.list(CanvasConversation.self, "/api/v1/conversations", [.init(name: "scope", value: "inbox")], maxPages: 2)
            async let calendar: [CanvasCalendarEvent]? = codes.isEmpty ? [] : try? await client.list(CanvasCalendarEvent.self, "/api/v1/calendar_events", codes + [
                .init(name: "type", value: "event"), .init(name: "start_date", value: startText), .init(name: "end_date", value: endText)], maxPages: 3)
            async let unread: CanvasUnreadCount? = try? await client.get(CanvasUnreadCount.self, "/api/v1/conversations/unread_count")

            if let m = await missingList { missingRaw = m } else { unavailable.insert("missing") }
            if let n = await news { announcements = n.sorted { ($0.postedAt ?? .distantPast) > ($1.postedAt ?? .distantPast) } } else { unavailable.insert("announcements") }
            if let p = await plan { planner = p } else { unavailable.insert("planner") }
            if let c = await inbox { conversations = c } else { unavailable.insert("inbox") }
            if let e = await calendar { events = e } else { unavailable.insert("calendar") }
            if let u = await unread { unreadMessages = Int(u.unreadCount ?? "") ?? 0 }

            self.unavailable = unavailable
            lastRefresh = Date()
            recordGrades()
            if !first { detectChanges(old: previous) }
            saveNow()
            CanvasNotifier.scheduleDeadlines(for: self)
            CanvasCalendarSync.shared.syncIfEnabled(store: self)
            CanvasWidgetBridge.update(self)
        } catch {
            handle(error)
        }
    }

    func handle(_ error: Error) {
        if error is CancellationError { return }
        guard let canvas = error as? CanvasError else { connection = .failed(error.localizedDescription); return }
        switch canvas {
        case .unauthorized: tokenExpired()
        case .offline(let why): connection = lastRefresh == nil ? .failed(why) : .offline(why)
        case .suspended, .noToken: break
        default: connection = lastRefresh == nil ? .failed(canvas.errorDescription ?? "Canvas error") : .connected
        }
    }

    // MARK: Background refresh (off by default)

    func applyBackgroundSetting() {
        backgroundActivity?.invalidate(); backgroundActivity = nil
        guard UserDefaults.standard.bool(forKey: Key.background), isConfigured else { return }
        let minutes = max(15, min(120, UserDefaults.standard.integer(forKey: Key.backgroundMinutes).nonZero ?? 30))
        let activity = NSBackgroundActivityScheduler(identifier: (Bundle.main.bundleIdentifier ?? "Fluence") + ".canvas.refresh")
        activity.repeats = true
        activity.interval = Double(minutes) * 60
        activity.tolerance = Double(minutes) * 30
        activity.qualityOfService = .utility
        activity.schedule { completion in
            Task { @MainActor in
                if CanvasStore.shared.connection != .expired { await CanvasStore.shared.refresh() }
                completion(.finished)
            }
        }
        backgroundActivity = activity
    }

    // MARK: Course filtering

    var hiddenCourseIDs: Set<Int> {
        get { Set((UserDefaults.standard.array(forKey: Key.hiddenCourses) as? [Int]) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: Key.hiddenCourses) }
    }

    var visibleCourses: [CanvasCourse] { courses.filter { !hiddenCourseIDs.contains($0.id.value) } }

    func setCourse(_ id: Int, visible: Bool) {
        var hidden = hiddenCourseIDs
        if visible { hidden.remove(id) } else { hidden.insert(id) }
        hiddenCourseIDs = hidden
        scheduleSave()
        CanvasNotifier.scheduleDeadlines(for: self)
        CanvasWidgetBridge.update(self)
    }

    func course(_ id: Int?) -> CanvasCourse? { id.flatMap { id in courses.first { $0.id.value == id } } }

    /// "WDD 330" from "WDD 330 - Web Frontend Development II".
    func shortName(_ id: Int?) -> String {
        guard let course = course(id) else { return "" }
        return Self.shortName(course)
    }

    nonisolated static func shortName(_ course: CanvasCourse) -> String {
        let code = course.courseCode ?? course.title
        let head = code.components(separatedBy: " - ").first ?? code
        return head.count > 24 ? String(head.prefix(24)) : head
    }

    // MARK: Derived lists

    struct DueItem: Identifiable, Hashable {
        var assignment: CanvasAssignment
        var courseId: Int
        var id: Int { assignment.id.value }
        var due: Date { assignment.dueAt ?? .distantFuture }
    }

    /// Work still to hand in, soonest first.
    func dueSoon(within days: Int? = nil, includeSubmitted: Bool = false) -> [DueItem] {
        let now = Date()
        let limit = days.map { now.addingTimeInterval(Double($0) * 86_400) }
        var items: [DueItem] = []
        for course in visibleCourses {
            for a in assignments[course.id.value] ?? [] {
                guard let due = a.dueAt, due >= now, a.published != false, !a.isExcused else { continue }
                if let limit, due > limit { continue }
                if !includeSubmitted && !a.isOutstanding { continue }
                if !a.needsSubmission && !includeSubmitted { continue }
                items.append(DueItem(assignment: a, courseId: course.id.value))
            }
        }
        return items.sorted { $0.due < $1.due }
    }

    /// Past due and not handed in: the API's own list, plus anything the cached assignments show.
    var missing: [DueItem] {
        let visible = Set(visibleCourses.map(\.id.value))
        var seen = Set<Int>()
        var items: [DueItem] = []
        for a in missingRaw {
            let cid = a.courseId?.value ?? 0
            guard visible.contains(cid), a.isExcused == false, seen.insert(a.id.value).inserted else { continue }
            items.append(DueItem(assignment: assignments[cid]?.first { $0.id == a.id } ?? a, courseId: cid))
        }
        for course in visibleCourses {
            for a in assignments[course.id.value] ?? [] where a.isMissing && a.isOutstanding && (a.pointsPossible ?? 0) > 0 && seen.insert(a.id.value).inserted {
                items.append(DueItem(assignment: a, courseId: course.id.value))
            }
        }
        return items.sorted { ($0.assignment.dueAt ?? .distantPast) > ($1.assignment.dueAt ?? .distantPast) }
    }

    var todayItems: [DueItem] {
        let calendar = Calendar.current
        return dueSoon(within: 2, includeSubmitted: true).filter { calendar.isDateInToday($0.due) }
    }

    var recentlyGraded: [DueItem] {
        var items: [DueItem] = []
        for course in visibleCourses {
            for a in assignments[course.id.value] ?? [] where a.submission?.gradedAt != nil && a.submission?.score != nil {
                items.append(DueItem(assignment: a, courseId: course.id.value))
            }
        }
        return items.sorted { ($0.assignment.submission?.gradedAt ?? .distantPast) > ($1.assignment.submission?.gradedAt ?? .distantPast) }
    }

    var unreadAnnouncements: [CanvasTopic] { announcements.filter(\.isUnread) }

    func allAssignments() -> [DueItem] {
        visibleCourses.flatMap { c in (assignments[c.id.value] ?? []).map { DueItem(assignment: $0, courseId: c.id.value) } }
    }

    /// Hours of work due each day over the next two weeks (points as a rough measure of size).
    func workload(days: Int = 14) -> [(day: Date, count: Int, points: Double)] {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        return (0..<days).map { offset in
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            let items = dueSoon(within: days + 1).filter { calendar.isDate($0.due, inSameDayAs: day) }
            return (day, items.count, items.reduce(0) { $0 + ($1.assignment.pointsPossible ?? 0) })
        }
    }

    // MARK: Search (over what's already saved: instant, offline)

    struct Hit: Identifiable, Hashable {
        enum Kind: String { case course, assignment, announcement, message, event }
        var id: String
        var kind: Kind
        var title: String
        var subtitle: String
        var link: String?
        var courseId: Int?
        var rank: Int
    }

    func search(_ query: String, limit: Int = 30) -> [Hit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 2 else { return [] }
        func rank(_ text: String) -> Int? {
            let lower = text.lowercased()
            if lower == needle { return 0 }
            if lower.hasPrefix(needle) { return 1 }
            if lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) }) { return 2 }
            return lower.contains(needle) ? 3 : nil
        }
        var hits: [Hit] = []
        for c in visibleCourses {
            if let r = [rank(c.title), rank(c.code)].compactMap({ $0 }).min() {
                hits.append(Hit(id: "c\(c.id.value)", kind: .course, title: c.title, subtitle: "Course", link: c.htmlUrl ?? "\(CanvasConfig.baseURL.absoluteString)/courses/\(c.id.value)", courseId: c.id.value, rank: r))
            }
        }
        for item in allAssignments() {
            if let r = rank(item.assignment.title) {
                let due = item.assignment.dueAt.map { " · due " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
                hits.append(Hit(id: "a\(item.id)", kind: .assignment, title: item.assignment.title, subtitle: shortName(item.courseId) + due, link: item.assignment.htmlUrl, courseId: item.courseId, rank: r + 1))
            }
        }
        for n in announcements {
            if let r = rank(n.title ?? "") {
                hits.append(Hit(id: "n\(n.id.value)", kind: .announcement, title: n.title ?? "Announcement", subtitle: "Announcement · " + shortName(n.courseID), link: n.htmlUrl, courseId: n.courseID, rank: r + 2))
            }
        }
        for m in conversations {
            if let r = rank(m.subject ?? "") {
                hits.append(Hit(id: "m\(m.id.value)", kind: .message, title: m.subject ?? "Message", subtitle: "Inbox", link: nil, courseId: nil, rank: r + 2))
            }
        }
        for e in events {
            if let r = rank(e.title ?? "") {
                hits.append(Hit(id: "e\(e.id.value)", kind: .event, title: e.title ?? "Event", subtitle: "Event" + (e.startAt.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""), link: e.htmlUrl, courseId: e.courseID, rank: r + 2))
            }
        }
        return Array(hits.sorted { ($0.rank, $0.title) < ($1.rank, $1.title) }.prefix(limit))
    }

    // MARK: Grades

    func recordGrades() {
        for c in courses {
            guard let score = c.currentScore else { continue }
            let last = gradeHistory.last { $0.courseId == c.id.value }
            if last == nil || abs((last?.score ?? 0) - score) > 0.004 {
                gradeHistory.append(GradePoint(date: Date(), courseId: c.id.value, score: score))
            }
        }
        if gradeHistory.count > 2000 { gradeHistory.removeFirst(gradeHistory.count - 2000) }
    }

    func history(for courseId: Int) -> [GradePoint] { gradeHistory.filter { $0.courseId == courseId } }

    /// Credit-weighted average across classes that report a grade.
    var overallScore: Double? {
        let scores = visibleCourses.compactMap(\.currentScore)
        return scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
    }

    // MARK: Change detection

    private func detectChanges(old: Snapshot) {
        var found: [Change] = []
        let defaults = UserDefaults.standard
        func on(_ key: String, default value: Bool = true) -> Bool { defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key) }

        let oldIDs = Set(old.announcements.map(\.id))
        for n in announcements where !oldIDs.contains(n.id) {
            found.append(Change(kind: .announcement, title: n.title ?? "New announcement", detail: shortName(n.courseID), courseId: n.courseID, link: n.htmlUrl))
        }
        let oldAssignments = Dictionary(old.assignments.values.flatMap { $0 }.map { ($0.id.value, $0) }, uniquingKeysWith: { a, _ in a })
        for item in allAssignments() {
            let a = item.assignment
            guard let before = oldAssignments[a.id.value] else {
                if a.published != false { found.append(Change(kind: .assignment, title: a.title, detail: "New in " + shortName(item.courseId) + (a.dueAt.map { " · due " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""), courseId: item.courseId, link: a.htmlUrl)) }
                continue
            }
            if let now = a.submission?.score, a.submission?.gradedAt != before.submission?.gradedAt || before.submission?.score != now {
                let points = a.pointsPossible.map { " / " + Self.number($0) } ?? ""
                found.append(Change(kind: .grade, title: a.title, detail: shortName(item.courseId) + " · " + Self.number(now) + points, courseId: item.courseId, link: a.htmlUrl))
            }
            if let was = before.dueAt, let now = a.dueAt, abs(was.timeIntervalSince(now)) > 60 {
                found.append(Change(kind: .dueMoved, title: a.title, detail: "Now due " + now.formatted(date: .abbreviated, time: .shortened), courseId: item.courseId, link: a.htmlUrl))
            }
        }
        let oldMissing = Set(old.missing.map(\.id))
        for item in missing where !oldMissing.contains(item.assignment.id) {
            found.append(Change(kind: .missing, title: item.assignment.title, detail: "Missing in " + shortName(item.courseId), courseId: item.courseId, link: item.assignment.htmlUrl))
        }
        let oldUnread = Set(old.conversations.filter(\.isUnread).map(\.id))
        for m in conversations where m.isUnread && !oldUnread.contains(m.id) {
            found.append(Change(kind: .message, title: m.subject ?? "New message", detail: m.participants?.first?.label ?? "Inbox", courseId: nil, link: nil))
        }
        guard !found.isEmpty else { return }
        changes = Array((found + changes).prefix(120))
        for change in found {
            let enabled: Bool
            switch change.kind {
            case .grade: enabled = on(Key.notifyGrades)
            case .announcement, .assignment, .dueMoved: enabled = on(Key.notifyAnnouncements)
            case .missing: enabled = on(Key.notifyMissing)
            case .message: enabled = on(Key.notifyInbox)
            }
            if enabled { CanvasNotifier.post(change) }
        }
    }

    nonisolated static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: Course detail

    func detail(_ courseId: Int) -> CanvasCourseData {
        if let existing = detailCache[courseId] { return existing }
        let data = CanvasCourseData(courseId: courseId, store: self)
        detailCache[courseId] = data
        return data
    }

    func markedComplete(_ id: String) { planner = planner.map { var p = $0; if p.id == id { p.plannerOverride = CanvasPlannerOverride(id: p.plannerOverride?.id, markedComplete: true, dismissed: false) }; return p }; scheduleSave() }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
