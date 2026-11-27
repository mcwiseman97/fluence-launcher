import AppKit
import Foundation
import Observation
import Security

/// One saved license. The key itself is never in this struct: it lives only in the Keychain, under `id`.
struct KeyItem: Identifiable, Codable, Hashable {
    var id = UUID()
    var app: String
    var link: String
    var email: String
    /// What I paid, in the Mac's currency.
    var price: Double?
    /// The normal list price.
    var retail: Double?
    /// The last day updates or support are covered. Nil with `lifetime` set means it never runs out.
    var supportUntil: Date?
    var lifetime: Bool?
    /// How many devices the key may be used on.
    var devices: Int?
    /// Anything else worth remembering (where the key really lives, whether it's still in use).
    var note: String?
    var created = Date()
    var updated = Date()
}

// MARK: - Secret storage

/// Where the key values are kept. The real one is the macOS Keychain (this Mac only, locked with the Mac). A test run
/// sets `FLUENCE_KEYS_MEMORY=1` and gets an in-memory stand-in, so tests never touch the login keychain.
enum KeysVault {
    nonisolated(unsafe) private static var memory: [String: String] = [:]
    private static var useMemory: Bool { ProcessInfo.processInfo.environment["FLUENCE_KEYS_MEMORY"] == "1" }
    private static var service: String { (Bundle.main.bundleIdentifier ?? "FluenceLauncher") + ".keys" }

