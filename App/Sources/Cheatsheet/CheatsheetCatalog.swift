import SwiftUI
import FluenceTools

/// Where an entry sits in the Cheatsheet.
enum CheatSection: String, CaseIterable, Identifiable {
    case launcher, tools, ai, screenshots, windows, webDev, notch, dock, swipePad, gestures, typing, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .launcher: "Launcher"
        case .tools: "Tools"
        case .ai: "AI & Voice"
        case .screenshots: "Screenshots & Recording"
        case .windows: "Windows & Displays"
        case .webDev: "Web Dev"
        case .notch: "Fluence Notch"
        case .dock: "Fluence Dock"
        case .swipePad: "Swipe Pad"
        case .gestures: "Gestures & Triggers"
        case .typing: "Typing & Keys"
        case .other: "Other Shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .launcher: "command"
        case .tools: "square.grid.2x2"
        case .ai: "sparkles"
        case .screenshots: "camera.viewfinder"
        case .windows: "macwindow"
        case .webDev: "chevron.left.forwardslash.chevron.right"
        case .notch: "rectangle.topthird.inset.filled"
        case .dock: "dock.rectangle"
        case .swipePad: "hand.draw"
        case .gestures: "hand.point.up.left"
        case .typing: "keyboard"
        case .other: "ellipsis.circle"
        }
    }

    var tint: Color {
        switch self {
        case .launcher: .indigo
        case .tools: .blue
        case .ai: .purple
        case .screenshots: .pink
        case .windows: .teal
        case .webDev: .orange
        case .notch: .mint
        case .dock: .cyan
        case .swipePad: .green
        case .gestures: .red
        case .typing: .brown
        case .other: .gray
        }
    }
}

/// A trackpad, mouse or drawing gesture that does (or starts) something.
struct CheatGesture: Identifiable, Hashable {
    let id: String
    let text: String
    let symbol: String
    /// The shape of a drawn gesture, to show beside the words.
    var shape: [CGPoint]?
}

/// One thing the launcher can do, with the keys and gestures that reach it.
struct CheatEntry: Identifiable {
    let id: String
    var section: CheatSection
    var title: String
    var detail: String
    var symbol: String
    var tint: Color
    /// The feature's id in `ShortcutStore` when its global shortcut can be changed here.
    var shortcutID: String?
    /// Keys that can't be changed (they only work inside a window of ours, or are part of how a feature works).
    var fixedKeys: [[String]] = []
    var gestures: [CheatGesture] = []
    /// False when the feature is switched off, so its keys and gestures do nothing right now.
    var isOn = true
    /// The Settings page that holds this feature's options.
    var settingsPane: String?
    /// Extra words that find the entry.
    var searchTerms: [String] = []

    var hasKeys: Bool { shortcutID != nil || !fixedKeys.isEmpty }
}

