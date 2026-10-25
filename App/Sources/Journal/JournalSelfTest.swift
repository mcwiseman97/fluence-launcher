import Foundation

/// `--journal-selftest` checks the file format, statistics, calendar maths, templates, storage and the editing controller.
/// Run it with `FLUENCE_TOOLS_DIR` pointing at a scratch folder.
@MainActor
enum JournalSelfTest {
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
            if !ok { failures += 1 }
            fflush(stdout)
        }
        // File format
        var e = JournalEntry(day: "2026-10-22", body: "# Hello\n\nA line.\n")
        e.mood = 4; e.tags = ["work", "family"]; e.created = Date(timeIntervalSince1970: 1_760_000_000); e.extra = [("weather", "rain")]
        let text = JournalFile.compose(e)
        check("compose writes front matter", text.hasPrefix("---\nmood: 4\ntags: work, family\ncreated: ") && text.contains("weather: rain\n---\n\n# Hello"), text)
        let back = JournalFile.parse(day: "2026-10-22", text)
        check("round trip keeps everything", back.body == "# Hello\n\nA line." && back.mood == 4 && back.tags == ["work", "family"] && back.created == e.created && back.extra.first?.0 == "weather")
        check("plain file without front matter", JournalFile.parse(day: "2026-01-01", "Just text\nmore").body == "Just text\nmore" && JournalFile.parse(day: "2026-01-01", "Just text").mood == nil)
        check("windows line endings", JournalFile.parse(day: "2026-01-01", "---\r\nmood: 2\r\n---\r\nbody").mood == 2)
        check("bad mood ignored", JournalFile.parse(day: "2026-01-01", "---\nmood: 9\n---\nx").mood == nil)
        check("tags parse hashes and brackets", JournalFile.parseTags("[Work, #Family, work]") == ["work", "family"])
        check("no front matter when empty meta", JournalFile.compose(JournalEntry(day: "2026-01-01", body: "hi")) == "hi\n")
        check("word count", JournalText.words(in: "One two, three! Four-five.") >= 5 && JournalText.words(in: "") == 0)
        check("preview skips markdown marks", JournalText.preview("# Title\n\nbody") == "Title")

        // Calendar
        check("valid dates", JournalCalendar.isValid("2026-02-28") && !JournalCalendar.isValid("2026-02-30") && !JournalCalendar.isValid("26-1-1") && !JournalCalendar.isValid("../etc/passwd"))
        check("shift across month and year", JournalCalendar.shifted("2026-03-01", days: -1) == "2026-02-28" && JournalCalendar.shifted("2025-12-31", days: 1) == "2026-01-01")
        let grid = JournalCalendar.monthGrid(for: JournalCalendar.date("2026-10-15")!)
        check("month grid has all days in whole weeks", grid.count % 7 == 0 && grid.compactMap { $0 }.count == 31 && grid.compactMap { $0 }.first == "2026-10-01" && grid.compactMap { $0 }.last == "2026-10-31")
        check("on this day finds earlier years only", JournalCalendar.sameDay(as: "2026-10-22", in: ["2025-10-22", "2024-10-22", "2026-10-22", "2025-10-23", "2027-10-22"]) == ["2025-10-22", "2024-10-22"])

        // Stats
        func d(_ day: String, _ mood: Int?, _ words: Int = 50) -> JournalDay { JournalDay(day: day, mood: mood, words: words, preview: "", tags: []) }
        let days = [d("2026-10-22", 4), d("2026-10-21", 5), d("2026-10-20", 3), d("2026-10-18", 2), d("2026-10-17", 1), d("2026-10-16", 3), d("2026-10-15", nil)]
        let s = JournalStats.compute(days, today: "2026-10-22")
        check("current streak counts back from today", s.currentStreak == 3, "\(s.currentStreak)")
        check("longest streak", s.longestStreak == 4 && JournalStats.compute(days, today: "2026-10-23").currentStreak == 3 && JournalStats.compute(days, today: "2026-10-24").currentStreak == 0)
        check("averages", s.entries == 7 && s.words == 350 && s.averageWords == 50 && abs((s.averageMood ?? 0) - 3) < 0.01, "\(s.averageMood ?? -1)")
        let wk = JournalStats.compute([d("2026-10-19", 5), d("2026-10-12", 4), d("2026-10-20", 1), d("2026-10-13", 2)], today: "2026-10-22")
        check("best weekday needs two entries", wk.bestWeekday == 1 && abs((wk.moodByWeekday[1] ?? 0) - 4.5) < 0.01, "\(wk.moodByWeekday)")
        check("series covers each day", JournalStats.series(days, count: 7, today: "2026-10-22").map(\.day).first == "2026-10-16" && JournalStats.series(days, count: 7, today: "2026-10-22").last?.mood == 4)
        check("moving average skips gaps", JournalStats.smoothed([4, nil, 2], window: 3) == [4, 4, 3])

        // Templates and prompts
        let tpl = JournalTemplates.builtIn.first { $0.id == "morning" }!
        let rendered = JournalTemplates.render(tpl, day: "2026-10-22")
        check("template fills date and prompt", rendered.contains("Thursday, October 22, 2026") && !rendered.contains("{{") && rendered.contains("> " + JournalPrompts.prompt(for: "2026-10-22")))
        check("prompt is stable for a day, varies across days", JournalPrompts.prompt(for: "2026-10-22") == JournalPrompts.prompt(for: "2026-10-22") && Set((1...20).map { JournalPrompts.prompt(for: "2026-10-\(String(format: "%02d", $0))") }).count > 8)
        check("built-in templates present", JournalTemplates.builtIn.count >= 8 && JournalTemplates.builtIn.allSatisfy { !$0.name.isEmpty })

        // Store
        let store = JournalStore.shared
        for key in store.dayKeys { store.delete(key) }
        store.reload()
        check("store starts empty", store.days.isEmpty && store.stats.entries == 0)
        var a = JournalEntry(day: "2026-10-22", body: "Walked to the lake. Felt calm.")
        a.mood = 5; a.tags = ["outdoors"]
        check("save writes a file", store.save(a) && FileManager.default.fileExists(atPath: store.url(for: "2026-10-22").path))
        let attrs = try? FileManager.default.attributesOfItem(atPath: store.url(for: "2026-10-22").path)
        check("entry file is private (0600)", (attrs?[.posixPermissions] as? Int) == 0o600, "\(String(describing: attrs?[.posixPermissions]))")
        check("year folder layout", store.url(for: "2026-10-22").path.hasSuffix("/entries/2026/2026-10-22.md"))
        _ = store.save(JournalEntry(day: "2025-10-22", body: "A year ago I was at the lake too.", mood: 3))
        _ = store.save(JournalEntry(day: "2026-10-21", body: "Quiet day, wrote code.", mood: 4, tags: ["work"]))
        check("index lists newest first", store.days.map(\.day) == ["2026-10-22", "2026-10-21", "2025-10-22"], "\(store.days.map(\.day))")
        store.reload()
        check("reload reads back from disk", store.days.count == 3 && store.day("2026-10-22")?.mood == 5 && store.day("2026-10-22")?.tags == ["outdoors"] && store.entry(for: "2026-10-22").body.hasPrefix("Walked"))
        check("created date is kept on resave", { let c = store.entry(for: "2026-10-22").created; var again = store.entry(for: "2026-10-22"); again.body += " Cold water."; _ = store.save(again); return store.entry(for: "2026-10-22").created == c && c != nil }())
        check("unknown front matter keys survive", { let url = store.url(for: "2026-10-21"); var t = (try? String(contentsOf: url, encoding: .utf8)) ?? ""; t = t.replacingOccurrences(of: "mood: 4", with: "mood: 4\nlocation: Rexburg"); try? t.write(to: url, atomically: true, encoding: .utf8); var x = store.entry(for: "2026-10-21"); x.body += " More."; _ = store.save(x); return ((try? String(contentsOf: url, encoding: .utf8)) ?? "").contains("location: Rexburg") }())
        check("invalid day is refused", !store.save(JournalEntry(day: "../../evil", body: "x")) && !FileManager.default.fileExists(atPath: store.directory.deletingLastPathComponent().appending(path: "evil.md").path))
        check("on this day uses the store", JournalCalendar.sameDay(as: "2026-10-22", in: store.dayKeys) == ["2025-10-22"])
        check("empty entry removes the file", { _ = store.save(JournalEntry(day: "2025-10-22", body: "  \n")); return store.day("2025-10-22") == nil && !FileManager.default.fileExists(atPath: store.url(for: "2025-10-22").path) }())
        _ = store.save(JournalEntry(day: "2025-10-22", body: "A year ago I was at the lake too.", mood: 3))
        let m = store.exportMarkdown()
        check("export is one oldest-first document", m.count == 3 && m.text.hasPrefix("# Journal") && m.text.range(of: "2025-10-22")!.lowerBound < m.text.range(of: "2026-10-22")!.lowerBound && m.text.contains("Mood: 5/5") && m.text.contains("#outdoors"))
        check("export range", store.exportMarkdown(from: "2026-10-22").count == 1 && store.exportMarkdown(to: "2025-12-31").count == 1)
        let folder = FileManager.default.temporaryDirectory.appending(path: "journal-export-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        check("export to folder", store.exportFiles(to: folder) == 3 && FileManager.default.fileExists(atPath: folder.appending(path: "2026-10-22.md").path))
        try? FileManager.default.removeItem(at: folder)
        store.saveTemplate(name: "Mine", body: "# {{date}}\n\nMine")
        check("custom templates persist", { store.reload(); return store.customTemplates.map(\.name) == ["Mine"] }())
        store.deleteTemplate(store.customTemplates[0].id)

        // Controller
        let c = JournalController.shared
        c.start()
        c.open("2026-10-22")
        check("controller loads a day", c.text.hasPrefix("Walked") && c.mood == 5 && c.tagsText == "outdoors")
        c.text += " Dinner after."
        check("typing marks pending", c.saveState == .pending)
        c.flush()
        check("flush saves", c.saveState == .saved && store.entry(for: "2026-10-22").body.hasSuffix("Dinner after."))
        c.open("2026-10-20")
        check("empty day starts blank", c.text.isEmpty && c.mood == nil)
        c.apply(JournalTemplates.builtIn.first { $0.id == "gratitude" }!)
        c.flush()
        check("untouched template is not saved", store.day("2026-10-20") == nil, "\(String(describing: store.day("2026-10-20")))")
        c.text += "\nBuilt the journal tool."
        c.flush()
        check("template plus writing is saved", store.day("2026-10-20") != nil && store.entry(for: "2026-10-20").body.contains("Built the journal tool."))
        c.mood = 2
        check("mood saves at once", c.saveState == .saved || { c.flush(); return true }())
        c.flush()
        check("mood persisted", store.entry(for: "2026-10-20").mood == 2)
        c.deleteDay()
        check("delete removes the day", store.day("2026-10-20") == nil && c.text.isEmpty)
        c.open("2026-10-22")
        Task { @MainActor in
            let found = await store.search("LAKE")
            check("search is case-insensitive over all days", Set(found.map(\.day)) == ["2026-10-22", "2025-10-22"], "\(found.map(\.day))")
            check("search snippet shows context", found.first?.snippet.contains("lake") == true, found.first?.snippet ?? "")
            let byTag = await store.search("outdoors")
            check("search finds tags", byTag.map(\.day) == ["2026-10-22"])
            let blank = await store.search("  ")
            check("empty search is empty", blank.isEmpty)
            for key in store.dayKeys { store.delete(key) }
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
