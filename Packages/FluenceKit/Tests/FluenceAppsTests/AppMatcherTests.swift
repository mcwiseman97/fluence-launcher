import Foundation
import Testing
@testable import FluenceApps

struct AppMatcherTests {
    private func tier(_ query: String, _ name: String) -> MatchTier? {
        AppMatcher.match(SearchQuery(query), SearchKey(name))?.tier
    }

    @Test func tiersFromStrongestToWeakest() {
        #expect(tier("safari", "Safari") == .exact)
        #expect(tier("saf", "Safari") == .prefix)
        #expect(tier("code", "Visual Studio Code") == .wordPrefix)
        #expect(tier("code visual", "Visual Studio Code") == .wordPrefix)
        #expect(tier("studio co", "Visual Studio Code") == .wordPrefix)
        #expect(tier("vsc", "Visual Studio Code") == .acronym)
        #expect(tier("vscode", "Visual Studio Code") == .acronym)
        #expect(tier("wifi", "Wi-Fi Explorer") == .acronym)
        #expect(tier("mirror", "iPhoneMirroring") == .boundary)
        #expect(tier("phone", "iPhone") == .boundary)
        #expect(tier("far", "Safari") == .substring)
        #expect(tier("sfri", "Safari") == .fuzzy)
        #expect(tier("zzz", "Safari") == nil)
        #expect(tier("", "Safari") == nil)
    }

    @Test func noFuzzyOnOneOrTwoLetters() {
        #expect(tier("sr", "Safari") == nil)
        #expect(tier("sri", "Safari") == .fuzzy)
    }

    @Test func fuzzyRejectsWidelySpreadLetters() {
        #expect(tier("abc", "axxxxxxbxxxxxxc") == nil)
    }

    @Test func ignoresCaseDiacriticsAndAppSuffix() {
        #expect(tier("CAFE", "Café Manager") == .prefix)
        #expect(tier("safari", "Safari.app") == .exact)
    }

    @Test func earlierWordsScoreHigherAndLengthDoesNotMatter() {
        #expect(AppMatcher.score(query: "ma", name: "Mail") == AppMatcher.score(query: "ma", name: "Mail Merge Tool"))
        #expect(AppMatcher.score(query: "co", name: "Visual Code")! > AppMatcher.score(query: "co", name: "Visual Studio Code")!)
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
