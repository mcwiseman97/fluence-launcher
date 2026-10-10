import Foundation
import Testing
@testable import FluenceApps

struct ResultRankerTests {
    private let names = ["Safari", "Stocks", "Siri", "Notes", "Mail", "Messages", "Safari Technology Preview"]

    private func rank(_ query: String, _ usage: UsageSnapshot = UsageSnapshot(), limit: Int = .max) -> [String] {
        ResultRanker.rank(query: query, items: names, id: { "app:" + $0 }, name: { $0 }, usage: usage, limit: limit)
    }

    @Test func emptyQueryPutsFavoritesThenMostUsed() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:Notes", "app:Mail"]
        usage.launchCounts = ["app:Mail": 2, "app:Notes": 9, "app:Stocks": 7, "app:Siri": 7, "app:Safari": 1]
        usage.lastUsed = ["app:Stocks": Date(timeIntervalSince1970: 100), "app:Siri": Date(timeIntervalSince1970: 200)]
        // Favorites by use (Notes 9 > Mail 2), then Siri/Stocks tie on count and
        // the newer one wins, then Safari, then never-used names by length.
        #expect(Array(rank("", usage).prefix(5)) == ["Notes", "Mail", "Siri", "Stocks", "Safari"])
    }

    @Test func emptyQueryWithNoHistoryIsAlphabeticalByLengthThenName() {
        #expect(rank("").prefix(2) == ["Mail", "Siri"])
    }

    @Test func plainMatchOrderWithoutHistory() {
        #expect(rank("saf") == ["Safari", "Safari Technology Preview"])
    }

    @Test func rememberedPickWinsForSameTypedText() {
        var usage = UsageSnapshot()
        usage.prefixPicks = ["s": ["app:Messages": 3]]
        #expect(rank("s", usage).first == "Messages")
    }

    @Test func rememberedPickAppliesToLongerAndShorterRelatedText() {
        var usage = UsageSnapshot()
        usage.prefixPicks = ["saf": ["app:Safari Technology Preview": 2]]
        #expect(rank("safa", usage).first == "Safari Technology Preview")   // typed more
        #expect(rank("sa", usage).first == "Safari Technology Preview")     // typed less
        #expect(rank("m", usage).first == "Mail")                            // unrelated: untouched
    }

    @Test func moreFrequentPickBeatsLessFrequent() {
        var usage = UsageSnapshot()
        usage.prefixPicks = ["s": ["app:Siri": 2, "app:Stocks": 5]]
        #expect(rank("s", usage).prefix(2) == ["Stocks", "Siri"])
    }

    @Test func favoritesStayOnTopOfRealMatches() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:Stocks"]
        usage.prefixPicks = ["s": ["app:Messages": 9]]
        #expect(rank("s", usage).first == "Stocks")
    }

    @Test func favoriteWithOnlyALooseMatchDoesNotJumpAhead() {
        var usage = UsageSnapshot()
        usage.favorites = ["app:Messages"]
        // "sfri" matches Safari by exact word order only loosely; Messages does not match at all.
        #expect(rank("sfri", usage) == ["Safari", "Safari Technology Preview"])
        usage.favorites = ["app:Safari Technology Preview"]
        #expect(rank("sfri", usage).first == "Safari")
    }

    @Test func limitApplies() {
        #expect(rank("", limit: 3).count == 3)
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
        store.recordLaunch(id: "app:Safari", query: "  SAF ")
        store.recordLaunch(id: "app:Safari", query: "")
        #expect(store.snapshot.launchCounts["app:Safari"] == 2)
        #expect(store.snapshot.prefixPicks == ["saf": ["app:Safari": 1]])
    }

    @Test func togglesFavoritesAndPersistsAcrossInstances() {
        let url = makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = UsageStore(storage: FileUsageStorage(url: url))
        first.toggleFavorite("app:Mail")
        first.toggleFavorite("app:Notes")
        first.toggleFavorite("app:Notes")
        first.recordLaunch(id: "app:Mail", query: "ma")

        let second = UsageStore(storage: FileUsageStorage(url: url))
        #expect(second.isFavorite("app:Mail"))
        #expect(!second.isFavorite("app:Notes"))
        #expect(second.snapshot.launchCounts["app:Mail"] == 1)
        #expect(second.snapshot.prefixPicks["ma"]?["app:Mail"] == 1)
    }

    @Test func corruptFileStartsEmpty() throws {
        let url = makeURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(UsageStore(storage: FileUsageStorage(url: url)).snapshot == UsageSnapshot())
    }
}
