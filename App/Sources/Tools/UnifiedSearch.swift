import AppKit
import FluenceApps
import FluenceData
import SwiftData
import SwiftUI

/// One ranked list over clipboard history, snippets, notes and files. Clipboard and notes are searched in the
/// database (not loaded and filtered in memory); files come from Spotlight inside the folders chosen for file search.
@MainActor
@Observable
final class UnifiedSearchModel {
    let files = FileSearcher(resultLimit: 8)
    @ObservationIgnored private var lastQuery = ""

    init() { files.scopeProvider = { ScopeStore.shared.scope } }

    func setQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != lastQuery else { return }
        lastQuery = trimmed
        files.search(trimmed)
    }

    private static func rank(_ title: String, _ needle: String) -> Int {
        let lower = title.lowercased(), n = needle.lowercased()
        if lower == n { return 0 }
        if lower.hasPrefix(n) { return 1 }
        if lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(n) }) { return 2 }
        return lower.contains(n) ? 3 : 4
    }

    func items(for query: String, dismiss: @escaping () -> Void) -> [ToolItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 2 else { return [] }
        setQuery(needle)
        var scored: [(rank: Int, item: ToolItem)] = []

        if let container = AppDelegate.shared?.dataContainer {
            let context = ModelContext(container)
            var clips = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.preview.localizedStandardContains(needle) },
                                                        sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
            clips.fetchLimit = 6
            clips.propertiesToFetch = [\.id, \.kind, \.preview, \.createdAt]
            for entry in (try? context.fetch(clips)) ?? [] where entry.kind == "text" {
                let id = entry.id
                scored.append((Self.rank(entry.preview, needle) + 1, ToolItem(id: "clip-" + id.uuidString, title: String(entry.preview.prefix(120)),
                                                                           subtitle: "Clipboard · ↩ copies", icon: .symbol("doc.on.clipboard")) {
                    let fresh = ModelContext(container)
                    var one = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.id == id })
                    one.fetchLimit = 1
                    if let text = (try? fresh.fetch(one))?.first?.text { copyToPasteboard(text) }
                    dismiss()
                }))
            }
            var snippets = FetchDescriptor<Snippet>(predicate: #Predicate {
                $0.name.localizedStandardContains(needle) || $0.keyword.localizedStandardContains(needle) || $0.text.localizedStandardContains(needle)
            })
            snippets.fetchLimit = 6
            for snippet in (try? context.fetch(snippets)) ?? [] {
                let text = snippet.text
                scored.append((Self.rank(snippet.name, needle), ToolItem(id: "snip-" + snippet.id.uuidString, title: snippet.name,
                                                                       subtitle: "Snippet · \(snippet.keyword) · ↩ copies", icon: .symbol("text.badge.plus")) {
                    copyToPasteboard(text); dismiss()
                }))
            }
            var notes = FetchDescriptor<Note>(predicate: #Predicate { $0.title.localizedStandardContains(needle) || $0.body.localizedStandardContains(needle) },
                                              sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
            notes.fetchLimit = 6
            for note in (try? context.fetch(notes)) ?? [] {
                scored.append((Self.rank(note.title, needle), ToolItem(id: "note-" + note.id.uuidString, title: note.title,
                                                                     subtitle: "Note · ↩ opens Notes", icon: .symbol("note.text")) {
                    AppDelegate.shared?.openTool("notes", immediately: true)
                }))
            }
        }

        if ToolSettings.shared.isEnabled(.canvas), CanvasKeychain.hasToken {
            CanvasStore.shared.loadIfNeeded()
            for hit in CanvasStore.shared.search(needle, limit: 5) {
                scored.append((Self.rank(hit.title, needle) + 1, ToolItem(id: "canvas-" + hit.id, title: hit.title, subtitle: "Canvas · " + hit.subtitle + " · ↩ opens Canvas",
                                                                       icon: .symbol("graduationcap")) {
                    AppDelegate.shared?.openTool("canvas", immediately: true)
                }))
            }
        }

        for hit in files.results.prefix(8) {
            let url = hit.url
            scored.append((Self.rank(hit.name, needle) + 1, ToolItem(id: "file-" + hit.id, title: hit.name,
                                                                  subtitle: "File · " + url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                                                                  icon: .image(FileIconCache.icon(for: url))) {
                NSWorkspace.shared.open(url); dismiss()
            }))
        }
        return scored.sorted { $0.rank < $1.rank }.map(\.item)
    }
}

struct UnifiedSearchScreen: View {
    let dismiss: () -> Void
    @State private var model = UnifiedSearchModel()

    var body: some View {
        ItemListScreen(prompt: "Search clipboard, snippets, notes and files", empty: "Type at least two letters",
                       leading: "Best matches first", refresh: .milliseconds(400)) { query in
            model.items(for: query, dismiss: dismiss)
        }
        .onDisappear { model.files.cancel() }
    }
}

extension LauncherTool {
    @MainActor static let unifiedSearch = LauncherTool(
        id: "unified-search", title: "Search Everything", summary: "One list over clipboard, snippets, notes and files",
        symbol: "magnifyingglass.circle", tint: .blue, keywords: ["search everything", "find anything", "unified", "everything"],
        screen: { dismiss in AnyView(UnifiedSearchScreen(dismiss: dismiss)) }
    )
}
