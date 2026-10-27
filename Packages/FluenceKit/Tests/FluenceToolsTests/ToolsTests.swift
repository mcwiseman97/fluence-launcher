import AppKit
import Foundation
import Testing
import FluenceXPC
@testable import FluenceTools

@Suite(.serialized)
struct InlineMathTests {
    @Test func liveRatesOverlayTheOfflineTable() {
        Currency.setLive(["usd": 1, "zzz": 0.5], date: "2026-10-12")
        defer { Currency.setLive([:], date: "") }
        #expect(Currency.isLive)
        #expect(Currency.convert(10, from: "usd", to: "zzz") == 5)
        // A code the live table lacks still uses the offline one.
        #expect(Currency.rate("gbp") == 0.78)
        #expect(Currency.sourceCaption.contains("Live"))
    }

    private func calc(_ s: String) -> String? { InlineMath.evaluate(s)?.copyText }

    @Test func arithmetic() {
        #expect(calc("2+2") == "4")
        #expect(calc("7/2") == "3.5")
        #expect(calc("(1+2)*3") == "9")
        #expect(calc("2^10") == "1024")
        #expect(calc("1,000 * 3") == "3000")
        #expect(calc("3 x 4") == "12")
        #expect(calc("0.1+0.2") == "0.3")
        #expect(calc("10 % 3") == "1")
        #expect(calc("2++3") == "5")   // a harmless unary plus; NSExpression crashed on this
        #expect(calc("-2*-3") == "6")
    }

    @Test func leavesOrdinaryTextAlone() {
        // None of these may crash (NSExpression would) or produce an answer.
        for text in ["safari", "42", "2+", "(2+3", "1 2", "x", "3.14", "a+b", "", "  ", "-", "-5", "5 apples", "1/0 / 0 /", "((", "1..2", "%", "10 % 0", "()"] {
            #expect(calc(text) == nil, "\(text)")
        }
        #expect(calc("1/0") == nil)   // infinity is not an answer
    }

    @Test func percentages() {
        #expect(calc("20% of 150") == "30")
        #expect(calc("7.5% of 200") == "15")
    }

    @Test func unitConversions() {
        #expect(InlineMath.evaluate("5 km to mi")?.display == "5 km = 3.106856 mi")
        #expect(calc("5 km to mi") == "3.106855961")
        #expect(calc("72 f to c") == "22.22222222")
        #expect(calc("100 c in f") == "212")
        #expect(calc("1 gb to mb") == "1000")
        #expect(calc("2 h to min") == "120")
        #expect(calc("10 lb to kg") == "4.5359237")
        #expect(calc("5 km to kg") == nil)   // different kinds
    }

    @Test func currencyIsLabelledAsOffline() throws {
        let result = try #require(InlineMath.evaluate("100 usd to eur"))
        #expect(result.copyText == "92.00")
        #expect(result.display == "100 USD = 92.00 EUR")
        #expect(result.caption.contains("Offline"))
        #expect(InlineMath.evaluate("5 xyz to usd") == nil)
    }
}

@Suite(.serialized)
struct LauncherMathTests {
    private func calc(_ s: String, ans: Double? = nil) -> String? { InlineMath.evaluate(s, ans: ans)?.copyText }
    private func rows(_ s: String) -> [String] { InlineMath.evaluateAll(s).map(\.copyText) }

    @Test func percentages() {
        #expect(calc("243 - 24%") == "184.68")
        #expect(calc("243 + 10%") == "267.3")
        #expect(calc("200 * 50%") == "100")
        #expect(calc("20 percent of 150") == "30")
        #expect(calc("what is 20% of 150") == "30")
        #expect(calc("15% off 80") == "68")
        #expect(rows("15% off 80") == ["68", "12"])
        #expect(calc("add 10% to 50") == "55")
        #expect(calc("subtract 10% from 50") == "45")
        #expect(calc("increase 50 by 10%") == "55")
        #expect(calc("25 is what % of 200") == "12.5%")
        #expect(calc("what percent is 3 of 4") == "75%")
        #expect(calc("3 out of 4") == "75%")
        #expect(calc("20 is 25% of what") == "80")
        #expect(calc("percent change from 50 to 75") == "50%")
        #expect(InlineMath.evaluate("percent change from 80 to 60")?.display == "= -25%")
        #expect(calc("percent difference between 50 and 150") == "100%")
        #expect(calc("0.375 as a percent") == "37.5%")
        #expect(calc("10 % 3") == "1")
        #expect(calc("17 mod 5") == "2")
    }

    @Test func functionsAndConstants() {
        #expect(calc("sqrt(16)") == "4")
        #expect(calc("sqrt 16 + 1") == "5")
        #expect(calc("square root of 144") == "12")
        #expect(calc("cube root of 27") == "3")
        #expect(calc("3rd root of 8") == "2")
        #expect(calc("2**10") == "1024")
        #expect(calc("2 to the power of 8") == "256")
        #expect(calc("5 squared") == "25")
        #expect(calc("5!") == "120")
        #expect(calc("10 factorial") == "3628800")
        #expect(calc("10 choose 3") == "120")
        #expect(calc("log(1000)") == "3")
        #expect(calc("log base 2 of 8") == "3")
        #expect(calc("ln(e)") == "1")
        #expect(calc("sin(30 deg)") == "0.5")
        #expect(calc("cos(180°)") == "-1")
        #expect(calc("2pi") == "6.283185307")
        #expect(calc("pi") == "3.141592654")
        #expect(calc("2(3+4)") == "14")
        #expect(calc("abs(-5) + max(1, 9, 3)") == "14")
        #expect(calc("round(3.14159, 2)") == "3.14")
        #expect(calc("gcd(12, 18)") == "6")
        #expect(calc("1.5e3 * 2") == "3000")
        #expect(calc("2k * 3") == "6000")
        #expect(calc("half of 90") == "45")
        #expect(calc("7 divided by 2") == "3.5")
        #expect(calc("ans * 2", ans: 21) == "42")
        #expect(calc("2^3^2") == "512")
        #expect(calc("-2^2") == "-4")
        #expect(calc("1/3 + 1/4 =") == "0.5833333333")
    }

