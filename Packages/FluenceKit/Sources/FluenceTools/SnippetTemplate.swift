import Foundation

/// Placeholders a snippet can contain, filled in when it is copied:
/// `{date}` `{time}` `{datetime}` `{weekday}` `{clipboard}` `{uuid}`. `{cursor}` is removed.
public enum SnippetTemplate {
    public static let placeholders: [(token: String, meaning: String)] = [
        ("{date}", "Today, 2026-10-09"), ("{time}", "Now, 14:05"), ("{datetime}", "Date and time"), ("{weekday}", "Friday"),
        ("{clipboard}", "What is on the clipboard"), ("{uuid}", "A new UUID"),
    ]

    /// How `{date}` and `{time}` are written (Unicode date patterns).
    public struct Formats: Equatable, Sendable {
        public var date: String
        public var time: String
        public init(date: String = "yyyy-MM-dd", time: String = "HH:mm") {
            self.date = date
            self.time = time
        }
        public static let dateChoices: [(pattern: String, label: String)] = [
            ("yyyy-MM-dd", "2026-10-09"), ("MM/dd/yyyy", "10/09/2026"), ("dd/MM/yyyy", "09/10/2026"), ("MMM d, yyyy", "Oct 9, 2026"), ("d MMMM yyyy", "9 October 2026"),
        ]
        public static let timeChoices: [(pattern: String, label: String)] = [("HH:mm", "14:05 (24-hour)"), ("h:mm a", "2:05 PM (12-hour)")]
    }

    public static func expand(_ text: String, now: Date = Date(), clipboard: String = "", calendar: Calendar = .current,
                              formats: Formats = Formats()) -> String {
        func format(_ pattern: String) -> String {
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            return f.string(from: now)
        }
        var result = text
        let replacements: [(String, () -> String)] = [
            ("{datetime}", { format(formats.date + " " + formats.time) }), ("{date}", { format(formats.date) }), ("{time}", { format(formats.time) }),
            ("{weekday}", { format("EEEE") }), ("{clipboard}", { clipboard }), ("{uuid}", { UUID().uuidString }), ("{cursor}", { "" }),
        ]
        for (token, value) in replacements where result.contains(token) {
            // Computed once per token, so every {uuid} in one snippet gets the same value.
            result = result.replacingOccurrences(of: token, with: value())
        }
        return result
    }

    public static func usesPlaceholders(_ text: String) -> Bool { placeholders.contains { text.contains($0.token) } }
}
