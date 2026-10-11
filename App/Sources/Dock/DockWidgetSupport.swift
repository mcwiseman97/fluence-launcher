import AppKit
import FluenceData
import SwiftUI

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

/// Something a widget hands to the app, such as a note to file.
struct DockWidgetSharedContext {
    enum Kind { case text }
    var id: String
    var kind: Kind
    var sourceID: String
    var title: String
    var body: String
}

enum DockWidgetAppAction { case addToNotes }

/// What a widget may ask the app to do for it.
@MainActor
struct DockWidgetAppBridge {
    /// Files text as a note in the launcher's Quick Notes.
    func perform(_ action: DockWidgetAppAction, with entity: DockWidgetSharedContext) -> Bool {
        switch action {
        case .addToNotes:
            guard let container = AppDelegate.shared?.dataContainer else { return false }
            let note = Note(body: entity.title.isEmpty ? entity.body : entity.title + "\n\n" + entity.body)
            container.mainContext.insert(note)
            return (try? container.mainContext.save()) != nil
        }
    }

    /// Starts a countdown in the launcher's Timers.
    func startTimer(label: String, duration: TimeInterval, context: DockWidgetSharedContext?) -> Bool {
        guard duration > 0 else { return false }
        TimerService.shared.start(seconds: duration, label: label)
        return true
    }
}

/// What the app gives a widget when it starts: its colors, a folder it may keep data in, and the app bridge.
struct DockWidgetContext {
    var theme: DockWidgetTheme
    var dataDirectory: URL
    @MainActor var app: DockWidgetAppBridge? { DockWidgetAppBridge() }

    @MainActor func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Opens a web link in the browser chosen in Settings, or a System Settings pane.
    @MainActor func open(_ url: URL) {
        if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { WebOpener.open(url) } else { NSWorkspace.shared.open(url) }
    }

    /// Asked to redraw; widgets here redraw themselves.
    @MainActor func invalidate() {}

    @MainActor
    static func make(widgetID: String) -> DockWidgetContext {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/DockWidgetData/\(widgetID)", isDirectory: true)
        return DockWidgetContext(theme: .current(), dataDirectory: directory)
    }
}

/// A hosting view that stays see-through, so the popover's glass shows behind a widget's content.
@MainActor
final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}
