import SwiftUI

extension LauncherTool {
    /// "barber": shows or hides the menu bar icons left of Barber's chevron. Its global shortcut is set in Settings → Barber.
    @MainActor static let barber = LauncherTool(
        id: "barber", title: "Barber", summary: "Show or hide menu bar icons",
        symbol: "scissors", tint: .indigo,
        keywords: ["barber", "menu bar", "menubar", "hide icons", "show icons", "bartender", "chevron"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { BarberService.shared.toggle() }
    )

    /// "hidden icons": lists the icons Barber keeps out of the bar and opens the one you pick.
    @MainActor static let barberHiddenIcons = LauncherTool(
        id: "barber-hidden", title: "Hidden Icons", summary: "Open a menu bar icon Barber is hiding",
        symbol: "eye.slash", tint: .indigo,
        keywords: ["hidden icons", "barber", "menu bar icons", "always hidden"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { BarberService.shared.showHiddenIconsMenu() }
    )
}
