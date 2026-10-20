import AppKit
import Foundation

/// Turns a finger's path across the keyboard into the word it most likely spells.
///
/// Each candidate word has an ideal path through its letters' key centres. The finger's path and each ideal path are
/// resampled to the same number of points and compared point by point; closer paths win, and common words get a small
/// head start so "the" beats "thy" when the two are about equally close.
final class SwipeDecoder: @unchecked Sendable {
    static let shared = SwipeDecoder()

    /// Width of the trackpad divided by its height. Distances are measured with the height as 1 so a key's shape is
    /// roughly what it is under the finger (tall and narrow), not what it is in the 0…1 square.
    static let aspect = 1.6
    private static let samples = 48

    struct Point { var x: Float; var y: Float }
    private struct Entry { let word: String; let rank: Int; let first: Point; let last: Point; let path: [Point]; let length: Float }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var loaded = false
    var wordCount: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

    /// Reads the word list and lays out every word's path. Takes a fraction of a second; safe to call repeatedly.
    func load() {
        lock.lock()
        if loaded { lock.unlock(); return }
        loaded = true
        lock.unlock()
        guard let url = Bundle.main.url(forResource: "words", withExtension: "txt", subdirectory: "SwipePad"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var built: [Entry] = []
        var known = Set<String>()
        for (rank, word) in text.split(separator: "\n").enumerated() {
            guard let entry = Self.entry(for: String(word), rank: rank) else { continue }
            built.append(entry)
            known.insert(entry.word)
        }
        // Names and everyday words the general list lacks (brands, apps, texting), ranked as fairly common.
        if let extra = Bundle.main.url(forResource: "extras", withExtension: "txt", subdirectory: "SwipePad"),
           let more = try? String(contentsOf: extra, encoding: .utf8) {
            for word in more.split(separator: "\n") where !known.contains(String(word)) {
                if let entry = Self.entry(for: String(word), rank: 1500) { built.append(entry) }
            }
        }
        lock.lock(); entries = built; lock.unlock()
    }

    private static func centres() -> [Character: Point] {
        Dictionary(uniqueKeysWithValues: SwipeKeyboard.keys.map {
            (Character($0.letter.lowercased()), Point(x: Float($0.centerX * aspect), y: Float($0.centerY)))
        })
    }
    private static let keyCentres = centres()

    private static func entry(for word: String, rank: Int) -> Entry? {
        var points: [Point] = []
        var previous: Character?
        for letter in word {
            guard let centre = keyCentres[letter] else { return nil }
            // A doubled letter is one stop on the way (nobody wiggles over "l" twice).
            if letter != previous { points.append(centre) }
            previous = letter
        }
        guard let first = points.first, let last = points.last else { return nil }
        let length = pathLength(points)
        // A word of one repeated letter ("aa") has no path to follow; only the one-letter words are kept.
        guard points.count >= 2 || word.count == 1 else { return nil }
        let path = points.count >= 2 ? resample(points, to: samples) : [Point](repeating: first, count: samples)
        return Entry(word: word, rank: rank, first: first, last: last, path: path, length: length)
    }

    static func pathLength(_ points: [Point]) -> Float {
        zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
    }

    /// `count` points spaced evenly along the path.
    static func resample(_ points: [Point], to count: Int) -> [Point] {
        let total = pathLength(points)
        guard total > 0, points.count > 1 else { return [Point](repeating: points.first ?? Point(x: 0, y: 0), count: count) }
        let step = total / Float(count - 1)
        var result = [points[0]]
        var carried: Float = 0
        var previous = points[0]
        var index = 1
        while index < points.count, result.count < count {
            let next = points[index]
            let segment = hypot(next.x - previous.x, next.y - previous.y)
            if segment > 0, carried + segment >= step {
                let t = (step - carried) / segment
                let point = Point(x: previous.x + (next.x - previous.x) * t, y: previous.y + (next.y - previous.y) * t)
                result.append(point)
                previous = point
                carried = 0
            } else {
                carried += segment
                previous = next
                index += 1
            }
        }
        while result.count < count { result.append(points[points.count - 1]) }
        return result
    }

    /// A finger path in the keyboard's 0…1 square (y down) as measured points.
    static func measured(_ raw: [(x: Double, y: Double)]) -> [Point] {
        raw.map { Point(x: Float($0.x * aspect), y: Float($0.y)) }
    }

    /// How a word is written: "i" as "I", and the contractions typed without their apostrophe.
    private static let contractions = [
        "i": "I", "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't", "wont": "won't", "youre": "you're",
        "theyre": "they're", "thats": "that's", "whats": "what's", "didnt": "didn't", "doesnt": "doesn't", "isnt": "isn't",
        "arent": "aren't", "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't", "hadnt": "hadn't",
        "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't", "theres": "there's", "heres": "here's",
    ]
    static func display(_ word: String) -> String { contractions[word] ?? word }

    /// The most likely words for the path, best first. Empty when nothing is close enough.
    func decode(_ raw: [(x: Double, y: Double)], limit: Int = 3) -> [String] {
        let gesture = Self.measured(raw)
        guard let start = gesture.first, let end = gesture.last else { return [] }
        lock.lock(); let all = entries; lock.unlock()
        let length = Self.pathLength(gesture)
        let path = Self.resample(gesture, to: Self.samples)
        // The word's first and last letters must be near where the finger started and stopped.
        let reach: Float = 0.30
        var scored: [(cost: Float, word: String)] = []
        for entry in all {
            guard hypot(entry.first.x - start.x, entry.first.y - start.y) < reach,
                  hypot(entry.last.x - end.x, entry.last.y - end.y) < reach else { continue }
            var sum: Float = 0
            for index in 0..<Self.samples {
                sum += hypot(entry.path[index].x - path[index].x, entry.path[index].y - path[index].y)
            }
            let shape = sum / Float(Self.samples)
            let lengthMismatch = entry.length > 0.01 && length > 0.01 ? abs(log(length / entry.length)) : 0
            let cost = shape + 0.03 * lengthMismatch + 0.012 * log(Float(entry.rank) + 1)
            scored.append((cost, entry.word))
        }
        scored.sort { $0.cost < $1.cost }
        // Not even the best is anywhere near: the finger wandered, so type nothing rather than nonsense.
        guard let best = scored.first, best.cost < 0.42 else { return [] }
        return scored.prefix(limit).map { Self.display($0.word) }
    }
}

/// Types text into whatever app has the keyboard, as if from the keyboard.
enum SwipeTyper {
    @MainActor
    static func type(_ text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            let end = min(index + 16, units.count)
            var chunk = Array(units[index..<end])
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                event?.setIntegerValueField(.eventSourceUserData, value: SwipeGuard.marker)
                event?.post(tap: .cghidEventTap)
            }
            index = end
        }
    }

    /// Presses a key by its code: 51 is Delete, 36 is Return.
    @MainActor
    static func press(_ code: CGKeyCode, times: Int = 1) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<times {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                event?.setIntegerValueField(.eventSourceUserData, value: SwipeGuard.marker)
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}

