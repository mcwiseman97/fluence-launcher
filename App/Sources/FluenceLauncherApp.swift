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
    }
}
