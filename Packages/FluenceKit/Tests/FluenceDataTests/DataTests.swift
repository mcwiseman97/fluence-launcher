import Foundation
import SwiftData
import Testing
@testable import FluenceData

@MainActor
struct DataTests {
    private func makeContext() throws -> ModelContext {
        ModelContext(try FluenceStore.makeContainer(inMemory: true))
    }

    @Test func titlesComeFromTheFirstLine() {
        #expect(NoteTitle.derive(from: "# Shopping list\n- milk") == "Shopping list")
        #expect(NoteTitle.derive(from: "   \n\nlater") == "later")
        #expect(NoteTitle.derive(from: "") == "Untitled")
        #expect(NoteTitle.derive(from: String(repeating: "x", count: 200)).count == 80)
    }

    @Test func notesUpdateTheirTitleAndTimestamp() throws {
        let context = try makeContext()
        let note = Note(body: "First")
        context.insert(note)
        let created = note.updatedAt
        note.update(body: "Renamed\nmore")
        #expect(note.title == "Renamed")
        #expect(note.updatedAt >= created)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<Note>()).count == 1)
    }

    @Test func clipboardRecordsTextAndImagesAndDeduplicates() throws {
        let store = ClipboardStore(context: try makeContext())
        let a = try store.record(text: "hello", imageData: nil, sourceApp: "com.apple.Safari", now: Date(timeIntervalSince1970: 100))
        _ = try store.record(text: "world", imageData: nil, sourceApp: nil, now: Date(timeIntervalSince1970: 200))
        let again = try store.record(text: "hello", imageData: nil, sourceApp: nil, now: Date(timeIntervalSince1970: 300))
        #expect(a === again)
        #expect(again?.createdAt == Date(timeIntervalSince1970: 300))
        let all = try store.context.fetch(FetchDescriptor<ClipboardEntry>())
        #expect(all.count == 2)

        let image = try store.record(text: nil, imageData: Data(repeating: 7, count: 2048), sourceApp: nil)
        #expect(image?.kind == "image" && image?.preview.hasPrefix("Image") == true)
        #expect(try store.record(text: "   \n ", imageData: nil, sourceApp: nil) == nil)
    }

