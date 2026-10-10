import Foundation

/// The "smart line" rules of Quick Notes. A line that says `math`, `sum`, `average`, `list`
/// or `to do` turns the lines below it (up to the next blank line) into something useful:
/// answers to sums, a total, bullets, or checkboxes.
public enum SmartNote {
    public enum Keyword: String, Sendable, CaseIterable {
        case math, sum, average, min, max, count, median, list, todo

        /// Words that start a block, spelled the way people type them.
        static let spellings: [String: Keyword] = [
            "math": .math, "calc": .math, "calculate": .math,
            "sum": .sum, "total": .sum,
            "average": .average, "avg": .average, "mean": .average,
            "min": .min, "minimum": .min, "max": .max, "maximum": .max,
            "count": .count, "median": .median,
            "list": .list, "bullets": .list,
            "todo": .todo, "to do": .todo, "to-do": .todo, "todos": .todo, "tasks": .todo, "checklist": .todo,
        ]

        public var isAggregate: Bool { [.sum, .average, .min, .max, .count, .median].contains(self) }
    }

    public enum Role: Equatable, Sendable {
        case normal
        case header(Keyword)
        case listItem
        case todo(done: Bool)
        case mathLine
    }

    public struct Line: Equatable, Sendable {
        /// The line's characters, without the line break (UTF-16 offsets into the whole text).
        public var range: NSRange
        public var text: String
        public var role: Role
        /// The answer shown at the right edge of the line, e.g. "= 14".
        public var result: String?
    }

    public static let bullet = "• ", unchecked = "☐ ", checked = "☑ "

    public static func keyword(of line: String) -> Keyword? {
        var t = line.trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasSuffix(":") { t.removeLast() }
        return Keyword.spellings[t.trimmingCharacters(in: .whitespaces)]
    }

    // MARK: Analysis

    public static func analyze(_ text: String) -> [Line] {
        let ns = text as NSString
        var lines: [Line] = []
        var location = 0
        while true {
            let full = ns.lineRange(for: NSRange(location: location, length: 0))
            var content = full
            while content.length > 0, [10, 13].contains(ns.character(at: content.location + content.length - 1)) { content.length -= 1 }
            lines.append(Line(range: content, text: ns.substring(with: content), role: .normal, result: nil))
            let next = full.location + full.length
            if next >= ns.length {
                // A trailing line break means one more, empty, line to type on.
                if full.length > 0, [10, 13].contains(ns.character(at: ns.length - 1)) {
                    lines.append(Line(range: NSRange(location: ns.length, length: 0), text: "", role: .normal, result: nil))
                }
                break
            }
            location = next
        }

        var block: Keyword?
        var headerIndex = 0
        var numbers: [Double] = []
        var variables: [String: Double] = [:]

        func finish() {
            guard let block, block.isAggregate, !numbers.isEmpty || block == .count else { return }
            lines[headerIndex].result = "= " + InlineMath.format(aggregate(block, numbers))
        }

        for index in lines.indices {
            let text = lines[index].text
            if text.trimmingCharacters(in: .whitespaces).isEmpty { finish(); block = nil; numbers = []; continue }
            if let kw = keyword(of: text) {
                finish()
                block = kw; headerIndex = index; numbers = []
                lines[index].role = .header(kw)
                continue
            }
            guard let current = block else { continue }
            switch current {
            case .math:
                if let answer = evaluateMathLine(text, variables: &variables) {
                    lines[index].role = .mathLine
                    lines[index].result = answer
                }
            case .sum, .average, .min, .max, .count, .median:
                if let value = number(in: text) { numbers.append(value) }
            case .list:
                if isBullet(text) { lines[index].role = .listItem }
            case .todo:
                if let done = todoState(text) { lines[index].role = .todo(done: done) }
            }
        }
        finish()
        return lines
    }

    static func aggregate(_ kind: Keyword, _ values: [Double]) -> Double {
        switch kind {
        case .sum: return values.reduce(0, +)
        case .average: return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        case .min: return values.min() ?? 0
        case .max: return values.max() ?? 0
        case .count: return Double(values.count)
        case .median:
            let s = values.sorted()
            guard !s.isEmpty else { return 0 }
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        default: return 0
        }
    }

    /// The value a line contributes to a total: its own sum if it is one ("12*3"), else the
    /// first number in it ("coffee $4.50", "1,200 rent").
    static func number(in text: String) -> Double? {
        if let answer = InlineMath.evaluate(text), let value = Double(answer.copyText) { return value }
        guard let match = text.firstMatch(of: /-?\d[\d,]*(\.\d+)?/) else { return nil }
        return Double(String(match.output.0).replacingOccurrences(of: ",", with: ""))
    }

