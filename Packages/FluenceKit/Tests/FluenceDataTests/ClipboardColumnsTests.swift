import Foundation
import SwiftData
import Testing
@testable import FluenceData

@MainActor
@Suite struct ClipboardColumnsTests {
    private func hex(_ text: String) -> String? { ColorParser.parse(text)?.storageHex }

    @Test func colorParsingAcrossFormats() {
        #expect(hex("#FF6347") == "#FF6347")
        #expect(hex("#f63") == "#FF6633")
        #expect(hex("#FF634780") == "#FF634780")
        #expect(hex("0xFF6347") == "#FF6347")
        #expect(hex("0x80FF6347") == "#FF634780")
        #expect(hex("rgb(255, 99, 71)") == "#FF6347")
        #expect(hex("rgb(255 99 71)") == "#FF6347")
        #expect(hex("rgba(255, 99, 71, 0.5)") == "#FF634780")
        #expect(hex("rgb(255 99 71 / 50%)") == "#FF634780")
        #expect(hex("rgb(100%, 0%, 0%)") == "#FF0000")
        #expect(hex("hsl(9, 100%, 64%)") == "#FF6347")
        #expect(hex("hsla(120, 100%, 25%, 1)") == "#008000")
        #expect(hex("hwb(120 0% 50%)") == "#008000")
        #expect(hex("hsb(120, 100%, 50%)") == "#008000")
        #expect(hex("lab(54.29% 80.8 69.89)") == "#FF0000")
        #expect(hex("lch(54.29% 106.84 40.86)") == "#FF0000")
        #expect(hex("oklab(62.8% 0.2249 0.1258)") == "#FF0000")
        #expect(hex("oklch(62.8% 0.2577 29.23)") == "#FF0000")
        #expect(hex("cmyk(0%, 100%, 100%, 0%)") == "#FF0000")
        #expect(hex("color(display-p3 1 0 0)") == "#FF0000")
        #expect(hex("color(srgb 0 0.5 0)") == "#008000")
        #expect(hex("UIColor(red: 1, green: 0, blue: 0, alpha: 1)") == "#FF0000")
        #expect(hex("UIColor(red: 255/255, green: 99/255, blue: 71/255, alpha: 1.0)") == "#FF6347")
        #expect(hex("UIColor(hue: 0.3333, saturation: 1, brightness: 0.5, alpha: 1)") == "#008000")
        #expect(hex("UIColor(white: 0.5, alpha: 1)") == "#808080")
        #expect(hex("NSColor(calibratedRed: 0, green: 1, blue: 0, alpha: 1)") == "#00FF00")
        #expect(hex("NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1.0)") == "#0000FF")
        #expect(hex("Color(red: 1, green: 0, blue: 0)") == "#FF0000")
        #expect(hex("Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1)") == "#00FF00")
        #expect(hex("#colorLiteral(red: 1, green: 0, blue: 0, alpha: 1)") == "#FF0000")
        #expect(hex("Color.parseColor(\"#FF0000\")") == "#FF0000")
        #expect(hex("Color(0xFFFF0000)") == "#FF0000")
        #expect(hex("new Color(255, 0, 0)") == "#FF0000")
        #expect(hex("Color.fromARGB(255, 255, 0, 0)") == "#FF0000")
        #expect(hex("--brand: #3366ff;") == "#3366FF")
    }

    @Test func notColors() {
        for text in ["hello", "ff8800", "12345", "#12", "rgb(1, 2)", "the color #fff is white", "cmyk of 4", "Color(red: x, green: 0, blue: 0)"] {
            #expect(ColorParser.parse(text) == nil, "\(text)")
        }
    }

    @Test func colorFormatsRoundTrip() throws {
        let color = try #require(ColorParser.parse("#3A7BD5"))
        #expect(ColorFormat.allCases.count >= 24)
        for format in ColorFormat.allCases {
            let text = format.string(for: color)
            let parsed = ColorParser.parse(text)
            #expect(parsed != nil, "\(format.title): \(text)")
            guard let back = parsed else { continue }
            #expect(abs(back.r - color.r) < 0.012 && abs(back.g - color.g) < 0.012 && abs(back.b - color.b) < 0.012, "\(format.title): \(text)")
        }
        #expect(ColorFormat.rgb.string(for: color) == "rgb(58, 123, 213)")
        #expect(ColorFormat.hex.string(for: color) == "#3A7BD5")
        #expect(ColorFormat.hexShort.string(for: ColorValue(red255: 255, green: 255, blue: 255)) == "#FFF")
        #expect(ColorFormat.oklch.string(for: ColorValue(red255: 255, green: 0, blue: 0)).hasPrefix("oklch(62.8"))
    }

