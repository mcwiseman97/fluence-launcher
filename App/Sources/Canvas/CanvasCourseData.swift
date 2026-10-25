import Foundation
import Observation

/// The parts of one course that are only fetched when someone looks at them: modules, pages, files, discussions,
/// quizzes, people, groups, assignment groups (for the grade calculator) and the syllabus. Each section loads once per
/// open and shows what it has meanwhile.
@MainActor
@Observable
final class CanvasCourseData {
    enum Section: String, CaseIterable { case syllabus, tabs, groupsOfAssignments, modules, discussions, pages, files, quizzes, people, groups }
    enum Phase: Equatable { case idle, loading, loaded, forbidden(String), failed(String) }

    let courseId: Int
    @ObservationIgnored private weak var store: CanvasStore?

    private(set) var phases: [Section: Phase] = [:]
    private(set) var syllabus: String?
    private(set) var teachers: [CanvasPerson] = []
    private(set) var tabs: [CanvasTab] = []
    private(set) var assignmentGroups: [CanvasAssignmentGroup] = []
    private(set) var modules: [CanvasModule] = []
    private(set) var discussions: [CanvasTopic] = []
    private(set) var pages: [CanvasPage] = []
    private(set) var files: [CanvasFile] = []
    private(set) var folders: [CanvasFolder] = []
    private(set) var quizzes: [CanvasQuiz] = []
    private(set) var people: [CanvasPerson] = []
    private(set) var groups: [CanvasGroup] = []

    init(courseId: Int, store: CanvasStore) { self.courseId = courseId; self.store = store }

    func phase(_ section: Section) -> Phase { phases[section] ?? .idle }
    private var base: String { "/api/v1/courses/\(courseId)" }

    /// Tab names the course shows its students, lowercase ("modules", "files", "grades"…).
    var enabledTabs: Set<String> { Set(tabs.filter { $0.hidden != true }.compactMap { $0.label?.lowercased() }) }
    func hasTab(_ id: String) -> Bool { tabs.isEmpty || tabs.contains { $0.id == id && $0.hidden != true } }

    /// The sections this class actually uses (its navigation tabs tell us); all of them until the tabs are known.
    var availableTabs: [CanvasCourseTab] {
        var all: [CanvasCourseTab] = [.home, .assignments, .grades]
        let hasTabs = !tabs.isEmpty
        func uses(_ id: String) -> Bool { !hasTabs || hasTab(id) }
        if uses("modules") { all.append(.modules) }
        all.append(.announcements)
        if uses("discussions") { all.append(.discussions) }
        if uses("pages") { all.append(.pages) }
        if uses("files") { all.append(.files) }
        if uses("quizzes") { all.append(.quizzes) }
        if uses("people") { all.append(.people) }
        if uses("groups") || !hasTabs { all.append(.groups) }
        if uses("syllabus") { all.append(.syllabus) }
        return all
    }

    func load(_ section: Section, force: Bool = false) async {
        if !force, phases[section] == .loading || phases[section] == .loaded { return }
        phases[section] = .loading
        let client = CanvasClient.shared
        do {
            switch section {
            case .syllabus:
                struct Syllabus: Decodable, Sendable { var syllabusBody: String?; var teachers: [CanvasPerson]? }
                let result = try await client.get(Syllabus.self, base, [.init(name: "include[]", value: "syllabus_body"), .init(name: "include[]", value: "teachers")])
                syllabus = result.syllabusBody; teachers = result.teachers ?? []
            case .tabs:
                tabs = try await client.list(CanvasTab.self, base + "/tabs")
            case .groupsOfAssignments:
                assignmentGroups = try await client.list(CanvasAssignmentGroup.self, base + "/assignment_groups", [
                    .init(name: "include[]", value: "assignments"), .init(name: "include[]", value: "submission"), .init(name: "include[]", value: "rules")])
            case .modules:
                modules = try await client.list(CanvasModule.self, base + "/modules", [.init(name: "include[]", value: "items"), .init(name: "include[]", value: "content_details")])
            case .discussions:
                discussions = try await client.list(CanvasTopic.self, base + "/discussion_topics", [.init(name: "order_by", value: "recent_activity")], maxPages: 3)
            case .pages:
                pages = try await client.list(CanvasPage.self, base + "/pages", [.init(name: "sort", value: "updated_at"), .init(name: "order", value: "desc")], maxPages: 3)
            case .files:
                async let f = client.list(CanvasFile.self, base + "/files", [.init(name: "sort", value: "updated_at"), .init(name: "order", value: "desc")], maxPages: 5)
                async let d = try? await client.list(CanvasFolder.self, base + "/folders")
                files = try await f; folders = await d ?? []
            case .quizzes:
                quizzes = try await client.list(CanvasQuiz.self, base + "/quizzes", maxPages: 3)
            case .people:
                people = try await client.list(CanvasPerson.self, base + "/users", [
                    .init(name: "include[]", value: "enrollments"), .init(name: "include[]", value: "avatar_url"), .init(name: "enrollment_type[]", value: "teacher"),
                    .init(name: "enrollment_type[]", value: "ta"), .init(name: "enrollment_type[]", value: "student")], maxPages: 4)
            case .groups:
                groups = try await client.list(CanvasGroup.self, base + "/groups", maxPages: 2)
            }
            phases[section] = .loaded
        } catch {
            if let canvas = error as? CanvasError {
                if case .forbidden(let why) = canvas { phases[section] = .forbidden(why.isEmpty ? "This class hides this section from students." : why); return }
                if case .notFound = canvas { phases[section] = .forbidden("This class doesn't use this section."); return }
                store?.handle(canvas)
                phases[section] = .failed(canvas.errorDescription ?? "Couldn't load.")
            } else if error is CancellationError { phases[section] = .idle }
            else { phases[section] = .failed(error.localizedDescription) }
        }
    }

    func reloadAll() async {
        for section in Section.allCases where phases[section] != nil { await load(section, force: true) }
    }

    /// One assignment with everything: description, rubric, the student's submission and teacher comments.
    func assignmentDetail(_ id: Int) async throws -> CanvasAssignment {
        try await CanvasClient.shared.get(CanvasAssignment.self, base + "/assignments/\(id)", [
            .init(name: "include[]", value: "submission"), .init(name: "include[]", value: "rubric_assessment"), .init(name: "include[]", value: "submission_comments")])
    }

    func submissionDetail(_ id: Int) async throws -> CanvasSubmission {
        try await CanvasClient.shared.get(CanvasSubmission.self, base + "/assignments/\(id)/submissions/self", [
            .init(name: "include[]", value: "submission_comments"), .init(name: "include[]", value: "rubric_assessment")])
    }

    func pageBody(_ page: CanvasPage) async throws -> CanvasPage {
        guard let url = page.url else { return page }
        return try await CanvasClient.shared.get(CanvasPage.self, base + "/pages/" + (url.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url))
    }

    func topicDetail(_ id: Int) async throws -> CanvasTopic {
        try await CanvasClient.shared.get(CanvasTopic.self, base + "/discussion_topics/\(id)")
    }

    func fileDetail(_ id: Int) async throws -> CanvasFile {
        try await CanvasClient.shared.get(CanvasFile.self, "/api/v1/files/\(id)")
    }
}
