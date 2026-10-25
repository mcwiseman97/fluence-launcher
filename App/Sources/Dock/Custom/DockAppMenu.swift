import AppKit
import SwiftUI

/// The right-click menu of an app tile: its windows (click to raise, or bring one to this display), what the app
/// itself offers (New Window, Open Recent), Hide, Quit, Force Quit, and where it sits on the dock.
struct DockAppMenu: View {
    let model: FluenceDockModel
    let tile: DockTile

    private var item: DockItem { tile.item }
    private let apps = DockAppsModel.shared
    private let intel = DockAppIntel.shared
    private var controller: FluenceDockController { .shared }

    var body: some View {
        let profile = model.profile.id
        // Read without observing, so nothing that changes while the menu is open rebuilds it under the pointer.
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: item.ref).isEmpty
        let screen = controller.screen(for: model)
        Button(running ? "Show" : "Open") { apps.activate(item, hideIfFront: false) }
        if running {
            let windows = intel.windowsSnapshot[item.ref] ?? []
            if !windows.isEmpty {
                Divider()
                Section("Windows") {
                    ForEach(windows.prefix(14)) { window in
                        Button { intel.raise(window, from: screen) } label: {
                            Label(label(for: window, screen: screen, count: windows.count), systemImage: window.onScreen ? "macwindow" : "rectangle.stack")
                        }
                    }
                }
                if NSScreen.screens.count > 1, let screen {
                    let elsewhere = windows.filter { $0.onScreen && intel.screen(of: $0) != screen }
                    if !elsewhere.isEmpty {
                        Menu("Move Window to This Display") {
                            ForEach(elsewhere.prefix(14)) { window in
                                Button(title(for: window)) { intel.move(window, to: screen) }
                            }
                        }
                    }
                }
            }
            let menus = intel.menusSnapshot[item.ref]
            if menus?.new != nil || menus?.recents.isEmpty == false {
                Divider()
                if let new = menus?.new {
                    Button(new.title) { intel.press(new, in: item.ref) }
                }
                if let recents = menus?.recents, !recents.isEmpty {
                    Menu("Open Recent") {
                        ForEach(recents) { entry in
                            Button(entry.title) { intel.press(entry, in: item.ref) }
                        }
                    }
                }
            }
            Divider()
            Button("Hide") { apps.hide(item.ref) }
            if item.ref != "com.apple.finder" {
                Button("Quit") { apps.quit(item.ref) }
                Button("Force Quit…") { intel.forceQuit(item.ref, name: apps.name(for: item)) }
            }
        }
        Divider()
        Button("Show in Finder") { apps.revealInFinder(item) }
        if tile.transient {
            Button("Keep in Dock") { controller.pin(item, in: profile) }
        } else {
            Button("Remove from Dock") { controller.remove(item, from: profile) }
        }
    }

    private func title(for window: DockAppIntel.Window) -> String {
        window.title.isEmpty ? "\(apps.name(for: item)) window" : window.title
    }

    private func label(for window: DockAppIntel.Window, screen: NSScreen?, count: Int) -> String {
        var text = title(for: window)
        if text.count > 48 { text = String(text.prefix(47)) + "…" }
        if let layout = intel.spaceLayout, let screen {
            let own = layout.spaces(for: screen)
            if let number = window.spaces.compactMap({ id in own.first { $0.id == id }?.number }).first, !window.spaces.contains(where: layout.current.contains) {
                return "\(text) — Desktop \(number)"
            }
        }
        return window.onScreen ? text : "\(text) — hidden or on another desktop"
    }
}