/// Builds the Cheatsheet from what the app actually has: the tool registry, the shortcut store and the live state of every
/// gesture. Nothing here is typed out per tool, so a tool added to `ToolRegistry` appears (with its shortcut field) by itself.
@MainActor
enum CheatsheetCatalog {
    static func entries() -> [CheatEntry] {
        var result: [CheatEntry] = []
        var claimed = Set<String>()   // shortcut ids that already have an entry

        func add(_ entry: CheatEntry) {
            if let id = entry.shortcutID { claimed.insert(id) }
            result.append(entry)
        }

        let drawn = DrawnGestures.snapshot()

        // MARK: Launcher
        add(CheatEntry(
            id: "launcher", section: .launcher, title: "Open the launcher", detail: "Search apps, tools and commands from any app.",
            symbol: "command", tint: .indigo, shortcutID: ShortcutStore.launcherID,
            gestures: radialGestures(for: ["launcher"]), settingsPane: "shortcuts", searchTerms: ["search", "spotlight", "palette"]
        ))
        let inLauncher: [(String, String, String, [[String]], String)] = [
            ("move", "Move through results", "arrow.up.arrow.down", [["↑"], ["↓"]], "Up and down choose a result in the launcher."),
            ("run", "Open the selected result", "return", [["↩"]], "Runs the highlighted app, tool or command."),
            ("actions", "Actions for the selection", "ellipsis.circle", [["⌘", "K"]], "Opens the actions menu for the highlighted result."),
            ("favorite", "Favorite or unfavorite", "star", [["⌘", "D"]], "Pins the highlighted result near the top."),
            ("settings", "Open Settings", "gearshape", [["⌘", ","]], "Opens Settings from inside the launcher."),
            ("launcher-menu", "Launcher menu", "line.3.horizontal", [["⌘", "⇧", ","]], "Actions for the launcher itself."),
            ("back", "Go back or close", "chevron.backward", [["⎋"]], "Closes a menu, steps out of a tool, then closes the launcher."),
        ]
        for item in inLauncher {
            add(CheatEntry(id: "launcher-" + item.0, section: .launcher, title: item.1, detail: item.4,
                           symbol: item.2, tint: .indigo, fixedKeys: item.3, searchTerms: ["launcher"]))
        }
        for action in AppAction.allCases where action.shortcut != nil {
            add(CheatEntry(id: "app-action-" + action.rawValue, section: .launcher, title: action.title, detail: "On the highlighted app, from the ⌘K menu or directly.",
                           symbol: action.symbol, tint: action.isDestructive ? .red : .indigo, fixedKeys: [action.chip.map { String($0) }]))
        }

        // MARK: Tools
        let settings = ToolSettings.shared
        for tool in ToolRegistry.tools where tool.listedInSearch {
            var gestures = radialGestures(for: ["tool:" + tool.id] + (tool.id == "caffeine" ? ["caffeine"] : []))
            gestures += drawn.gestures(forTool: tool.id)
            if tool.id == "caffeine" { gestures += drawn.gestures { if case .toggleCaffeine = $0 { true } else { false } } }
            var keys: [[String]] = []
            switch tool.id {
            case "hop":
                if HopChord.shared.isEnabled {
                    gestures.append(CheatGesture(id: "hop-chord", text: "Press both ⌘ keys together", symbol: "command"))
                }
            case "window-switcher":
                if CommandTabService.shared.isEnabled { keys = [["⌘", "⇥"], ["⌘", "`"]] }
            case "shelf":
                if UserDefaults.standard.object(forKey: ShelfShake.enabledKey) as? Bool ?? true {
                    gestures.append(CheatGesture(id: "shelf-shake", text: "Drag a file and shake it", symbol: "arrow.left.and.right"))
                }
            default: break
            }
            var terms = tool.aliases
            let own = ShortcutStore.shared.alias(for: tool.id)
            if !own.isEmpty { terms.append(own) }
            add(CheatEntry(
                id: "tool:" + tool.id, section: section(for: tool), title: tool.title, detail: tool.summary,
                symbol: tool.symbol, tint: tool.tint, shortcutID: ShortcutStore.toolKey(tool.id), fixedKeys: keys,
                gestures: gestures, isOn: settings.isEnabled(tool), settingsPane: tool.hasSettingsPage ? "tool-" + tool.id : "shortcuts",
                searchTerms: terms
            ))
        }

        // MARK: Windows
        for action in WindowShortcut.all {
            var gestures = radialGestures(for: [action.layout.map { "layout:" + $0.rawValue } ?? (action.key == "window:restore" ? "restore" : "next-display")])
            if let layout = action.layout {
                gestures += titleBarGestures(for: "layout:" + layout.rawValue)
                if let zone = dragSnapZone(layout), DragSnap.shared.isEnabled {
                    gestures.append(CheatGesture(id: "snap-" + layout.rawValue, text: "Drag a window to \(zone)", symbol: "macwindow.badge.plus"))
                }
            } else if action.key == "window:restore" {
                gestures += titleBarGestures(for: "restore")
            }
            add(CheatEntry(
                id: action.key, section: .windows, title: action.title, detail: "Acts on the front window.", symbol: action.symbol,
                tint: .teal, shortcutID: action.key, gestures: gestures, isOn: settings.isEnabled(.windows),
                settingsPane: "tool-windows", searchTerms: ["window", "snap", "resize"]
            ))
        }

        // MARK: Fluence Notch
        let notchOn = NotchPreferences.shared.data.enabled
        var notchGestures = [CheatGesture(id: "notch-click", text: "Click the notch", symbol: "cursorarrow.click")]
        if NotchPreferences.shared.data.openOnHover {
            notchGestures.append(CheatGesture(id: "notch-hover", text: "Rest the pointer on the notch", symbol: "cursorarrow.motionlines"))
        }
        notchGestures.append(CheatGesture(id: "notch-swipe", text: "Two-finger swipe sideways on the open notch to turn pages", symbol: "hand.draw"))
        let notchSymbols = [NotchController.toggleShortcutID: "rectangle.topthird.inset.filled", NotchController.snoozeShortcutID: "moon.zzz",
                            NotchController.nextShortcutID: "chevron.right", NotchController.previousShortcutID: "chevron.left"]
        for id in [NotchController.toggleShortcutID, NotchController.snoozeShortcutID, NotchController.nextShortcutID, NotchController.previousShortcutID] {
            add(CheatEntry(
                id: id, section: .notch, title: shortTitle(NotchController.shortcutTitles[id] ?? id), detail: id == NotchController.toggleShortcutID
                    ? "Opens or closes the dashboard at the top of the screen." : "Fluence Notch.",
                symbol: notchSymbols[id] ?? "rectangle.topthird.inset.filled", tint: .mint, shortcutID: id,
                gestures: id == NotchController.toggleShortcutID ? notchGestures : [], isOn: notchOn, settingsPane: "notch"
            ))
        }

        // MARK: Fluence Dock
        let dockOn = FluenceDockController.shared.isEnabled
        add(CheatEntry(
            id: FluenceDockController.focusShortcutID, section: .dock, title: shortTitle(FluenceDockController.shortcutTitles[FluenceDockController.focusShortcutID] ?? "Control with the keyboard"),
            detail: "Puts the keyboard on the Dock so you can move, open and jump without the pointer.", symbol: "keyboard",
            tint: .cyan, shortcutID: FluenceDockController.focusShortcutID, isOn: dockOn, settingsPane: "fluence-dock"
        ))
        let dockKeys: [(String, String, String, [[String]], String)] = [
            ("move", "Move between tiles", "arrow.left.arrow.right", [["←"], ["→"]], "Use ↑ and ↓ on a Dock at the side of the screen."),
            ("tab", "Next or previous tile", "arrow.right.to.line", [["⇥"], ["⇧", "⇥"]], "Steps through the tiles."),
            ("open", "Open the tile", "return", [["↩"], ["Space"]], "Launches an app, opens a widget or folder."),
            ("jump", "Jump to a tile", "number", [["1"], ["…"], ["0"]], "A digit goes to that slot; a letter goes to the next name starting with it."),
            ("leave", "Give the keyboard back", "escape", [["⎋"]], "Leaves keyboard control."),
        ]
        for item in dockKeys {
            add(CheatEntry(id: "dock-key-" + item.0, section: .dock, title: item.1, detail: "While the Dock has the keyboard. " + item.4,
                           symbol: item.2, tint: .cyan, fixedKeys: item.3, isOn: dockOn, settingsPane: "fluence-dock"))
        }

        // MARK: Swipe Pad
        add(CheatEntry(
            id: SwipePadService.toggleShortcutID, section: .swipePad, title: shortTitle(SwipePadService.shortcutTitles[SwipePadService.toggleShortcutID] ?? "Enter or leave"),
            detail: "Turns the trackpad into a keyboard you write on by swiping across the letters.", symbol: "hand.draw", tint: .green,
            shortcutID: SwipePadService.toggleShortcutID,
            gestures: [CheatGesture(id: "swipepad-write", text: "Slide a finger across the letters to write a word", symbol: "scribble")],
            isOn: SwipePadService.shared.isEnabled, settingsPane: "swipe-pad", searchTerms: ["swipe", "typing", "trackpad keyboard"]
        ))

        // MARK: Gestures & triggers
        let radial = RadialModel.shared
        var radialTriggers: [CheatGesture] = []
        if radial.fourFingerClick {
            let word = radial.fingerCount == 3 ? "Three" : "Four"
            radialTriggers.append(CheatGesture(id: "radial-fingers", text: "\(word)-finger click on the trackpad", symbol: "hand.point.up.left.fill"))
        }
        if let button = radial.mouseButton {
            radialTriggers.append(CheatGesture(id: "radial-mouse", text: "Mouse button \(button + 1)", symbol: "computermouse"))
        }
        if radial.flickToChoose {
            radialTriggers.append(CheatGesture(id: "radial-flick", text: "Hold the click and flick toward a slice", symbol: "arrow.up.right"))
        }
        add(CheatEntry(
            id: "gesture-radial", section: .gestures, title: "Radial menu", detail: "A ring of actions opens at the pointer. Move onto a slice and let go. Slices are chosen in Settings.",
            symbol: "circle.hexagongrid", tint: .red, gestures: radialTriggers,
            isOn: radial.isEnabled && !radialTriggers.isEmpty, settingsPane: "radial", searchTerms: ["ring", "pie", "four finger"]
        ))
        add(CheatEntry(
            id: "gesture-draw", section: .gestures, title: "Draw a gesture", detail: "Hold ⌘ on its own and draw a shape you taught. It runs what you chose for it.",
            symbol: "scribble", tint: .red,
            gestures: [CheatGesture(id: "draw-cmd", text: "Hold ⌘ and draw with the pointer", symbol: "scribble")],
            isOn: GestureStore.shared.isEnabled && !GestureStore.shared.gestures.isEmpty, settingsPane: "gestures", searchTerms: ["draw", "shape", "trained"]
        ))
        for (index, gesture) in GestureStore.shared.gestures.enumerated() {
            add(CheatEntry(
                id: "drawn-" + gesture.id.uuidString, section: .gestures, title: gesture.action.title, detail: "A drawn gesture: hold ⌘ and draw this shape.",
                symbol: gesture.action.symbol, tint: .red,
                gestures: [CheatGesture(id: "drawn-shape-\(index)", text: "Hold ⌘ and draw", symbol: "scribble", shape: gesture.samples.first)],
                isOn: GestureStore.shared.isEnabled, settingsPane: "gestures", searchTerms: ["draw", "shape"]
            ))
        }
        let swipe = TitleBarSwipe.shared
        let swipeGestures: [CheatGesture] = TitleBarSwipe.Direction.allCases.compactMap { direction in
            let action = TitleBarSwipe.action(for: direction)
            guard action != "none" else { return nil }
            return CheatGesture(id: "swipe-" + direction.rawValue, text: "Two-finger swipe \(direction.rawValue) on a title bar: \(describe(windowAction: action))", symbol: swipeSymbol(direction))
        }
        add(CheatEntry(
            id: "gesture-titlebar", section: .gestures, title: "Swipe on a title bar", detail: "Two fingers on the trackpad over a window's title bar snap the window the way you swipe.",
            symbol: "macwindow", tint: .red, gestures: swipeGestures, isOn: swipe.isEnabled && !swipeGestures.isEmpty,
            settingsPane: "tool-windows", searchTerms: ["snap", "window", "swipe"]
        ))
        let edges = EdgeSliderService.shared
        var edgeGestures: [CheatGesture] = []
        if edges.topAction != .none { edgeGestures.append(CheatGesture(id: "edge-top", text: "Slide along the top edge: \(edges.topAction.title)", symbol: edges.topAction.symbol)) }
        if edges.bottomAction != .none { edgeGestures.append(CheatGesture(id: "edge-bottom", text: "Slide along the bottom edge: \(edges.bottomAction.title)", symbol: edges.bottomAction.symbol)) }
        if !edges.isEnabled { edgeGestures = [] } else if edges.leftAction != .none { edgeGestures.append(CheatGesture(id: "edge-left", text: "Slide along the left edge: \(edges.leftAction.title)", symbol: edges.leftAction.symbol)) }
        if edges.cornersEnabled {
            for corner in TrackpadCorner.allCases {
                let id = edges.cornerAction(corner)
                let title = id == "toggle:mute" ? "Mute / Unmute" : RadialModel.shared.action(id)?.title
                if let title { edgeGestures.append(CheatGesture(id: "corner-" + corner.rawValue, text: "Double-press the \(corner.title.lowercased()) corner: \(title)", symbol: "hand.tap")) }
            }
        }
        add(CheatEntry(
            id: "gesture-edges", section: .gestures, title: "Trackpad edges", detail: "Slide one finger along an edge of the trackpad to change a level, or double-press a corner to run an action.",
            symbol: "rectangle.and.hand.point.up.left", tint: .red, gestures: edgeGestures, isOn: !edgeGestures.isEmpty,
            settingsPane: "trackpad-edges", searchTerms: ["volume", "brightness", "slider", "keyboard", "corner", "mute"]
        ))
        add(CheatEntry(
            id: "gesture-green", section: .gestures, title: "Green button maximizes", detail: "Clicking a window's green button maximizes it instead of entering full screen. Hold ⇧ for full screen.",
            symbol: "plus.circle.fill", tint: .green,
            gestures: [CheatGesture(id: "green-click", text: "Click the green window button", symbol: "cursorarrow.click")],
            isOn: GreenButtonMaximize.shared.isEnabled, settingsPane: "tool-windows", searchTerms: ["maximize", "full screen", "zoom"]
        ))
        add(CheatEntry(
            id: "gesture-dragsnap", section: .gestures, title: "Drag a window to an edge", detail: "A preview shows where it will land; let go to snap. Sides make halves, the top maximizes, corners make quarters.",
            symbol: "macwindow.badge.plus", tint: .teal,
            gestures: [CheatGesture(id: "snap-drag", text: "Drag a window by its title bar to a screen edge or corner", symbol: "arrow.up.left.and.arrow.down.right")],
            isOn: DragSnap.shared.isEnabled, settingsPane: "tool-windows", searchTerms: ["snap", "tile", "edge"]
        ))

        // MARK: Typing & keys
        let hyper = HyperKeyService.shared
        add(CheatEntry(
            id: "typing-hyper", section: .typing, title: "Hyper key", detail: "One key acts as ⌃⌥⇧⌘ together, so it can start shortcuts nothing else uses.",
            symbol: "capslock", tint: .brown,
            gestures: [CheatGesture(id: "hyper-hold", text: "Hold \(hyper.sourceKey.title) and press a shortcut key", symbol: "capslock")],
            isOn: hyper.isEnabled, settingsPane: "shortcuts", searchTerms: ["caps lock", "modifier"]
        ))
        add(CheatEntry(
            id: "typing-findercut", section: .typing, title: "Cut and paste in Finder", detail: "Moves files instead of copying them.",
            symbol: "scissors", tint: .brown, fixedKeys: [["⌘", "X"], ["⌘", "V"]], isOn: FinderCutPaste.shared.isEnabled,
            settingsPane: "finder-cut-paste", searchTerms: ["move", "files"]
        ))
        add(CheatEntry(
            id: "typing-snippets", section: .typing, title: "Expand snippets as you type", detail: "Type a snippet's trigger in any app and it is replaced by its text.",
            symbol: "text.insert", tint: .brown, isOn: TypingAssist.shared.snippetsEnabled && settings.isEnabled(.snippets),
            settingsPane: "tool-snippets", searchTerms: ["text expansion", "abbreviation"]
        ))
        add(CheatEntry(
            id: "typing-emoji", section: .typing, title: "Emoji search while typing", detail: "Type a colon and a name in any app, such as :smile, to pick an emoji.",
            symbol: "face.smiling", tint: .brown, fixedKeys: [[":", "name"]], isOn: TypingAssist.shared.emojiEnabled,
            settingsPane: "tool-snippets", searchTerms: ["emoji", "colon"]
        ))

        // MARK: Anything else with a shortcut slot
        let titles = ShortcutStore.shared.titles
        for id in titles.keys.sorted() where !claimed.contains(id) {
            add(CheatEntry(
                id: id, section: .other, title: titles[id] ?? id, detail: "A global shortcut.", symbol: "keyboard", tint: .gray,
                shortcutID: id, settingsPane: "shortcuts"
            ))
        }
        return result
    }

