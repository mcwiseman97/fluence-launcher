import Foundation
import Testing
@testable import FluenceApps

struct AppRemovalTests {
    private let id = "com.fluencetest.dummy.app"

    private func makeLibrary() throws -> URL {
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        return library
    }

    private func touch(_ library: URL, _ path: String, directory: Bool = false) throws {
        let url = library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if directory {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try Data("x".utf8).write(to: url)
        }
    }

    @Test func findsLeftoversByExactBundleIdentifier() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library.deletingLastPathComponent()) }
        let hostUUID = UUID().uuidString

        for dir in ["Application Support/\(id)", "Caches/\(id)", "Containers/\(id)", "Saved Application State/\(id).savedState",
                    "Logs/\(id)", "Group Containers/group.\(id)", "Group Containers/ABCDE12345.\(id)"] {
            try touch(library, dir + "/file", directory: false)
        }
        for file in ["Preferences/\(id).plist", "LaunchAgents/\(id).plist", "Preferences/ByHost/\(id).\(hostUUID).plist"] {
            try touch(library, file)
        }
        // Lookalikes that must be left alone.
        for other in ["Application Support/\(id).pro/file", "Application Support/Other/file", "Caches/\(id)x/file",
                      "Preferences/\(id).helper.plist", "Preferences/ByHost/\(id).notauuid.plist",
                      "Group Containers/group.\(id).shared/file", "Group Containers/XX.com.other.\(id)extra/file"] {
            try touch(library, other)
        }

        let found = LeftoverFinder.find(bundleIdentifier: id, library: library).map { $0.path.replacingOccurrences(of: library.path + "/", with: "") }
        #expect(Set(found) == [
            "Application Support/\(id)", "Caches/\(id)", "Containers/\(id)", "Saved Application State/\(id).savedState",
            "Logs/\(id)", "Group Containers/group.\(id)", "Group Containers/ABCDE12345.\(id)",
            "Preferences/\(id).plist", "LaunchAgents/\(id).plist", "Preferences/ByHost/\(id).\(hostUUID).plist",
        ])
    }

    @Test func refusesIdentifiersThatCouldMatchTooMuch() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library.deletingLastPathComponent()) }
        try touch(library, "Caches/com.apple/file")
        for bad in ["", "a", "com", "com.apple", "../x.y.z", "com.*.foo", ".hidden.x.y"] {
            #expect(LeftoverFinder.find(bundleIdentifier: bad, library: library).isEmpty)
        }
    }

    @Test func systemAndProtectedAppsAreNotRemovable() {
        #expect(AppRemoval.removability(of: URL(filePath: "/System/Applications/Calculator.app")) == .notRemovable(reason: "System app"))
        #expect(AppRemoval.removability(of: URL(filePath: "/Applications/Safari.app")) == .notRemovable(reason: "System app"))
    }

    @Test func undeletableAppsAreNotRemovable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("X.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(AppRemoval.removability(of: app) == .removable)
        #expect(AppRemoval.removability(of: app, isDeletable: { _ in false }).isRemovable == false)
    }

    @Test func protectedBundleIdentifierIsNotRemovable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("Self.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.fluencetest.self.app", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Self.app")
        #expect(AppRemoval.removability(of: url, protectedBundleIdentifiers: ["com.fluencetest.self.app"]) == .notRemovable(reason: "Required by Fluence Launcher"))
    }

    @Test func uninstallTrashesAppThenLeftoversAndStopsIfAppFails() {
        let app = URL(filePath: "/tmp/A.app")
        let plan = UninstallPlan(app: app, bundleIdentifier: id, leftovers: [URL(filePath: "/tmp/l1"), URL(filePath: "/tmp/l2")])
        var order: [String] = []
        let ok = Uninstaller.perform(plan, trash: { order.append($0.lastPathComponent) })
        #expect(order == ["A.app", "l1", "l2"])
        #expect(ok.isComplete)

        struct Denied: Error {}
        var attempted: [String] = []
        let failed = Uninstaller.perform(plan, trash: { attempted.append($0.lastPathComponent); throw Denied() })
        #expect(attempted == ["A.app"])
        #expect(!failed.appRemoved && failed.trashed.isEmpty)

        var count = 0
        let partial = Uninstaller.perform(plan, trash: { url in count += 1; if url.lastPathComponent == "l1" { throw Denied() } })
        #expect(partial.appRemoved && partial.trashed.count == 2 && partial.failures.count == 1 && count == 3)
    }

    @Test func usageStoreDisablesAndForgets() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("u.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try await MainActor.run {
            let store = UsageStore(storage: FileUsageStorage(url: url))
            store.setDisabled("app:X", true)
            store.toggleFavorite("app:X")
            store.recordLaunch(id: "app:X", query: "xy")
            #expect(UsageStore(storage: FileUsageStorage(url: url)).isDisabled("app:X"))
            store.forget("app:X")
            let reloaded = UsageStore(storage: FileUsageStorage(url: url)).snapshot
            #expect(reloaded == UsageSnapshot())
        }
    }

    @Test func resetsHistoryWithoutTouchingFavoritesAndClearsFavoritesSeparately() async {
        await MainActor.run {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("u.json")
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let store = UsageStore(storage: FileUsageStorage(url: url))
            store.toggleFavorite("app:A")
            store.setDisabled("app:B", true)
            store.recordLaunch(id: "app:A", query: "a")
            store.resetHistory()
            #expect(store.snapshot.launchCounts.isEmpty && store.snapshot.lastUsed.isEmpty && store.snapshot.prefixPicks.isEmpty)
            #expect(store.isFavorite("app:A") && store.isDisabled("app:B"))
            store.clearFavorites()
            #expect(!store.isFavorite("app:A") && store.isDisabled("app:B"))
        }
    }

    @Test func oldUsageFilesWithoutNewFieldsStillLoad() throws {
        let json = #"{"favorites":["app:A"],"launchCounts":{},"lastUsed":{},"prefixPicks":{}}"#
        let snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.favorites == ["app:A"] && snapshot.disabled.isEmpty)
    }
}
