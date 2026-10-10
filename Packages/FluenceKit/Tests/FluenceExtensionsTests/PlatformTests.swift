import Foundation
import Synchronization
import Testing
@testable import FluenceExtensions

// MARK: Helpers

/// Builds a zip with stored (uncompressed) entries, including names `zip` itself would refuse.
enum TestZip {
    static func make(_ entries: [(name: String, data: Data)], at url: URL) throws {
        var archive = Data()
        var central = Data()
        func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(archive.count)
            var local = Data([0x50, 0x4B, 0x03, 0x04]) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21)
            local += le32(crc) + le32(UInt32(entry.data.count)) + le32(UInt32(entry.data.count)) + le16(name.count) + le16(0) + name
            archive += local + entry.data
            var dir = Data([0x50, 0x4B, 0x01, 0x02]) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21)
            dir += le32(crc) + le32(UInt32(entry.data.count)) + le32(UInt32(entry.data.count)) + le16(name.count)
            dir += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + name
            central += dir
        }
        let start = UInt32(archive.count)
        var end = Data([0x50, 0x4B, 0x05, 0x06]) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
        end += le32(UInt32(central.count)) + le32(start) + le16(0)
        try (archive + central + end).write(to: url)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
}

func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fluence-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func manifestJSON(id: String = "com.test.sample", version: String = "1.0.0", permissions: String = "[]", extra: String = "") -> Data {
    Data("""
    {"id":"\(id)","name":"Sample","version":"\(version)","permissions":\(permissions)\(extra)}
    """.utf8)
}

let sampleScript = Data("function run(q){ return { items: [{ id: 'a', title: 'hi ' + q }] }; }".utf8)

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, Data())
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

// MARK: Manifest and versions

struct ManifestTests {
    @Test func legacyManifestsStillDecodeAndKeepClipboardAccess() throws {
        let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(#"{"id":"com.fluence.hello","name":"Text Tools","icon":"textformat"}"#.utf8))
        #expect(manifest.validate().isEmpty)
        #expect(manifest.requestedPermissions == [.clipboardRead, .clipboardWrite])
        #expect(manifest.resolvedCommands.map(\.id) == ["default"])
        #expect(manifest.resolvedCommands.first?.name == "Text Tools")
    }

    @Test func fullManifestDecodes() throws {
        let json = """
        {"id":"com.example.repos","name":"Repos","version":"2.1.0","author":"A","permissions":["network","storage"],
         "hosts":["api.github.com"],"minAppVersion":"0.1.0","keywords":["git"],
         "commands":[{"id":"mine","name":"My Repos","keywords":["github"]},{"id":"search","name":"Search Repos"}]}
        """
        let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(json.utf8))
        #expect(manifest.validate().isEmpty)
        #expect(manifest.requestedPermissions == [.network, .storage])
        #expect(manifest.resolvedCommands.map(\.id) == ["mine", "search"])
    }

    @Test func problemsAreExplained() {
        let bad = ExtensionManifest(id: "Bad Id", name: " ", version: "1.0", permissions: ["teleport"], hosts: ["x.com"],
                                    commands: [ExtensionCommand(id: "a", name: "A"), ExtensionCommand(id: "a", name: "B")])
        let text = bad.validate().joined(separator: "\n")
        #expect(text.contains("reverse-DNS"))
        #expect(text.contains("“name” is empty"))
        #expect(text.contains("1.2.3"))
        #expect(text.contains("Unknown permission “teleport”"))
        #expect(text.contains("hosts"))
        #expect(text.contains("unique"))
        #expect(ExtensionManifest(id: "com.a.b", name: "A", main: "../x.js").validate().count == 1)
    }

    @Test func versionsCompareNumerically() {
        #expect(SemanticVersion("1.10.0")! > SemanticVersion("1.9.0")!)
        #expect(SemanticVersion("2.0.0")! > SemanticVersion("1.99.99")!)
        #expect(SemanticVersion("1.2")  == nil)
        #expect(SemanticVersion("1.2.x") == nil)
        #expect(SemanticVersion("1.2.3")!.description == "1.2.3")
    }
}

// MARK: Permissions, storage, network

@MainActor
struct RuntimeAPITests {
    let fake = FakeHost()

