import Foundation
import Testing
@testable import FluenceApps

struct SearchScopeTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func defaultsToTheHomeFolder() {
        #expect(SearchScope().included == [SearchScope.homePath])
        #expect(SearchScope().excluded.isEmpty)
    }

    @Test func excludesAFolderAndEverythingInsideItButNotLookalikes() {
        let scope = SearchScope(included: ["/Users/x"], excluded: ["/Users/x/Documents/Private"])
        #expect(scope.isExcluded("/Users/x/Documents/Private"))
        #expect(scope.isExcluded("/Users/x/Documents/Private/taxes/2025.pdf"))
        #expect(!scope.isExcluded("/Users/x/Documents/Private notes"))
        #expect(!scope.isExcluded("/Users/x/Documents"))
    }

    @Test func excludesWinOverIncludes() {
        let scope = SearchScope(included: ["/Users/x", "/Users/x/Documents/Work"], excluded: ["/Users/x/Documents"])
        #expect(scope.searchedFolders == ["/Users/x"])
        #expect(scope.isExcluded("/Users/x/Documents/Work/plan.txt"))
    }

    @Test func pathsCompareAfterResolvingSymlinksAndSlashes() throws {
        let dir = try temp(); defer { try? FileManager.default.removeItem(at: dir) }
        var scope = SearchScope(included: [])
        let added = scope.include(dir.path + "/")
        let again = scope.include(dir.resolvingSymlinksInPath().path)   // same folder, already there
        #expect(added && !again)
        #expect(scope.included.count == 1)
        let excludedFirst = scope.exclude(dir.appendingPathComponent("sub").path)
        let excludedAgain = scope.exclude(dir.appendingPathComponent("sub").path + "/")
        #expect(excludedFirst && !excludedAgain)
        scope.removeIncluded(dir.path)
        #expect(scope.included.isEmpty)
        scope.removeExcluded(dir.appendingPathComponent("sub").path)
        #expect(scope.excluded.isEmpty)
    }

    @Test func appFoldersAddUserFoldersAndDropExcludedOnes() {
        let scope = SearchScope(included: [SearchScope.homePath, "/Volumes/Tools"], excluded: ["/System/Applications/Utilities", "/Volumes/Skip"])
        let dirs = scope.appDirectories(defaults: ["/Applications", "/System/Applications", "/System/Applications/Utilities"])
        #expect(dirs == ["/Applications", "/System/Applications", "/Volumes/Tools"])
    }

    @Test func scannerSkipsExcludedFolders() throws {
        let root = try temp(); defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        for path in ["Keep.app", "Sub/Hidden.app", "Sub/Deeper/AlsoHidden.app", "Other/Visible.app"] {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let scope = SearchScope(included: [root.path], excluded: [root.appendingPathComponent("Sub").path])
        #expect(AppScanner.scan(directories: [root], scope: scope).map(\.name) == ["Keep", "Visible"])
        #expect(AppScanner.scan(directories: [root]).count == 3)   // the third level is beyond the scan depth
    }

    @Test func libraryNoiseRuleYieldsToChosenFolders() {
        let home = "/Users/x"
        let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        #expect(FileRanker.isExcluded(icloud + "/notes.txt", home: home))
        #expect(!FileRanker.isExcluded(icloud + "/notes.txt", home: home, allowedRoots: [icloud]))
        #expect(FileRanker.isExcluded(home + "/Library/Caches/x", home: home, allowedRoots: [icloud]))
    }

    @Test func roundTripsThroughJSON() throws {
        let scope = SearchScope(included: ["/a", "/b"], excluded: ["/c"])
        let data = try JSONEncoder().encode(scope)
        #expect(try JSONDecoder().decode(SearchScope.self, from: data) == scope)
    }
}
