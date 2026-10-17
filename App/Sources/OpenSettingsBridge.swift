import AppKit
import SwiftUI

/// Only SwiftUI can open the Settings window scene, through `openWindow`. The launcher's view used to hand that action
/// to the app delegate when it was built at launch; now the launcher is built only when shown, so this tiny invisible
/// window keeps the action available from the first moment, for the menu bar item and the notch.
@MainActor
enum OpenSettingsBridge {
    private static var window: NSWindow?

    static func install() {
        guard window == nil else { return }
        let window = NSWindow(contentRect: NSRect(x: -100, y: -100, width: 1, height: 1), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .normal
        window.collectionBehavior = [.stationary, .ignoresCycle, .transient]
        window.identifier = ScreenGrabber.chromeIdentifier
        window.contentView = NSHostingView(rootView: Bridge())
        window.orderFront(nil)
        self.window = window
    }

    private struct Bridge: View {
        @Environment(\.openWindow) private var openWindow
        var body: some View {
            Color.clear
                .frame(width: 1, height: 1)
                .onAppear { AppDelegate.shared?.openSettingsHandler = { openWindow(id: SettingsView.windowID) } }
                .task { AppDelegate.shared?.openSettingsHandler = { openWindow(id: SettingsView.windowID) } }
        }
    }
}