    @Test func linkCleaning() {
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x&id=7&fbclid=abc").link == "https://example.com/a?id=7")
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x&gclid=1").link == "https://example.com/a")
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x#top").link == "https://example.com/a#top")
        #expect(LinkCleaner.clean("https://example.com/a?q=swift").removed == 0)
        #expect(LinkCleaner.clean("https://youtu.be/abc?si=zzz&t=30").link == "https://youtu.be/abc?t=30")
        #expect(LinkCleaner.clean("https://example.com/a?si=zzz").link == "https://example.com/a?si=zzz")
        #expect(LinkCleaner.cleanText("https://a.com/?utm_medium=x\nhttps://b.com/?ok=1").text == "https://a.com/\nhttps://b.com/?ok=1")
        #expect(!LinkCleaner.isLinkText("see https://a.com for more"))
    }

    @Test func privacyRules() {
        #expect(ClipboardPrivacy.blocks(text: "https://www.pornhub.com/view?x=1", sourceURL: nil, blockAdult: true, excluded: []))
        #expect(!ClipboardPrivacy.blocks(text: "https://www.pornhub.com/view?x=1", sourceURL: nil, blockAdult: false, excluded: []))
        #expect(ClipboardPrivacy.blocks(text: "look https://my.bank.com/accounts/1 ok", sourceURL: nil, blockAdult: true, excluded: ["bank.com"]))
        #expect(!ClipboardPrivacy.blocks(text: "https://notbank.com/", sourceURL: nil, blockAdult: true, excluded: ["bank.com"]))
        #expect(ClipboardPrivacy.blocks(text: "anything", sourceURL: "https://secret.example.com/page", blockAdult: true, excluded: ["*.example.com"]))
        #expect(ClipboardPrivacy.blocks(text: "https://site.com/account/x", sourceURL: nil, blockAdult: true, excluded: ["site.com/account"]))
        #expect(!ClipboardPrivacy.blocks(text: "https://site.com/blog", sourceURL: nil, blockAdult: true, excluded: ["site.com/account"]))
    }

    @Test func codeDetection() {
        #expect(CodeDetector.language(of: "func greet(name: String) -> String {\n    let message = \"Hi \\(name)\"\n    return message\n}") == "swift")
        #expect(CodeDetector.language(of: "def total(items):\n    return sum(i.price for i in items)\n\nprint(total([]))") == "python")
        #expect(CodeDetector.language(of: "const add = (a, b) => a + b;\nconsole.log(add(1, 2));") == "javascript")
        #expect(CodeDetector.language(of: "{\"name\": \"fluence\", \"tags\": [1, 2]}") == "json")
        #expect(CodeDetector.language(of: "<div class=\"box\"><p>Hello</p></div>") == "html")
        #expect(CodeDetector.language(of: "SELECT id, name FROM users WHERE active = 1 ORDER BY name") == "sql")
        #expect(CodeDetector.language(of: "git commit -m \"fix\" && git push --force-with-lease") == "shell")
        #expect(CodeDetector.language(of: ".box {\n  color: red;\n  margin: 0 auto;\n}") == "css")
        #expect(CodeDetector.language(of: "Dear team,\nThanks for the update. The meeting is moved to Thursday.\nSee you then!") == nil)
        #expect(CodeDetector.language(of: "just a few words") == nil)
        #expect(CodeDetector.language(of: "Meeting notes: let me know what you think, I will var-iate on it.") == nil)
    }

