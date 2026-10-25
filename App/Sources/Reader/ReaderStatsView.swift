import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A backup of everything Reader remembers: the library, bookmarks, highlights and the reading log.
struct ReaderBackup: Codable {
    var version = 1
    var library: LibraryFile
    var stats: StatsFile
}

@MainActor
enum ReaderBackupIO {
    static func export() {
        let lib = ReaderLibrary.shared, stats = ReadingStats.shared
        lib.load(); stats.load()
        let backup = ReaderBackup(library: LibraryFile(books: lib.books, bookmarks: lib.bookmarks, highlights: lib.highlights), stats: StatsFile(days: stats.days))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(backup) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "fluence-reader-data.json"
        panel.allowedContentTypes = [.json]
        AppDelegate.shared?.suspendLauncher(); defer { AppDelegate.shared?.resumeLauncher() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Merges a backup into what is here: reading days keep the larger figure, books already in the library keep their
    /// own place, and marks and highlights are added unless they are already present.
    @discardableResult
    static func merge(_ backup: ReaderBackup) -> (books: Int, marks: Int) {
        let lib = ReaderLibrary.shared, stats = ReadingStats.shared
        lib.load(); stats.load()
        stats.merge(backup.stats.days)
        return lib.merge(backup.library)
    }

    static func importFile() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        AppDelegate.shared?.suspendLauncher(); defer { AppDelegate.shared?.resumeLauncher() }
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(ReaderBackup.self, from: data) else { return "That file isn't Reader data." }
        let r = merge(backup)
        return "Imported \(wdPlural(r.books, "book")) and \(wdPlural(r.marks, "bookmark or highlight"))."
    }
}

extension ReaderLibrary {
    /// Adds the books, bookmarks and highlights of a backup that this library doesn't already have.
    func merge(_ file: LibraryFile) -> (books: Int, marks: Int) {
        var map: [UUID: UUID] = [:]
        var newBooks = 0, newMarks = 0
        for incoming in file.books {
            if let existing = books.first(where: { $0.title == incoming.title && $0.format == incoming.format && $0.units == incoming.units }) {
                map[incoming.id] = existing.id
            } else {
                var copy = incoming
                copy.hasCover = false
                addImported(copy)
                map[incoming.id] = copy.id
                newBooks += 1
            }
        }
        for b in file.bookmarks {
            guard let target = map[b.bookID], !bookmarks.contains(where: { $0.id == b.id }) else { continue }
            var copy = b; copy.bookID = target
            addBookmark(copy); newMarks += 1
        }
        for h in file.highlights {
            guard let target = map[h.bookID], !highlights.contains(where: { $0.id == h.id }) else { continue }
            var copy = h; copy.bookID = target
            addHighlight(copy); newMarks += 1
        }
        return (newBooks, newMarks)
    }
}

// MARK: - Panel beside the page

struct ReaderStatsPanel: View {
    let session: ReaderSession
    @State private var stats = ReadingStats.shared

    var body: some View {
        let id = session.record.id.uuidString
        let book = ReadingStatsCalc.totals(for: id, stats.days)
        let streak = stats.streaks
        let goal = ReaderPrefs.defaultInt(ReaderPrefs.goalMinutes, 20)
        let today = Double(streak.todaySeconds) / 60
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    GoalRing(value: today, goal: Double(goal)).frame(width: 74, height: 74)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Today").font(.system(size: 10.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
                        Text(ReadingStatsCalc.format(Double(streak.todaySeconds))).font(.system(size: 18, weight: .semibold, design: .rounded)).accessibilityIdentifier("rd-today")
                        Text("goal \(goal) min").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                    }
                }
                row("Streak", "\(streak.current) day\(streak.current == 1 ? "" : "s")", "best \(streak.longest)")
                WDLabel("This book")
                row("Time reading", ReadingStatsCalc.format(Double(book.seconds)), "\(book.days) day\(book.days == 1 ? "" : "s")")
                row("Pages turned", "\(book.turns)", nil)
                row("Read", "\(Int((session.progress * 100).rounded()))%", session.locationLabel)
                row("Time left", ReadingStatsCalc.format(session.timeLeftBook), speedText(session))
                if let chapter = session.timeLeftChapter { row("In this chapter", ReadingStatsCalc.format(chapter), nil) }
                if let first = book.firstDay { row("Started", first, nil) }
                if !session.history.isEmpty { WDButton(title: "Go back to where you were", symbol: "arrow.uturn.backward", id: "rd-stats-goback") { session.goBack() } }
            }
        }
    }

    private func speedText(_ s: ReaderSession) -> String? {
        let t = ReadingStatsCalc.totals(for: s.record.id.uuidString, stats.days)
        guard let fpm = ReadingStatsCalc.fractionPerMinute(t) else { return "typical pace until you've read a bit more" }
        if let words = s.wordsInBook, words > 0 { return "\(Int(fpm * Double(words))) words/min" }
        return String(format: "%.1f%% per minute", fpm * 100)
    }

    private func row(_ title: String, _ value: String, _ sub: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                if let sub { Text(sub).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).lineLimit(1) }
            }
        }
        .padding(8).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct GoalRing: View {
    let value: Double
    let goal: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 8)
            Circle().trim(from: 0, to: min(1, goal > 0 ? value / goal : 0)).stroke(value >= goal ? WDStyle.good : WDStyle.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
            if value >= goal && goal > 0 { Image(systemName: "checkmark").font(.system(size: 18, weight: .bold)).foregroundStyle(WDStyle.good) }
            else { Text("\(Int(min(100, goal > 0 ? value / goal * 100 : 0)))%").font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit() }
        }
        // The stroke is centred on the circle's edge, so it needs half its width of room all round.
        .padding(5)
        .accessibilityLabel("Daily goal \(Int(value)) of \(Int(goal)) minutes")
    }
}

