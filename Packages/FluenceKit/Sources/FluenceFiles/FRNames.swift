import Foundation

/// Turns whatever a model or a template produced into a name a person would write, and into a name the file system
/// accepts. The extension is never decided here: the engine always puts the original one back.
public enum FRNames {
    public static let maxBaseLength = 120

    /// Words models like to start with that add nothing to a name.
    static let fillerPrefixes = [
        "a photo of", "a photograph of", "a picture of", "an image of", "a screenshot of", "a close-up of", "a closeup of",
        "photo of", "photograph of", "picture of", "image of", "screenshot of", "close-up of", "closeup of",
        "this is a", "this is an", "this is", "an illustration of", "illustration of", "scan of", "a scan of",
        "image showing", "photo showing", "picture showing", "screenshot showing", "a document showing", "document showing",
    ]

    /// 3 to 8 plain words in sentence case: "Golden retriever on the beach". Returns "" when nothing usable is left.
    public static func plainTitle(_ raw: String, maxWords: Int = 8) -> String {
        var t = raw.replacingOccurrences(of: "_", with: " ")
        t = t.components(separatedBy: .newlines).first ?? t
        t = t.replacingOccurrences(of: #"[\"“”‘’`*#<>|\\]"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        // Some models answer "Title: …".
        if let colon = t.firstIndex(of: ":"), t.distance(from: t.startIndex, to: colon) <= 12,
           ["title", "name", "filename", "file name"].contains(t[..<colon].lowercased()) {
            t = String(t[t.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        var lowered = t.lowercased()
        var stripped = true
        var removedFiller = false
        while stripped {
            stripped = false
            for prefix in fillerPrefixes where lowered.hasPrefix(prefix + " ") {
                t = String(t.dropFirst(prefix.count + 1)); lowered = t.lowercased(); stripped = true; removedFiller = true
            }
        }
        // "A photo of a dog" → "dog", not "a dog".
        if removedFiller {
            for article in ["a ", "an "] where lowered.hasPrefix(article) { t = String(t.dropFirst(article.count)); lowered = t.lowercased() }
        }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?-–—").union(.whitespaces))
        var words = t.split(separator: " ").map(String.init)
        if words.count > maxWords { words = Array(words.prefix(maxWords)) }
        // Drop a dangling joining word left by the cut ("Dog playing with a").
        while let last = words.last, words.count > 2, ["a", "an", "the", "and", "with", "of", "on", "in", "at", "to", "for", "or", "by"].contains(last.lowercased()) {
            words.removeLast()
        }
        guard !words.isEmpty else { return "" }
        words = sentenceCase(words)
        return safeBase(words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:")))
    }

    /// Title Case Like This becomes Sentence case like this. Words with capitals inside (iCloud, macOS) or all
    /// capitals (PDF, USA) or digits keep their spelling. Text already in sentence case is left alone.
    static func sentenceCase(_ words: [String]) -> [String] {
        func isPlainCapitalized(_ w: String) -> Bool {
            guard let first = w.first, first.isUppercase else { return false }
            let rest = w.dropFirst()
            return !rest.isEmpty && rest.allSatisfy { !$0.isUppercase } && !w.contains(where: \.isNumber)
        }
        let capitalized = words.dropFirst().filter(isPlainCapitalized).count
        let others = max(1, words.count - 1)
        let titleCase = words.count >= 3 && Double(capitalized) / Double(others) >= 0.6
        var out = words
        if titleCase {
            for i in out.indices.dropFirst() where isPlainCapitalized(out[i]) { out[i] = out[i].lowercased() }
        }
        if let first = out.first, let c = first.first, c.isLowercase { out[0] = c.uppercased() + first.dropFirst() }
        return out
    }

    /// Puts back the capitals a name had in the file itself: "Itinerary to lisbon" → "Itinerary to Lisbon" when the
    /// file says "Flight to Lisbon", and "frstore" → "FRStore". Capitals seen only at the start of a line or sentence
    /// don't count (that's grammar, not a name), unless the word has capitals inside it (iCloud) or is all capitals (PDF).
    public static func restoreCasing(_ title: String, from source: String) -> String {
        guard !source.isEmpty else { return title }
        var casing: [String: String] = [:]
        for line in source.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" })
            for (i, w) in words.enumerated() {
                let word = String(w).trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
                guard word.contains(where: \.isUppercase), word.count > 1 else { continue }
                let inner = word.dropFirst().contains(where: \.isUppercase)
                let startOfSentence = i == 0 || line.range(of: word).map { r in
                    let before = line[line.startIndex..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                    return before.isEmpty || before.hasSuffix(".") || before.hasSuffix(":") || before.hasSuffix("!") || before.hasSuffix("?")
                } ?? true
                if inner || !startOfSentence { casing[word.lowercased()] = casing[word.lowercased()] ?? word }
            }
        }
        guard !casing.isEmpty else { return title }
        var out: [String] = []
        for (i, part) in title.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            let p = String(part)
            let core = p.trimmingCharacters(in: CharacterSet(charactersIn: ",;()"))
            if let fixed = casing[core.lowercased()], fixed != core {
                out.append(p.replacingOccurrences(of: core, with: i == 0 ? fixed.prefix(1).uppercased() + fixed.dropFirst() : fixed))
            } else {
                out.append(p)
            }
        }
        return out.joined(separator: " ")
    }

    /// A file-system-safe base name: no slashes, colons, control characters or leading dots; at most 120 characters.
    public static func safeBase(_ raw: String, maxLength: Int = maxBaseLength) -> String {
        var t = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        t = String(t.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix(".") { t.removeFirst() }
        t = t.trimmingCharacters(in: .whitespaces)
        if t.count > maxLength {
            t = String(t.prefix(maxLength))
            if let space = t.lastIndex(of: " "), t.distance(from: t.startIndex, to: space) > maxLength / 2 { t = String(t[..<space]) }
        }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .-,;"))
        return t
    }

    /// Base plus the original extension, kept within the 255-byte limit.
    public static func fileName(base: String, extension ext: String) -> String {
        var b = base
        let suffix = ext.isEmpty ? "" : "." + ext
        while !b.isEmpty, (b + suffix).utf8.count > 255 { b.removeLast() }
        return b + suffix
    }

    /// "Report" → "Report 2" (and "Report 2" → "Report 3"), for a name that is taken.
    public static func numbered(_ base: String, _ n: Int) -> String { n <= 1 ? base : "\(base) \(n)" }

    /// One folder name from a template part. Empty, "." and ".." come back nil.
    public static func safeComponent(_ raw: String) -> String? {
        let t = safeBase(raw, maxLength: 80)
        return t.isEmpty || t == "." || t == ".." ? nil : t
    }

    /// A tag from a template: trimmed, no newlines, at most 40 characters.
    public static func safeTag(_ raw: String) -> String? {
        let t = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(40))
    }
}