    @Test func radixLiteralsAndBases() {
        #expect(calc("0xff + 1") == "256")
        #expect(calc("0b101 * 2") == "10")
        #expect(rows("0xff + 1").count == 4)
        #expect(calc("255 to hex") == "0xFF")
        #expect(calc("255 in binary") == "0b11111111")
        #expect(calc("0xff to decimal") == "255")
        #expect(calc("ff hex to dec") == "255")
        #expect(calc("1010 binary to decimal") == "10")
        #expect(calc("hex 4095") == "0xFFF")
        #expect(calc("255 in base 7") == "513")
        #expect(calc("2^8 - 1 to hex") == "0xFF")
    }

    @Test func tipsAndSplits() {
        #expect(rows("tip 20% on 85.50") == ["102.6", "17.1"])
        #expect(calc("tip 18% on 120 split 4") == "35.4")
        #expect(calc("split 100 3 ways") == "33.34")
        #expect(rows("tip 85") == ["15.3", "12.75", "17"])
        #expect(calc("20% tip on 60") == "72")
    }

    @Test func notationRoundingAndLists() {
        #expect(calc("12345 to scientific") == "1.2345e4")
        #expect(rows("12345 to scientific") == ["1.2345e4", "12.345e3"])
        #expect(calc("0.00012 in sci") == "1.2e-4")
        #expect(calc("1.5e6 to decimal") == "1500000")
        #expect(calc("round 3.14159 to 2 decimals") == "3.14")
        #expect(calc("round 1234 to nearest 100") == "1200")
        #expect(calc("round up 4.2") == "5")
        #expect(calc("sum 1 2 3 4") == "10")
        #expect(calc("average of 4, 8, 15, 16") == "10.75")
        #expect(calc("median 5 1 9") == "5")
        #expect(calc("max 3, 9, 2") == "9")
        #expect(calc("sum 1,000 2,500") == "3500")
        #expect(calc("avg 100,200,300") == "200")
        #expect(rows("stats 2 4 6").first == "12")
        #expect(calc("0.75 as a fraction") == "3/4")
        #expect(calc("1.25 as fraction") == "5/4")
    }

    @Test func staysQuietOnOrdinarySearches() {
        for text in ["7-zip", "1password", "pi-hole", "e", "ans", "sin", "log", "hex editor", "round", "3d", "x-code", "50%", "tip", "sum", "2fa",
                     "0xzz", "0b2", "photoshop 2024", "word of the day", "what is love", "sqrt", "()", "5!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"] {
            #expect(InlineMath.evaluate(text) == nil, "\(text)")
        }
        #expect(calc("999999999999^999999") == nil)       // overflow is not an answer
        #expect(calc("171!") == nil)
        #expect(calc("5 / 0") == nil)
        #expect(calc(String(repeating: "(", count: 5000) + "1" + String(repeating: ")", count: 5000)) == nil)   // depth and length are capped
    }
}

@Suite(.serialized)
struct ConversionTests {
    // Wed 21 Oct 2026, 21:00 UTC: New York is on daylight time (EDT, UTC-4), Tokyo is UTC+9, London is on GMT.
    let now = Date(timeIntervalSince1970: 1_792_616_400)
    let ny = TimeZone(identifier: "America/New_York")!

    private func all(_ s: String, zone: TimeZone? = nil) -> [InlineResult] { InlineMath.evaluateAll(s, now: now, timeZone: zone ?? ny) }

    @Test func unitPhrasing() {
        #expect(InlineMath.evaluate("12 stone in kg")?.copyText == "76.20351816")
        #expect(InlineMath.evaluate("12 stone in kg")?.display.hasPrefix("12 st = 76.20352") == true)
        #expect(InlineMath.evaluate("5 miles to km")?.copyText == "8.04672")
        #expect(InlineMath.evaluate("2 cups in ml")?.copyText == "473.176473")
        #expect(InlineMath.evaluate("1 furlong in m")?.copyText == "201.168")
        #expect(InlineMath.evaluate("convert 10 pounds to kg")?.copyText == "4.5359237")
        #expect(InlineMath.evaluate("how many feet in 2 miles")?.copyText == "10560")
        #expect(InlineMath.evaluate("1/2 cup in tbsp")?.copyText == "8")
        #expect(InlineMath.evaluate("1 acre in sq ft")?.copyText == "43560")
        #expect(InlineMath.evaluate("60 mph in km/h")?.copyText == "96.56064")
        #expect(InlineMath.evaluate("30 mpg to l/100km")?.display.contains("7.84") == true)
        #expect(InlineMath.evaluate("12 in in cm")?.copyText == "30.48")
        #expect(InlineMath.evaluate("1 kwh in kj")?.copyText == "3600")
        #expect(InlineMath.evaluate("5 km in kg") == nil)
        #expect(InlineMath.evaluate("5 apples in the box") == nil)
    }

