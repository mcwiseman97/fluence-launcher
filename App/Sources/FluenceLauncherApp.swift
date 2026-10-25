import SwiftUI

@main
struct FluenceLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Preferences live in their own window, never inside the launcher panel.
        Window("Fluence Settings", id: SettingsView.windowID) {
            SettingsHost {
                SettingsView()
                    .environment(appDelegate.extensions)
                    .environment(appDelegate.usage)
                    .environment(appDelegate.appIndex)
                    .modelContainer(appDelegate.dataContainer)
            }
        }
        .defaultSize(width: 820, height: 580)
        .windowResizability(.contentMinSize)
        // Settings opens only when asked for, never at launch, on reopen or from window restoration.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // fluence:// links are handled by the app delegate; they must not open the Settings window.
        .handlesExternalEvents(matching: [])
    }
}

/// Keeps the Settings window's content only while the window is open. SwiftUI holds a closed window's whole view tree
/// (every pane's views, menus and symbols); this drops it on close and rebuilds it when the window comes back.
private struct SettingsHost<Content: View>: View {
    @State private var released = false
    @ViewBuilder let content: () -> Content

    private func isSettings(_ note: Notification) -> Bool { (note.object as? NSWindow)?.title == "Fluence Settings" }

    var body: some View {
        Group {
            if released { Color.clear } else { content() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard isSettings(note) else { return }
            released = true
            MemoryRelief.schedule(after: 1.5)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if isSettings(note) { released = false }
        }
    }
}
