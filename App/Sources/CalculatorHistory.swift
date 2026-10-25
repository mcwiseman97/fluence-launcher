import AppKit
import FluenceTools

/// The last few answers copied from the launcher's calculator. "ans" in a later sum stands for the newest, and
/// typing "calc history" lists them, so a number worked out earlier is one Return away.
@MainActor
enum CalculatorHistory {
    private struct Entry: Codable {
        var expression: String
        var display: String
        var copyText: String
        var date: Date
    }

    private static let key = "calculatorHistory"
    private static let limit = 30

    private static var entries: [Entry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
        }
    }

    /// Notes an answer that was copied or pasted. Repeating a calculation moves it back to the top.
    static func record(_ result: InlineResult) {
        guard !result.copyText.isEmpty else { return }
        var all = entries.filter { !($0.expression == result.expression && $0.copyText == result.copyText) }
        all.insert(Entry(expression: result.expression, display: result.display, copyText: result.copyText, date: Date()), at: 0)
        entries = Array(all.prefix(limit))
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    /// What the word "ans" stands for: the newest answer that is a plain number.
    static var lastValue: Double? {
        entries.lazy.compactMap { Double($0.copyText) }.first
    }

    static func isHistoryQuery(_ query: String) -> Bool {
        ["calc history", "calculator history", "math history", "calculation history"]
            .contains(query.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Rows for the history list, newest first.
    static var rows: [InlineResult] {
        let all = entries
        guard !all.isEmpty else {
            return [InlineResult(display: "No calculations yet", copyText: "", caption: "Answers you copy from the launcher show up here", symbol: "clock.arrow.circlepath")]
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return all.map { entry in
            InlineResult(display: entry.display, copyText: entry.copyText,
                         caption: "\(entry.expression) · \(formatter.localizedString(for: entry.date, relativeTo: Date()))",
                         symbol: "clock.arrow.circlepath", expression: entry.expression)
        }
    }
}
