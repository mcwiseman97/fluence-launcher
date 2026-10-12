import AppKit
import FluenceTools
import Observation

/// One line in the palette: something that can be done with the text, and what it would produce.
struct TextActionRow: Identifiable, Hashable {
    enum Kind { case typos, answer, transform, utility }
    var id: String
    var kind: Kind
    var title: String
    var detail: String?
    var symbol: String
    var category: String
    var keywords: [String] = []
    /// The text that replaces the selection or gets copied. Nil for utilities that do something else.
    var result: String?
}

/// What the palette and the bar show for one piece of text.
@MainActor
@Observable
final class TextActionsModel {
    let source: SelectedText?
    private(set) var text: String
    var query = ""
    var selection = 0
    private(set) var rows: [TextActionRow] = []
    private(set) var typoFix: SpellFixer.Result?

    /// Closes the surface this model is shown on.
    @ObservationIgnored var close: () -> Void = {}

    init(text: String, source: SelectedText? = nil) {
        self.source = source
        self.text = text
        rebuild()
    }

    var canReplace: Bool { source?.canReplace ?? false }

    func setText(_ newText: String) {
        guard newText != text else { return }
        text = newText
        rebuild()
    }

    var homeCurrencies: [String] {
        (UserDefaults.standard.string(forKey: TextActionsSettings.currenciesKey) ?? "")
            .split(whereSeparator: { !$0.isLetter }).map { String($0).lowercased() }
    }

    private func rebuild() {
        var built: [TextActionRow] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { rows = []; typoFix = nil; return }

        // Spelling first: the point of the feature for most people.
        let fix = trimmed.count <= 20_000 ? SpellFixer.fix(text) : SpellFixer.Result(text: text, fixes: [])
        if fix.text != text, !fix.fixes.isEmpty {
            typoFix = fix
            let summary = fix.fixes.prefix(3).map { "\($0.from) → \($0.to)" }.joined(separator: ", ")
            built.append(TextActionRow(id: "typos", kind: .typos, title: "Fix spelling", detail: summary + (fix.fixes.count > 3 ? " …" : ""),
                                       symbol: "wand.and.stars", category: "Spelling", keywords: ["typo", "typos", "spell", "correct", "autocorrect", "mistakes"],
                                       result: fix.text))
        } else {
            typoFix = nil
        }

        for answer in TextAnswers.answers(for: text, homeCurrencies: homeCurrencies) {
            built.append(TextActionRow(id: "answer-" + answer.id, kind: .answer, title: answer.title, detail: answer.detail,
                                       symbol: answer.id.hasPrefix("cur-") ? "dollarsign.arrow.circlepath" : "equal.circle",
                                       category: "Answers", keywords: [], result: answer.text))
        }

        for (action, result) in TextActionCatalog.available(for: text) {
            built.append(TextActionRow(id: "action-" + action.id, kind: .transform, title: action.title,
                                       detail: Self.preview(result), symbol: action.symbol, category: action.category,
                                       keywords: action.keywords, result: result))
        }

        // Things that don't change the text.
        let single = trimmed.count <= 200 && !trimmed.contains("\n")
        built.append(TextActionRow(id: "util-search", kind: .utility, title: "Search the web", detail: single ? trimmed : nil,
                                   symbol: "magnifyingglass", category: "Look up", keywords: ["google", "find", "web"]))
        if single, trimmed.split(separator: " ").count <= 3 {
            built.append(TextActionRow(id: "util-define", kind: .utility, title: "Look up in Dictionary", detail: trimmed,
                                       symbol: "character.book.closed", category: "Look up", keywords: ["define", "meaning", "definition"]))
        }
        if let url = Self.link(in: trimmed) {
            built.append(TextActionRow(id: "util-open", kind: .utility, title: "Open link", detail: url.absoluteString,
                                       symbol: "safari", category: "Look up", keywords: ["url", "browser", "website"]))
        }
        built.append(TextActionRow(id: "util-ai", kind: .utility, title: "Ask AI about this", detail: nil,
                                   symbol: "sparkles", category: "Look up", keywords: ["chat", "explain", "summarize", "rewrite", "translate"]))
        rows = built
        selection = 0
    }

    private static func preview(_ result: String) -> String {
        let flat = result.replacingOccurrences(of: "\n", with: " ⏎ ")
        return flat.count > 60 ? String(flat.prefix(60)) + "…" : flat
    }

    static func link(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(location: 0, length: (text as NSString).length)
        guard let match = detector?.firstMatch(in: text, options: [], range: range), match.range.length >= text.count - 2 else { return nil }
        return match.url
    }

    /// Rows matching the query, best first. Empty query keeps the natural order.
    var visibleRows: [TextActionRow] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return rows }
        func score(_ row: TextActionRow) -> Int? {
            let title = row.title.lowercased()
            if title.hasPrefix(needle) { return 0 }
            if title.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { return 1 }
            if title.contains(needle) { return 2 }
            if row.keywords.contains(where: { $0.lowercased().hasPrefix(needle) }) { return 3 }
            if row.keywords.contains(where: { $0.lowercased().contains(needle) }) { return 4 }
            if row.category.lowercased().contains(needle) { return 5 }
            return nil
        }
        return rows.compactMap { row in score(row).map { (row, $0) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }
}
