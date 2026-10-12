import AppKit
import Foundation

/// Corrects misspelled words with the system spell checker, cautiously: a word is only changed when the
/// suggestion is close to what was typed, and names, codes, links and acronyms are left alone.
@MainActor
enum SpellFixer {
    struct Fix: Equatable { let from: String; let to: String }
    struct Result { var text: String; var fixes: [Fix] }

    /// Lower-case, upper-case first, or all capitals — whichever the original used.
    private static func matchCase(of original: String, in replacement: String) -> String {
        if original.count > 1, original == original.uppercased() { return replacement.uppercased() }
        if let first = original.first, first.isUppercase { return replacement.prefix(1).uppercased() + replacement.dropFirst() }
        return replacement
    }

    /// Typos and dropped apostrophes that the system dictionary accepts as words, so it never flags them.
    private static let common: [String: String] = [
        "teh": "the", "adn": "and", "taht": "that", "wiht": "with", "jsut": "just", "thier": "their", "alot": "a lot",
        "dont": "don't", "cant": "can't", "wont": "won't", "im": "I'm", "ive": "I've", "ill": "I'll", "youre": "you're",
        "thats": "that's", "doesnt": "doesn't", "didnt": "didn't", "isnt": "isn't", "wasnt": "wasn't", "couldnt": "couldn't",
        "shouldnt": "shouldn't", "wouldnt": "wouldn't", "havent": "haven't", "hasnt": "hasn't", "arent": "aren't",
        "werent": "weren't", "theyre": "they're", "whats": "what's", "youve": "you've", "youll": "you'll",
        "wierd": "weird", "freind": "friend", "becuase": "because", "beleive": "believe", "occured": "occurred",
        "untill": "until", "tommorow": "tomorrow", "tomorow": "tomorrow", "definately": "definitely", "seperate": "separate",
        "goverment": "government", "enviroment": "environment", "acheive": "achieve", "accomodate": "accommodate",
        "recieve": "receive", "wich": "which", "wheather": "whether", "sincerly": "sincerely", "thankyou": "thank you",
        "infact": "in fact", "incase": "in case", "atleast": "at least", "aswell": "as well",
    ]
    /// "ill" is a real word; it is only changed where "I'll" is clearly meant.
    private static let needsWholeWord: Set<String> = ["ill"]

