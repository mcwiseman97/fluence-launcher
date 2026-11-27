import Foundation
import Testing
@testable import FluenceApps

private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// A small launcher: real app names beside tools whose keywords collide with them.
private let catalog = SearchCatalog(
    ["Terminal", "Calendar", "Calculator", "Visual Studio Code", "Notes", "System Settings", "Safari",
     "Dia", "Dialup", "Disk Utility", "Dunk"].map { SearchItem(id: "app:" + $0, title: $0, kind: .app) }
    + [
        SearchItem(id: "tool:dev", title: "Developer Tools", kind: .tool, keywords: ["code", "calc", "css", "terminal", "text"]),
        SearchItem(id: "tool:quick", title: "Quick Capture", kind: .tool, keywords: ["notes", "set timer", "temp"]),
        SearchItem(id: "tool:convert", title: "Converter", kind: .tool, keywords: ["calc", "calculator"], alias: "cv"),
        SearchItem(id: "tool:canvas", title: "Canvas", kind: .tool, keywords: ["lms", "school"]),
        SearchItem(id: "system:restart", title: "Restart Computer", kind: .system, keywords: ["reboot"], browsing: .onceUsedOrFavorite),
        SearchItem(id: "shortcut:Standup", title: "Standup", kind: .shortcut, browsing: .never),
    ]
)

/// Types a query one letter at a time, as the launcher sees it, and returns the final names.
private func type(_ text: String, _ ranker: inout ResultRanker, _ usage: UsageSnapshot = UsageSnapshot(), limit: Int = 8) -> [String] {
    var hits: [SearchHit] = []
    for length in 1...text.count {
        hits = ranker.rank(String(text.prefix(length)), usage: usage, limit: limit, now: now)
    }
    return hits.map { ranker.catalog.items[$0.index].displayTitle }
}

private func top(_ text: String, _ usage: UsageSnapshot = UsageSnapshot()) -> String? {
    var ranker = ResultRanker(catalog: catalog)
    return type(text, &ranker, usage).first
}

private func picking(_ title: String, typed query: String, into usage: inout UsageSnapshot) {
    let id = catalog.items.first { $0.displayTitle == title }!.id
    var history = usage.frecency[id] ?? Frecency(value: 0, updated: now)
    history.recordUse(at: now)
    usage.frecency[id] = history
    usage.picks.record(id, query: SearchText.normalized(query), now: now)
}

struct ResultRankerTests {
    @Test(arguments: [
        ("t", "Terminal"), ("te", "Terminal"), ("ter", "Terminal"), ("term", "Terminal"), ("terminal", "Terminal"),
        ("cal", "Calendar"), ("calc", "Calculator"), ("calcu", "Calculator"),
        ("v", "Visual Studio Code"), ("vs", "Visual Studio Code"), ("vsc", "Visual Studio Code"), ("vscode", "Visual Studio Code"),
        ("co", "Converter"), ("code", "Visual Studio Code"),
        ("n", "Notes"), ("no", "Notes"), ("notes", "Notes"),
        ("set", "System Settings"), ("sett", "System Settings"),
        ("saf", "Safari"), ("sfri", "Safari"),
        ("reboot", "Restart Computer"), ("lms", "Canvas"), ("standup", "Standup"), ("cv", "Converter"),
    ])
    func goldenTopResult(query: String, expected: String) {
        #expect(top(query) == expected)
    }

    @Test func favoriteCanvasThenPickingCalendarPutsCalendarFirstAndCanvasSecond() {
        var usage = UsageSnapshot()
        usage.favorites = ["tool:canvas"]
        var before = ResultRanker(catalog: catalog)
        #expect(type("ca", &before, usage).first == "Canvas")

        picking("Calendar", typed: "ca", into: &usage)
        var after = ResultRanker(catalog: catalog)
        #expect(Array(type("ca", &after, usage).prefix(2)) == ["Calendar", "Canvas"])
    }

    @Test func eachTypedTextRemembersItsOwnPick() {
        var usage = UsageSnapshot()
        picking("Dunk", typed: "d", into: &usage)
        picking("Dialup", typed: "di", into: &usage)
        #expect(top("d", usage) == "Dunk")
        #expect(top("di", usage) == "Dialup")
        #expect(top("dia", usage) == "Dia")
    }

