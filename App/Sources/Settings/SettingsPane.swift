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
    let content: @MainActor () -> AnyView

    static func == (lhs: SettingsPane, rhs: SettingsPane) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Every settings screen, in sidebar order.
@MainActor
enum SettingsRegistry {
    /// The built-in pages, then one page per tool (from `ToolRegistry`).
    static var panes: [SettingsPane] {
        [.general, .appearance, .shortcuts, .dockBar, .extensions, .extensionStore, .appsAndSearch]
            + ToolRegistry.tools.map(\.settingsPane)
            + [.about]
    }
}
