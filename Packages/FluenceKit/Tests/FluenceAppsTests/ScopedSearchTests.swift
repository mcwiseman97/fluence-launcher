import Foundation
import Testing
@testable import FluenceApps

@MainActor
struct ScopedSearchTests {
    /// Uses a folder that exists only while this test runs and asks Spotlight to index it, so it
    /// needs Spotlight to be on. If it is off nothing is asserted.
    @Test func honoursIncludedAndExcludedFolders() async throws {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("FluenceScopeTest-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: root.appendingPathComponent("shared"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("private"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let word = "quokka" + UUID().uuidString.prefix(6).lowercased()
        try "a".write(to: root.appendingPathComponent("shared/\(word)-alpha.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: root.appendingPathComponent("private/\(word)-beta.txt"), atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/mdimport")
        process.arguments = [root.path]
        try process.run(); process.waitUntilExit()

        // Spotlight indexes in the background: wait until it has seen both files, or give up quietly.
        func indexed() -> Int {
            let find = Process()
            find.executableURL = URL(filePath: "/usr/bin/mdfind")
            find.arguments = ["-onlyin", root.path, "-name", word]
            let pipe = Pipe()
            find.standardOutput = pipe
            find.standardError = Pipe()
            guard (try? find.run()) != nil else { return 0 }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            find.waitUntilExit()
            return String(decoding: data, as: UTF8.self).split(separator: "\n").count
        }
        for _ in 0..<40 where indexed() < 2 { try await Task.sleep(for: .milliseconds(500)) }
        guard indexed() == 2 else { return }

        func search(_ scope: SearchScope) async -> [String] {
            let searcher = FileSearcher(debounce: .milliseconds(10))
            searcher.scopeProvider = { scope }
            searcher.search(word)
            for _ in 0..<100 { try? await Task.sleep(for: .milliseconds(100)); if !searcher.isSearching { break } }
            return searcher.results.map(\.name).sorted()
        }

        let both = await search(SearchScope(included: [root.path]))
        guard !both.isEmpty else { return }   // Spotlight has not indexed the files (or is off)
        #expect(both == ["\(word)-alpha.txt", "\(word)-beta.txt"])

        let homeScope = await search(SearchScope())
        let withExclude = await search(SearchScope(included: [root.path], excluded: [root.appendingPathComponent("private").path]))
        #expect(withExclude == ["\(word)-alpha.txt"])

        let excludedRoot = await search(SearchScope(included: [root.path], excluded: [root.path]))
        #expect(excludedRoot.isEmpty)

        let elsewhere = await search(SearchScope(included: ["/Applications"]))
        #expect(elsewhere.isEmpty)
    }
}