    // MARK: Helpers

    private static func section(for tool: LauncherTool) -> CheatSection {
        let id = tool.id
        if id.hasPrefix("screenshot") { return .screenshots }
        if id.hasPrefix("wd-") || id == "web-dev-toolkit" { return .webDev }
        if id.hasPrefix("jarvis") || id.hasPrefix("ask-ai") { return .ai }
        if ["windows", "window-layouts", "window-switcher", "displays", "hop"].contains(id) { return .windows }
        return .tools
    }

    /// "Notch: Snooze" becomes "Snooze" under the Notch heading.
    private static func shortTitle(_ title: String) -> String {
        guard let range = title.range(of: ": ") else { return title }
        return String(title[range.upperBound...])
    }

    private static func describe(windowAction action: String) -> String {
        if action.hasPrefix("layout:") { return String(action.dropFirst("layout:".count)) }
        switch action {
        case "minimize": return "Minimize"
        case "restore": return "Restore Previous Size"
        default: return action.capitalized
        }
    }

    private static func swipeSymbol(_ direction: TitleBarSwipe.Direction) -> String {
        switch direction {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .up: "arrow.up"
        case .down: "arrow.down"
        }
    }

    private static func dragSnapZone(_ layout: WindowLayout) -> String? {
        switch layout {
        case .leftHalf: "the left edge"
        case .rightHalf: "the right edge"
        case .maximize: "the top edge"
        case .topLeft: "the top-left corner"
        case .topRight: "the top-right corner"
        case .bottomLeft: "the bottom-left corner"
        case .bottomRight: "the bottom-right corner"
        default: nil
        }
    }

