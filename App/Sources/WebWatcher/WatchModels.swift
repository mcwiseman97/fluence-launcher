import Foundation

enum WatchTarget: String, Codable, CaseIterable, Sendable {
    case page, element
    var title: String { self == .page ? "Whole page" : "One element (CSS selector)" }
}

enum WatchCondition: String, Codable, CaseIterable, Sendable {
    case anyChange, newItems, appears, disappears, below, above, down
    var title: String {
        switch self {
        case .anyChange: "Anything changes"
        case .newItems: "New items appear"
        case .appears: "Text appears"
        case .disappears: "Text disappears"
        case .below: "Number drops below"
        case .above: "Number rises above"
        case .down: "Site goes down or comes back"
        }
    }
    var needsValue: Bool { self == .appears || self == .disappears || self == .below || self == .above }
    var valueIsNumber: Bool { self == .below || self == .above }
}

enum WatchHealth: String, Codable, Sendable { case unchecked, ok, failing }

struct WatchVersion: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var date: Date
    var text: String
    var summary: String
}

struct Watch: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var url = ""
    var target = WatchTarget.page
    var selector = ""
    var condition = WatchCondition.anyChange
    var value = ""
    var renderScripts = false
    var intervalMinutes = 30
    var enabled = true
    /// Lines matching this regular expression are ignored (a clock, a visitor counter).
    var ignorePattern = ""
    /// Name of an extra request header (for a page behind a token). Its value lives in the Keychain, never in this file.
    var headerName = ""
    var createdAt = Date()

    // State
    var lastCheck: Date?
    var lastChange: Date?
    var health = WatchHealth.unchecked
    var lastError: String?
    var lastStatusCode: Int?
    var lastDurationMs: Int?
    var consecutiveFailures = 0
    var isDown = false
    var current = ""
    var currentMatches = 0
    var unread = false
    var latestSummary = ""
    var versions: [WatchVersion] = []

    var host: String { URL(string: url)?.host ?? url }
    var displayName: String { name.isEmpty ? host : name }

    var effectiveInterval: Int { max(condition == .down ? 1 : 5, intervalMinutes) }
}

/// What a check found, compared with the last one.
struct WatchOutcome: Sendable, Equatable {
    var changed: Bool            // the watched text is different
    var alert: String?           // set when the user's condition was met
    var summary: String          // always filled when `changed`
}

enum WatchEvaluator {
    static func normalized(_ text: String, ignore: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !ignore.isEmpty, let regex = try? NSRegularExpression(pattern: ignore) else { return lines.joined(separator: "\n") }
        return lines.filter { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) == nil }.joined(separator: "\n")
    }

    /// Compares the previous and current text under the watch's condition. The first reading is a baseline and never alerts.
    static func evaluate(_ watch: Watch, old: String?, new: String) -> WatchOutcome {
        guard let old else { return WatchOutcome(changed: false, alert: nil, summary: "First reading saved.") }
        let changed = old != new
        let summary = changed ? describe(old: old, new: new) : "No change."
        switch watch.condition {
        case .down:
            return WatchOutcome(changed: changed, alert: nil, summary: summary)
        case .anyChange:
            return WatchOutcome(changed: changed, alert: changed ? summary : nil, summary: summary)
        case .newItems:
            let before = Set(old.split(separator: "\n").map(String.init))
            let fresh = new.split(separator: "\n").map(String.init).filter { !before.contains($0) }
            guard !fresh.isEmpty else { return WatchOutcome(changed: changed, alert: nil, summary: summary) }
            let head = fresh[0].count > 90 ? String(fresh[0].prefix(90)) + "…" : fresh[0]
            return WatchOutcome(changed: true, alert: fresh.count == 1 ? "New: \(head)" : "\(fresh.count) new items. First: \(head)", summary: summary)
        case .appears, .disappears:
            let needle = watch.value
            guard !needle.isEmpty else { return WatchOutcome(changed: changed, alert: nil, summary: summary) }
            let was = old.localizedCaseInsensitiveContains(needle), now = new.localizedCaseInsensitiveContains(needle)
            if watch.condition == .appears, !was, now { return WatchOutcome(changed: changed, alert: "“\(needle)” appeared on the page.", summary: summary) }
            if watch.condition == .disappears, was, !now { return WatchOutcome(changed: changed, alert: "“\(needle)” is gone from the page.", summary: summary) }
            return WatchOutcome(changed: changed, alert: nil, summary: summary)
        case .below, .above:
            guard let limit = NumberParser.parse(watch.value), let after = NumberParser.parse(new) else { return WatchOutcome(changed: changed, alert: nil, summary: summary) }
            let before = NumberParser.parse(old)
            let wasMet = before.map { watch.condition == .below ? $0 < limit : $0 > limit } ?? false
            let isMet = watch.condition == .below ? after < limit : after > limit
            guard isMet, !wasMet else { return WatchOutcome(changed: changed, alert: nil, summary: summary) }
            let verb = watch.condition == .below ? "dropped below" : "rose above"
            return WatchOutcome(changed: changed, alert: "Now \(NumberParser.format(after)), which \(verb) \(NumberParser.format(limit)).", summary: summary)
        }
    }

    static func describe(old: String, new: String) -> String {
        if let a = NumberParser.parse(old), let b = NumberParser.parse(new), !old.contains("\n"), !new.contains("\n") {
            return "\(NumberParser.format(a)) → \(NumberParser.format(b))"
        }
        let diff = TextDiff.compare(old, new)
        let added = diff.filter { $0.kind == .added }.count, removed = diff.filter { $0.kind == .removed }.count
        if !old.contains("\n"), !new.contains("\n"), old.count < 140, new.count < 140 { return "“\(old)” → “\(new)”" }
        return "\(added) added, \(removed) removed"
    }
}