    @Test func multipleUnitTargets() {
        let rows = all("1 mile in km, m and ft")
        #expect(rows.map(\.copyText) == ["1.609344", "1609.344", "5280"])
        #expect(all("1 mile in km, bogus").isEmpty)
    }

    @Test func currencyWithRates() throws {
        Currency.setLive(["usd": 1, "eur": 0.5, "gbp": 0.25, "jpy": 100], date: "2026-10-21", updated: now.addingTimeInterval(-300))
        defer { Currency.setLive([:], date: "") }
        let r = try #require(InlineMath.evaluate("200 eur in usd"))
        #expect(r.display == "200 EUR = 400.00 USD")
        #expect(r.copyText == "400.00")
        #expect(r.caption.contains("1 EUR = 2 USD"))
        #expect(r.caption.contains("Live rates"))
        #expect(InlineMath.evaluate("$100 to eur")?.copyText == "50.00")
        #expect(InlineMath.evaluate("€10 in yen")?.copyText == "2000")
        #expect(InlineMath.evaluate("2k usd in jpy")?.copyText == "200000")
        #expect(InlineMath.evaluate("100 pounds in usd")?.copyText == "400.00")   // sterling next to a currency
        #expect(InlineMath.evaluate("100 usd in pounds")?.copyText == "25.00")
        #expect(InlineMath.evaluate("100 pounds in kg")?.copyText == "45.359237")  // a weight otherwise
        #expect(all("100 usd in eur, gbp, jpy").map(\.copyText) == ["50.00", "25.00", "10000"])
        #expect(InlineMath.evaluate("5 xyz in usd") == nil)
    }

    @Test func captionShowsAgeAndCacheState() {
        Currency.setLive(["usd": 1, "eur": 0.9], date: "2026-10-21", updated: now.addingTimeInterval(-7200))
        defer { Currency.setLive([:], date: ""); Currency.setRefreshFailed(false) }
        #expect(Currency.sourceCaption(now: now) == "Live rates · updated 2 h ago")
        Currency.setRefreshFailed(true)
        #expect(Currency.sourceCaption(now: now).hasPrefix("Cached rates"))
    }

    @Test func timeZonesAndDaylightSaving() throws {
        let r = try #require(all("3pm EST in Tokyo").first)
        // 3 PM Eastern is 15:00 EDT on 21 Oct (UTC-4) = 19:00 UTC = 04:00 next day in Tokyo.
        #expect(r.display.contains("EDT"))
        #expect(r.display.contains("JST"))
        #expect(r.display.contains("4:00") || r.display.contains("04:00"))
        #expect(r.display.contains("next day"))
        #expect(r.caption.contains("13 h ahead"))
        // The same wall time in January is standard time (UTC-5).
        let winter = Date(timeIntervalSince1970: 1_799_000_000)   // 2027-01-03
        let w = try #require(InlineMath.evaluateAll("3pm est in utc", now: winter, timeZone: ny).first)
        #expect(w.display.contains("EST"))
        #expect(w.display.contains("8:00") || w.display.contains("20:00"))
    }

    @Test func timeZoneForms() {
        #expect(all("now in tokyo").count == 1)
        // London is still on British Summer Time on 21 Oct (it ends on the 25th): 21:00 UTC is 10 pm there.
        #expect(all("time in london").first?.display.contains("BST") == true)
        #expect(all("time in london").first?.display.contains("10:00") == true || all("time in london").first?.display.contains("22:00") == true)
        #expect(all("tokyo time").count == 1)
        #expect(all("9:30 london to new york").first?.display.contains("BST") == true)
        #expect(all("noon utc in los angeles, tokyo and sydney").count == 3)
        #expect(all("tomorrow 9am pst in cet").count == 1)
        #expect(all("15:00 utc+5:30 in utc-8").count == 1)
        #expect(all("friday 5pm in tokyo").count == 1)
        #expect(all("3pm in atlantis").isEmpty)
        #expect(all("3pm").isEmpty)
        #expect(all("5pm friday").isEmpty)
        #expect(all("25:00 utc in tokyo").isEmpty)
        #expect(all("13pm utc in tokyo").isEmpty)
    }

    @Test func dayRolloverAndMissingTimes() throws {
        let back = try #require(all("1am tokyo in new york").first)
        #expect(back.display.contains("previous day"))
        // 2:30 AM on 8 Mar 2026 does not exist in New York (clocks jump from 2 to 3).
        let gap = Date(timeIntervalSince1970: 1_772_841_600)   // 2026-03-07 00:00 UTC
        let r = try #require(InlineMath.evaluateAll("sunday 2:30am in tokyo", now: gap, timeZone: ny).first)
        #expect(r.caption.contains("doesn't exist"))
    }

    @Test func copyTextIsPlain() throws {
        let r = try #require(all("3pm est in tokyo").first)
        #expect(!r.copyText.contains("\u{202F}"))
        #expect(r.copyText.contains("JST"))
    }
}

struct DevUtilsTests {
    @Test func hashes() {
        #expect(DevUtils.hash("hello", .md5) == "5d41402abc4b2a76b9719d911017c592")
        #expect(DevUtils.hash("hello", .sha1) == "aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d")
        #expect(DevUtils.hash("hello", .sha256) == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(DevUtils.hash("hello", .sha512).count == 128)
    }