    @Test func clipboardNeedsItsPermission() async throws {
        let manager = ExtensionManager(host: fake.host)
        let none = ExtensionManifest(id: "com.t.none", name: "N", permissions: [])
        try await manager.load(none, source: "function run(){ return { title: clipboard.readText(), items: [] }; }")
        await #expect(throws: ExtensionError.self) { try await manager.run("com.t.none", query: "") }
        do { _ = try await manager.run("com.t.none", query: "") } catch {
            #expect(error.localizedDescription.contains("clipboard.read"))
            #expect(error.localizedDescription.contains("manifest.json"))
        }
        let reader = ExtensionManifest(id: "com.t.read", name: "R", permissions: ["clipboard.read"])
        try await manager.load(reader, source: "function run(){ return { title: clipboard.readText(), items: [] }; }")
        #expect(try await manager.run("com.t.read", query: "").title == "from host")
        // Reading works, writing was never asked for.
        try await manager.load(ExtensionManifest(id: "com.t.write", name: "W", permissions: ["clipboard.read"]),
                               source: "function run(){ clipboard.writeText('x'); return { items: [] }; }")
        await #expect(throws: ExtensionError.self) { try await manager.run("com.t.write", query: "") }
    }

    @Test func userCanSwitchAPermissionOff() async throws {
        let host = ExtensionHost(readClipboard: { "secret" }, writeClipboard: { _ in }, log: { _ in },
                                 grants: { _ in [] })
        let manager = ExtensionManager(host: host)
        try await manager.load(ExtensionManifest(id: "com.t.off", name: "O", permissions: ["clipboard.read"]),
                               source: "function run(){ return { title: clipboard.readText(), items: [] }; }")
        do { _ = try await manager.run("com.t.off", query: ""); Issue.record("expected failure") } catch {
            #expect(error.localizedDescription.contains("switched off"))
        }
        #expect(manager.activePermissions(of: "com.t.off").isEmpty)
    }

    @Test func storagePersistsAcrossReloadsAndHasAQuota() async throws {
        let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let host = ExtensionHost(readClipboard: { nil }, writeClipboard: { _ in }, log: { _ in }, storageDirectory: dir)
        let manifest = ExtensionManifest(id: "com.t.store", name: "S", permissions: ["storage"])
        let source = """
        function run(q) {
          if (q === "big") { storage.set("big", "x".repeat(300000)); }
          const n = (storage.get("count") || 0) + 1;
          storage.set("count", n);
          storage.set("obj", { a: [1, 2] });
          return { title: String(n) + ":" + JSON.stringify(storage.get("obj")) + ":" + storage.keys().join(","), items: [] };
        }
        """
        let first = ExtensionManager(host: host)
        try await first.load(manifest, source: source)
        #expect(try await first.run("com.t.store", query: "").title == "1:{\"a\":[1,2]}:count,obj")
        let second = ExtensionManager(host: host)   // a fresh runtime reads the file
        try await second.load(manifest, source: source)
        #expect(try await second.run("com.t.store", query: "").title?.hasPrefix("2:") == true)
        do { _ = try await second.run("com.t.store", query: "big"); Issue.record("expected quota error") } catch {
            #expect(error.localizedDescription.contains("full"))
        }
        second.clearData(of: "com.t.store")
        let third = ExtensionManager(host: host)
        try await third.load(manifest, source: source)
        #expect(try await third.run("com.t.store", query: "").title?.hasPrefix("1:") == true)
    }