    @Test func accidentalOneLetterPickDoesNotHijackALongerQuery() {
        var usage = UsageSnapshot()
        picking("System Settings", typed: "s", into: &usage)
        #expect(top("saf", usage) == "Safari")
    }

    /// "dia" only sits inside "Ardia", yet choosing it must win in the end.
    @Test func consistentPicksLiftAMidWordMatchToTheTop() {
        let apps = SearchCatalog(
            ["Ardia", "Dialup", "Disk", "Diagnostics", "Dictionary"].map { SearchItem(id: $0, title: $0, kind: .app) }
            + [SearchItem(id: "Charts", title: "Charts", kind: .tool, keywords: ["diagram"])]
        )
        func names(_ query: String, _ usage: UsageSnapshot) -> [String] {
            var ranker = ResultRanker(catalog: apps)
            return type(query, &ranker, usage)
        }
        var usage = UsageSnapshot()
        func pickArdia() {
            var history = usage.frecency["Ardia"] ?? Frecency(value: 0, updated: now)
            history.recordUse(at: now)
            usage.frecency["Ardia"] = history
            usage.picks.record("Ardia", query: "dia", now: now)
        }
        #expect(names("dia", usage).first != "Ardia")

        pickArdia()
        #expect(names("dia", usage).first == "Ardia")
        // Shorter text only gets a capped hint, so it does not take over there, however often.
        for _ in 0..<30 { pickArdia() }
        #expect(usage.picks.preferences(for: "di")["Ardia"]?.leads == false)
        #expect(names("di", usage).first != "Ardia")
        #expect(names("d", usage).first != "Ardia")
        #expect(names("dia", usage).first == "Ardia")
    }

    @Test func theLatestPickWinsAtOnce() {
        var usage = UsageSnapshot()
        for _ in 0..<20 { picking("Calendar", typed: "cal", into: &usage) }
        picking("Calculator", typed: "cal", into: &usage)
        #expect(top("cal", usage) == "Calculator")
        picking("Calendar", typed: "cal", into: &usage)
        #expect(top("cal", usage) == "Calendar")
    }

    @Test func longerTextNeverDisplacesAChoiceForShorterText() {
        var usage = UsageSnapshot()
        picking("Dunk", typed: "d", into: &usage)
        for _ in 0..<10 {
            picking("Dialup", typed: "dialup", into: &usage)
            picking("Disk Utility", typed: "disk", into: &usage)
        }
        #expect(top("d", usage) == "Dunk")
    }

