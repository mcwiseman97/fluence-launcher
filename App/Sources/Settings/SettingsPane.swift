import Observation
import SwiftUI

/// One entry in the Settings sidebar and the screen it shows.
///
/// To add settings for a new feature: write its view, define a
/// `SettingsPane` for it in an extension next to the view, and add that
/// one value to `SettingsRegistry.panes`. Nothing else changes.
struct SettingsPane: Identifiable, Hashable {
    let id: String
    let title: String
    /// SF Symbol shown in the sidebar.
    let symbol: String
    /// Color of the sidebar icon tile.
    let tint: Color
    /// Sidebar section heading; panes without one sit at the top.
    var group: String? = nil
    /// Extra words that find the page in Settings search.
    var keywords: [String] = []
    /// One line under the title at the top of the page; says what the page is for.
    var subtitle: String? = nil
    /// False for a page that draws its own header (About).
    var showsHeader = true
    let content: @MainActor () -> AnyView

    static func == (lhs: SettingsPane, rhs: SettingsPane) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One sidebar section: what its pages have in common, and the pages in order.
struct SettingsGroup {
    let title: String
    /// One line saying what belongs here; shown as the section's tooltip and matched by search.
    let summary: String
    /// Page ids, in sidebar order.
    let ids: [String]
}

/// Every settings screen, in sidebar order.
@MainActor
enum SettingsRegistry {
    /// The built-in pages, then one page per tool (from `ToolRegistry`), placed into `groups`.
    static var panes: [SettingsPane] {
        let all = [.general, .appearance, .shortcuts, .gestures, .radial, .appsAndSearch, .fluenceDock, .dockBar, .notch, .vitals, .extensions, .extensionStore]
            + ToolRegistry.tools.filter(\.hasSettingsPage).map(\.settingsPane) + [.barber, .finderCut, .quitOnClose, .dmgInstall, .smoothScroll, .trackpadEdges, .swipePad]
            + [.scripts, .backup, .performance, .crashLogs, .about]
        var placed: [SettingsPane] = []
        for group in groups {
            for id in group.ids {
                guard var pane = all.first(where: { $0.id == id }) else { continue }
                pane.group = group.title
                pane.keywords = keywords[id] ?? []
                placed.append(pane)
            }
        }
        // A page nobody placed still shows, at the end, rather than vanishing.
        let strays = all.filter { pane in !placed.contains { $0.id == pane.id } }.map { pane -> SettingsPane in
            var pane = pane
            pane.group = "More"
            return pane
        }
        return placed + strays
    }

    /// The sidebar sections, top to bottom. Each page lives in exactly one.
    static let groups: [SettingsGroup] = [
        SettingsGroup(title: "Launcher", summary: "The launcher window itself: startup, look and which apps it lists.",
                      ids: ["general", "appearance", "apps"]),
        SettingsGroup(title: "Shortcuts & Input", summary: "Keys, gestures and trackpad or mouse behavior that start things.",
                      ids: ["shortcuts", "gestures", "radial", "trackpad-edges", "swipe-pad", "smooth-scroll"]),
        SettingsGroup(title: "Dock & Notch", summary: "Surfaces that live at the edge of the screen.",
                      ids: ["fluence-dock", "dock-bar", "notch", "vitals"]),
        SettingsGroup(title: "Windows & Screen", summary: "Arrange windows and displays, capture and read the screen.",
                      ids: ["tool-windows", "tool-window-switcher", "tool-window-layouts", "tool-displays", "tool-screenshot", "tool-text-grab", "tool-color-picker", "tool-hop"]),
        SettingsGroup(title: "Write & Clipboard", summary: "Text, notes and things you copy, save or send.",
                      ids: ["tool-clipboard", "tool-snippets", "tool-notes", "tool-side-notes", "tool-emoji", "tool-gifs", "tool-text-actions", "tool-reminders", "tool-shelf"]),
        SettingsGroup(title: "Find & Calculate", summary: "Look things up, search files and work things out.",
                      ids: ["tool-unified-search", "tool-search-files", "tool-define-word", "tool-converter", "tool-dev-tools"]),
        SettingsGroup(title: "Automation & Extensions", summary: "Your own scripts, chains and Shortcuts, plus add-ons from the store.",
                      ids: ["scripts", "tool-command-chain", "tool-apple-shortcuts", "extensions", "store"]),
        SettingsGroup(title: "AI", summary: "Chat with models and let Jarvis act on your Mac.",
                      ids: ["tool-ask-ai", "tool-ask-ai-history", "tool-jarvis", "tool-jarvis-voice", "tool-jarvis-voice-selection"]),
        SettingsGroup(title: "Mac Tweaks", summary: "Background fixes that change how macOS behaves.",
                      ids: ["finder-cut-paste", "quit-on-close", "dmg-install", "barber", "tool-caffeine"]),
        SettingsGroup(title: "System & Time", summary: "System commands, running processes, the network, timers and meetings.",
                      ids: ["tool-system", "tool-processes", "tool-network", "tool-timers", "tool-join-meeting"]),
        SettingsGroup(title: "App", summary: "Fluence itself: backups, resource use and version.",
                      ids: ["backup", "performance", "crash-logs", "about"]),
    ]

    /// Words that find a page in Settings search beyond its title and subtitle.
    static let keywords: [String: [String]] = [
        "general": ["login", "startup", "launch at login", "web search", "browser", "links", "url scheme", "fluence://"],
        "appearance": ["theme", "glass", "paper", "dark", "light", "menu bar icon", "keyboard hints", "color scheme"],
        "shortcuts": ["hotkey", "hyper key", "caps lock", "alias", "launcher shortcut", "spotlight"],
        "gestures": ["draw", "shape", "command key"],
        "radial": ["ring", "pie menu", "four finger", "flick"],
        "trackpad-edges": ["volume", "brightness", "slider", "keyboard backlight", "corner", "mute", "double press"],
        "swipe-pad": ["swipe typing", "keyboard", "trackpad"],
        "smooth-scroll": ["mouse wheel", "scrolling"],
        "apps": ["applications", "hidden apps", "excluded folders", "index", "history", "favorites", "spotlight"],
        "fluence-dock": ["profiles", "scenes", "displays"],
        "dock-bar": ["widgets"],
        "vitals": ["battery", "wifi", "wi-fi", "bluetooth", "airpods", "ring", "menu bar", "status", "control center", "volume", "cpu", "memory"],
        "notch": ["media", "calendar", "to-do", "focus", "wellness"],
        "tool-side-notes": ["sidenotes", "sticky", "side panel", "markdown", "open bar", "hot side", "folders"],
        "scripts": ["shell", "terminal", "commands"],
        "extensions": ["plugins", "install"],
        "store": ["plugins", "download"],
        "finder-cut-paste": ["move files", "cut"],
        "quit-on-close": ["last window"],
        "dmg-install": ["disk image", "installer"],
        "barber": ["menu bar", "icons", "hide"],
        "backup": ["export", "import", "icloud", "sync", "restore"],
        "performance": ["quiet mode", "cpu", "memory", "battery"],
        "crash-logs": ["crash", "log", "quit", "closed unexpectedly", "diagnostic"],
        "about": ["version", "license", "credits"],
    ]
}


/// Lets other parts of the app open Settings on a particular page.
@MainActor
@Observable
final class SettingsNavigator {
    static let shared = SettingsNavigator()
    /// The id of the page to show; the Settings window picks it up and clears it.
    var request: String?
}
