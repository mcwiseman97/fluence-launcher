import Foundation
import Testing
@testable import FluenceApps

struct FallbackClassifierTests {
    private func url(_ s: String) -> String? {
        if case .url(let u)? = FallbackClassifier.classify(s) { return u.absoluteString }
        return nil
    }

    @Test func urlsWithSchemeAreKept() {
        #expect(url("https://example.com/a?b=1") == "https://example.com/a?b=1")
        #expect(url("http://localhost:3000") == "http://localhost:3000")
    }

    @Test func bareDomainsGetHTTPS() {
        #expect(url("example.com") == "https://example.com")
        #expect(url("www.apple.com/mac") == "https://www.apple.com/mac")
        #expect(url("github.com/anthropics?tab=repos") == "https://github.com/anthropics?tab=repos")
        #expect(url("localhost:8080/x") == "https://localhost:8080/x")
        #expect(url("192.168.1.1") == "https://192.168.1.1")
        #expect(url("Example.IO") == "https://Example.IO")
    }

    @Test func nonWebTextIsNotAURL() {
        #expect(url("main.swift") == nil)
        #expect(url("notes.md") == nil)
        #expect(url("v1.2.3") == nil)
        #expect(url("ftp://example.com") == nil)
        #expect(url("file:///etc/passwd") == nil)
        #expect(url("javascript://x") == nil)
        #expect(url("two words.com") == nil)
    }

    @Test func singleWordsAreLookups() {
        #expect(FallbackClassifier.classify("serendipity") == .word("serendipity"))
        #expect(FallbackClassifier.classify("  well-known ") == .word("well-known"))
        #expect(FallbackClassifier.classify("don't") == .word("don't"))
    }

    @Test func everythingElseHasNoFallback() {
        for text in ["", "   ", "a", "two words", "42", "3+4", "what is this?", "snake_case", "a@b.com"] {
            #expect(FallbackClassifier.classify(text) == nil)
        }
    }
}

struct DictionaryParserTests {
    @Test func parsesSingleSenseEntryWithExamplesAndOrigin() {
        let raw = "serendipity ser·en·dip·i·ty | ˌserənˈdipədē | noun the occurrence and development of events by chance in a happy or beneficial way: a fortunate stroke of serendipity | a series of small serendipities. ORIGIN 1754: coined by Horace Walpole, suggested by The Three Princes of Serendip."
        let entry = DictionaryLookup.parse(raw)
        #expect(entry.headword == "serendipity ser·en·dip·i·ty")
        #expect(entry.pronunciation == "ˌserənˈdipədē")
        #expect(entry.sections.count == 1)
        #expect(entry.sections[0].partOfSpeech == "noun")
        #expect(entry.sections[0].senses.count == 1)
        #expect(entry.sections[0].senses[0].text == "the occurrence and development of events by chance in a happy or beneficial way")
        #expect(entry.sections[0].senses[0].examples == ["a fortunate stroke of serendipity", "a series of small serendipities."])
        #expect(entry.origin?.hasPrefix("1754: coined by Horace Walpole") == true)
    }

    @Test func parsesNumberedSensesSubsensesAndInflectionGroups() {
        let raw = "run | rən | verb (runs) (, running | ˈrəniNG |) (past; ran | ran |) 1 [no object] move at a speed faster than a walk: the dog ran across the road | she ran the last few yards. • run as a sport or for exercise: I run every morning. • [with object] enter (a racehorse) for a race. 2 pass or cause to pass quickly or smoothly in a particular direction: [no object, with adverbial of direction] : the rumor ran through the pack | [with object] : Helen ran her fingers through her hair. noun (plural runs) 1 an act of running: she set off at a run. ORIGIN Old English rinnan."
        let entry = DictionaryLookup.parse(raw)
        #expect(entry.headword == "run" && entry.pronunciation == "rən")
        #expect(entry.sections.map(\.partOfSpeech) == ["verb", "noun"])

        let verb = entry.sections[0]
        #expect(verb.senses.count == 2)
        #expect(verb.senses[0].subsenses.count == 2)
        #expect(verb.senses[0].subsenses[0].text == "run as a sport or for exercise")
        #expect(verb.senses[0].examples == ["the dog ran across the road", "she ran the last few yards."])
        #expect(verb.senses[1].text == "pass or cause to pass quickly or smoothly in a particular direction")
        #expect(verb.senses[1].examples == ["the rumor ran through the pack", "Helen ran her fingers through her hair."])
        #expect(entry.sections[1].senses.first?.text == "an act of running")
        #expect(entry.origin == "Old English rinnan.")
    }

    @Test func numbersInsideASenseDoNotSplitIt() {
        let raw = "x | eks | verb 1 he has run 42 marathons without stopping. 2 do another thing."
        let senses = DictionaryLookup.parse(raw).sections[0].senses
        #expect(senses.count == 2)
        #expect(senses[0].text.contains("42 marathons"))
    }

    @Test func plainTextIsReadable() {
        let entry = DictionaryLookup.parse("go | ɡō | verb 1 move: he went home.")
        #expect(entry.plainText.contains("go | ɡō |"))
        #expect(entry.plainText.contains("1. move"))
    }

    @Test func lookupFindsRealWordsOffline() {
        #expect(DictionaryLookup.definition(for: "dictionary")?.isEmpty == false)
        #expect(DictionaryLookup.definition(for: "qwxzvvk") == nil)
    }
}
