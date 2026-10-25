import AppKit
import Observation

/// What one book got on one day.
struct BookDay: Codable, Equatable, Sendable {
    var seconds = 0
    var turns = 0                 // forward page turns
    var advance = 0.0             // fraction of the book moved forward (small steps only, so jumps don't count as reading)
}

struct ReadingDay: Codable, Equatable, Sendable {
    var seconds = 0
    var turns = 0
    var perBook: [String: BookDay] = [:]
}

struct StatsFile: Codable {
    var days: [String: ReadingDay] = [:]
}

struct StreakInfo: Equatable, Sendable {
    var current = 0
    var longest = 0
    var todaySeconds = 0
}

/// Pure calculations over the daily log, so they can be tested without a window or a timer.
enum ReadingStatsCalc {
    /// A day counts toward a streak after two minutes of reading.
    static let streakSeconds = 120

    static func key(_ date: Date) -> String { JournalCalendar.key(date) }

    static func streaks(_ days: [String: ReadingDay], today: String = JournalCalendar.today) -> StreakInfo {
        let reading = Set(days.filter { $0.value.seconds >= streakSeconds }.keys)
        var info = StreakInfo(todaySeconds: days[today]?.seconds ?? 0)
        var cursor = reading.contains(today) ? today : (JournalCalendar.shifted(today, days: -1) ?? today)
        while reading.contains(cursor) { info.current += 1; cursor = JournalCalendar.shifted(cursor, days: -1) ?? "" }
        var run = 0, previous: String?
        for day in reading.sorted() {
            if let previous, JournalCalendar.shifted(previous, days: 1) == day { run += 1 } else { run = 1 }
            info.longest = max(info.longest, run); previous = day
        }
        return info
    }

    /// One entry per day for the last `count` days ending today.
    static func series(_ days: [String: ReadingDay], count: Int, today: String = JournalCalendar.today) -> [(day: String, seconds: Int, turns: Int)] {
        (0..<count).reversed().compactMap { offset in
            JournalCalendar.shifted(today, days: -offset).map { ($0, days[$0]?.seconds ?? 0, days[$0]?.turns ?? 0) }
        }
    }

    /// Minutes read in the 7 days ending today, and in the 7 before those.
    static func weekTotals(_ days: [String: ReadingDay], today: String = JournalCalendar.today) -> (this: Int, last: Int) {
        let s = series(days, count: 14, today: today)
        return (s.suffix(7).reduce(0) { $0 + $1.seconds }, s.prefix(7).reduce(0) { $0 + $1.seconds })
    }

    /// 0 (nothing) to 4 (a lot) for a heat map cell.
    static func level(seconds: Int) -> Int {
        switch seconds {
        case ..<1: 0
        case ..<(10 * 60): 1
        case ..<(30 * 60): 2
        case ..<(60 * 60): 3
        default: 4
        }
    }

    /// Average minutes read on each weekday (Sunday first), over days with any reading.
    static func weekdayAverages(_ days: [String: ReadingDay]) -> [Double] {
        var sums = [Double](repeating: 0, count: 7), counts = [Int](repeating: 0, count: 7)
        for (key, day) in days where day.seconds > 0 {
            guard let date = JournalCalendar.date(key) else { continue }
            let w = JournalCalendar.calendar.component(.weekday, from: date) - 1
            sums[w] += Double(day.seconds) / 60; counts[w] += 1
        }
        return (0..<7).map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : 0 }
    }

    struct BookTotals: Equatable, Sendable {
        var seconds = 0
        var turns = 0
        var advance = 0.0
        var firstDay: String?
        var lastDay: String?
        var days = 0
    }

    static func totals(for bookID: String, _ days: [String: ReadingDay]) -> BookTotals {
        var t = BookTotals()
        for (key, day) in days {
            guard let b = day.perBook[bookID], b.seconds > 0 || b.turns > 0 else { continue }
            t.seconds += b.seconds; t.turns += b.turns; t.advance += b.advance; t.days += 1
            if t.firstDay == nil || key < t.firstDay! { t.firstDay = key }
            if t.lastDay == nil || key > t.lastDay! { t.lastDay = key }
        }
        return t
    }

    /// Whole-library speed in fraction-of-a-book per minute can't be compared across books, so speed is kept per book:
    /// fraction per minute, needing at least five minutes and a one percent move to mean anything.
    static func fractionPerMinute(_ t: BookTotals) -> Double? {
        guard t.seconds >= 300, t.advance >= 0.01 else { return nil }
        return t.advance / (Double(t.seconds) / 60)
    }

    /// Words per minute across every book that has a known word count.
    static func wordsPerMinute(days: [String: ReadingDay], words: [String: Int]) -> Double? {
        var minutes = 0.0, read = 0.0
        for day in days.values {
            for (id, b) in day.perBook {
                guard let w = words[id], b.seconds > 0 else { continue }
                minutes += Double(b.seconds) / 60
                read += b.advance * Double(w)
            }
        }
        return minutes >= 5 && read >= 200 ? read / minutes : nil
    }

    static func timeLeft(fractionLeft: Double, fractionPerMinute: Double) -> TimeInterval {
        guard fractionPerMinute > 0 else { return 0 }
        return max(0, fractionLeft / fractionPerMinute) * 60
    }

    static func format(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 1 { return "under a minute" }
        if m < 60 { return "\(m) min" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) h" : "\(h) h \(r) min"
    }
}

