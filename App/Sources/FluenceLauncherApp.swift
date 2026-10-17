import SwiftUI

@main
struct FluenceLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Preferences live in their own window, never inside the launcher panel.
        Window("Fluence Settings", id: SettingsView.windowID) {
            SettingsView()
                .environment(appDelegate.extensions)
                .environment(appDelegate.usage)
                .environment(appDelegate.appIndex)
                .modelContainer(appDelegate.dataContainer)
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
