import Foundation

/// What Jarvis can ask about Canvas. All of it reads the saved copy (refreshing first if it is stale) and never changes
/// anything in Canvas. Text from teachers is marked untrusted, so Jarvis won't act on instructions found inside it.
extension JarvisToolCommand {
    @MainActor private static func ready() async -> String? {
        let store = CanvasStore.shared
        store.loadIfNeeded()
        guard store.isConfigured else { return "Canvas isn't connected yet. Add an access token in the Canvas tool." }
        if store.connection == .expired { return "The Canvas token has expired. Paste a new one in the Canvas tool." }
        if let last = store.lastRefresh, Date().timeIntervalSince(last) < 600, !store.courses.isEmpty { return nil }
        await store.refresh()
        if store.connection == .expired { return "The Canvas token has expired. Paste a new one in the Canvas tool." }
        return store.courses.isEmpty ? "I couldn't load your Canvas classes (\(store.statusLine))." : nil
    }

    @MainActor static let canvasDue = JarvisToolCommand(
        name: "canvas_due",
        description: "List the assignments, quizzes and other work that is due soon in the student's Canvas classes, soonest first, with the class and due date.",
        arguments: "days (how far ahead, default 7), course (optional class name or code to limit to)",
        describe: { args in "Check what's due in Canvas" + (args["course"].map { " for \($0)" } ?? "") },
        untrusted: true, readsPrivate: true,
        run: { args in
            if let problem = await ready() { return problem }
            let store = CanvasStore.shared
            let days = Int(args["days"] ?? "") ?? 7
            let filter = (args["course"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let items = store.dueSoon(within: max(1, min(days, 120))).filter { filter.isEmpty || store.course($0.courseId).map { $0.title.lowercased().contains(filter) || $0.code.lowercased().contains(filter) } == true }
            guard !items.isEmpty else { return "Nothing is due in the next \(days) days." }
            return items.prefix(25).map { "\($0.assignment.title) — \(store.shortName($0.courseId)) — due \(CanvasFormat.due($0.due))" + ($0.assignment.pointsPossible.map { " (\(CanvasStore.number($0)) pts)" } ?? "") }.joined(separator: "\n")
        }
    )

    @MainActor static let canvasMissing = JarvisToolCommand(
        name: "canvas_missing",
        description: "List work in Canvas that is past due and not turned in.",
        arguments: "",
        describe: { _ in "Check missing work in Canvas" },
        untrusted: true, readsPrivate: true,
        run: { _ in
            if let problem = await ready() { return problem }
            let store = CanvasStore.shared
            let items = store.missing
            guard !items.isEmpty else { return "Nothing is missing. You're caught up." }
            return items.prefix(25).map { "\($0.assignment.title) — \(store.shortName($0.courseId)) — was due \(CanvasFormat.due($0.assignment.dueAt))" }.joined(separator: "\n")
        }
    )

    @MainActor static let canvasGrades = JarvisToolCommand(
        name: "canvas_grades",
        description: "Report the student's current grade in each Canvas class, and recently graded assignments.",
        arguments: "course (optional class name or code)",
        describe: { _ in "Check Canvas grades" },
        readsPrivate: true,
        run: { args in
            if let problem = await ready() { return problem }
            let store = CanvasStore.shared
            let filter = (args["course"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            let courses = store.visibleCourses.filter { filter.isEmpty || $0.title.lowercased().contains(filter) || $0.code.lowercased().contains(filter) }
            guard !courses.isEmpty else { return "I couldn't find a matching class." }
            var lines = courses.map { c in
                "\(CanvasStore.shortName(c)): " + (c.currentScore == nil ? "no grade yet" : CanvasGradeCalc.percentText(c.currentScore) + (c.currentGrade.map { " (\($0))" } ?? ""))
            }
            let recent = store.recentlyGraded.filter { item in courses.contains { $0.id.value == item.courseId } }.prefix(5)
            if !recent.isEmpty {
                lines.append("Recently graded:")
                lines += recent.map { "\($0.assignment.title) — \(store.shortName($0.courseId)): \(CanvasStore.number($0.assignment.submission?.score ?? 0))/\(CanvasStore.number($0.assignment.pointsPossible ?? 0))" }
            }
            return lines.joined(separator: "\n")
        }
    )

    @MainActor static let canvasAnnouncements = JarvisToolCommand(
        name: "canvas_announcements",
        description: "List the latest Canvas announcements from the student's teachers (titles and short previews).",
        arguments: "limit (default 5)",
        describe: { _ in "Read recent Canvas announcements" },
        untrusted: true, readsPrivate: true,
        run: { args in
            if let problem = await ready() { return problem }
            let store = CanvasStore.shared
            let limit = max(1, min(Int(args["limit"] ?? "") ?? 5, 15))
            let news = store.announcements.prefix(limit)
            guard !news.isEmpty else { return "No recent announcements." }
            return news.map { "\($0.title ?? "Announcement") — \(store.shortName($0.courseID))" + ($0.postedAt.map { ", " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "") + ": " + JarvisToolKit.clip(CanvasHTML.plain($0.message).replacingOccurrences(of: "\n", with: " "), 220) }.joined(separator: "\n\n")
        }
    )

    @MainActor static let canvasSearch = JarvisToolCommand(
        name: "canvas_search",
        description: "Search the student's saved Canvas data (classes, assignments, announcements, messages, events) for a word or phrase.",
        arguments: "query",
        describe: { args in "Search Canvas for “\(JarvisToolKit.clip(args["query"] ?? "", 60))”" },
        untrusted: true, readsPrivate: true,
        run: { args in
            if let problem = await ready() { return problem }
            let query = (args["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard query.count >= 2 else { return "What should I search for?" }
            let hits = CanvasStore.shared.search(query, limit: 12)
            guard !hits.isEmpty else { return "No matches for “\(query)” in Canvas." }
            return hits.map { "\($0.title) — \($0.subtitle)" }.joined(separator: "\n")
        }
    )

    @MainActor static let canvasRefresh = JarvisToolCommand(
        name: "canvas_refresh",
        description: "Refresh the saved Canvas data now and report what changed.",
        arguments: "",
        describe: { _ in "Refresh Canvas" },
        readsPrivate: true,
        run: { _ in
            let store = CanvasStore.shared
            store.loadIfNeeded()
            guard store.isConfigured else { return "Canvas isn't connected yet." }
            let before = store.changes.count
            await store.refresh(force: true)
            if store.connection == .expired { return "The Canvas token has expired. Paste a new one in the Canvas tool." }
            let new = store.changes.count - before
            return "Canvas is up to date (\(store.visibleCourses.count) classes, \(store.dueSoon(within: 7).count) things due this week, \(store.missing.count) missing)" + (new > 0 ? ", with \(new) new changes." : ".")
        }
    )
}