    private static func base(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    static func secret(_ id: UUID) -> String? {
        if useMemory { return memory[id.uuidString] }
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setSecret(_ value: String, for id: UUID) -> Bool {
        if useMemory { memory[id.uuidString] = value; return true }
        let data = Data(value.utf8)
        let status = SecItemUpdate(base(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = base(id)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func deleteSecret(_ id: UUID) {
        if useMemory { memory[id.uuidString] = nil; return }
        SecItemDelete(base(id) as CFDictionary)
    }
}

// MARK: - Copying

enum KeysPasteboard {
    /// How long a copied secret stays on the pasteboard.
    static let clearAfter: TimeInterval = 45

    /// Copies text. A secret is marked concealed (clipboard managers skip it) and removed after a short delay, unless
    /// something else was copied in the meantime. One delayed call, no timer.
    static func copy(_ text: String, secret: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        guard secret else { return }
        board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) {
            if NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
        }
    }
}

// MARK: - Store

/// The list of licenses. Loaded when the screen opens and released when the last screen closes; the key values are
/// never held here, only read from the Keychain at the moment of a copy or reveal.
@MainActor
@Observable
final class KeysStore {
    static let shared = KeysStore()
    static let tool = "Keys"
    static let file = "keys.json"

    private(set) var items: [KeyItem] = []
    private(set) var loaded = false
    private(set) var failed = false

    func load() {
        guard !loaded else { return }
        let found = ToolStorage.load([KeyItem].self, tool: Self.tool, file: Self.file)
        let path = ToolStorage.directory(Self.tool).appending(path: Self.file).path
        // A file that exists but can't be read is left alone, and saving is refused so it is never overwritten.
        failed = found == nil && FileManager.default.fileExists(atPath: path)
        items = (found ?? []).sorted { $0.app.localizedCaseInsensitiveCompare($1.app) == .orderedAscending }
        loaded = true
    }

    /// The launcher screen and the window can both be open; the list is released when the last one closes.
    @ObservationIgnored private var users = 0
    func acquire() { users += 1; load() }
    func release() { users = max(0, users - 1); if users == 0 { unload() } }

    func unload() { items = []; loaded = false }

    func filtered(_ query: String) -> [KeyItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { [$0.app, $0.link, $0.email, $0.note ?? ""].contains { $0.localizedCaseInsensitiveContains(q) } }
    }

    var totalSpent: Double { items.reduce(0) { $0 + ($1.price ?? 0) } }
    var totalRetail: Double { items.reduce(0) { $0 + ($1.retail ?? 0) } }
    /// Retail minus paid, over the licenses that have both prices and were bought for less.
    var totalSaved: Double {
        items.reduce(0) { sum, item in
            guard let retail = item.retail, let paid = item.price else { return sum }
            return sum + max(0, retail - paid)
        }
    }

    static func money(_ value: Double) -> String {
        value.formatted(.currency(code: Locale.current.currency?.identifier ?? "USD"))
    }

    /// Adds or updates a license; `secret` nil keeps the stored key. Returns false when nothing could be saved.
    @discardableResult
    func save(_ item: KeyItem, secret: String?) -> Bool {
        load()
        guard !failed else { return false }
        var item = item
        item.app = item.app.trimmingCharacters(in: .whitespacesAndNewlines)
        item.link = item.link.trimmingCharacters(in: .whitespacesAndNewlines)
        item.email = item.email.trimmingCharacters(in: .whitespacesAndNewlines)
        item.updated = Date()
        if let secret, !secret.isEmpty {
            guard KeysVault.setSecret(secret.trimmingCharacters(in: .whitespacesAndNewlines), for: item.id) else { return false }
        }
        var next = items
        if let i = next.firstIndex(where: { $0.id == item.id }) { next[i] = item } else { next.append(item) }
        next.sort { $0.app.localizedCaseInsensitiveCompare($1.app) == .orderedAscending }
        guard ToolStorage.save(next, tool: Self.tool, file: Self.file) else { return false }
        items = next
        return true
    }

    func delete(_ item: KeyItem) {
        load()
        guard !failed else { return }
        let next = items.filter { $0.id != item.id }
        guard ToolStorage.save(next, tool: Self.tool, file: Self.file) else { return }
        KeysVault.deleteSecret(item.id)
        items = next
    }

    /// One-time import from a JSON file: [{app, key, note?, devices?, lifetime?}]. Apps already saved are skipped.
    /// Returns (added, skipped), or nil when the file or the store can't be used.
    func importFile(_ url: URL) -> (added: Int, skipped: Int)? {
        struct Row: Decodable { var app: String; var key: String?; var note: String?; var devices: Int?; var lifetime: Bool? }
        load()
        guard !failed, let data = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
        var added = 0, skipped = 0
        for row in rows {
            if items.contains(where: { $0.app.caseInsensitiveCompare(row.app) == .orderedSame }) { skipped += 1; continue }
            var item = KeyItem(app: row.app, link: "", email: "")
            item.note = row.note; item.devices = row.devices; item.lifetime = row.lifetime
            if save(item, secret: row.key) { added += 1 }
        }
        return (added, skipped)
    }

    /// The address to open for a saved link: a bare "example.com" gets https. Anything but http(s) is refused.
    static func url(for link: String) -> URL? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let full = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }
}

// MARK: - Self test

/// `--keys-selftest`: run with FLUENCE_TOOLS_DIR set to a scratch folder and FLUENCE_KEYS_MEMORY=1.
@MainActor
enum KeysSelfTest {
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS " : "FAIL ") + name)
            if !ok { failures += 1 }
        }
        guard ProcessInfo.processInfo.environment["FLUENCE_KEYS_MEMORY"] == "1",
              ProcessInfo.processInfo.environment["FLUENCE_TOOLS_DIR"] != nil else {
            print("FAIL refusing to run without FLUENCE_TOOLS_DIR and FLUENCE_KEYS_MEMORY=1"); exit(2)
        }
        let store = KeysStore()
        store.load()
        check("starts empty", store.items.isEmpty)
        let a = KeyItem(app: "Zed Editor", link: "zed.dev/download", email: "me@example.com")
        let b = KeyItem(app: "alpha", link: "", email: "x@y.com")
        check("add a", store.save(a, secret: "AAAA-1111"))
        check("add b", store.save(b, secret: "BBBB-2222"))
        check("sorted case-insensitively", store.items.map(\.app) == ["alpha", "Zed Editor"])
        check("secret in vault", KeysVault.secret(a.id) == "AAAA-1111")
        check("secret not in file", !((try? String(contentsOf: ToolStorage.directory("Keys").appending(path: "keys.json"), encoding: .utf8))?.contains("AAAA") ?? true))
        check("search by app", store.filtered("zed").count == 1)
        check("search by email", store.filtered("x@y").count == 1)
        check("search ignores key", store.filtered("AAAA").isEmpty)
        var edited = a; edited.email = "new@example.com"
        check("edit keeps secret", store.save(edited, secret: nil) && KeysVault.secret(a.id) == "AAAA-1111")
        check("edit changes secret", store.save(edited, secret: "CCCC") && KeysVault.secret(a.id) == "CCCC")
        let again = KeysStore(); again.load()
        check("persisted", again.items.count == 2 && again.items.contains { $0.email == "new@example.com" })
        var priced = edited; priced.price = 10; priced.retail = 25; priced.devices = 3; priced.lifetime = true
        check("fields saved", store.save(priced, secret: nil) && store.totalSpent == 10 && store.totalRetail == 25 && store.totalSaved == 15)
        let old = #"[{"id":"\#(UUID().uuidString)","app":"Old","link":"","email":"","created":"2026-01-01T00:00:00Z","updated":"2026-01-01T00:00:00Z"}]"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        check("old file still loads", (try? decoder.decode([KeyItem].self, from: Data(old.utf8)))?.first?.price == nil)
        again.delete(b)
        check("delete removes item and secret", again.items.count == 1 && KeysVault.secret(b.id) == nil)
        check("url adds https", KeysStore.url(for: "zed.dev/x")?.absoluteString == "https://zed.dev/x")
        check("url refuses other schemes", KeysStore.url(for: "file:///etc/passwd") == nil && KeysStore.url(for: "javascript:alert(1)") == nil)
        KeysPasteboard.copy("secret-test", secret: true)
        check("copied", NSPasteboard.general.string(forType: .string) == "secret-test")
        NSPasteboard.general.clearContents()
        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