    /// The radial menu's opening gesture, for an action that sits on one of its rings.
    private static func radialGestures(for ids: [String]) -> [CheatGesture] {
        let radial = RadialModel.shared
        guard radial.isEnabled, radial.fourFingerClick || radial.mouseButton != nil else { return [] }
        let placed = Set(radial.inner + radial.outer + radial.sets.flatMap { $0.inner + $0.outer })
        guard ids.contains(where: placed.contains) else { return [] }
        var text = radial.fourFingerClick ? "\(radial.fingerCount == 3 ? "Three" : "Four")-finger click, then pick it from the ring" : "Open the radial menu, then pick it"
        if !radial.fourFingerClick, let button = radial.mouseButton { text = "Mouse button \(button + 1), then pick it from the ring" }
        return [CheatGesture(id: "radial-" + (ids.first ?? ""), text: text, symbol: "circle.hexagongrid")]
    }

    private static func titleBarGestures(for action: String) -> [CheatGesture] {
        guard TitleBarSwipe.shared.isEnabled else { return [] }
        return TitleBarSwipe.Direction.allCases.filter { TitleBarSwipe.action(for: $0) == action }.map {
            CheatGesture(id: "swipe-" + action + "-" + $0.rawValue, text: "Two-finger swipe \($0.rawValue) on a title bar", symbol: swipeSymbol($0))
        }
    }
}

/// The drawn gestures grouped by what they run, so a tool's entry can show the shape that starts it.
@MainActor
private struct DrawnGestures {
    let all: [DrawnGesture]

    static func snapshot() -> DrawnGestures {
        DrawnGestures(all: GestureStore.shared.isEnabled ? GestureStore.shared.gestures : [])
    }

    func gestures(forTool id: String) -> [CheatGesture] {
        gestures { if case .tool(let toolID) = $0 { toolID == id } else { false } }
    }

    func gestures(_ matches: (GestureAction) -> Bool) -> [CheatGesture] {
        all.filter { matches($0.action) }.map {
            CheatGesture(id: "drawn-" + $0.id.uuidString, text: "Hold ⌘ and draw", symbol: "scribble", shape: $0.samples.first)
        }
    }
}