    /// Understands `x = 5 * 2`, later lines that use `x`, and `ans` for the previous answer.
    static func evaluateMathLine(_ raw: String, variables: inout [String: Double]) -> String? {
        var expression = raw.trimmingCharacters(in: .whitespaces)
        var target: String?
        if let m = expression.firstMatch(of: /^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+)$/) {
            target = String(m.output.1).lowercased()
            expression = String(m.output.2)
        }
        for (name, value) in variables.sorted(by: { $0.key.count > $1.key.count }) {
            expression = expression.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", with: "(\(value))", options: [.regularExpression, .caseInsensitive])
        }
        // Inside a math block a bare number is an answer too ("price = 12.5").
        let bare = expression.trimmingCharacters(in: CharacterSet(charactersIn: "() ")).replacingOccurrences(of: ",", with: "")
        guard let answer = InlineMath.evaluate(expression) ?? Double(bare).map({ InlineResult(display: "= \(InlineMath.format($0))", copyText: InlineMath.format($0), caption: expression) }) else { return nil }
        let shown: String
        if answer.display.hasPrefix("= ") { shown = answer.display }
        else if let eq = answer.display.range(of: " = ") { shown = "= " + answer.display[eq.upperBound...] }
        else { shown = "= " + answer.copyText }
        if let value = Double(answer.copyText) {
            variables["ans"] = value
            if let target { variables[target] = value }
        }
        return shown
    }

    static func isBullet(_ text: String) -> Bool { text.hasPrefix(bullet) || text.hasPrefix("- ") || text.hasPrefix("* ") }

    static func todoState(_ text: String) -> Bool? {
        if text.hasPrefix(unchecked) || text.hasPrefix("[ ] ") { return false }
        if text.hasPrefix(checked) || text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return true }
        return nil
    }

    // MARK: Editing rules

    public struct Edit: Equatable, Sendable {
        public var range: NSRange
        public var replacement: String
        /// Where the caret goes afterwards (UTF-16 offset in the new text).
        public var caret: Int
    }

    private static func lineIndex(in lines: [Line], at caret: Int) -> Int? {
        lines.lastIndex { $0.range.location <= caret }.flatMap { caret <= lines[$0].range.location + lines[$0].range.length ? $0 : nil }
    }

    /// The block keyword that governs line `index`, found by walking up to the header.
    private static func blockKeyword(_ lines: [Line], _ index: Int) -> Keyword? {
        var i = index
        while i >= 0 {
            if lines[i].text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            if case .header(let kw) = lines[i].role { return kw }
            i -= 1
        }
        return nil
    }

    /// What pressing Return should do: continue a list or checklist with a new marker, or
    /// end it when the current item is empty. `nil` means "insert a plain line break".
    public static func returnEdit(text: String, caret: Int) -> Edit? {
        let lines = analyze(text)
        guard let i = lineIndex(in: lines, at: caret), let kw = blockKeyword(lines, i), kw == .list || kw == .todo else { return nil }
        let line = lines[i]
        let marker = kw == .list ? bullet : unchecked
        if case .header = line.role {
            guard caret == line.range.location + line.range.length else { return nil }
            return Edit(range: NSRange(location: caret, length: 0), replacement: "\n" + marker, caret: caret + 1 + marker.utf16.count)
        }
        guard let existing = markerPrefix(of: line.text) else { return nil }
        let rest = String(line.text.dropFirst(existing.count)).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty {
            // An empty item: Return ends the list and leaves a normal, empty line.
            return Edit(range: line.range, replacement: "", caret: line.range.location)
        }
        guard caret >= line.range.location + existing.utf16.count else { return nil }
        return Edit(range: NSRange(location: caret, length: 0), replacement: "\n" + marker, caret: caret + 1 + marker.utf16.count)
    }

    /// Backspace right after a bullet or checkbox removes the marker, going back to normal writing.
    public static func backspaceEdit(text: String, caret: Int) -> Edit? {
        let lines = analyze(text)
        guard let i = lineIndex(in: lines, at: caret) else { return nil }
        let line = lines[i]
        guard let marker = markerPrefix(of: line.text), marker != "- ", marker != "* ",
              caret == line.range.location + marker.utf16.count else { return nil }
        return Edit(range: NSRange(location: line.range.location, length: marker.utf16.count), replacement: "", caret: line.range.location)
    }

    /// Turns a checkbox on the caret's line on or off.
    public static func toggleTodo(text: String, caret: Int) -> Edit? {
        let lines = analyze(text)
        guard let i = lineIndex(in: lines, at: caret) else { return nil }
        let line = lines[i]
        guard let done = todoState(line.text) else { return nil }
        let markerLength = line.text.hasPrefix("[") ? 4 : unchecked.utf16.count
        let replacement = done ? unchecked : checked
        return Edit(range: NSRange(location: line.range.location, length: markerLength), replacement: replacement,
                    caret: caret - markerLength + replacement.utf16.count > line.range.location ? caret - markerLength + replacement.utf16.count : line.range.location + replacement.utf16.count)
    }

    static func markerPrefix(of text: String) -> String? {
        [bullet, unchecked, checked, "- ", "* ", "[ ] ", "[x] ", "[X] "].first { text.hasPrefix($0) }
    }
}