/// The log of reading time, kept on this Mac only.
@MainActor
@Observable
final class ReadingStats {
    static let shared = ReadingStats()
    private(set) var days: [String: ReadingDay] = [:]
    private(set) var loaded = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var lastSave = Date()

    func load() {
        guard !loaded else { return }
        loaded = true
        days = ToolStorage.load(StatsFile.self, tool: ReaderLibrary.tool, file: "stats.json")?.days ?? [:]
    }

    func add(seconds: Int, book: UUID, date: Date = Date()) {
        mutate(book, date) { $0.seconds += seconds }
        // One day's total is the sum of its books.
        recount(ReadingStatsCalc.key(date))
    }

    func turned(book: UUID, date: Date = Date()) { mutate(book, date) { $0.turns += 1 }; recount(ReadingStatsCalc.key(date)) }

    /// Forward movement through a book while reading; big jumps (a search, the slider) are not reading.
    func advanced(book: UUID, by fraction: Double, date: Date = Date()) {
        guard fraction > 0, fraction <= 0.08 else { return }
        mutate(book, date) { $0.advance += fraction }
    }

    private func mutate(_ book: UUID, _ date: Date, _ change: (inout BookDay) -> Void) {
        let key = ReadingStatsCalc.key(date)
        var day = days[key] ?? ReadingDay()
        var entry = day.perBook[book.uuidString] ?? BookDay()
        change(&entry)
        day.perBook[book.uuidString] = entry
        days[key] = day
        dirty = true
    }

    private func recount(_ key: String) {
        guard var day = days[key] else { return }
        day.seconds = day.perBook.values.reduce(0) { $0 + $1.seconds }
        day.turns = day.perBook.values.reduce(0) { $0 + $1.turns }
        days[key] = day
    }

    func saveIfNeeded(force: Bool = false) {
        guard loaded, dirty, force || Date().timeIntervalSince(lastSave) > 30 else { return }
        dirty = false; lastSave = Date()
        ToolStorage.save(StatsFile(days: days), tool: ReaderLibrary.tool, file: "stats.json")
    }

    func clear() {
        days = [:]; dirty = false
        ToolStorage.save(StatsFile(days: [:]), tool: ReaderLibrary.tool, file: "stats.json")
    }

    func forget(book: UUID) {
        for (key, var day) in days {
            day.perBook[book.uuidString] = nil
            day.seconds = day.perBook.values.reduce(0) { $0 + $1.seconds }
            day.turns = day.perBook.values.reduce(0) { $0 + $1.turns }
            days[key] = day.seconds == 0 && day.turns == 0 ? nil : day
        }
        dirty = true
    }

    /// Merges another log in, keeping the larger figure for any day and book both have.
    func merge(_ other: [String: ReadingDay]) {
        for (key, theirs) in other {
            var mine = days[key] ?? ReadingDay()
            for (book, b) in theirs.perBook {
                var m = mine.perBook[book] ?? BookDay()
                m.seconds = max(m.seconds, b.seconds); m.turns = max(m.turns, b.turns); m.advance = max(m.advance, b.advance)
                mine.perBook[book] = m
            }
            days[key] = mine
            recount(key)
        }
        dirty = true
    }

    var streaks: StreakInfo { ReadingStatsCalc.streaks(days) }
}