    @Test func base64AndUrl() {
        #expect(DevUtils.base64Encode("hi there") == "aGkgdGhlcmU=")
        #expect(DevUtils.base64Decode("aGkgdGhlcmU=") == "hi there")
        #expect(DevUtils.base64Decode("aGkgdGhlcmU") == "hi there")   // missing padding
        #expect(DevUtils.base64Decode("!!!") == nil)
        #expect(DevUtils.urlEncode("a b&c=d") == "a%20b%26c%3Dd")
        #expect(DevUtils.urlDecode("a%20b") == "a b")
    }

    @Test func json() {
        #expect(DevUtils.jsonMinify("{ \"b\": 1, \"a\": [1, 2] }") == "{\"a\":[1,2],\"b\":1}")
        #expect(DevUtils.jsonFormat("{\"a\":1}")?.contains("\n") == true)
        #expect(DevUtils.jsonFormat("{nope") == nil)
    }

    @Test func timestampsAndLorem() {
        #expect(DevUtils.timestamp("0") == "1970-01-01T00:00:00Z")
        #expect(DevUtils.timestamp("1970-01-01T00:01:00Z") == "60")
        #expect(DevUtils.timestamp("not a date") == nil)
        #expect(DevUtils.lorem(words: 5) == "Lorem ipsum dolor sit amet.")
        #expect(UUID(uuidString: DevUtils.uuid()) != nil)
    }

    @Test func textTransforms() {
        #expect(TextTransform.camelCase.apply("hello big_world-foo") == "helloBigWorldFoo")
        #expect(TextTransform.snakeCase.apply("HelloWorld again") == "hello_world_again")
        #expect(TextTransform.kebabCase.apply("Hello World") == "hello-world")
        #expect(TextTransform.titleCase.apply("the quick fox") == "The Quick Fox")
        #expect(TextTransform.singleLine.apply("a\n  b \n\nc") == "a b c")
        #expect(TextTransform.sorted.apply("b\na\nc") == "a\nb\nc")
        #expect(TextTransform.unique.apply("a\nb\na") == "a\nb")
    }
}

struct MiscToolTests {
    @Test func colors() {
        #expect(ColorFormats.hex(r: 1, g: 0.5, b: 0) == "#FF8000")
        #expect(ColorFormats.rgb(r: 1, g: 0.5, b: 0) == "rgb(255, 128, 0)")
        #expect(ColorFormats.hsl(r: 1, g: 0, b: 0) == "hsl(0, 100%, 50%)")
        #expect(ColorFormats.hsl(r: 0, g: 0, b: 1) == "hsl(240, 100%, 50%)")
        #expect(ColorFormats.hsl(r: 0.5, g: 0.5, b: 0.5) == "hsl(0, 0%, 50%)")
        let c = ColorFormats.parseHex("#0f8")
        #expect(c?.r == 0 && c?.g == 1 && abs((c?.b ?? 0) - 136.0 / 255) < 0.001)
        #expect(ColorFormats.parseHex("zzz") == nil)
    }