    @Test func oversizeItemsAreRejectedAndHistoryIsCapped() throws {
        let store = ClipboardStore(context: try makeContext())
        let limits = ClipboardLimits(maxItems: 3, maxTotalBytes: 1_000_000, maxItemBytes: 100)
        #expect(try store.record(text: String(repeating: "a", count: 101), imageData: nil, sourceApp: nil, limits: limits) == nil)
        for i in 0..<6 {
            _ = try store.record(text: "item \(i)", imageData: nil, sourceApp: nil, limits: limits, now: Date(timeIntervalSince1970: Double(i)))
        }
        let kept = try store.context.fetch(FetchDescriptor<ClipboardEntry>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
        #expect(kept.map(\.preview) == ["item 5", "item 4", "item 3"])
    }

    @Test func pinnedItemsSurvivePruningAndClearAll() throws {
        let store = ClipboardStore(context: try makeContext())
        let limits = ClipboardLimits(maxItems: 1)
        let pinned = try #require(try store.record(text: "keep me", imageData: nil, sourceApp: nil, limits: limits, now: Date(timeIntervalSince1970: 1)))
        try store.togglePin(pinned)
        for i in 2..<5 { _ = try store.record(text: "n\(i)", imageData: nil, sourceApp: nil, limits: limits, now: Date(timeIntervalSince1970: Double(i))) }
        #expect(try store.context.fetch(FetchDescriptor<ClipboardEntry>()).count == 2)
        try store.deleteAll(keepPinned: true)
        #expect(try store.context.fetch(FetchDescriptor<ClipboardEntry>()).map(\.preview) == ["keep me"])
        try store.deleteAll(keepPinned: false)
        #expect(try store.context.fetch(FetchDescriptor<ClipboardEntry>()).isEmpty)
    }

    @Test func modelsAreCloudKitReady() {
        // CloudKit needs every attribute defaulted or optional, so a bare init must work.
        _ = ClipboardEntry(); _ = Note(); _ = Snippet()
    }

    @Test func storePersistsToDisk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("t.store")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let context = ModelContext(try FluenceStore.makeContainer(url: url))
            context.insert(Snippet(name: "Sig", keyword: "sig", text: "Best,\nMe"))
            try context.save()
        }
        let again = ModelContext(try FluenceStore.makeContainer(url: url))
        #expect(try again.fetch(FetchDescriptor<Snippet>()).first?.keyword == "sig")
    }

    @Test func contentKinds() {
        #expect(ContentKind.detect("https://apple.com/mac") == .link)
        #expect(ContentKind.detect("hello@example.com") == .email)
        #expect(ContentKind.detect("#FF8800") == .color)
        #expect(ContentKind.detect("rgb(1, 2, 3)") == .color)
        #expect(ContentKind.detect("1,234.5") == .number)
        #expect(ContentKind.detect("~/Documents/a.txt") == .path)
        #expect(ContentKind.detect("func main() {\n  let x = 1;\n  return x\n}") == .code)
        #expect(ContentKind.detect("just some words here") == .text)
        #expect(ContentKind.detect("ff8800") == .text)   // a bare hex string is not assumed to be a color
    }

    @Test func textStats() {
        let stats = TextStats("Hello there\nworld")
        #expect(stats.characters == 17 && stats.words == 3 && stats.lines == 2 && stats.bytes == 17)
        #expect(stats.summary == "17 characters · 3 words · 2 lines")
        #expect(TextStats("a").summary == "1 character · 1 word · 1 line")
        #expect(TextStats("").lines == 0)
        #expect(TextStats(String(repeating: "word ", count: 440)).readingMinutes == 2)
        #expect(TextStats("héllo 🚀").bytes == 11)
    }

    @Test func secretsAreSpottedButOrdinaryTextIsNot() {
        for secret in ["sk-abcdefghijklmnopqrstuvwxyz123456", "ghp_abcdefghijklmnopqrstuvwxyz0123456789", "AKIAIOSFODNN7EXAMPLE",
                       "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dBjftJeZ4CVPmB92K27uhbUJU1p1r_wW1gFWFOEjXk",
                       "4111 1111 1111 1111", "4111-1111-1111-1111", "-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----"] {
            #expect(SecretDetector.looksSensitive(secret), "\(secret.prefix(20))")
        }
        for fine in ["hello world", "4111 1111 1111 1112", "1234567890", "ghp_short", "my sk-1 note", "https://example.com/sk-abcdefghijklmnopqrstuvwxyz123456", "2026-10-09"] {
            #expect(!SecretDetector.looksSensitive(fine), "\(fine)")
        }
    }

    @Test func clipboardSkipsSecretsCountsRepeatsAndExpires() throws {
        let store = ClipboardStore(context: try makeContext())
        #expect(try store.record(text: "sk-abcdefghijklmnopqrstuvwxyz123456", imageData: nil, sourceApp: nil) == nil)
        #expect(try store.record(text: "sk-abcdefghijklmnopqrstuvwxyz123456", imageData: nil, sourceApp: nil, limits: ClipboardLimits(skipSecrets: false)) != nil)

        let first = Date(timeIntervalSinceNow: -3600), second = Date()
        let a = try #require(try store.record(text: "again", imageData: nil, sourceApp: nil, now: first))
        _ = try store.record(text: "again", imageData: nil, sourceApp: "com.apple.Safari", now: second)
        #expect(a.copyCount == 2 && a.firstCopiedAt == first && a.sourceApp == "com.apple.Safari")

        let old = try #require(try store.record(text: "ancient", imageData: nil, sourceApp: nil, now: Date(timeIntervalSinceNow: -40 * 86_400)))
        let pinned = try #require(try store.record(text: "old but pinned", imageData: nil, sourceApp: nil, now: Date(timeIntervalSinceNow: -40 * 86_400)))
        try store.togglePin(pinned)
        try store.prune(limits: ClipboardLimits(maxAgeDays: 30))
        let remaining = try store.context.fetch(FetchDescriptor<ClipboardEntry>()).map(\.preview)
        #expect(!remaining.contains(old.preview))
        #expect(remaining.contains("old but pinned") && remaining.contains("again"))
    }

    @Test func chatsKeepMessagesAndTitleFromFirstQuestion() throws {
        let context = try makeContext()
        let chat = ChatConversation(providerID: "ollama", model: "llama3")
        context.insert(chat)
        chat.adoptTitle(from: "How do I reverse a list in Swift?\nWith an example please")
        #expect(chat.title == "How do I reverse a list in Swift?")
        chat.adoptTitle(from: "A later message")
        #expect(chat.title == "How do I reverse a list in Swift?")
        context.insert(ChatMessage(conversationID: chat.id, role: "user", content: "hi"))
        context.insert(ChatMessage(conversationID: chat.id, role: "assistant", content: "hello", model: "llama3"))
        context.insert(ChatMessage(conversationID: UUID(), role: "user", content: "other chat"))
        try context.save()
        let id = chat.id
        let mine = try context.fetch(FetchDescriptor<ChatMessage>(predicate: #Predicate { $0.conversationID == id }, sortBy: [SortDescriptor(\.createdAt)]))
        #expect(mine.map(\.content) == ["hi", "hello"])
    }

    @Test func renamedChatsKeepTheirTitle() {
        let chat = ChatConversation()
        chat.title = "Trip ideas"
        chat.hasCustomTitle = true
        chat.adoptTitle(from: "something else")
        #expect(chat.title == "Trip ideas")
    }
}