/// `--swipepad-selftest`: draws sloppy paths for common words (corners cut, hands wobbling) and logs how often the
/// decoder gets them back.
enum SwipeDecoderSelfTest {
    static func run() {
        let decoder = SwipeDecoder.shared
        decoder.load()
        let words = (try? String(contentsOf: Bundle.main.url(forResource: "words", withExtension: "txt", subdirectory: "SwipePad")!, encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
        var generator = SystemRandomNumberGenerator()
        func gauss() -> Double {
            let u1 = Double.random(in: 0.0001...1, using: &generator), u2 = Double.random(in: 0...1, using: &generator)
            return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        }
        for word in ["youtube", "google", "hello"] {
            let path = word.compactMap { letter in SwipeKeyboard.keys.first { $0.letter.lowercased() == String(letter) }.map { (x: $0.centerX, y: $0.centerY) } }
            NSLog("swipepad-selftest: %@ -> %@", word, decoder.decode(path).joined(separator: ", "))
        }
        for noise in [0.5, 1.0] {
            var top1 = 0, top3 = 0, total = 0
            for word in words.prefix(3000) where word.count >= 3 {
                let centres: [(x: Double, y: Double)] = word.compactMap { letter in
                    SwipeKeyboard.keys.first { $0.letter.lowercased() == String(letter) }.map { (x: $0.centerX, y: $0.centerY) }
                }
                // Hands miss the key centre by up to about a third of a key; two of the three directions are scaled by `noise`.
                let waypoints = centres.map { (x: $0.x + gauss() * 0.03 * noise, y: $0.y + gauss() * 0.07 * noise) }
                var dense: [(x: Double, y: Double)] = []
                for (a, b) in zip(waypoints, waypoints.dropFirst()) {
                    for step in 0..<12 { let t = Double(step) / 12; dense.append((a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)) }
                }
                dense.append(waypoints[waypoints.count - 1])
                // Corner cutting: a moving average rounds the path off.
                let smooth = dense.indices.map { i -> (x: Double, y: Double) in
                    let range = max(0, i - 5)...min(dense.count - 1, i + 5)
                    return (range.map { dense[$0].x }.reduce(0, +) / Double(range.count), range.map { dense[$0].y }.reduce(0, +) / Double(range.count))
                }
                let result = decoder.decode(smooth)
                total += 1
                if result.first == word { top1 += 1 }
                if result.contains(word) { top3 += 1 }
            }
            NSLog("swipepad-selftest: noise %.1f words %d top1 %.1f%% top3 %.1f%% (list %d)", noise, total, 100 * Double(top1) / Double(max(total, 1)), 100 * Double(top3) / Double(max(total, 1)), decoder.wordCount)
        }
    }
}
