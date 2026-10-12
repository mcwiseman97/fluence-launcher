import Foundation
import Testing
@testable import FluenceTools

struct AmountParserTests {
    @Test func readsSymbolsCodesAndUnits() {
        #expect(AmountParser.parse("$50") == ParsedAmount(value: 50, currency: "usd", unit: nil))
        #expect(AmountParser.parse("€1,299.99")?.value == 1299.99)
        #expect(AmountParser.parse("50 usd")?.currency == "usd")
        #expect(AmountParser.parse("100 euros")?.currency == "eur")
        #expect(AmountParser.parse("$5k")?.value == 5000)
        #expect(AmountParser.parse("2.5m eur")?.value == 2_500_000)
        #expect(AmountParser.parse("20 €")?.currency == "eur")
        #expect(AmountParser.parse("3,5 eur")?.value == 3.5)
        #expect(AmountParser.parse("1.299,99 eur")?.value == 1299.99)
        #expect(AmountParser.parse("5 km")?.unit == "km")
        #expect(AmountParser.parse("72°F")?.unit == "°F")
        #expect(AmountParser.parse("hello") == nil)
        #expect(AmountParser.parse("5 xyz") == nil)
        #expect(AmountParser.parse("12 apples") == nil)
    }
}

struct TextAnswersTests {
    @Test func moneyConvertsToSeveralCurrencies() {
        let answers = TextAnswers.answers(for: "$100", homeCurrencies: ["eur"])
        #expect(answers.first?.id == "cur-eur")
        #expect(answers.first?.text == "€92.00")
        #expect(answers.contains { $0.id == "cur-jpy" })
        #expect(!answers.contains { $0.id == "cur-usd" })
    }

    @Test func unitsConvertToSiblings() {
        let answers = TextAnswers.answers(for: "10 km")
        #expect(answers.contains { $0.text == "6.213712 mi" })
        #expect(answers.contains { $0.text == "10000 m" })
        let temperature = TextAnswers.answers(for: "100 c")
        #expect(temperature.contains { $0.text == "212 °F" })
    }

    @Test func mathAndColors() {
        #expect(TextAnswers.answers(for: "12*7+3").first?.text == "87")
        #expect(TextAnswers.answers(for: "#ff0000").contains { $0.title.contains("255") })
        #expect(TextAnswers.answers(for: "hello there").isEmpty)
    }
}

struct TextActionTests {
    private func run(_ id: String, _ text: String) -> String? { TextActionCatalog.action(id: id)?.apply(text) }

    @Test func caseTransforms() {
        #expect(run("upper", "hello") == "HELLO")
        #expect(run("title", "the lord of the rings") == "The Lord of the Rings")
        #expect(run("sentence", "hello there. how are you? i am fine") == "Hello there. How are you? I am fine")
        #expect(run("snake", "Hello World Foo") == "hello_world_foo")
        #expect(run("pascal", "hello world") == "HelloWorld")
        #expect(run("constant", "hello world") == "HELLO_WORLD")
        #expect(run("upper", "ABC") == nil)   // no change, so not offered
    }

    @Test func cleanup() {
        #expect(run("collapse", "a   b    c") == "a b c")
        #expect(run("punctuation", "hello ,world !") == "hello, world!")
        #expect(run("smart-quotes", "\"hi\" it's") == "\u{201C}hi\u{201D} it\u{2019}s")
        #expect(run("straight-quotes", "\u{201C}hi\u{201D}") == "\"hi\"")
        #expect(run("strip-format", "**bold** and `code` and [link](http://x.y)") == "bold and code and link")
        #expect(run("slugify", "Héllo, World! 2026") == "hello-world-2026")
    }

    @Test func linesAndEncoding() {
        #expect(run("sort-az", "b\na\nc") == "a\nb\nc")
        #expect(run("unique", "a\nb\na") == "a\nb")
        #expect(run("blank-lines", "a\n\nb") == "a\nb")
        #expect(run("lines-to-commas", "a\nb\nc") == "a, b, c")
        #expect(run("commas-to-lines", "a, b") == "a\nb")
        #expect(run("b64-encode", "hello") == "aGVsbG8=")
        #expect(run("b64-decode", "aGVsbG8=") == "hello")
        #expect(run("url-encode", "a b&c") == "a%20b%26c")
        #expect(run("html-encode", "<a href=\"x\">&</a>") == "&lt;a href=&quot;x&quot;&gt;&amp;&lt;/a&gt;")
        #expect(run("html-decode", "&lt;b&gt; &amp; &#65;") == "<b> & A")
        #expect(run("json-pretty", "{\"a\":1}")?.contains("\"a\" : 1") == true)
        #expect(run("rot13", "Hello") == "Uryyb")
    }

    @Test func numbers() {
        #expect(run("spell-out", "42") == "forty-two")
        #expect(run("thousands", "1234567") == "1,234,567")
        #expect(run("percent-of", "25%") == "0.25")
    }

    @Test func availableOnlyListsWhatChangesTheText() {
        let offered = TextActionCatalog.available(for: "hello world").map(\.action.id)
        #expect(offered.contains("upper"))
        #expect(!offered.contains("lower"))   // already lower case
        #expect(!offered.contains("json-pretty"))
        #expect(TextActionCatalog.available(for: "").isEmpty)
    }
}