    @Test func fetchWorksWithPermissionAndPromisesAreAwaited() async throws {
        StubURLProtocol.handler = { request in
            #expect(request.url?.host == "api.example.com")
            return (200, Data(#"{"name":"Fluence"}"#.utf8))
        }
        let host = ExtensionHost(readClipboard: { nil }, writeClipboard: { _ in }, log: { _ in }, urlSession: StubURLProtocol.session)
        let manager = ExtensionManager(host: host)
        let manifest = ExtensionManifest(id: "com.t.net", name: "N", permissions: ["network"], hosts: ["example.com"])
        try await manager.load(manifest, source: """
        async function run(q, command) {
          const response = await fetch("https://api.example.com/thing");
          const data = await response.json();
          return { title: command + ":" + response.status, items: [{ id: "1", title: data.name }] };
        }
        """)
        let response = try await manager.run("com.t.net", query: "", command: "lookup")
        #expect(response.title == "lookup:200")
        #expect(response.items.first?.title == "Fluence")
    }

    @Test func fetchIsLimitedByPermissionSchemeAndHosts() async throws {
        let host = ExtensionHost(readClipboard: { nil }, writeClipboard: { _ in }, log: { _ in }, urlSession: StubURLProtocol.session)
        let manager = ExtensionManager(host: host)
        let script = "function run(q){ return fetch(q).then(function(){ return { items: [] }; }); }"
        // No network permission.
        try await manager.load(ExtensionManifest(id: "com.t.a", name: "A", permissions: []), source: script)
        do { _ = try await manager.run("com.t.a", query: "https://example.com"); Issue.record("expected failure") } catch {
            #expect(error.localizedDescription.contains("network"))
        }
        // Permission, but plain http and a host that isn't listed.
        try await manager.load(ExtensionManifest(id: "com.t.b", name: "B", permissions: ["network"], hosts: ["example.com"]), source: script)
        do { _ = try await manager.run("com.t.b", query: "http://example.com"); Issue.record("expected failure") } catch {
            #expect(error.localizedDescription.contains("https"))
        }
        do { _ = try await manager.run("com.t.b", query: "https://evil.test/x"); Issue.record("expected failure") } catch {
            #expect(error.localizedDescription.contains("hosts"))
        }
    }

    @Test func commandIdReachesTheScript() async throws {
        let manager = ExtensionManager(host: fake.host)
        try await manager.load(ExtensionManifest(id: "com.t.cmd", name: "C"), source: "function run(q, command){ return { title: command + '/' + q, items: [] }; }")
        #expect(try await manager.run("com.t.cmd", query: "x", command: "two").title == "two/x")
        #expect(try await manager.run("com.t.cmd", query: "y").title == "default/y")
    }
}

// MARK: Installing

struct InstallerTests {
    private func makeFolder(in root: URL, id: String = "com.test.sample", version: String = "1.0.0") throws -> URL {
        let folder = root.appendingPathComponent("source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try manifestJSON(id: id, version: version).write(to: folder.appendingPathComponent("manifest.json"))
        try sampleScript.write(to: folder.appendingPathComponent("main.js"))
        return folder
    }

    @Test func installsFromAFolderAndUpdatesInPlace() throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let extensions = root.appendingPathComponent("Extensions")
        let manifest = try ExtensionInstaller.install(from: try makeFolder(in: root), into: extensions)
        #expect(manifest.id == "com.test.sample")
        #expect(FileManager.default.fileExists(atPath: extensions.appendingPathComponent("com.test.sample/main.js").path))
        #expect(ExtensionInstaller.loadRecords(in: extensions)["com.test.sample"]?.source == "folder")
        // A newer version replaces it.
        _ = try ExtensionInstaller.install(from: try makeFolder(in: root, version: "1.1.0"), into: extensions)
        #expect(ExtensionInstaller.loadRecords(in: extensions)["com.test.sample"]?.version == "1.1.0")
        try ExtensionInstaller.uninstall(id: "com.test.sample", from: extensions)
        #expect(!FileManager.default.fileExists(atPath: extensions.appendingPathComponent("com.test.sample").path))
        #expect(ExtensionInstaller.loadRecords(in: extensions).isEmpty)
    }

    @Test func installsFromAZipWithOrWithoutATopFolder() throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let flat = root.appendingPathComponent("flat.zip")
        try TestZip.make([("manifest.json", manifestJSON()), ("main.js", sampleScript)], at: flat)
        #expect(try ExtensionInstaller.install(from: flat, into: root.appendingPathComponent("A")).id == "com.test.sample")
        let nested = root.appendingPathComponent("nested.zip")
        try TestZip.make([("sample/manifest.json", manifestJSON()), ("sample/main.js", sampleScript)], at: nested)
        #expect(try ExtensionInstaller.install(from: nested, into: root.appendingPathComponent("B")).id == "com.test.sample")
    }

    @Test func refusesUnsafeOrBrokenPackages() throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("Extensions")
        let slip = root.appendingPathComponent("slip.zip")
        try TestZip.make([("manifest.json", manifestJSON()), ("main.js", sampleScript), ("../escaped.txt", Data("x".utf8))], at: slip)
        #expect(throws: InstallError.self) { try ExtensionInstaller.install(from: slip, into: target) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.txt").path))

        let noScript = root.appendingPathComponent("noscript.zip")
        try TestZip.make([("manifest.json", manifestJSON())], at: noScript)
        #expect(throws: InstallError.missingScript("main.js")) { try ExtensionInstaller.install(from: noScript, into: target) }

        let invalid = root.appendingPathComponent("invalid.zip")
        try TestZip.make([("manifest.json", manifestJSON(id: "NOPE")), ("main.js", sampleScript)], at: invalid)
        #expect(throws: InstallError.self) { try ExtensionInstaller.install(from: invalid, into: target) }

        let nothing = root.appendingPathComponent("nothing.zip")
        try TestZip.make([("readme.txt", Data("hi".utf8))], at: nothing)
        #expect(throws: InstallError.notAnExtension) { try ExtensionInstaller.install(from: nothing, into: target) }

        let notZip = root.appendingPathComponent("not.zip")
        try Data("this is not a zip".utf8).write(to: notZip)
        #expect(throws: InstallError.unzipFailed) { try ExtensionInstaller.install(from: notZip, into: target) }

        // Nothing was left behind by any of them.
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: target.path)) ?? []).filter { !$0.hasPrefix(".") }.isEmpty)
    }

    @Test func refusesLinksAndBuiltInIdentifiers() throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = try makeFolder(in: root)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: URL(filePath: "/etc"))
        #expect(throws: InstallError.self) { try ExtensionInstaller.install(from: folder, into: root.appendingPathComponent("E")) }
        let clean = try makeFolder(in: root, id: "com.fluence.hello")
        #expect(throws: InstallError.alreadyBuiltIn("com.fluence.hello")) {
            try ExtensionInstaller.install(from: clean, into: root.appendingPathComponent("E"), reserved: ["com.fluence.hello"])
        }
    }
}