    @Test func windowLayouts() {
        let area = CGRect(x: 0, y: 25, width: 1200, height: 800)
        #expect(WindowLayout.leftHalf.frame(in: area) == CGRect(x: 0, y: 25, width: 600, height: 800))
        #expect(WindowLayout.rightThird.frame(in: area) == CGRect(x: 800, y: 25, width: 400, height: 800))
        #expect(WindowLayout.bottomRight.frame(in: area) == CGRect(x: 600, y: 425, width: 600, height: 400))
        #expect(WindowLayout.maximize.frame(in: area) == area)
        #expect(WindowLayout.center.frame(in: area, current: CGSize(width: 400, height: 200)) == CGRect(x: 400, y: 325, width: 400, height: 200))
        #expect(WindowLayout.center.frame(in: area, current: CGSize(width: 5000, height: 5000)) == area)
        // Every layout stays inside the area.
        for layout in WindowLayout.allCases { #expect(area.contains(layout.frame(in: area))) }
    }

    @Test func durations() {
        #expect(DurationParser.seconds(from: "25") == 1500)
        #expect(DurationParser.seconds(from: "90s") == 90)
        #expect(DurationParser.seconds(from: "1h30m") == 5400)
        #expect(DurationParser.seconds(from: "1:30") == 90)
        #expect(DurationParser.seconds(from: "pomodoro") == 1500)
        #expect(DurationParser.seconds(from: "soon") == nil)
        #expect(DurationParser.seconds(from: "0") == nil)
        #expect(DurationParser.clock(65) == "01:05")
        #expect(DurationParser.clock(3725) == "1:02:05")
    }

    @Test func psParsing() {
        let rows = ProcessParser.parse("  1  0.0  1234 /sbin/launchd\n 4242 12.5 204800 /Applications/Foo Bar.app/Contents/MacOS/Foo Bar\nbad line\n")
        #expect(rows.count == 2)
        #expect(rows[1].pid == 4242 && rows[1].cpu == 12.5 && rows[1].name == "Foo Bar")
    }

    @Test func emojiCatalogIsBuiltFromUnicode() {
        #expect(EmojiCatalog.emoji.count > 700)
        #expect(EmojiCatalog.search("grinning face", in: EmojiCatalog.emoji).contains { $0.character == "😀" })
        #expect(EmojiCatalog.search("rocket", in: EmojiCatalog.emoji).first?.character == "🚀")
        #expect(EmojiCatalog.search("arrow", in: EmojiCatalog.symbols).count >= 4)
    }

    @Test func clipboardPolicyIgnoresSecrets() {
        #expect(ClipboardPolicy.shouldIgnore(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], sourceApp: nil))
        #expect(ClipboardPolicy.shouldIgnore(types: ["public.utf8-plain-text"], sourceApp: "com.1password.1password"))
        #expect(!ClipboardPolicy.shouldIgnore(types: ["public.utf8-plain-text"], sourceApp: "com.apple.Safari"))
    }

    @Test func clipboardReaderSeesFilesTextAndPictures() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("fluence-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }

        board.clearContents()
        #expect(ClipboardReader.read(board) == nil)

        // Finder puts the file URL and its name as text; the files win.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appendingPathComponent("a.txt"), b = folder.appendingPathComponent("b.png")
        try Data("x".utf8).write(to: a); try Data("y".utf8).write(to: b)
        board.clearContents()
        board.writeObjects([a as NSURL, b as NSURL])
        board.setString("a.txt", forType: .string)
        let files = try #require(ClipboardReader.read(board))
        #expect(files.filePaths.map { ($0 as NSString).lastPathComponent } == ["a.txt", "b.png"])
        #expect(files.text == nil)

        board.clearContents()
        board.setString("hello", forType: .string)
        board.setString("https://example.com/page", forType: NSPasteboard.PasteboardType("org.chromium.source-url"))
        let text = try #require(ClipboardReader.read(board))
        #expect(text.text == "hello" && text.filePaths.isEmpty && text.sourceURL == "https://example.com/page")

        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        board.clearContents()
        board.writeObjects([image])
        let picture = try #require(ClipboardReader.read(board))
        #expect(picture.imagePNG != nil && picture.text == nil)
    }
}

struct SnippetAndDevTests {
    @Test func snippetPlaceholders() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_760_000_000)   // 2025-10-09 08:53 UTC, a Thursday
        let out = SnippetTemplate.expand("Hi {clipboard}, on {weekday} {date} at {time}.{cursor}", now: date, clipboard: "Sam", calendar: calendar)
        #expect(out == "Hi Sam, on Thursday 2025-10-09 at 08:53.")
        #expect(SnippetTemplate.expand("{datetime}", now: date, calendar: calendar) == "2025-10-09 08:53")
        let twice = SnippetTemplate.expand("{uuid}/{uuid}")
        let parts = twice.split(separator: "/")
        #expect(parts.count == 2 && parts[0] == parts[1])
        #expect(SnippetTemplate.expand("no tokens") == "no tokens")
        #expect(SnippetTemplate.usesPlaceholders("a {date} b") && !SnippetTemplate.usesPlaceholders("plain"))
    }

    @Test func jwtDecoding() throws {
        // {"alg":"HS256","typ":"JWT"} . {"sub":"42","exp":1760000000}
        let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsImV4cCI6MTc2MDAwMDAwMH0.signature"
        let decoded = try #require(DevUtils.jwtDecode(token))
        #expect(decoded.header.contains("\"alg\" : \"HS256\""))
        #expect(decoded.payload.contains("\"sub\" : \"42\""))
        #expect(decoded.expires == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(DevUtils.jwtDecode("not.a.jwt") == nil)
        #expect(DevUtils.jwtDecode("a.b") == nil)
    }

    @Test func numberBases() throws {
        let rows = try #require(DevUtils.numberBases("0xFF"))
        #expect(rows.map(\.value) == ["255", "0xFF", "0b11111111", "0o377"])
        #expect(DevUtils.numberBases("255")?.first?.value == "255")
        #expect(DevUtils.numberBases("0b101")?[0].value == "5")
        #expect(DevUtils.numberBases("hello") == nil)
    }

    @Test func urlParts() throws {
        let rows = try #require(DevUtils.urlParts("https://example.com:8080/a/b?x=1&y=two#frag"))
        #expect(rows.map(\.label) == ["Scheme", "Host", "Port", "Path", "Query · x", "Query · y", "Fragment"])
        #expect(rows.first { $0.label == "Query · y" }?.value == "two")
        #expect(DevUtils.urlParts("just text") == nil)
    }

    @Test func almostMaximizeLeavesAMargin() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let frame = WindowLayout.almostMaximize.frame(in: area)
        #expect(frame == CGRect(x: 50, y: 40, width: 900, height: 720))
    }
}

struct SmartNoteTests {
    private func results(_ text: String) -> [String?] { SmartNote.analyze(text).map(\.result) }

    @Test func mathBlockAnswersEachLine() {
        let text = "math\n2+2\n(3+4)*2\n20% of 150\njust a comment\n5 km to mi"
        #expect(results(text) == [nil, "= 4", "= 14", "= 30", nil, "= 3.106856 mi"])
        #expect(SmartNote.analyze(text)[4].role == .normal)
    }

    @Test func mathVariablesAndAns() {
        let r = results("math\nprice = 12.5\nqty = 4\nprice * qty\nans + 10\ncost = ans * 2")
        #expect(r == [nil, "= 12.5", "= 4", "= 50", "= 60", "= 120"])
    }

    @Test func aggregatesShowOnTheHeaderLine() {
        #expect(results("sum\n10\n$4.50 coffee\n1,200 rent\n2*3")[0] == "= 1220.5")
        #expect(results("average\n2\n4\n9")[0] == "= 5")
        #expect(results("max\n3\n9\n4")[0] == "= 9")
        #expect(results("min\n3\n9\n4")[0] == "= 3")
        #expect(results("count\n3\nnotes\n9")[0] == "= 2")
        #expect(results("median\n1\n7\n3\n10")[0] == "= 5")
        #expect(results("sum\nonly words")[0] == nil)
    }

