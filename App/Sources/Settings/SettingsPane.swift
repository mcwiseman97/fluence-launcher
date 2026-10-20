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
    /// One line under the title at the top of the page; says what the page is for.
    var subtitle: String? = nil
    /// False for a page that draws its own header (About).
    var showsHeader = true
    let content: @MainActor () -> AnyView

    static func == (lhs: SettingsPane, rhs: SettingsPane) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Every settings screen, in sidebar order.
@MainActor
enum SettingsRegistry {
    /// The built-in pages, then one page per tool (from `ToolRegistry`).
    static var panes: [SettingsPane] {
        let all = [.general, .appearance, .shortcuts, .gestures, .radial, .appsAndSearch, .fluenceDock, .dockBar, .notch, .extensions, .extensionStore]
            + ToolRegistry.tools.filter(\.hasSettingsPage).map(\.settingsPane) + [.barber, .finderCut, .quitOnClose, .dmgInstall, .smoothScroll, .trackpadEdges, .swipePad]
            + [.scripts, .backup, .performance, .about]
        // Sidebar order: by group, then as listed, so related pages sit together.
        return all.enumerated().sorted {
            let a = groupOrder.firstIndex(of: $0.element.group ?? "") ?? groupOrder.count
            let b = groupOrder.firstIndex(of: $1.element.group ?? "") ?? groupOrder.count
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }

    /// The sidebar sections, top to bottom: what each group of pages is for.
    static let groupOrder = [
        "Launcher", "Dock", "Notch", "Extensions",
        "Write & Clipboard", "Find & Calculate", "Mac & Windows", "AI", "About",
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
