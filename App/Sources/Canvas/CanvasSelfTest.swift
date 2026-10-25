import Foundation

/// `--canvas-selftest [live]`: checks the grade maths, the HTML converter, the date and id decoding, and (with `live`)
/// reads the real account and prints only counts and field names, never names, scores or messages.
@MainActor
enum CanvasSelfTest {
    private static var failures = 0
    private static func check(_ name: String, _ ok: Bool) {
        if !ok { failures += 1 }
        print((ok ? "PASS " : "FAIL ") + name)
    }

    static func run(live: Bool) {
        Task { @MainActor in
            logic()
            if live { await liveProbe() }
            print(failures == 0 ? "CANVAS SELFTEST OK" : "CANVAS SELFTEST FAILED (\(failures))")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func assignment(_ id: Int, points: Double, score: Double?, group: Int) -> CanvasAssignment {
        CanvasAssignment(id: CanvasID(id), pointsPossible: points, assignmentGroupId: CanvasID(group),
                         submission: score.map { CanvasSubmission(score: $0, workflowState: "graded") })
    }

    private static func logic() {
        // Decoding: snake_case, string ids, ISO dates with and without fractions.
        let json = #"{"id":"42","name":"Test","course_code":"TST 101","term":{"name":"Fall"},"enrollments":[{"type":"student","computed_current_score":91.5,"computed_current_grade":"A-"}],"start_at":"2026-09-01T06:00:00Z","end_at":"2026-12-20T06:00:00.123Z"}"#
        let course = try? CanvasCoding.decoder.decode(CanvasCourse.self, from: Data(json.utf8))
        check("course decodes with string id", course?.id.value == 42)
        check("grade fields decode", course?.currentScore == 91.5 && course?.currentGrade == "A-")
        check("dates with and without fractions decode", course?.startAt != nil && course?.endAt != nil)
        check("re-encoding round-trips", {
            guard let course, let data = try? CanvasCoding.encoder.encode(course), let again = try? CanvasCoding.decoder.decode(CanvasCourse.self, from: data) else { return false }
            return again.id == course.id && again.currentScore == course.currentScore
        }())

        // Grades: unweighted and weighted, drops, what-if and "what do I need".
        let hw = CanvasAssignmentGroup(id: 1, name: "Homework", groupWeight: 40, position: 1, assignments: [
            assignment(1, points: 10, score: 10, group: 1), assignment(2, points: 10, score: 5, group: 1), assignment(3, points: 10, score: nil, group: 1)])
        let exams = CanvasAssignmentGroup(id: 2, name: "Exams", groupWeight: 60, position: 2, assignments: [assignment(4, points: 100, score: 80, group: 2)])
        let plain = CanvasGradeCalc.compute(groups: [hw, exams], weighted: false)
        check("unweighted total is 95/120", abs((plain.percent ?? 0) - 95.0 / 120.0 * 100) < 0.001)
        let weighted = CanvasGradeCalc.compute(groups: [hw, exams], weighted: true)
        check("weighted grade is 0.4*75 + 0.6*80", abs((weighted.percent ?? 0) - 78) < 0.001)
        let whatIf = CanvasGradeCalc.compute(groups: [hw, exams], weighted: true, whatIf: [3: 10])
        check("what-if raises the grade", (whatIf.percent ?? 0) > (weighted.percent ?? 0))
        var dropper = hw; dropper.rules = CanvasGroupRules(dropLowest: 1)
        check("drop lowest ignores the 5/10", abs((CanvasGradeCalc.compute(groups: [dropper], weighted: false).percent ?? 0) - 100) < 0.001)
        if let need = CanvasGradeCalc.needed(target: 85, assignment: 3, groups: [hw, exams], weighted: true, whatIf: [:]) {
            var scenario = [3: need]
            scenario[3] = need
            check("needed score reaches target", (CanvasGradeCalc.compute(groups: [hw, exams], weighted: true, whatIf: scenario).percent ?? 0) >= 84.99)
        } else { check("needed score found", false) }
        check("unreachable target returns nil", CanvasGradeCalc.needed(target: 99.9, assignment: 3, groups: [hw, exams], weighted: true, whatIf: [:]) == nil)

        // HTML: tags go, links stay (web only), scripts and javascript: links vanish.
        let html = #"<h2>Week 1</h2><p>Read <a href="https://example.com/a?b=1&amp;c=2">the <b>guide</b></a> &amp; <a href="javascript:alert(1)">bad</a>.</p><script>alert(1)</script><ul><li>One</li><li>Two</li></ul>"#
        let md = CanvasHTML.markdown(html)
        check("html heading kept", md.contains("## Week 1"))
        check("html link becomes markdown", md.contains("](https://example.com/a?b=1&c=2)"))
        check("javascript link dropped", !md.contains("javascript"))
        check("script removed", !md.contains("alert"))
        check("list items bulleted", md.contains("• One") && md.contains("• Two"))

        // Host validation: a token must only ever go to a plain https host.
        check("host accepts bare name", CanvasConfig.normalize("School.Instructure.com") == "school.instructure.com")
        check("host strips scheme and path", CanvasConfig.normalize("https://school.instructure.com/courses/1") == "school.instructure.com")
        check("host rejects http", CanvasConfig.normalize("http://school.instructure.com") == nil)
        check("host rejects credentials and ports", CanvasConfig.normalize("evil.com@school.instructure.com") == nil && CanvasConfig.normalize("school.instructure.com:8080") == nil)
        check("download names are safe", CanvasDownloads.safeName("../../etc/passwd") == "..-..-etc-passwd" || !CanvasDownloads.safeName("../../etc/passwd").contains("/"))
    }

    private static func liveProbe() async {
        let client = CanvasClient.shared
        print("--- live (counts and field names only) ---")
        print("token in Keychain: \(CanvasKeychain.hasToken), host: \(CanvasConfig.host)")
        guard CanvasKeychain.hasToken else { print("SKIP live: no token"); return }
        do {
            let p = try await client.raw("/api/v1/users/self/profile")
            print("profile: HTTP \(p.status) cost=\(p.cost ?? -1) remaining=\(p.remaining ?? -1) \(p.shape)")
        } catch { print("profile: \(error.localizedDescription)"); check("live profile", false); return }
        let store = CanvasStore.shared
        store.loadIfNeeded()
        await store.refresh(force: true)
        print("connection: \(store.connection)")
        check("live refresh connected", store.connection == .connected)
        print("courses: \(store.courses.count), visible: \(store.visibleCourses.count)")
        for (index, course) in store.visibleCourses.enumerated() {
            let list = store.assignments[course.id.value] ?? []
            print("course#\(index): assignments=\(list.count) withSubmission=\(list.filter { $0.submission != nil }.count) graded=\(list.filter { $0.submission?.score != nil }.count) outstanding=\(list.filter(\.isOutstanding).count) rubric=\(list.filter { $0.rubric != nil }.count) gradeVisible=\(course.currentScore != nil) hasTerm=\(course.term != nil) teachers=\(course.teachers?.count ?? 0)")
        }
        print("dueSoon(14d): \(store.dueSoon(within: 14).count), missing: \(store.missing.count), announcements: \(store.announcements.count), planner: \(store.planner.count), conversations: \(store.conversations.count), unread: \(store.unreadMessages), events: \(store.events.count)")
        print("unavailable sections: \(store.unavailable.sorted())")
        do {
            let r = try await client.raw("/api/v1/planner/items", [.init(name: "start_date", value: "2026-10-01"), .init(name: "end_date", value: "2026-12-31")])
            print("planner probe: HTTP \(r.status) \(r.shape)")
        } catch { print("planner probe error: \(error.localizedDescription)") }
        print("planner decode: " + (await client.decodeReport(CanvasPlannerItem.self, "/api/v1/planner/items", [.init(name: "start_date", value: "2026-10-01"), .init(name: "end_date", value: "2026-12-31")])))
        print("announcements decode: " + (await client.decodeReport(CanvasTopic.self, "/api/v1/announcements", store.visibleCourses.map { URLQueryItem(name: "context_codes[]", value: "course_\($0.id.value)") })))
        print("conversations decode: " + (await client.decodeReport(CanvasConversation.self, "/api/v1/conversations")))
        print("calendar decode: " + (await client.decodeReport(CanvasCalendarEvent.self, "/api/v1/users/self/calendar_events", [.init(name: "start_date", value: "2026-10-01"), .init(name: "end_date", value: "2026-12-31")])))
        do {
            let r = try await client.raw("/api/v1/users/self/todo")
            print("todo probe: HTTP \(r.status) \(r.shape)")
        } catch { print("todo probe error: \(error.localizedDescription)") }
        if let first = store.visibleCourses.first {
            let data = store.detail(first.id.value)
            for section in CanvasCourseData.Section.allCases {
                await data.load(section)
                print("course#0 \(section.rawValue): \(data.phase(section))")
            }
            print("course#0 tabs: \(data.tabs.map { ($0.id) + ($0.hidden == true ? "(hidden)" : "") })")
            print("course#0 counts: groups-of-assignments=\(data.assignmentGroups.count) modules=\(data.modules.count) discussions=\(data.discussions.count) pages=\(data.pages.count) files=\(data.files.count) quizzes=\(data.quizzes.count) people=\(data.people.count) groups=\(data.groups.count) syllabusChars=\(data.syllabus?.count ?? 0)")
            let calc = CanvasGradeCalc.compute(groups: data.assignmentGroups, weighted: first.applyAssignmentGroupWeights ?? false)
            print("course#0 calculator vs Canvas: haveBoth=\(calc.percent != nil && first.currentScore != nil) diff=\(calc.percent != nil && first.currentScore != nil ? String(format: "%.2f", abs((calc.percent ?? 0) - (first.currentScore ?? 0))) : "n/a")")
        }
    }
}