    @Test func aBlankLineEndsABlock() {
        let r = results("sum\n1\n2\n\n100\n200")
        #expect(r[0] == "= 3" && r[4] == nil && r[5] == nil)
        // A new header starts a new block.
        #expect(results("sum\n1\n2\naverage\n4\n8")[0] == "= 3" && results("sum\n1\n2\naverage\n4\n8")[3] == "= 6")
    }

    @Test func keywordsAreForgiving() {
        for word in ["math", "Math", "MATH:", "  math  ", "to do", "To-Do", "todo:", "checklist", "avg", "Total"] {
            #expect(SmartNote.keyword(of: word) != nil, "\(word)")
        }
        for word in ["mathematics", "to do list", "list of things", "sum of"] { #expect(SmartNote.keyword(of: word) == nil, "\(word)") }
    }

    @Test func rolesForListsAndTodos() {
        let lines = SmartNote.analyze("list\n• apple\n- pear\nplain\n\ntodo\n☐ a\n☑ b\n[x] c")
        #expect(lines.map(\.role) == [.header(.list), .listItem, .listItem, .normal, .normal, .header(.todo), .todo(done: false), .todo(done: true), .todo(done: true)])
    }

    @Test func returnContinuesAList() throws {
        let text = "list"
        let edit = try #require(SmartNote.returnEdit(text: text, caret: 4))
        #expect(edit.replacement == "\n• " && edit.caret == 7)
        let afterApple = "list\n• apple"
        let next = try #require(SmartNote.returnEdit(text: afterApple, caret: afterApple.utf16.count))
        #expect(next.replacement == "\n• " && next.range == NSRange(location: afterApple.utf16.count, length: 0))
    }

    @Test func returnContinuesATodoListWithUncheckedBoxes() throws {
        let text = "todo\n☑ done thing"
        let edit = try #require(SmartNote.returnEdit(text: text, caret: text.utf16.count))
        #expect(edit.replacement == "\n☐ ")
    }

    @Test func returnOnAnEmptyItemEndsTheList() throws {
        let text = "list\n• apple\n• "
        let edit = try #require(SmartNote.returnEdit(text: text, caret: text.utf16.count))
        #expect(edit.replacement == "" && edit.range == NSRange(location: 13, length: 2) && edit.caret == 13)
    }

    @Test func returnOutsideAListIsLeftAlone() {
        #expect(SmartNote.returnEdit(text: "hello", caret: 5) == nil)
        #expect(SmartNote.returnEdit(text: "math\n2+2", caret: 8) == nil)
        #expect(SmartNote.returnEdit(text: "list\n• a\n\nafter", caret: 16) == nil)   // past the blank line, the list is over
    }

    @Test func backspaceAfterTheMarkerRemovesIt() throws {
        let text = "list\n• "
        let edit = try #require(SmartNote.backspaceEdit(text: text, caret: 7))
        #expect(edit.range == NSRange(location: 5, length: 2) && edit.replacement == "" && edit.caret == 5)
        #expect(SmartNote.backspaceEdit(text: "list\n• a", caret: 8) == nil)   // inside the text, backspace is normal
        let box = try #require(SmartNote.backspaceEdit(text: "todo\n☐ ", caret: 7))
        #expect(box.range.length == 2)
    }

    @Test func togglingACheckbox() throws {
        let off = try #require(SmartNote.toggleTodo(text: "todo\n☐ buy milk", caret: 12))
        #expect(off.replacement == "☑ " && off.range == NSRange(location: 5, length: 2))
        let on = try #require(SmartNote.toggleTodo(text: "todo\n☑ buy milk", caret: 5))
        #expect(on.replacement == "☐ ")
        let md = try #require(SmartNote.toggleTodo(text: "todo\n[ ] x", caret: 6))
        #expect(md.range.length == 4 && md.replacement == "☑ ")
        #expect(SmartNote.toggleTodo(text: "plain", caret: 2) == nil)
    }

    @Test func rangesAreUTF16OffsetsEvenWithEmoji() {
        let lines = SmartNote.analyze("sum\n🚀 5\n7")
        #expect(lines[0].result == "= 12")
        #expect(lines[1].range == NSRange(location: 4, length: 4))
    }
}

struct InsertionPlannerTests {
    @Test func textInputsAreRecognised() {
        #expect(InsertionPlanner.acceptsText(role: "AXTextField", subrole: nil, hasSelectedTextRange: false))
        #expect(InsertionPlanner.acceptsText(role: "AXTextArea", subrole: nil, hasSelectedTextRange: true))
        #expect(InsertionPlanner.acceptsText(role: "AXGroup", subrole: nil, hasSelectedTextRange: true))   // an editable web area
        #expect(!InsertionPlanner.acceptsText(role: "AXButton", subrole: nil, hasSelectedTextRange: false))
        #expect(!InsertionPlanner.acceptsText(role: nil, subrole: nil, hasSelectedTextRange: false))
        #expect(!InsertionPlanner.acceptsText(role: "AXTextField", subrole: "AXSecureTextField", hasSelectedTextRange: true))
    }

