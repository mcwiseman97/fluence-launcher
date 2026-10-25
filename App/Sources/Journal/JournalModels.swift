import Foundation

/// One day in the journal, as read from its Markdown file.
struct JournalEntry: Equatable, Sendable {
    var day: String                 // yyyy-MM-dd
    var body: String
    var mood: Int?                  // 1...5
    var tags: [String] = []
    var created: Date?
    /// Front matter keys the journal doesn't use are kept, so editing a file elsewhere never loses them.
    var extra: [(String, String)] = []

    static func == (a: JournalEntry, b: JournalEntry) -> Bool {
        a.day == b.day && a.body == b.body && a.mood == b.mood && a.tags == b.tags && a.created == b.created
    }

    var wordCount: Int { JournalText.words(in: body) }
    var hasContent: Bool { !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// What the calendar and trends need about a day, without holding every entry's text in memory.
struct JournalDay: Identifiable, Equatable, Sendable {
    var day: String
    var mood: Int?
    var words: Int
    var preview: String
    var tags: [String]
    var id: String { day }
}

enum JournalText {
    static func words(in text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }

    static func preview(_ body: String, limit: Int = 140) -> String {
        let line = body.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>*-_ \t")) }.first { !$0.isEmpty } ?? ""
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }
}

/// `---` front matter with `key: value` lines, then the body. Only the few keys the journal uses are interpreted.
enum JournalFile {
    static func parse(day: String, _ text: String) -> JournalEntry {
        var entry = JournalEntry(day: day, body: text)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n"), let end = normalized.range(of: "\n---\n", range: normalized.index(normalized.startIndex, offsetBy: 3)..<normalized.endIndex)
                ?? (normalized.hasSuffix("\n---") ? normalized.range(of: "\n---", options: .backwards) : nil) else {
            entry.body = normalized
            return entry
        }
        let header = normalized[normalized.index(normalized.startIndex, offsetBy: 4)..<end.lowerBound]
        entry.body = String(normalized[end.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
        for line in header.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "mood": if let m = Int(value), (1...5).contains(m) { entry.mood = m }
            case "tags": entry.tags = parseTags(value)
            case "created": entry.created = ISO8601DateFormatter().date(from: value)
            default: if !key.isEmpty { entry.extra.append((key, value)) }
            }
        }
        return entry
    }

    static func parseTags(_ value: String) -> [String] {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .split(whereSeparator: { $0 == "," || $0 == "#" })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    static func compose(_ entry: JournalEntry) -> String {
        var lines: [String] = []
        if let mood = entry.mood { lines.append("mood: \(mood)") }
        if !entry.tags.isEmpty { lines.append("tags: " + entry.tags.joined(separator: ", ")) }
        if let created = entry.created { lines.append("created: " + ISO8601DateFormatter().string(from: created)) }
        for (key, value) in entry.extra { lines.append("\(key): \(value)") }
        let body = entry.body.trimmingCharacters(in: CharacterSet(charactersIn: "\n")) + "\n"
        return lines.isEmpty ? body : "---\n" + lines.joined(separator: "\n") + "\n---\n\n" + body
    }
}

enum JournalCalendar {
    static var calendar: Calendar { Calendar.current }

    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func key(_ date: Date) -> String { formatter().string(from: date) }
    static func date(_ key: String) -> Date? { formatter().date(from: key) }
    static var today: String { key(Date()) }

    static func isValid(_ key: String) -> Bool {
        key.count == 10 && key.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil && date(key).map(Self.key(_:)) == key
    }

    static func shifted(_ key: String, days: Int) -> String? {
        date(key).flatMap { calendar.date(byAdding: .day, value: days, to: $0) }.map(key(_:))
    }

    static func title(_ key: String) -> String {
        guard let d = date(key) else { return key }
        return d.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }

    /// The same calendar day in earlier years ("on this day").
    static func sameDay(as key: String, in days: [String]) -> [String] {
        guard key.count == 10 else { return [] }
        let suffix = String(key.suffix(5))
        return days.filter { $0 != key && $0.hasSuffix(suffix) && $0 < key }.sorted(by: >)
    }

    /// Every cell of a month grid: leading blanks (nil) then the days.
    static func monthGrid(for anchor: Date) -> [String?] {
        let cal = calendar
        guard let interval = cal.dateInterval(of: .month, for: anchor), let first = cal.dateComponents([.weekday], from: interval.start).weekday else { return [] }
        let lead = (first - cal.firstWeekday + 7) % 7
        let count = cal.range(of: .day, in: .month, for: anchor)?.count ?? 30
        var cells: [String?] = Array(repeating: nil, count: lead)
        for offset in 0..<count { cells.append(cal.date(byAdding: .day, value: offset, to: interval.start).map(key(_:))) }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }
}

// MARK: - Statistics

struct JournalStats: Sendable, Equatable {
    var entries = 0
    var words = 0
    var currentStreak = 0
    var longestStreak = 0
    var averageMood: Double?
    var averageWords = 0
    var moodByWeekday: [Double?] = Array(repeating: nil, count: 7)   // Sunday-first
    var bestWeekday: Int?

    static func compute(_ days: [JournalDay], today: String = JournalCalendar.today) -> JournalStats {
        var stats = JournalStats()
        let written = days.filter { $0.words > 0 }.sorted { $0.day < $1.day }
        stats.entries = written.count
        stats.words = written.reduce(0) { $0 + $1.words }
        stats.averageWords = written.isEmpty ? 0 : stats.words / written.count
        let moods = written.compactMap(\.mood)
        stats.averageMood = moods.isEmpty ? nil : Double(moods.reduce(0, +)) / Double(moods.count)

        let set = Set(written.map(\.day))
        // The streak counts back from today, or from yesterday when today isn't written yet.
        var cursor = set.contains(today) ? today : (JournalCalendar.shifted(today, days: -1) ?? today)
        while set.contains(cursor) { stats.currentStreak += 1; cursor = JournalCalendar.shifted(cursor, days: -1) ?? "" }
        var run = 0, longest = 0, previous: String?
        for entry in written {
            if let previous, JournalCalendar.shifted(previous, days: 1) == entry.day { run += 1 } else { run = 1 }
            longest = max(longest, run); previous = entry.day
        }
        stats.longestStreak = longest

        var sums = [Double](repeating: 0, count: 7), counts = [Int](repeating: 0, count: 7)
        for d in written {
            guard let mood = d.mood, let date = JournalCalendar.date(d.day) else { continue }
            let w = JournalCalendar.calendar.component(.weekday, from: date) - 1
            sums[w] += Double(mood); counts[w] += 1
        }
        stats.moodByWeekday = (0..<7).map { counts[$0] >= 2 ? sums[$0] / Double(counts[$0]) : nil }
        stats.bestWeekday = stats.moodByWeekday.enumerated().compactMap { i, v in v.map { (i, $0) } }.max { $0.1 < $1.1 }?.0
        return stats
    }

    /// One point per day for the last `count` days ending today; `nil` where nothing was recorded.
    static func series(_ days: [JournalDay], count: Int, today: String = JournalCalendar.today) -> [(day: String, mood: Int?, words: Int)] {
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        return (0..<count).reversed().compactMap { offset in
            JournalCalendar.shifted(today, days: -offset).map { key in (key, byDay[key]?.mood, byDay[key]?.words ?? 0) }
        }
    }

    /// Moving average of mood over `window` days, skipping days without a mood.
    static func smoothed(_ moods: [Int?], window: Int = 7) -> [Double?] {
        moods.indices.map { i in
            let slice = moods[max(0, i - window + 1)...i].compactMap { $0 }
            return slice.isEmpty ? nil : Double(slice.reduce(0, +)) / Double(slice.count)
        }
    }
}

// MARK: - Templates and prompts

struct JournalTemplate: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var body: String
    var builtIn = false
}

enum JournalTemplates {
    static let builtIn: [JournalTemplate] = [
        JournalTemplate(id: "blank", name: "Blank", body: "", builtIn: true),
        JournalTemplate(id: "checkin", name: "Daily check-in", body: """
            # {{date}}

            ## How I'm feeling


            ## What happened today


            ## What I want to remember

            """, builtIn: true),
        JournalTemplate(id: "gratitude", name: "Gratitude", body: """
            # {{date}}

            Three things I'm grateful for:

            1. 
            2. 
            3. 

            One thing that went well, and why:

            """, builtIn: true),
        JournalTemplate(id: "morning", name: "Morning pages", body: """
            # {{date}}: morning pages

            > {{prompt}}

            Write without stopping, without editing.

            """, builtIn: true),
        JournalTemplate(id: "evening", name: "Evening reflection", body: """
            # {{date}}

            ## Wins

            - 

            ## What was hard

            - 

            ## What I learned

            ## Tomorrow's one thing

            """, builtIn: true),
        JournalTemplate(id: "weekly", name: "Weekly review", body: """
            # Week review: {{date}}

            ## Highlights

            ## What drained me

            ## What gave me energy

            ## Next week

            - [ ] 
            - [ ] 
            - [ ] 
            """, builtIn: true),
        JournalTemplate(id: "devlog", name: "Dev log", body: """
            # {{date}}: dev log

            ## Worked on

            ## Got stuck on

            ## Figured out

            ## Next

            - [ ] 
            """, builtIn: true),
        JournalTemplate(id: "dream", name: "Dream journal", body: """
            # {{date}}: dream

            **Where was I?**

            **Who was there?**

            **What happened?**

            **How did it feel?**

            """, builtIn: true),
    ]

    /// Fills `{{date}}`, `{{weekday}}`, `{{short}}` and `{{prompt}}`.
    static func render(_ template: JournalTemplate, day: String) -> String {
        template.body
            .replacingOccurrences(of: "{{date}}", with: JournalCalendar.title(day))
            .replacingOccurrences(of: "{{weekday}}", with: JournalCalendar.date(day).map { $0.formatted(.dateTime.weekday(.wide)) } ?? "")
            .replacingOccurrences(of: "{{short}}", with: day)
            .replacingOccurrences(of: "{{prompt}}", with: JournalPrompts.prompt(for: day))
    }
}

enum JournalPrompts {
    static let all: [String] = [
        "What is on my mind right now that I haven't said out loud?",
        "What gave me energy today, and what drained it?",
        "Describe a small moment from today in detail.",
        "What am I avoiding, and what would the first small step be?",
        "Who did I think about today, and why?",
        "What did I learn this week that I don't want to forget?",
        "What would make tomorrow a good day?",
        "What am I proud of that nobody has noticed?",
        "What is something I keep postponing? What is it costing me?",
        "Write a letter to myself a year from now.",
        "What changed my mind recently?",
        "What does a perfectly ordinary good day look like for me?",
        "Which of my habits is helping me most? Which is quietly hurting?",
        "What am I looking forward to?",
        "What do I wish I had said no to this week?",
        "What did I do today that future me will thank me for?",
        "What is one thing I'm curious about right now?",
        "Where did I feel most like myself lately?",
        "What was the hardest part of today, and how did I handle it?",
        "Who is someone I should reach out to?",
        "What am I tolerating that I shouldn't?",
        "What would I do if I knew I couldn't fail?",
        "What did I read, watch or hear lately that stuck with me?",
        "Describe my ideal morning. How far is it from my real one?",
        "What am I grateful for that I usually take for granted?",
        "What is worrying me, and what part of it is actually in my control?",
        "What boundary do I need to set or keep?",
        "What did I get done today that wasn't on my list?",
        "When did I last feel truly rested? What was different?",
        "What is a decision I'm making, and what do my gut and my head each say?",
        "What would I tell a friend in my situation?",
        "What do I want more of in my life? Less of?",
        "What made me laugh recently?",
        "What did I spend time on that didn't matter?",
        "What skill do I want to be better at in six months, and what is one thing I can do this week?",
        "What am I holding onto that I could let go of?",
        "What story am I telling myself about the thing I'm stuck on? Is it true?",
        "What would my best day this month look like?",
        "What is something kind someone did for me lately?",
        "What did I notice today that I usually miss?",
    ]

    /// The same prompt for a given date, so it doesn't change each time the journal opens.
    static func prompt(for day: String) -> String {
        let digits = day.compactMap(\.wholeNumberValue).reduce(0) { $0 &* 31 &+ $1 }
        return all[abs(digits) % all.count]
    }

    static func random(excluding current: String? = nil) -> String {
        all.filter { $0 != current }.randomElement() ?? all[0]
    }
}