    @Test(arguments: [
        // Saved by the first format, then by the new format before weights were capped.
        #"{"prefixPicks":{"cal":{"app:Calendar":20}},"launchCounts":{"app:Calendar":20}}"#,
        #"{"favorites":[],"frecency":{"app:Calendar":{"v":15,"t":821692800}},"picks":{"cal":{"w":{"app:Calendar":20},"t":821692800}}}"#,
    ])
    func oldHistoryGivesWayAfterTwoPicks(saved: String) throws {
        var usage = try JSONDecoder().decode(UsageSnapshot.self, from: Data(saved.utf8))
        #expect(usage.picks.weights(for: "cal") == ["app:Calendar": 3])
        picking("Calculator", typed: "cal", into: &usage)
        #expect(top("cal", usage) == "Calendar")
        picking("Calculator", typed: "cal", into: &usage)
        #expect(top("cal", usage) == "Calculator")

        // The cap applies once: what is saved now loads unchanged.
        let again = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(usage))
        #expect(again == usage)
    }

    @Test func favoriteThatOnlyContainsTheTextDoesNotBeatAPrefixMatch() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:System Settings"]   // "te" is inside "System"
        #expect(top("te", usage) == "Terminal")
    }

    @Test func exactUserAliasBeatsEverything() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:Calendar"]
        for _ in 0..<10 { picking("Calendar", typed: "cv", into: &usage) }
        #expect(top("cv", usage) == "Converter")
    }

    @Test func previousTopStaysUnlessClearlyBeaten() {
        let ranked = SearchCatalog(["Maps", "Mail"].map { SearchItem(id: $0, title: $0, kind: .app) })
        var ranker = ResultRanker(catalog: ranked)
        var usage = UsageSnapshot()
        usage.frecency["Mail"] = Frecency(value: 1, updated: now)
        #expect(ranker.rank("m", usage: usage, limit: 8, now: now).first?.index == 1)
        usage.frecency = ["Maps": Frecency(value: 1.5, updated: now), "Mail": Frecency(value: 1, updated: now)]
        // Maps now leads by less than the margin, so Mail keeps the top while the word is typed.
        #expect(ranker.rank("ma", usage: usage, limit: 8, now: now).first?.index == 1)
        // Asking again for the same text gives the same answer.
        #expect(ranker.rank("ma", usage: usage, limit: 8, now: now).first?.index == 1)
        var fresh = ResultRanker(catalog: ranked)
        #expect(fresh.rank("ma", usage: usage, limit: 8, now: now).first?.index == 0)
    }

    @Test func narrowingFindsExactlyWhatAFreshSearchFinds() {
        let queries = ["terminal", "visual studio c", "code visual", "calculator", "sfri", "dev tools", "restart co"]
        var incremental = ResultRanker(catalog: catalog)
        for query in queries {
            // Type it, then erase it again.
            let lengths = Array(1...query.count) + Array((1..<query.count).reversed())
            for length in lengths {
                let text = String(query.prefix(length))
                var fresh = ResultRanker(catalog: catalog)
                let a = incremental.rank(text, usage: UsageSnapshot(), limit: 100, now: now)
                let b = fresh.rank(text, usage: UsageSnapshot(), limit: 100, now: now)
                #expect(a.sorted { $0.index < $1.index } == b.sorted { $0.index < $1.index }, "\(text)")
            }
        }
    }

    @Test func emptyQueryListsFavoritesThenFrecencyThenName() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:Notes"]
        picking("Safari", typed: "", into: &usage)
        var ranker = ResultRanker(catalog: catalog)
        let names = ranker.rank("", usage: usage, limit: 100, now: now).map { catalog.items[$0.index].displayTitle }
        #expect(Array(names.prefix(4)) == ["Notes", "Safari", "Calculator", "Calendar"])
        #expect(!names.contains("Restart Computer") && !names.contains("Standup"))
        picking("Restart Computer", typed: "", into: &usage)
        #expect(ranker.rank("", usage: usage, limit: 100, now: now).count == names.count + 1)
    }

    @Test func limitApplies() {
        var ranker = ResultRanker(catalog: catalog)
        #expect(ranker.rank("c", usage: UsageSnapshot(), limit: 3, now: now).count == 3)
        #expect(ranker.rank("", usage: UsageSnapshot(), limit: 3, now: now).count == 3)
    }
}

struct FrecencyAndPicksTests {
    @Test func frecencyHalvesEveryTenDays() {
        var history = Frecency(value: 4, updated: now)
        #expect(history.value(at: now.addingTimeInterval(Frecency.halfLife)) == 2)
        history.recordUse(at: now.addingTimeInterval(Frecency.halfLife))
        #expect(history.value == 3)
        #expect(Frecency(value: 1, updated: now).boost(at: now) == 100)
        #expect(Frecency(value: 1000, updated: now).boost(at: now) == 300)
    }

    @Test func lookupIsForTheExactTypedPrefixOnly() {
        var picks = LearnedPicks()
        picks.record("app:Safari", query: "saf", now: now)
        #expect(picks.weights(for: "saf") == ["app:Safari": 1])
        #expect(picks.weights(for: "sa") == ["app:Safari": 0.25])
        #expect(picks.weights(for: "safa").isEmpty)
    }

    @Test func leastRecentlyUsedPrefixesAreDroppedAtTheCap() {
        var picks = LearnedPicks()
        for i in 0..<2500 {
            picks.record("app:X", query: "q\(i)", now: now.addingTimeInterval(Double(i)))
        }
        #expect(picks.count == LearnedPicks.capacity)
        #expect(picks.weights(for: "q0").isEmpty)
        #expect(!picks.weights(for: "q2499").isEmpty)
        picks.forget("app:X")
        #expect(picks.isEmpty)
    }
}

struct SearchPerformanceTests {
    private func time(_ catalog: SearchCatalog, query: String, usage: UsageSnapshot) -> (worst: Double, average: Double) {
        var ranker = ResultRanker(catalog: catalog)
        let clock = ContinuousClock()
        var worst = 0.0, total = 0.0, found = 0
        for length in 1...query.count {
            let text = String(query.prefix(length))
            let duration = clock.measure { found += ranker.rank(text, usage: usage, limit: 8, now: now).count }
            let milliseconds = Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000
            worst = max(worst, milliseconds)
            total += milliseconds
        }
        #expect(found > 0)
        return (worst, total / Double(query.count))
    }