    @Test func recordSortsIntoColumns() throws {
        let store = ClipboardStore(context: try ModelContext(FluenceStore.makeContainer(inMemory: true)))
        func category(_ text: String) throws -> String? { try store.record(text: text, imageData: nil, sourceApp: nil)?.category }
        #expect(try category("hello world") == "text")
        #expect(try category("#3366FF") == "color")
        #expect(try category("https://example.com/page") == "link")
        #expect(try category("def f(x):\n    return x + 1\n\nprint(f(2))") == "code")
        let image = try store.record(text: nil, imageData: Data(repeating: 1, count: 100), sourceApp: nil)
        #expect(image?.category == "media")

        let cleaned = try #require(try store.record(text: "https://example.com/p?utm_campaign=a&fbclid=b&id=1", imageData: nil, sourceApp: nil))
        #expect(cleaned.text == "https://example.com/p?id=1")
        #expect(cleaned.cleanedParams == 2)
        let kept = try #require(try store.record(text: "https://keep.com/p?utm_campaign=a", imageData: nil, sourceApp: nil, limits: ClipboardLimits(cleanLinks: false)))
        #expect(kept.text == "https://keep.com/p?utm_campaign=a")
    }

    @Test func filesAndFolders() throws {
        let store = ClipboardStore(context: try ModelContext(FluenceStore.makeContainer(inMemory: true)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let one = try #require(try store.record(text: nil, imageData: nil, filePaths: ["/tmp/report.pdf"], sourceApp: nil))
        #expect(one.category == "file" && one.filePaths == ["/tmp/report.pdf"] && one.preview == "report.pdf")
        let many = try #require(try store.record(text: nil, imageData: nil, filePaths: ["/tmp/a.txt", "/tmp/b.txt", "/tmp/c.txt", "/tmp/d.txt"], sourceApp: nil))
        #expect(many.category == "file" && many.filePaths.count == 4 && many.preview == "a.txt, b.txt and 2 more")
        let dir = try #require(try store.record(text: nil, imageData: nil, filePaths: [folder.path], sourceApp: nil))
        #expect(dir.category == "file" && dir.mediaKind == "folder")
        let media = try #require(try store.record(text: nil, imageData: nil, filePaths: ["/tmp/clip.mov", "/tmp/photo.HEIC"], sourceApp: nil))
        #expect(media.category == "media")
        let song = try #require(try store.record(text: nil, imageData: nil, filePaths: ["/tmp/song.mp3"], sourceApp: nil))
        #expect(song.category == "media" && song.mediaKind == "audio")
        let mixed = try #require(try store.record(text: nil, imageData: nil, filePaths: ["/tmp/photo.png", "/tmp/notes.txt"], sourceApp: nil))
        #expect(mixed.category == "file")
    }

    @Test func privacyKeepsItemsOut() throws {
        let store = ClipboardStore(context: try ModelContext(FluenceStore.makeContainer(inMemory: true)))
        let limits = ClipboardLimits(excludedSites: ["private.example.org"])
        #expect(try store.record(text: "https://private.example.org/x", imageData: nil, sourceApp: nil, limits: limits) == nil)
        #expect(try store.record(text: "https://www.xvideos.com/video1", imageData: nil, sourceApp: nil, limits: limits) == nil)
        #expect(try store.record(text: "ok", imageData: nil, sourceApp: nil, sourceURL: "https://private.example.org/", limits: limits) == nil)
        #expect(try store.record(text: "https://fine.example.org/x", imageData: nil, sourceApp: nil, limits: limits) != nil)
        #expect(try store.context.fetchCount(FetchDescriptor<ClipboardEntry>()) == 1)
    }

    @Test func legacyHistoryMigrates() throws {
        let context = try ModelContext(FluenceStore.makeContainer(inMemory: true))
        for text in ["plain words", "#FF8800", "https://a.com", "func a() {\n  let x = 1;\n  return x\n}"] {
            let entry = ClipboardEntry(); entry.text = text; entry.contentHash = text; context.insert(entry)
        }
        let image = ClipboardEntry(); image.kind = "image"; image.contentHash = "img"; context.insert(image)
        try context.save()
        let store = ClipboardStore(context: context)
        #expect(try store.migrateCategories(batch: 3) == 3)
        #expect(try store.migrateCategories(batch: 3) == 2)
        #expect(try store.migrateCategories() == 0)
        let all = try context.fetch(FetchDescriptor<ClipboardEntry>())
        #expect(Set(all.map(\.category)) == ["text", "color", "link", "code", "media"])
        #expect(all.first { $0.text == "#FF8800" }?.colorHex == "#FF8800")
    }
}