// MARK: - Library stats

struct ReaderStatsView: View {
    let library: ReaderLibrary
    let embedded: Bool
    @State private var stats = ReadingStats.shared
    @State private var notice: String?
    @AppStorage(ReaderPrefs.goalMinutes) private var goalMinutes = 20
    @AppStorage(ReaderPrefs.goalPages) private var goalPages = 20
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed

    var body: some View {
        let days = stats.days
        let streak = ReadingStatsCalc.streaks(days)
        let week = ReadingStatsCalc.weekTotals(days)
        let total = days.values.reduce(0) { $0 + $1.seconds }
        let wordsByBook = Dictionary(uniqueKeysWithValues: library.books.compactMap { b in b.words.map { (b.id.uuidString, $0) } })
        let wpm = ReadingStatsCalc.wordsPerMinute(days: days, words: wordsByBook)
        let year = String(JournalCalendar.today.prefix(4))
        let finished = library.books.filter { $0.finishedAt.map { JournalCalendar.key($0).hasPrefix(year) } == true }.count
        let todayDay = days[JournalCalendar.today]
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    goalCard("Minutes today", value: Double(todayDay?.seconds ?? 0) / 60, goal: Double(goalMinutes), unit: "min")
                    goalCard("Pages today", value: Double(todayDay?.turns ?? 0), goal: Double(goalPages), unit: "pages")
                    VStack(spacing: 8) {
                        card("Streak", "\(streak.current) day\(streak.current == 1 ? "" : "s")", "best \(streak.longest)")
                        card("This week", ReadingStatsCalc.format(Double(week.this * 1)), week.last > 0 ? "last week \(ReadingStatsCalc.format(Double(week.last)))" : "no reading last week")
                    }
                }
                HStack(spacing: 8) {
                    card("All time", ReadingStatsCalc.format(Double(total)), "\(days.filter { $0.value.seconds > 0 }.count) reading days")
                    card("Finished this year", "\(finished)", "\(library.books.filter(\.finished).count) in all")
                    card("Reading speed", wpm.map { "\(Int($0)) wpm" } ?? "–", "words per minute, from your books")
                    card("Pages turned", "\(days.values.reduce(0) { $0 + $1.turns })", "\(ReadingStatsCalc.series(days, count: 30).reduce(0) { $0 + $1.turns }) in 30 days")
                }
                chartCard("Last 6 months", note: "Each square is a day; darker means more reading.") { Heatmap(days: days).frame(height: 112) }
                chartCard("Minutes per day, last 30 days", note: "The line is your daily goal.") { DayBars(series: ReadingStatsCalc.series(days, count: 30), goalMinutes: goalMinutes).frame(height: 120) }
                HStack(alignment: .top, spacing: 12) {
                    chartCard("By weekday", note: "Average minutes") { WeekdayBars(values: ReadingStatsCalc.weekdayAverages(days)).frame(height: 100) }
                    goalSettings
                }
                booksTable(days)
                dataControls
            }
            .padding(.bottom, embedded ? 44 : 8)
        }
        .scrollIndicators(.never)
        .accessibilityIdentifier("rd-stats-view")
    }

    private func goalCard(_ title: String, value: Double, goal: Double, unit: String) -> some View {
        HStack(spacing: 10) {
            GoalRing(value: value, goal: goal).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 1) {
                Text(title.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
                Text("\(Int(value)) / \(Int(goal))").font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func card(_ title: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(sub).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func chartCard<C: View>(_ title: String, note: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(title).font(.system(size: 13, weight: .semibold)); Spacer(); Text(note).font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary) }
            content()
        }
        .padding(12).frame(maxWidth: .infinity)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private var goalSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Daily goals").font(.system(size: 13, weight: .semibold))
            Stepper("Minutes: \(goalMinutes)", value: $goalMinutes, in: 5...300, step: 5).accessibilityIdentifier("rd-goal-minutes")
            Stepper("Page turns: \(goalPages)", value: $goalPages, in: 5...500, step: 5).accessibilityIdentifier("rd-goal-pages")
            Text("A day counts toward your streak after two minutes of reading. Time only counts while the Reader window is in front and you've turned a page, scrolled or clicked in the last minute and a half.")
                .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
        }
        .font(.system(size: 12.5))
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func booksTable(_ days: [String: ReadingDay]) -> some View {
        let rows = library.books.map { ($0, ReadingStatsCalc.totals(for: $0.id.uuidString, days)) }.filter { $0.1.seconds > 0 || $0.0.progress > 0 }.sorted { $0.1.seconds > $1.1.seconds }
        return chartCard("Per book", note: "\(rows.count) with reading") {
            VStack(spacing: 4) {
                ForEach(rows, id: \.0.id) { book, t in
                    HStack(spacing: 8) {
                        Text(book.title).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(ReadingStatsCalc.format(Double(t.seconds))).frame(width: 80, alignment: .trailing)
                        Text("\(t.turns) pages").frame(width: 70, alignment: .trailing)
                        Text("\(Int((book.progress * 100).rounded()))%").frame(width: 44, alignment: .trailing)
                        Image(systemName: book.finished ? "checkmark.circle.fill" : "circle").foregroundStyle(book.finished ? WDStyle.good : WDStyle.tertiary)
                    }
                    .font(.system(size: 11.5)).monospacedDigit()
                }
                if rows.isEmpty { Text("Open a book and read to see it here.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary) }
            }
        }
    }

    private var dataControls: some View {
        HStack(spacing: 8) {
            WDButton(title: "Export Reading Data…", symbol: "square.and.arrow.up", id: "rd-export-data") { ReaderBackupIO.export() }
            WDButton(title: "Import…", symbol: "square.and.arrow.down", id: "rd-import-data") { notice = ReaderBackupIO.importFile() }
            WDButton(title: "Clear Reading Stats…", symbol: "trash", tint: WDStyle.danger, id: "rd-clear-stats") {
                wdConfirm(navigation, windowed: windowed, title: "Clear all reading stats?", message: "Your time, streaks and goals history are erased. Books, bookmarks and highlights stay.", confirmTitle: "Clear") { stats.clear() }
            }
            if let notice { Text(notice).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
            Spacer()
        }
    }
}

private struct Heatmap: View {
    let days: [String: ReadingDay]
    var body: some View {
        Canvas { context, size in
            let weeks = 26, cell = min(size.width / CGFloat(weeks + 1), size.height / 8), gap: CGFloat = 2
            let today = JournalCalendar.today
            guard let end = JournalCalendar.date(today) else { return }
            let cal = JournalCalendar.calendar
            let weekdayToday = cal.component(.weekday, from: end) - 1
            for w in 0..<weeks {
                for d in 0..<7 {
                    let back = (weeks - 1 - w) * 7 + (weekdayToday - d)
                    guard back >= 0, let key = JournalCalendar.shifted(today, days: -back) else { continue }
                    let level = ReadingStatsCalc.level(seconds: days[key]?.seconds ?? 0)
                    let rect = CGRect(x: CGFloat(w) * (cell + gap), y: CGFloat(d) * (cell + gap), width: cell, height: cell)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(level == 0 ? Color.primary.opacity(0.07) : WDStyle.accent.opacity(0.22 + 0.2 * Double(level))))
                }
            }
        }
        .accessibilityLabel("Reading heat map")
    }
}

private struct DayBars: View {
    let series: [(day: String, seconds: Int, turns: Int)]
    let goalMinutes: Int
    var body: some View {
        Canvas { context, size in
            let peak = max(Double(series.map(\.seconds).max() ?? 1) / 60, Double(goalMinutes) * 1.1, 10)
            let slot = size.width / CGFloat(max(series.count, 1))
            for (i, s) in series.enumerated() where s.seconds > 0 {
                let h = size.height * CGFloat(Double(s.seconds) / 60 / peak)
                context.fill(Path(roundedRect: CGRect(x: CGFloat(i) * slot + slot * 0.14, y: size.height - h, width: max(2, slot * 0.72), height: h), cornerRadius: 2.5),
                             with: .color(Double(s.seconds) / 60 >= Double(goalMinutes) ? WDStyle.good : WDStyle.accent.opacity(0.8)))
            }
            let y = size.height - size.height * CGFloat(Double(goalMinutes) / peak)
            var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(.secondary.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .accessibilityLabel("Minutes read per day")
    }
}

private struct WeekdayBars: View {
    let values: [Double]
    var body: some View {
        let symbols = Calendar.current.shortWeekdaySymbols
        let order = (0..<7).map { ($0 + Calendar.current.firstWeekday - 1) % 7 }
        Canvas { context, size in
            let peak = max(values.max() ?? 1, 1), slot = size.width / 7
            for (i, d) in order.enumerated() {
                let h = (size.height - 18) * CGFloat(values[d] / peak)
                let cx = slot * (CGFloat(i) + 0.5)
                context.fill(Path(roundedRect: CGRect(x: cx - slot * 0.3, y: size.height - 16 - h, width: slot * 0.6, height: max(2, h)), cornerRadius: 3), with: .color(WDStyle.accent.opacity(0.75)))
                context.draw(Text(symbols[d]).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: cx, y: size.height - 6))
            }
        }
        .accessibilityLabel("Average reading by weekday")
    }
}