// MARK: Scaffold

@MainActor
struct ScaffoldTests {
    @Test func newExtensionIsValidLoadsAndRuns() async throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = try ExtensionScaffold.create(named: "My Cool Tool!", author: "Me", in: root)
        #expect(folder.lastPathComponent == "local.my-cool-tool")
        let manifest = try ExtensionInstaller.validate(folder: folder)
        #expect(manifest.author == "Me")
        #expect(manifest.requestedPermissions == [.clipboardWrite])
        let manager = ExtensionManager(host: FakeHost().host)
        await manager.reload(from: [root])
        #expect(manager.loadErrors.isEmpty)
        let response = try await manager.run("local.my-cool-tool", query: "Ada", command: "greet")
        #expect(response.items.first?.title == "Hello, Ada!")
        #expect(try ExtensionScaffold.create(named: "My Cool Tool!", in: root).lastPathComponent == "local.my-cool-tool-2")
    }
}

// MARK: Registry

struct RegistryTests {
    private func makePackage(in root: URL, id: String = "com.test.reg", version: String = "1.2.0", permissions: String = "[\"storage\"]") throws -> (URL, String) {
        let url = root.appendingPathComponent("\(id)-\(version).zip")
        try TestZip.make([("manifest.json", manifestJSON(id: id, version: version, permissions: permissions)), ("main.js", sampleScript)], at: url)
        return (url, try RegistryClient.sha256(of: url))
    }

    private func writeIndex(_ entries: [RegistryEntry], in root: URL) throws -> URL {
        let url = root.appendingPathComponent("index.json")
        try JSONEncoder().encode(RegistryIndex(name: "Test", extensions: entries)).write(to: url)
        return url
    }