    private static func applyCommon(_ text: String) -> (text: String, fixes: [Fix]) {
        guard let regex = try? NSRegularExpression(pattern: #"\b[A-Za-z]+\b"#) else { return (text, []) }
        let ns = text as NSString
        var out = ns
        var fixes: [Fix] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let word = ns.substring(with: match.range)
            if word == "i" {
                // A lone "i" between words or punctuation, not an index in code ("a[i]", "i++").
                let beforeChar = match.range.location > 0 ? ns.substring(with: NSRange(location: match.range.location - 1, length: 1)) : " "
                let afterChar = afterIndexChar(ns, match.range)
                guard beforeChar.rangeOfCharacter(from: .whitespacesAndNewlines) != nil || "\"(".contains(beforeChar),
                      afterChar.rangeOfCharacter(from: .whitespacesAndNewlines) != nil || ",.!?;:'\u{2019})".contains(afterChar) else { continue }
                out = out.replacingCharacters(in: match.range, with: "I") as NSString
                fixes.insert(Fix(from: "i", to: "I"), at: 0)
                continue
            }
            guard let replacement = common[word.lowercased()] else { continue }
            if word.count > 1, word == word.uppercased() { continue }   // IM, ILL: acronyms and shouting stay
            // "ill", "wont" and friends are real words: leave them in a few harmless contexts.
            if needsWholeWord.contains(word.lowercased()) {
                if word.lowercased() == "ill", word == "ill" || word == "Ill" {
                    // Only "I'll" when it clearly starts a clause: after a sentence start or "and/but/so".
                    let before = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces).lowercased()
                    guard before.isEmpty || before.hasSuffix(".") || before.hasSuffix("!") || before.hasSuffix("?")
                        || before.hasSuffix(" and") || before.hasSuffix(" but") || before.hasSuffix(" so") || before.hasSuffix(",") else { continue }
                }
            }
            // Don't rewrite part of an apostrophe word that is already correct ("don't" splits to "don" and "t").
            if match.range.location > 0, ns.substring(with: NSRange(location: match.range.location - 1, length: 1)) == "'" { continue }
            let afterIndex = match.range.location + match.range.length
            if afterIndex < ns.length, ns.substring(with: NSRange(location: afterIndex, length: 1)) == "'" { continue }
            let fixed = matchCase(of: word, in: replacement)
            out = out.replacingCharacters(in: match.range, with: fixed) as NSString
            fixes.insert(Fix(from: word, to: fixed), at: 0)
        }
        return (out as String, fixes)
    }

    private static func afterIndexChar(_ ns: NSString, _ range: NSRange) -> String {
        let index = range.location + range.length
        return index < ns.length ? ns.substring(with: NSRange(location: index, length: 1)) : " "
    }

    /// With `confidentOnly`, a word is changed only when the system's own autocorrect has a single answer for it
    /// (used while typing, where a wrong guess is worse than a missed one).
    static func fix(_ input: String, confidentOnly: Bool = false) -> Result {
        guard input.count <= 20_000 else { return Result(text: input, fixes: []) }
        let first = applyCommon(input)
        let text = first.text
        let checker = NSSpellChecker.shared
        let tag = NSSpellChecker.uniqueSpellDocumentTag()
        defer { checker.closeSpellDocument(withTag: tag) }

        let ns = text as NSString
        var replacements: [(range: NSRange, word: String, fix: String)] = []
        var location = 0
        var guardCount = 0
        while location < ns.length, guardCount < 400 {
            guardCount += 1
            let range = checker.checkSpelling(of: text, startingAt: location, language: nil, wrap: false,
                                              inSpellDocumentWithTag: tag, wordCount: nil)
            guard range.location != NSNotFound, range.length > 0 else { break }
            location = range.location + range.length
            let word = ns.substring(with: range)
            guard shouldTouch(word, range: range, in: ns) else { continue }
            var candidate = checker.correction(forWordRange: range, in: text, language: checker.language(), inSpellDocumentWithTag: tag)
            if candidate == nil, !confidentOnly {
                candidate = checker.guesses(forWordRange: range, in: text, language: checker.language(), inSpellDocumentWithTag: tag)?.first
            }
            guard let candidate, candidate.lowercased() != word.lowercased(), isClose(word.lowercased(), candidate.lowercased(), strict: confidentOnly),
                  !candidate.contains(" ") || word.count > 6 else { continue }
            replacements.append((range, word, matchCase(of: word, in: candidate)))
        }

        var result = ns
        var fixes: [Fix] = []
        for item in replacements.reversed() {
            result = result.replacingCharacters(in: item.range, with: item.fix) as NSString
            fixes.insert(Fix(from: item.word, to: item.fix), at: 0)
        }
        fixes = first.fixes + fixes
        var output = result as String
        // A word typed twice in a row ("the the").
        let doubled = output.replacingOccurrences(of: #"\b([A-Za-z]{2,})\s+\1\b"#, with: "$1", options: [.regularExpression, .caseInsensitive])
        if doubled != output {
            fixes.append(Fix(from: "repeated word", to: "removed"))
            output = doubled
        }
        return Result(text: output, fixes: fixes)
    }

    /// Words that look intentional are left alone.
    private static func shouldTouch(_ word: String, range: NSRange, in text: NSString) -> Bool {
        guard word.count >= 3, word.count <= 30 else { return false }
        if word.rangeOfCharacter(from: .decimalDigits) != nil { return false }
        if word.contains("_") || word.contains("@") { return false }
        // ALL CAPS is an acronym or an abbreviation; camelCase is code.
        if word == word.uppercased(), word.count > 1 { return false }
        let tail = word.dropFirst()
        if tail.contains(where: \.isUppercase) { return false }
        // Part of a path, address, handle or tag.
        if range.location > 0 {
            let before = text.substring(with: NSRange(location: range.location - 1, length: 1))
            if "/\\.@#:_-".contains(before) { return false }
        }
        let afterIndex = range.location + range.length
        if afterIndex < text.length {
            let after = text.substring(with: NSRange(location: afterIndex, length: 1))
            if "/\\@_".contains(after) { return false }
            if after == "." , afterIndex + 1 < text.length, text.substring(with: NSRange(location: afterIndex + 1, length: 1)).rangeOfCharacter(from: .letters) != nil {
                return false   // file.ext, domain.com
            }
        }
        return true
    }

    /// Damerau-Levenshtein distance within a small budget, so a suggestion can't change the word wholesale.
    private static func isClose(_ a: String, _ b: String, strict: Bool) -> Bool {
        let x = Array(a), y = Array(b)
        // While typing, only a single slip (a swapped, missing, extra or wrong letter) is corrected on its own.
        let budget = strict ? (x.count <= 8 ? 1 : 2) : (x.count <= 4 ? 1 : (x.count <= 8 ? 2 : 3))
        if abs(x.count - y.count) > budget { return false }
        var previous2: [Int] = []
        var previous = Array(0...y.count)
        for i in 1...max(x.count, 1) where i <= x.count {
            var row = [i] + Array(repeating: 0, count: y.count)
            for j in 1...max(y.count, 1) where j <= y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                row[j] = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] {
                    row[j] = min(row[j], previous2[j - 2] + 1)
                }
            }
            previous2 = previous
            previous = row
        }
        return previous[y.count] <= budget
    }
}