    private func synthetic(apps: Int, tools: Int) -> SearchCatalog {
        let words = ["Visual", "Studio", "Code", "Photo", "Mail", "Disk", "Utility", "Sound", "Desk", "Note", "Time", "Net"]
        func name(_ i: Int) -> String { "\(words[i % 12]) \(words[(i / 12) % 12]) \(words[(i / 7) % 12]) \(i)" }
        return SearchCatalog(
            (0..<apps).map { SearchItem(id: "app:\($0)", title: name($0), kind: .app) }
            + (0..<tools).map { i in
                SearchItem(id: "tool:\(i)", title: name(i + 5), kind: .tool, keywords: (0..<8).map { name(i * 8 + $0) })
            }
        )
    }

    @Test func tenThousandItemsStayQuick() {
        let result = time(synthetic(apps: 10_000, tools: 0), query: "visual studio code", usage: UsageSnapshot())
        print(String(format: "SEARCH PERF 10,000 items: average %.2f ms, worst %.2f ms per keystroke", result.average, result.worst))
        #expect(result.worst < 250)
    }

    /// About the size of the real launcher: apps plus tools carrying roughly 800 keywords.
    @Test func launcherSizedCatalog() {
        let result = time(synthetic(apps: 250, tools: 110), query: "visual studio code", usage: UsageSnapshot())
        print(String(format: "SEARCH PERF 360 items / 880 keywords: average %.3f ms, worst %.3f ms per keystroke", result.average, result.worst))
        #expect(result.worst < 50)
    }
}

@MainActor
struct UsageStoreTests {
    private func makeURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("usage.json")
    }

    @Test func recordsLaunchesAndLearnsPrefixes() {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = UsageStore(storage: FileUsageStorage(url: url))
        store.recordLaunch(id: "app:Safari", query: "  SAF ", now: now)
        store.recordLaunch(id: "app:Safari", query: "", now: now)
        #expect(store.snapshot.frecency["app:Safari"] == Frecency(value: 2, updated: now))
        #expect(store.snapshot.picks.weights(for: "saf") == ["app:Safari": 1])
        #expect(store.snapshot.picks.count == 3)
    }

    @Test func togglesFavoritesAndPersistsAcrossInstances() {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = UsageStore(storage: FileUsageStorage(url: url))
        first.toggleFavorite("app:Mail")
        first.toggleFavorite("app:Notes")
        first.toggleFavorite("app:Notes")
        first.recordLaunch(id: "app:Mail", query: "ma", now: now)

        let second = UsageStore(storage: FileUsageStorage(url: url))
        #expect(second.isFavorite("app:Mail"))
        #expect(!second.isFavorite("app:Notes"))
        #expect(second.snapshot == first.snapshot)
    }

    @Test func migratesTheFirstFormatOnceAndKeepsTheOriginal() throws {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let used = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let old = """
        {"favorites":["app:A"],"launchCounts":{"app:A":50,"app:B":3},"lastUsed":{"app:A":800000000},
         "prefixPicks":{"ca":{"app:A":30},"c":{"app:B":1}},"disabled":["app:C"]}
        """
        try old.write(to: url, atomically: true, encoding: .utf8)

        let migrated = UsageStore(storage: FileUsageStorage(url: url)).snapshot
        #expect(migrated.favorites == ["app:A"] && migrated.disabled == ["app:C"])
        #expect(migrated.frecency["app:A"] == Frecency(value: 20, updated: used))
        #expect(migrated.frecency["app:B"]?.value == 3)
        #expect(migrated.picks.weights(for: "ca") == ["app:A": 3])
        #expect(migrated.picks.weights(for: "c") == ["app:A": 0.75, "app:B": 1])

        let backup = url.deletingPathExtension().appendingPathExtension("legacy.json")
        #expect(try String(contentsOf: backup, encoding: .utf8) == old)
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(!saved.contains("launchCounts") && !saved.contains("prefixPicks"))
        #expect(UsageStore(storage: FileUsageStorage(url: url)).snapshot == migrated)
    }

    @Test func corruptFileStartsEmpty() throws {
        let url = makeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(UsageStore(storage: FileUsageStorage(url: url)).snapshot == UsageSnapshot())
    }
}
