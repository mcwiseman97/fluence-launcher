import Foundation

/// A name prepared for matching: lowercased, diacritic-folded UTF-8 bytes plus
/// the places a word begins. Built once, so a keystroke only compares bytes.
public struct SearchKey: Equatable, Sendable {
    struct Boundary: Equatable, Sendable {
        let offset: Int
        /// How many whole words come before this one.
        let word: Int
        /// True after a space or punctuation; false for camelCase and digit boundaries.
        let startsWord: Bool
    }

    let bytes: [UInt8]
    let boundaries: [Boundary]

    public init(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 4, text.lowercased().hasSuffix(".app") { text.removeLast(4) }
        let characters = Array(text)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var boundaries: [Boundary] = []
        var word = -1
        var previous: Character?
        for (index, character) in characters.enumerated() {
            if character.isLetter || character.isNumber {
                if let previous, previous.isLetter || previous.isNumber {
                    let next = index + 1 < characters.count ? characters[index + 1] : nil
                    let camel = character.isUppercase
                        && (previous.isLowercase || (previous.isUppercase && next?.isLowercase == true))
                    if camel || previous.isNumber != character.isNumber {
                        boundaries.append(Boundary(offset: bytes.count, word: max(word, 0), startsWord: false))
                    }
                } else {
                    word += 1
                    boundaries.append(Boundary(offset: bytes.count, word: word, startsWord: true))
                }
            }
            SearchText.appendFolded(character, to: &bytes)
            // An apostrophe stays inside its word ("Don't").
            if character != "'" && character != "\u{2019}" { previous = character }
        }
        self.bytes = bytes
        self.boundaries = boundaries
    }
}

/// What the user typed, normalized once per keystroke.
public struct SearchQuery: Equatable, Sendable {
    public let text: String
    let bytes: [UInt8]
    /// The space-separated words, only when there is more than one.
    let words: [[UInt8]]
    let characterCount: Int

    public init(_ raw: String) {
        text = SearchText.normalized(raw)
        bytes = Array(text.utf8)
        let parts = text.split(separator: " ")
        words = parts.count > 1 ? parts.map { Array($0.utf8) } : []
        characterCount = text.count
    }

    public var isEmpty: Bool { bytes.isEmpty }
}

/// The one definition of how text is compared and remembered.
public enum SearchText {
    /// Trimmed, single-spaced, lowercased and without diacritics.
    public static func normalized(_ string: String) -> String {
        string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func appendFolded(_ character: Character, to bytes: inout [UInt8]) {
        if let ascii = character.asciiValue {
            bytes.append(ascii >= 65 && ascii <= 90 ? ascii + 32 : ascii)
        } else {
            let folded = String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            bytes.append(contentsOf: folded.utf8)
        }
    }
}
