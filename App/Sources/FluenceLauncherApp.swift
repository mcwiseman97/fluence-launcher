import SwiftUI

@main
struct FluenceLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(MenuBarIcon.storageKey) private var menuBarSymbol = MenuBarIcon.defaultSymbol

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(appDelegate: appDelegate)
        } label: {
            Image(systemName: CaffeineService.shared.isActive ? "cup.and.saucer.fill" : MenuBarIcon.resolved(menuBarSymbol))
                .accessibilityLabel("Fluence Launcher")
        }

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

private struct MenuBarContent: View {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Launcher") { appDelegate.toggleLauncher() }
            .keyboardShortcut(.space, modifiers: .option)
        Button("Settings…") {
            openWindow(id: SettingsView.windowID)
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Fluence Launcher") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
