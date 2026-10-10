import Foundation
import Synchronization
import Testing
@testable import FluenceExtensions

final class FakeHost: Sendable {
    let clipboard = Mutex<String?>("from host")
    let logs = Mutex<[ExtensionLogEntry]>([])

    var host: ExtensionHost {
        ExtensionHost(
            readClipboard: { self.clipboard.withLock { $0 } },
            writeClipboard: { text in self.clipboard.withLock { $0 = text } },
            log: { entry in self.logs.withLock { $0.append(entry) } }
        )
    }
}

@MainActor
struct ExtensionManagerTests {
    let fake = FakeHost()
    let manifest = ExtensionManifest(id: "test", name: "Test")

    @Test func decodesDeclarativeResponse() async throws {
        let manager = ExtensionManager(host: fake.host)
        try await manager.load(manifest, source: """
        function run(query) {
          return { title: "Results", items: [
            { id: "1", title: "Hello " + query, subtitle: "sub", icon: "star",
              action: { type: "copy", text: query } },
            { id: "2", title: "Site", action: { type: "open", url: "https://example.com" } }
          ] };
        }
        """)
        let response = try await manager.run("test", query: "world")
        #expect(response.title == "Results")
        #expect(response.items.count == 2)
        #expect(response.items[0].title == "Hello world")
        #expect(response.items[0].action == .copy(text: "world"))
        #expect(response.items[1].action == .open(url: URL(string: "https://example.com")!))
    }

    @Test func bridgesClipboardAndConsole() async throws {
        let manager = ExtensionManager(host: fake.host)
        try await manager.load(manifest, source: """
        function run(query) {
          console.warn("clipboard was", clipboard.readText());
          clipboard.writeText(query);
          return { items: [] };
        }
        """)
        _ = try await manager.run("test", query: "copied")
        #expect(fake.clipboard.withLock { $0 } == "copied")
        let logs = fake.logs.withLock { $0 }
        #expect(logs.count == 1)
        #expect(logs.first?.level == .warn)
        #expect(logs.first?.message == "clipboard was from host")
        #expect(logs.first?.extensionID == "test")
    }

    @Test func extensionsDoNotShareGlobals() async throws {
        let manager = ExtensionManager(host: fake.host)
        try await manager.load(ExtensionManifest(id: "a", name: "A"), source: """
        globalThis.secret = "a-only";
        function run() { return { items: [] }; }
        """)
        try await manager.load(ExtensionManifest(id: "b", name: "B"), source: """
        function run() { return { title: typeof globalThis.secret, items: [] }; }
        """)
        #expect(try await manager.run("b", query: "").title == "undefined")
    }

    @Test func exposesNoNativeAPIsBeyondTheHost() async throws {
        let manager = ExtensionManager(host: fake.host)
        try await manager.load(manifest, source: """
        function run() {
          const names = ["XMLHttpRequest", "require", "process", "window", "document", "Buffer", "XPCNativeWrapper"];
          return { title: names.filter(n => typeof globalThis[n] !== "undefined").join(","), items: [] };
        }
        """)
        #expect(try await manager.run("test", query: "").title == "")
    }

    @Test func surfacesJavaScriptErrors() async throws {
        let manager = ExtensionManager(host: fake.host)
        await #expect(throws: ExtensionError.missingRunFunction) {
            try await manager.load(manifest, source: "var x = 1;")
        }
        try await manager.load(manifest, source: "function run() { throw new Error('boom'); }")
        await #expect(throws: ExtensionError.javaScriptException("Error: boom")) {
            try await manager.run("test", query: "")
        }
        try await manager.load(manifest, source: "function run() { return 42; }")
        await #expect(throws: ExtensionError.self) {
            try await manager.run("test", query: "")
        }
        await #expect(throws: ExtensionError.unknownExtension("nope")) {
            try await manager.run("nope", query: "")
        }
    }

    @Test func reloadsFromDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let good = root.appendingPathComponent("good")
        let bad = root.appendingPathComponent("bad")
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try #"{"id":"com.test.good","name":"Good"}"#.write(to: good.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try "function run(q) { return { items: [{ id: q, title: q }] }; }"
            .write(to: good.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        try #"{"id":"com.test.bad","name":"Bad","main":"../good/main.js"}"#.write(to: bad.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let manager = ExtensionManager(host: fake.host)
        await manager.reload(from: [root])
        #expect(manager.extensions.map(\.id) == ["com.test.good"])
        #expect(manager.loadErrors["bad"] != nil)
        #expect(try await manager.run("com.test.good", query: "x").items.first?.title == "x")

        manager.unload("com.test.good")
        #expect(manager.extensions.isEmpty)
    }
}
