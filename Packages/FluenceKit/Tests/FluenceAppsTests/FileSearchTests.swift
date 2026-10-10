import Foundation
import Testing
@testable import FluenceApps

struct FileSearchTests {
    private func hit(_ name: String, dir: Bool = false, used: TimeInterval? = nil, in folder: String = "/Users/x/Documents") -> FileHit {
        FileHit(url: URL(filePath: "\(folder)/\(name)"), name: name, isDirectory: dir, lastUsed: used.map { Date(timeIntervalSince1970: $0) })
    }

    @Test func ordersByNameMatchThenRecency() {
        let hits = [hit("budget notes.txt", used: 50), hit("Budget", dir: true, used: 10), hit("old budget.pdf", used: 100), hit("budget.xlsx", used: 90)]
        let ranked = FileRanker.rank(hits, query: "budget", limit: 10).map(\.name)
        #expect(ranked == ["Budget", "budget.xlsx", "budget notes.txt", "old budget.pdf"])
    }

    @Test func recencyBreaksTiesBetweenEqualMatches() {
        let hits = [hit("report A.pdf", used: 10), hit("report B.pdf", used: 500), hit("report C.pdf")]
        #expect(FileRanker.rank(hits, query: "report", limit: 3).map(\.name) == ["report B.pdf", "report A.pdf", "report C.pdf"])
    }

    @Test func multiWordQueriesMatchEveryWord() {
        let hits = [hit("tax return 2025.pdf"), hit("return policy.pdf")]
        let ranked = FileRanker.rank(hits, query: "tax return", limit: 5)
        #expect(ranked.first?.name == "tax return 2025.pdf")
    }

    @Test func wholePhraseMatchBeatsSeparateWords() {
        let hits = [hit("Fluence Launcher.xcodeproj", used: 900), hit("Fluence Launcher", dir: true, used: 10), hit("Launcher Fluence notes", used: 800)]
        #expect(FileRanker.rank(hits, query: "Fluence Launcher", limit: 3).map(\.name) == ["Fluence Launcher", "Fluence Launcher.xcodeproj", "Launcher Fluence notes"])
    }

    @Test func limitsAndIsStable() {
        let hits = (0..<100).map { hit("file \($0).txt") }
        let first = FileRanker.rank(hits, query: "file", limit: 40)
        #expect(first.count == 40)
        #expect(first == FileRanker.rank(hits.reversed(), query: "file", limit: 40))
    }

    @Test func excludesNoisyLocations() {
        let home = "/Users/x"
        #expect(FileRanker.isExcluded("/Users/x/Library/Caches/foo", home: home))
        #expect(FileRanker.isExcluded("/Users/x/dev/app/node_modules/pkg/a.js", home: home))
        #expect(FileRanker.isExcluded("/Applications/Foo.app/Contents/Info.plist", home: home))
        #expect(FileRanker.isExcluded("/Users/x/.Trash/old.txt", home: home))
        #expect(!FileRanker.isExcluded("/Users/x/Documents/Library notes.txt", home: home))
        #expect(!FileRanker.isExcluded("/Users/x/Documents/plan.pdf", home: home))
    }

    @Test @MainActor func shortQueriesSearchNothing() {
        let searcher = FileSearcher()
        searcher.search("a")
        #expect(searcher.results.isEmpty && !searcher.isSearching)
    }

    @Test @MainActor func findsARealFileThroughSpotlightWhenAvailable() async throws {
        // Spotlight indexes asynchronously, so use something that always exists.
        let searcher = FileSearcher(scopes: [NSMetadataQueryLocalComputerScope], debounce: .milliseconds(10))
        searcher.search("Safari")
        for _ in 0..<100 where searcher.isSearching || searcher.results.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(!searcher.isSearching)
        // If Spotlight is disabled on this machine there is nothing to assert.
        if let first = searcher.results.first { #expect(first.name.localizedCaseInsensitiveContains("safari")) }
    }
}
