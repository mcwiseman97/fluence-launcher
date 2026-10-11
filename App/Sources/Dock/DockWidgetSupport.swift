import AppKit

/// How a widget is drawn: the small tile in the bar, a wider tile, or the popover that opens above it.
enum DockWidgetSurface {
    case compact, inline, popup
}

/// Colors for a widget, so one set of views works whether the Mac is in light or dark appearance.
struct DockWidgetTheme: Equatable {
    var accentColor: NSColor
    var isDark: Bool
    var primaryTextColor: NSColor
    var secondaryTextColor: NSColor
    var tileTextColor: NSColor

    @MainActor
    static func current() -> DockWidgetTheme {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return DockWidgetTheme(accentColor: .controlAccentColor, isDark: dark, primaryTextColor: .labelColor,
                               secondaryTextColor: .secondaryLabelColor, tileTextColor: .labelColor)
    }
}

/// What the app gives a widget when it starts: its colors and a folder it may keep data in.
struct DockWidgetContext {
    var theme: DockWidgetTheme
    var dataDirectory: URL

    @MainActor
    static func make(widgetID: String) -> DockWidgetContext {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/DockWidgetData/\(widgetID)", isDirectory: true)
        return DockWidgetContext(theme: .current(), dataDirectory: directory)
    }
}
