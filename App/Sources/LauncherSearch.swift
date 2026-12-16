import FluenceApps
import FluenceExtensions
import Foundation

/// The root list's search: builds the catalog once, keeps it until something it
/// was built from changes, and ranks it as the user types.
@MainActor
final class LauncherSearch {
    /// Everything the catalog is built from. Reading it while a view renders also
    /// makes the view follow these values. Comparing unchanged collections is
    /// instant because they share storage with the previous copy.
    struct Inputs: Equatable {
        var apps: [AppEntry]
        var extensions: [ExtensionManifest]
        var toolOverrides: [String: Bool]
        var systemCommands: [SystemCommand]
        var scripts: [ScriptCommand]
        var shortcuts: [String]
        var disabled: Set<String>
        var aliases: [String: String]

        @MainActor
        static func current(apps: AppIndex, extensions: ExtensionManager, disabled: Set<String>) -> Inputs {
            let tools = ToolSettings.shared
            return Inputs(
                apps: apps.apps,
                extensions: extensions.extensions,
                toolOverrides: tools.overrides,
                systemCommands: tools.isEnabled(.system) ? SystemCommand.allCases.filter(\.isShown) : [],
                scripts: ScriptLibrary.shared.commands,
                shortcuts: tools.isEnabled(.appleShortcuts) ? ShortcutsLibrary.shared.names : [],
                disabled: disabled,
                aliases: ShortcutStore.shared.aliases
            )
        }
    }

    private var inputs: Inputs?
    private var ranker = ResultRanker(catalog: SearchCatalog([]))
    /// The row each catalog item stands for, in catalog order.
    private var rows: [LauncherResult] = []
    private var usage = UsageSnapshot()

    func results(for query: String, inputs: Inputs, usage: UsageSnapshot, limit: Int) -> [LauncherResult] {
        if inputs != self.inputs { rebuild(from: inputs) }
        if usage != self.usage {
            self.usage = usage
            ranker.releaseTopRow()
        }
        return ranker.rank(query, usage: usage, limit: limit).map { rows[$0.index] }
    }

    private func rebuild(from inputs: Inputs) {
        self.inputs = inputs
        var items: [SearchItem] = []
        var rows: [LauncherResult] = []
        var seen = Set<String>()

        func add(
            _ row: LauncherResult, _ kind: SearchItem.Kind, keywords: [String] = [], alias: String = "",
            browsing: SearchItem.Browsing = .always, searchable: Bool = true
        ) {
            guard seen.insert(row.id).inserted else { return }
            items.append(SearchItem(
                id: row.id, title: row.title, kind: kind, keywords: keywords, alias: alias,
                browsing: browsing, isSearchable: searchable
            ))
            rows.append(row)
        }

        for app in inputs.apps where !inputs.disabled.contains(app.launcherID) {
            add(.app(app), .app)
        }
        for manifest in inputs.extensions where !inputs.disabled.contains("command:" + manifest.id) {
            for command in manifest.resolvedCommands {
                add(.command(manifest, command), .extensionCommand, keywords: command.keywords ?? [])
            }
        }
        for tool in ToolRegistry.tools where ToolSettings.shared.isEnabled(tool) {
            add(.tool(tool), .tool, keywords: tool.keywords, alias: inputs.aliases[tool.id] ?? "",
                searchable: tool.listedInSearch)
        }
        // Power commands stay out of the browsing list until you use or favorite one; typing finds them.
        for command in inputs.systemCommands {
            add(.system(command), .system, keywords: command.aliases, browsing: .onceUsedOrFavorite)
        }
        for command in inputs.scripts {
            add(.script(command), .script, keywords: command.keywords)
        }
        // Apple Shortcuts are found by typing their names; the full list lives in the Shortcuts tool.
        for name in inputs.shortcuts {
            add(.shortcut(name), .shortcut, browsing: .never)
        }

        self.rows = rows
        ranker = ResultRanker(catalog: SearchCatalog(items))
    }
}