    @Test func pasteOnlyWhenEverythingLinesUp() {
        #expect(InsertionPlanner.plan(pastingEnabled: true, accessibilityGranted: true, textFieldFocused: true) == .paste)
        #expect(InsertionPlanner.plan(pastingEnabled: false, accessibilityGranted: true, textFieldFocused: true) == .copyOnly)
        #expect(InsertionPlanner.plan(pastingEnabled: true, accessibilityGranted: false, textFieldFocused: true) == .copyOnly)
        #expect(InsertionPlanner.plan(pastingEnabled: true, accessibilityGranted: true, textFieldFocused: false) == .copyOnly)
    }
}

struct PaletteTests {
    @Test func hslRoundTrips() {
        for (r, g, b) in [(1.0, 0.0, 0.0), (0.2, 0.4, 0.6), (0.9, 0.8, 0.1), (0.5, 0.5, 0.5), (0.0, 1.0, 1.0)] {
            let hsl = ColorFormats.toHSL(r: r, g: g, b: b)
            let back = ColorFormats.fromHSL(h: hsl.h, s: hsl.s, l: hsl.l)
            #expect(abs(back.r - r) < 0.001 && abs(back.g - g) < 0.001 && abs(back.b - b) < 0.001)
        }
    }

    @Test func harmoniesRotateTheHue() throws {
        let palettes = try #require(ColorPalettes.palettes(forHex: "#FF0000"))
        #expect(palettes.map(\.name) == ["Analogous", "Complementary", "Triadic", "Compound"])
        #expect(palettes[1].hexes == ["#FF0000", "#00FFFF"])                      // complement of red is cyan
        #expect(palettes[2].hexes == ["#FF0000", "#00FF00", "#0000FF"])           // triad
        #expect(palettes[0].hexes == ["#FF0080", "#FF0000", "#FF8000"])           // analogous: -30°, base, +30°
        #expect(palettes[3].hexes == ["#FF0000", "#00FF80", "#007FFF"])           // split-complementary
        #expect(ColorPalettes.palettes(forHex: "nope") == nil)
    }

    @Test func greysStayGrey() throws {
        let palettes = try #require(ColorPalettes.palettes(forHex: "#808080"))
        #expect(palettes.allSatisfy { $0.hexes.allSatisfy { $0 == "#808080" } })
    }
}

@Suite("Web search") struct WebSearchTests {
    @Test func googleEncodesText() {
        #expect(SearchEngine.google.url(for: "swift & ui")?.absoluteString == "https://www.google.com/search?q=swift%20%26%20ui")
    }
    @Test func eachBuiltInEngineProducesAWebAddress() {
        for engine in SearchEngine.builtIn {
            let url = engine.url(for: "hello world")
            #expect(url?.scheme == "https")
            #expect(url?.absoluteString.contains("hello%20world") == true)
        }
    }
    @Test func customTemplateIsUsedAndValidated() {
        let engine = SearchEngine.resolve(id: "custom", customTemplate: "https://example.com/find/{query}/now")
        #expect(engine.url(for: "a b")?.absoluteString == "https://example.com/find/a%20b/now")
        #expect(SearchEngine.resolve(id: "custom", customTemplate: "not a url").url(for: "x") == nil)
        #expect(SearchEngine.resolve(id: "custom", customTemplate: "https://example.com/").url(for: "x") == nil)
        #expect(SearchEngine.resolve(id: "custom", customTemplate: "javascript:{query}").url(for: "x") == nil)
    }
    @Test func unknownEngineFallsBackToGoogleAndEmptyTextHasNoURL() {
        #expect(SearchEngine.resolve(id: "zzz", customTemplate: "").id == "google")
        #expect(SearchEngine.google.url(for: "   ") == nil)
    }
}

@Suite("Shortcuts and aliases") struct ShortcutTests {
    @Test func displayShowsModifiersInMacOrder() {
        #expect(Shortcut(keyCode: 2, modifiers: [.control, .option]).display == "⌃⌥D")
        #expect(Shortcut(keyCode: 49, modifiers: [.command, .shift, .option]).display == "⌥⇧⌘Space")
        #expect(Shortcut.optionSpace.display == "⌥Space")
    }
    @Test func shortcutsNeedAUsableModifier() {
        #expect(ShortcutRules.validate(Shortcut(keyCode: 2, modifiers: [])) != nil)
        #expect(ShortcutRules.validate(Shortcut(keyCode: 2, modifiers: [.shift])) != nil)
        #expect(ShortcutRules.validate(Shortcut(keyCode: 8, modifiers: [.command])) == nil)   // ⌘C
        #expect(ShortcutRules.validate(Shortcut(keyCode: 21, modifiers: [.command, .shift])) == nil)   // ⇧⌘4
        #expect(ShortcutRules.validate(Shortcut(keyCode: 8, modifiers: [.command, .shift])) == nil)    // ⇧⌘C
        #expect(ShortcutRules.validate(Shortcut(keyCode: 21, modifiers: [.command])) == nil)           // ⌘4
        #expect(ShortcutRules.validate(Shortcut(keyCode: 122, modifiers: [])) == nil)          // F1 alone is fine
        #expect(ShortcutRules.validate(Shortcut(keyCode: 2, modifiers: [.control, .option])) == nil)
    }
    @Test func systemShortcutsAreReserved() {
        // ⌘Space is allowed: Spotlight's own shortcut can be switched off, and then Fluence can have it.
        #expect(ShortcutRules.reservedOwner(of: Shortcut(keyCode: 49, modifiers: [.command])) == nil)
        #expect(ShortcutRules.validate(Shortcut(keyCode: 49, modifiers: [.command])) == nil)
        #expect(ShortcutRules.reservedOwner(of: Shortcut(keyCode: 49, modifiers: [.command, .option])) == "Finder search")
        #expect(ShortcutRules.reservedOwner(of: Shortcut(keyCode: 49, modifiers: [.option])) == nil)
    }
    @Test func duplicatesAreReportedButReassigningTheSameOwnerIsFine() {
        let mine = Shortcut(keyCode: 2, modifiers: [.control, .option])
        let map = ShortcutMap(bindings: ["tool:define": mine])
        let titles = ["tool:define": "Define Word", "tool:notes": "Quick Notes"]
        #expect(map.issue(for: mine, assignedTo: "tool:notes", titles: titles) == .assigned(to: "Define Word"))
        #expect(map.issue(for: mine, assignedTo: "tool:define", titles: titles) == nil)
        #expect(map.issue(for: Shortcut(keyCode: 49, modifiers: [.control]), assignedTo: "x", titles: [:]) == .reserved("Input source switching"))
    }
    @Test func aliasesMustBeUnique() {
        let taken = ["notes": "notes-tool", "define": "define-tool"]
        #expect(AliasRules.problem(for: "Notes", id: "other", taken: taken, titles: ["notes-tool": "Quick Notes"]) == "“Notes” already finds Quick Notes.")
        #expect(AliasRules.problem(for: "notes", id: "notes-tool", taken: taken) == nil)
        #expect(AliasRules.problem(for: "n", id: "other", taken: taken) == nil)
        #expect(AliasRules.problem(for: "", id: "other", taken: taken) == nil)
        #expect(AliasRules.problem(for: String(repeating: "a", count: 30), id: "x", taken: [:]) != nil)
        #expect(AliasRules.normalized("  Qn ") == "qn")
    }
    @Test func shortcutMapSurvivesEncoding() throws {
        let map = ShortcutMap(bindings: ["launcher": .optionSpace])
        #expect(try JSONDecoder().decode(ShortcutMap.self, from: JSONEncoder().encode(map)) == map)
    }
}

@Suite("Snippet formats") struct SnippetFormatTests {
    @Test func dateAndTimeFollowTheChosenFormats() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_760_000_000)   // 2025-10-09 08:53 UTC
        let formats = SnippetTemplate.Formats(date: "MMM d, yyyy", time: "h:mm a")
        #expect(SnippetTemplate.expand("{date} {time}", now: date, calendar: calendar, formats: formats) == "Oct 9, 2025 8:53 AM")
        #expect(SnippetTemplate.expand("{datetime}", now: date, calendar: calendar, formats: formats) == "Oct 9, 2025 8:53 AM")
        #expect(SnippetTemplate.expand("{date}", now: date, calendar: calendar) == "2025-10-09")
    }
}

