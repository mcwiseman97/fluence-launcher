import AppKit
import FluenceTools
import Observation

/// Every global shortcut and tool alias, in one place. Shortcuts are checked against each
/// other and against macOS's own before they are saved; saved values apply immediately.
@MainActor
@Observable
final class ShortcutStore {
    static let shared = ShortcutStore()
    static let launcherID = "launcher"
    private static let bindingsKey = "shortcutBindings"
    private static let aliasesKey = "toolAliases"

    private(set) var map: ShortcutMap
    private(set) var aliases: [String: String]
    /// Shortcuts macOS refused (another app already owns them), by feature id.
    var failures: [String: String] = [:]
    /// While a recorder is waiting for keys, the real shortcuts are released so pressing one can be recorded.
    var isRecording = false { didSet { if isRecording != oldValue { onChange?() } } }
    @ObservationIgnored var onChange: (() -> Void)?

    private let defaults = UserDefaults.standard

    init() {
        var loaded = defaults.data(forKey: Self.bindingsKey).flatMap { try? JSONDecoder().decode(ShortcutMap.self, from: $0) } ?? ShortcutMap()
        // Carry over the older preset choice.
        if loaded.bindings[Self.launcherID] == nil, let raw = defaults.string(forKey: HotKeyPreset.storageKey),
           let preset = HotKeyPreset(rawValue: raw) {
            var modifiers: Shortcut.Modifier = []
            if preset.modifiers.contains(.command) { modifiers.insert(.command) }
            if preset.modifiers.contains(.option) { modifiers.insert(.option) }
            if preset.modifiers.contains(.control) { modifiers.insert(.control) }
            if preset.modifiers.contains(.shift) { modifiers.insert(.shift) }
            loaded.bindings[Self.launcherID] = Shortcut(keyCode: preset.keyCode, modifiers: modifiers)
        }
        map = loaded
        aliases = defaults.dictionary(forKey: Self.aliasesKey) as? [String: String] ?? [:]
    }

    // MARK: Shortcuts

    var launcherShortcut: Shortcut { map.bindings[Self.launcherID] ?? .optionSpace }

    func shortcut(for id: String) -> Shortcut? {
        id == Self.launcherID ? launcherShortcut : map.bindings[id]
    }

    /// Feature id → name, for conflict messages.
    var titles: [String: String] {
        var result = [Self.launcherID: "Open the launcher"]
        for tool in ToolRegistry.tools { result[Self.toolKey(tool.id)] = tool.title }
        for action in WindowShortcut.all { result[action.key] = "Window: " + action.title }
        result.merge(NotchController.shortcutTitles) { current, _ in current }
        result.merge(SwipePadService.shortcutTitles) { current, _ in current }
        result.merge(FluenceDockController.shortcutTitles) { current, _ in current }
        return result
    }

    static func toolKey(_ toolID: String) -> String { "tool:" + toolID }

    /// Saves `shortcut` for `id` (nil clears it). Returns the problem instead of saving when there is one.
    @discardableResult
    func set(_ shortcut: Shortcut?, for id: String) -> ShortcutIssue? {
        if let shortcut {
            // The launcher's own default may be reassigned freely; everything else is checked against the map.
            var effective = map
            if effective.bindings[Self.launcherID] == nil { effective.bindings[Self.launcherID] = .optionSpace }
            if let issue = effective.issue(for: shortcut, assignedTo: id, titles: titles) { return issue }
            map.bindings[id] = shortcut
        } else if id == Self.launcherID {
            map.bindings[id] = nil   // back to the default
        } else {
            map.bindings[id] = nil
        }
        failures[id] = nil
        persist()
        return nil
    }

    func resetLauncher() { set(nil, for: Self.launcherID) }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(map), forKey: Self.bindingsKey)
        onChange?()
    }

    // MARK: Aliases

    func alias(for toolID: String) -> String { aliases[toolID] ?? "" }

    /// Every name that already finds something, lowercased, with its owner's title.
    private var takenNames: [String: String] {
        var taken: [String: String] = [:]
        for tool in ToolRegistry.tools {
            for name in tool.aliases { taken[AliasRules.normalized(name)] = tool.id }
        }
        for (toolID, alias) in aliases { taken[AliasRules.normalized(alias)] = toolID }
        return taken
    }

    /// Saves a short name for a tool. Returns why it can't be used, if it can't.
    @discardableResult
    func setAlias(_ alias: String, for toolID: String) -> String? {
        let titles = Dictionary(uniqueKeysWithValues: ToolRegistry.tools.map { ($0.id, $0.title) })
        if let problem = AliasRules.problem(for: alias, id: toolID, taken: takenNames, titles: titles) { return problem }
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { aliases[toolID] = nil } else { aliases[toolID] = name }
        defaults.set(aliases, forKey: Self.aliasesKey)
        return nil
    }
}

/// One window action that can have its own global shortcut: a layout, Restore, or Move to Next Display.
struct WindowShortcut: Identifiable {
    let key: String
    let title: String
    let symbol: String
    let layout: WindowLayout?
    var id: String { key }

    static let all: [WindowShortcut] = WindowLayout.allCases.map {
        WindowShortcut(key: "window:" + $0.rawValue, title: $0.rawValue, symbol: $0.symbol, layout: $0)
    } + [
        WindowShortcut(key: "window:restore", title: "Restore Previous Size", symbol: "arrow.uturn.backward", layout: nil),
        WindowShortcut(key: "window:next-display", title: "Move to Next Display", symbol: "rectangle.2.swap", layout: nil),
    ]

    /// Applies the action to the front app's window. Returns a message when it couldn't.
    @MainActor func perform() -> String? {
        if let layout { return WindowManager.apply(layout) }
        return key == "window:restore" ? WindowManager.restore() : WindowManager.moveToNextDisplay()
    }
}
