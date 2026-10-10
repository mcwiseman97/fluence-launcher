import CoreServices
import Foundation
import Synchronization

public struct DictionarySense: Equatable, Sendable {
    public var text: String
    public var examples: [String]
    public var subsenses: [DictionarySense]
}

public struct DictionarySection: Equatable, Sendable {
    public var partOfSpeech: String
    public var senses: [DictionarySense]
}

public struct DictionaryEntry: Equatable, Sendable {
    public var headword: String
    public var pronunciation: String?
    public var sections: [DictionarySection]
    public var origin: String?
    /// The dictionary's own text, kept in case the structure is wrong.
    public var raw: String

    /// A readable, paste-friendly version of the whole entry.
    public var plainText: String {
        var lines = [headword + (pronunciation.map { " | \($0) |" } ?? "")]
        for section in sections {
            lines.append("")
            lines.append(section.partOfSpeech)
            for (index, sense) in section.senses.enumerated() {
                lines.append("\(index + 1). \(sense.text)")
                for example in sense.examples { lines.append("   \u{201C}\(example)\u{201D}") }
                for sub in sense.subsenses { lines.append("   \u{2022} \(sub.text)") }
            }
        }
        if let origin { lines.append(""); lines.append("Origin: \(origin)") }
        return lines.joined(separator: "\n")
    }
}

/// Looks words up in the dictionaries macOS already has, on-device and
/// offline, and turns the plain-text entry into structured pieces.
public enum DictionaryLookup {
    /// Remembered per word (an empty string means "not in the dictionary") so
    /// the launcher can ask on every keystroke without paying for the lookup twice.
    private static let cache = Mutex<[String: String]>([:])

    public static func definition(for word: String) -> String? {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return nil }
        let key = word.lowercased()
        if let cached = cache.withLock({ $0[key] }) { return cached.isEmpty ? nil : cached }

        let range = CFRange(location: 0, length: (word as NSString).length)
        let found = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String?
        cache.withLock { $0[key] = found ?? "" }
        return found
    }

    public static func entry(for word: String) -> DictionaryEntry? {
        definition(for: word).map(parse)
    }

    // MARK: Parsing

    private static let partsOfSpeech = "noun|verb|adjective|adverb|pronoun|preposition|conjunction|exclamation|determiner|abbreviation|prefix|suffix|symbol|contraction|interjection|numeral|modal verb|auxiliary verb|combining form"
    private static let tailKeywords = "PHRASES|PHRASAL VERBS|DERIVATIVES|USAGE|ORIGIN|ETYMOLOGY|SPECIAL USAGE"

    public static func parse(_ raw: String) -> DictionaryEntry {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var headword = text
        var pronunciation: String?

        // "headword | pronunciation | rest"
        if let first = text.range(of: " | ") {
            headword = String(text[..<first.lowerBound])
            let afterFirst = text[first.upperBound...]
            if let second = afterFirst.range(of: " | ") {
                pronunciation = String(afterFirst[..<second.lowerBound])
                text = String(afterFirst[second.upperBound...])
            } else {
                text = String(afterFirst)
            }
        } else {
            return DictionaryEntry(headword: headword, pronunciation: nil, sections: [], origin: nil, raw: raw)
        }
        // "set 1" -> "set"
        headword = headword.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)

        // Inflection groups carry their own pronunciations: "(, running | ˈrəniNG |)".
        while let group = text.range(of: #"\((?:[^()]*\|[^()]*)\)"#, options: .regularExpression) {
            text.removeSubrange(group)
        }
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)

        // Split off the trailing notes (origin and friends).
        var origin: String?
        if let tail = text.range(of: " (\(tailKeywords))\\b", options: .regularExpression) {
            let notes = String(text[tail.lowerBound...]).trimmingCharacters(in: .whitespaces)
            text = String(text[..<tail.lowerBound])
            if notes.hasPrefix("ORIGIN") {
                var body = String(notes.dropFirst("ORIGIN".count)).trimmingCharacters(in: .whitespaces)
                if let next = body.range(of: " (\(tailKeywords))\\b", options: .regularExpression) {
                    body = String(body[..<next.lowerBound])
                }
                origin = body.isEmpty ? nil : body
            }
        }

        let sections = splitSections(text.trimmingCharacters(in: .whitespaces))
        return DictionaryEntry(headword: headword, pronunciation: pronunciation, sections: sections, origin: origin, raw: raw)
    }

    private static func splitSections(_ text: String) -> [DictionarySection] {
        guard !text.isEmpty else { return [] }

        // A new part of speech follows the end of a sentence and is itself
        // followed by a sense number or a "[with object]" style tag.
        let boundary = try! NSRegularExpression(
            pattern: "(?<=[.!?\\u201D\\u2019)\\]] )(\(partsOfSpeech))(?=(?: \\([^)]*\\))* (?:\\d|\\[))"
        )
        let ns = text as NSString
        let starts = [0] + boundary.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range.location)
        var sections: [DictionarySection] = []

        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : ns.length
            var chunk = ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespaces)

            var pos = ""
            if let match = chunk.range(of: "^(\(partsOfSpeech))\\b", options: .regularExpression) {
                pos = String(chunk[match])
                chunk = String(chunk[match.upperBound...]).trimmingCharacters(in: .whitespaces)
                // Drop inflection notes such as "(runs)" or "(plural dictionaries)".
                while chunk.hasPrefix("("), let close = chunk.firstIndex(of: ")") {
                    chunk = String(chunk[chunk.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                }
            }
            let senses = splitSenses(chunk)
            if !senses.isEmpty { sections.append(DictionarySection(partOfSpeech: pos, senses: senses)) }
        }
        return sections
    }

    private static func splitSenses(_ body: String) -> [DictionarySense] {
        guard !body.isEmpty else { return [] }
        var segments: [String] = []

        if body.hasPrefix("1 ") {
            // Numbered senses are sequential, and each number follows the end of
            // the previous sense, which keeps "ran 42 marathons" intact.
            var rest = String(body.dropFirst(2))
            var next = 2
            while let marker = rest.range(of: "(?<=[.!?\\u201D\\u2019)\\]] )\(next) (?=[A-Za-z\\[(\\u2018\\u201C])", options: .regularExpression) {
                segments.append(String(rest[..<marker.lowerBound]).trimmingCharacters(in: .whitespaces))
                rest = String(rest[marker.upperBound...])
                next += 1
            }
            segments.append(rest.trimmingCharacters(in: .whitespaces))
        } else {
            segments = [body]
        }
        return segments.filter { !$0.isEmpty }.map(parseSense)
    }

    private static func parseSense(_ segment: String) -> DictionarySense {
        let parts = segment.components(separatedBy: " \u{2022} ")
        var sense = parseLeaf(parts[0])
        sense.subsenses = parts.dropFirst().map(parseLeaf).filter { !$0.text.isEmpty }
        return sense
    }

    /// "definition: example | example"
    private static func parseLeaf(_ text: String) -> DictionarySense {
        var definition = text.trimmingCharacters(in: .whitespaces)
        var examples: [String] = []
        if let colon = definition.range(of: ": ") {
            let tail = String(definition[colon.upperBound...])
            definition = String(definition[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            examples = tail.components(separatedBy: " | ").map {
                $0.replacingOccurrences(of: #"^\[[^\]]*\]\s*:\s*"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
        // Drop usage tags ("[with object]") and stray sub-numbering ("1 feel ...").
        definition = definition.replacingOccurrences(of: #"^(\[[^\]]*\]\s*)+(\d+\s+)?"#, with: "", options: .regularExpression)
        return DictionarySense(text: definition, examples: examples, subsenses: [])
    }
}