    @Test func readsAnIndexAndResolvesRelativePackages() async throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (_, sum) = try makePackage(in: root)
        let entry = RegistryEntry(id: "com.test.reg", name: "Reg", version: "1.2.0", permissions: ["storage"], downloadURL: "com.test.reg-1.2.0.zip", sha256: sum)
        let index = try writeIndex([entry], in: root)
        let loaded = try await RegistryClient().fetchIndex(from: index)
        #expect(loaded.extensions.map(\.id) == ["com.test.reg"])
        #expect(RegistryClient.packageURL(for: entry, index: index)?.lastPathComponent == "com.test.reg-1.2.0.zip")
        #expect(RegistryClient.packageURL(for: RegistryEntry(id: "a.b", name: "", version: "1.0.0", downloadURL: "https://cdn.example.com/x.zip", sha256: ""), index: index)?.host == "cdn.example.com")
    }

    @Test func rejectsBadIndexesAndUnsafeAddresses() async throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let bad = root.appendingPathComponent("bad.json")
        try Data("{ nope".utf8).write(to: bad)
        await #expect(throws: RegistryError.self) { try await RegistryClient().fetchIndex(from: bad) }
        let future = root.appendingPathComponent("future.json")
        try JSONEncoder().encode(RegistryIndex(schemaVersion: 99, extensions: [])).write(to: future)
        await #expect(throws: RegistryError.unsupportedSchema(99)) { try await RegistryClient().fetchIndex(from: future) }
        await #expect(throws: RegistryError.self) { try await RegistryClient().fetchIndex(from: URL(string: "http://example.com/index.json")!) }
        #expect(throws: Never.self) { try RegistryClient.checkAddress(URL(string: "http://localhost:8080/index.json")!) }
        #expect(throws: RegistryError.self) { try RegistryClient.checkAddress(URL(string: "ftp://example.com/x")!) }
    }

    @Test func verifiesChecksumsBeforeAnythingIsInstalled() async throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let (_, sum) = try makePackage(in: root)
        var entry = RegistryEntry(id: "com.test.reg", name: "Reg", version: "1.2.0", permissions: ["storage"], downloadURL: "com.test.reg-1.2.0.zip", sha256: sum)
        let index = try writeIndex([entry], in: root)
        let good = try await RegistryClient().download(entry, indexURL: index)
        #expect(FileManager.default.fileExists(atPath: good.path))
        try? FileManager.default.removeItem(at: good)

        entry.sha256 = String(repeating: "0", count: 64)
        await #expect(throws: RegistryError.checksumMismatch) { try await RegistryClient().download(entry, indexURL: index) }
        entry.downloadURL = "missing.zip"
        await #expect(throws: RegistryError.self) { try await RegistryClient().download(entry, indexURL: index) }
    }

    @Test func installedPackageMustMatchItsListing() throws {
        let root = try tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("Extensions")
        let (zip, sum) = try makePackage(in: root, permissions: "[\"storage\",\"network\"]")
        let honest = RegistryEntry(id: "com.test.reg", name: "Reg", version: "1.2.0", permissions: ["storage", "network"], downloadURL: "x", sha256: sum)
        let app = SemanticVersion("0.1.0")

        // The listing hides the network permission.
        var hiding = honest; hiding.permissions = ["storage"]
        #expect(throws: RegistryError.self) { try RegistryClient.install(package: zip, for: hiding, into: target, appVersion: app) }
        // Wrong id and wrong version.
        var wrongID = honest; wrongID.id = "com.test.other"
        #expect(throws: RegistryError.self) { try RegistryClient.install(package: zip, for: wrongID, into: target, appVersion: app) }
        var wrongVersion = honest; wrongVersion.version = "9.9.9"
        #expect(throws: RegistryError.self) { try RegistryClient.install(package: zip, for: wrongVersion, into: target, appVersion: app) }
        // App too old.
        var needsNewer = honest; needsNewer.minAppVersion = "5.0.0"
        #expect(throws: RegistryError.appTooOld(needs: "5.0.0")) { try RegistryClient.install(package: zip, for: needsNewer, into: target, appVersion: app) }
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("com.test.reg").path))

        let manifest = try RegistryClient.install(package: zip, for: honest, into: target, appVersion: app)
        #expect(manifest.version == "1.2.0")
        #expect(ExtensionInstaller.loadRecords(in: target)["com.test.reg"]?.source == "registry")
    }

    @Test func updateStatusAndNewPermissions() {
        let entry = RegistryEntry(id: "a.b", name: "AB", version: "1.3.0", permissions: ["network", "storage"], downloadURL: "x", sha256: "")
        let app = SemanticVersion("1.0.0")
        #expect(RegistryClient.status(of: entry, installedVersion: nil, appVersion: app) == .notInstalled)
        #expect(RegistryClient.status(of: entry, installedVersion: "1.3.0", appVersion: app) == .upToDate)
        #expect(RegistryClient.status(of: entry, installedVersion: "1.2.0", appVersion: app) == .updateAvailable(installed: "1.2.0"))
        var newer = entry; newer.minAppVersion = "2.0.0"
        #expect(RegistryClient.status(of: newer, installedVersion: nil, appVersion: app) == .needsNewerApp("2.0.0"))
        let installed = ExtensionManifest(id: "a.b", name: "AB", permissions: ["storage"])
        #expect(RegistryClient.newPermissions(in: entry, comparedTo: installed) == [.network])
        #expect(RegistryClient.newPermissions(in: entry, comparedTo: nil) == [.network, .storage])
    }
}
