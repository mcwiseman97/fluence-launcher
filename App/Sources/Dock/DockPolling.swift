import Foundation

/// Widgets are always on the dock as tiles, but most of what they poll is only worth reading quickly while their
/// popup is open. This sleeps for the short interval while the popup is open and the long one while only the
/// tile shows, and notices an opening popup within a second.
@MainActor
enum WidgetPolling {
    static func sleep(widget: String, fast: Double, slow: Double) async {
        let started = Date()
        while !Task.isCancelled {
            let open = DockBarController.shared.isPopupOpen(widget)
            let remaining = (open ? fast : (QuietMode.shared.isQuiet ? slow * 4 : slow)) - Date().timeIntervalSince(started)
            if remaining <= 0 { return }
            try? await Task.sleep(for: .seconds(min(remaining, open ? fast : 1.0)))
        }
    }

    static func isOpen(_ widget: String) -> Bool { DockBarController.shared.isPopupOpen(widget) }
}