@Suite("Hyper key") struct HyperKeyTests {
    @Test func holdingHyperAddsModifiersToOtherKeys() {
        var machine = HyperKeyMachine()
        #expect(machine.handle(keyCode: 2, isDown: true, time: 0) == .passThrough)      // before Hyper: untouched
        #expect(machine.handle(keyCode: 79, isDown: true, time: 1) == .swallow)
        #expect(machine.isHeld)
        #expect(machine.handle(keyCode: 79, isDown: true, time: 1.1) == .swallow)       // auto-repeat
        #expect(machine.handle(keyCode: 2, isDown: true, time: 1.2) == .addHyper)
        #expect(machine.handle(keyCode: 2, isDown: false, time: 1.25) == .addHyper)
        #expect(machine.handle(keyCode: 79, isDown: false, time: 1.4) == .swallow)      // used as modifier: no tap
        #expect(!machine.isHeld)
        #expect(machine.handle(keyCode: 2, isDown: true, time: 2) == .passThrough)
    }

    @Test func aQuickTapIsATapAndALongHoldIsNot() {
        var machine = HyperKeyMachine(tapThreshold: 0.3)
        _ = machine.handle(keyCode: 79, isDown: true, time: 10)
        #expect(machine.handle(keyCode: 79, isDown: false, time: 10.1) == .tap)
        _ = machine.handle(keyCode: 79, isDown: true, time: 20)
        #expect(machine.handle(keyCode: 79, isDown: false, time: 21) == .swallow)       // held too long
    }

    @Test func releaseWithoutPressIsHarmless() {
        var machine = HyperKeyMachine()
        #expect(machine.handle(keyCode: 79, isDown: false, time: 0) == .swallow)
        machine.reset()
        #expect(!machine.isHeld)
    }

    @Test func hidMappingParsesMergesAndRemoves() {
        let output = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771181;
                HIDKeyboardModifierMappingSrc = 30064771129;
            },
                {
                HIDKeyboardModifierMappingDst = 30064771300;
                HIDKeyboardModifierMappingSrc = 30064771298;
            }
        )
        """
        let pairs = HIDKeyMapping.parse(output)
        #expect(pairs.count == 2)
        #expect(pairs[0] == HIDKeyMapping.Pair(source: HyperSource.capsLock.hidUsage, destination: HIDKeyMapping.f18Usage))
        #expect(HIDKeyMapping.parse("(null)").isEmpty)
        // The same mapping reported for several devices counts once.
        #expect(HIDKeyMapping.parse(output + "\n" + output).count == 2)
        // The user's own remapping (the second pair) survives adding and removing Hyper.
        let added = HIDKeyMapping.adding(.rightCommand, to: pairs)
        #expect(added.count == 2)
        #expect(added.contains(HIDKeyMapping.Pair(source: HyperSource.rightCommand.hidUsage, destination: HIDKeyMapping.f18Usage)))
        let removed = HIDKeyMapping.removingHyper(from: added)
        #expect(removed == [pairs[1]])
        #expect(HIDKeyMapping.json(for: []) == "{\"UserKeyMapping\":[]}")
        #expect(HIDKeyMapping.json(for: [pairs[0]]).contains("30064771129"))
    }
}