enum NumberParser {
    /// The first number in a piece of text: "$1,299.99" → 1299.99, "1.299,99 €" → 1299.99, "In stock (12)" → 12.
    static func parse(_ text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: #"[-+]?\d[\d.,  ]*\d|\d"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return nil }
        var token = String(text[range]).replacingOccurrences(of: "\u{202F}", with: "").replacingOccurrences(of: "\u{00A0}", with: "")
        let lastDot = token.lastIndex(of: "."), lastComma = token.lastIndex(of: ",")
        switch (lastDot, lastComma) {
        case let (dot?, comma?):
            if dot > comma { token = token.replacingOccurrences(of: ",", with: "") }
            else { token = token.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        case let (nil, comma?):
            let digitsAfter = token.distance(from: comma, to: token.endIndex) - 1
            let commas = token.filter { $0 == "," }.count
            if commas == 1 && digitsAfter != 3 { token = token.replacingOccurrences(of: ",", with: ".") }
            else { token = token.replacingOccurrences(of: ",", with: "") }
        case let (dot?, nil):
            _ = dot
            if token.filter({ $0 == "." }).count > 1 { token = token.replacingOccurrences(of: ".", with: "") }
        default: break
        }
        return Double(token)
    }

    static func format(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e9 ? String(format: "%.0f", value) : String(format: "%.2f", value)
    }
}

// MARK: - Diff

struct DiffPart: Identifiable, Sendable {
    enum Kind: Sendable { case same, added, removed }
    var id = UUID()
    var kind: Kind
    var text: String
}

enum TextDiff {
    /// Line by line, or word by word when both sides are a single short line. Capped so a huge page can't stall the app.
    static func compare(_ old: String, _ new: String) -> [DiffPart] {
        let wordMode = !old.contains("\n") && !new.contains("\n")
        let a = tokens(old, words: wordMode), b = tokens(new, words: wordMode)
        guard a.count + b.count <= 6000 else {
            return [DiffPart(kind: .removed, text: "(\(a.count) lines before)"), DiffPart(kind: .added, text: "(\(b.count) lines now. Too large to compare line by line.)")]
        }
        let difference = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var parts: [DiffPart] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { parts.append(DiffPart(kind: .removed, text: a[i])); i += 1 }
            else if j < b.count, inserted.contains(j) { parts.append(DiffPart(kind: .added, text: b[j])); j += 1 }
            else if i < a.count, j < b.count { parts.append(DiffPart(kind: .same, text: a[i])); i += 1; j += 1 }
            else if i < a.count { parts.append(DiffPart(kind: .removed, text: a[i])); i += 1 }
            else { parts.append(DiffPart(kind: .added, text: b[j])); j += 1 }
        }
        return parts
    }

    private static func tokens(_ text: String, words: Bool) -> [String] {
        words ? text.split(separator: " ").map(String.init) : text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}
