import Foundation
import Testing
@testable import FluenceApps

struct AppMatcherTests {
    private func rank(_ query: String, _ names: [String]) -> [String] {
        AppMatcher.rank(query: query, items: names, name: { $0 })
    }

    @Test func ordersExactThenPrefixThenWordThenInitialsThenSubstring() {
        let names = ["Notes Archive", "Safari Technology Preview", "Safari", "Web Safari Helper", "Super Awesome Fast App Reader", "Unsafariish"]
        #expect(rank("safari", names) == ["Safari", "Safari Technology Preview", "Web Safari Helper", "Unsafariish"])
        #expect(rank("saf", names).first == "Safari")
        #expect(rank("sfri", ["Safari", "Notes"]) == ["Safari"])
    }

    @Test func matchesInitials() {
        #expect(rank("vsc", ["Visual Studio Code", "Voice Memos"]) == ["Visual Studio Code"])
    }

    @Test func ignoresCaseAndDiacritics() {
        #expect(rank("CAFE", ["Café Manager", "Calendar"]) == ["Café Manager"])
    }

    @Test func emptyAndUnmatchedQueriesReturnNothing() {
        #expect(rank("", ["Safari"]).isEmpty)
        #expect(rank("zzz", ["Safari"]).isEmpty)
    }

    @Test func shorterNamesWinThenAlphabetical() {
        #expect(rank("ma", ["Mail Merge Tool", "Maps", "Mail"]) == ["Mail", "Maps", "Mail Merge Tool"])
    }

    @Test func limitsResults() {
        #expect(AppMatcher.rank(query: "a", items: ["Aa", "Ab", "Ac"], name: { $0 }, limit: 2).count == 2)
    }
}

struct AppScannerTests {
    @Test func findsAppsInSubfoldersWithoutEnteringBundles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        for path in ["One.app/Contents/Nested.app", "Utilities/Two.app", "Deep/Deeper/Deepest/Four.app", "Docs"] {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }

        let names = AppScanner.scan(directories: [root]).map(\.name)
        #expect(names == ["One", "Two"])
    }

    @Test func earlierDirectoryWinsOnDuplicateNames() throws {
        let fm = FileManager.default
        let a = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let b = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: a.appendingPathComponent("Same.app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: b.appendingPathComponent("Same.app"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: a); try? fm.removeItem(at: b) }

        let found = AppScanner.scan(directories: [a, b])
        #expect(found.count == 1)
        #expect(found.first?.url.resolvingSymlinksInPath().path.hasPrefix(a.resolvingSymlinksInPath().path) == true)
    }

    @Test func includesSymlinkedApps() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let real = root.appendingPathComponent("real/Linked.app")
        let apps = root.appendingPathComponent("apps")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: apps.appendingPathComponent("Linked.app"), withDestinationURL: real)
        defer { try? fm.removeItem(at: root) }

        #expect(AppScanner.scan(directories: [apps]).map(\.name) == ["Linked"])
    }
}
