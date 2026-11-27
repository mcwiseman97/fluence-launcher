import AppKit
import SwiftUI

enum FDScreens {
    @MainActor static var dock: NSScreen {
        let name = FDStore.shared.s.dockDisplay
        return NSScreen.screens.first { $0.localizedName == name } ?? NSScreen.screens[0]
    }
    @MainActor static var dockFrame: NSRect { dock.frame }
}

/// A folder's contents in a panel beside the dock, drawn as a list, a grid, or an accordion.
@MainActor
final class FDFolderPopup {
    private var panel: FDPopupPanel?

    func show(path: String, anchor: NSRect) {
        close()
        let p = FDPopupPanel()
        p.onClose = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: FDFolderView(url: URL(fileURLWithPath: path), close: { [weak self] in self?.close() }))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        let size = host.fittingSize
        let screen = FDScreens.dockFrame
        var origin: NSPoint
        switch FDStore.shared.s.edge {
        case .bottom: origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + 12)
        case .left: origin = NSPoint(x: anchor.maxX + 12, y: anchor.midY - size.height / 2)
        case .right: origin = NSPoint(x: anchor.minX - size.width - 12, y: anchor.midY - size.height / 2)
        }
        origin.x = max(screen.minX + 8, min(origin.x, screen.maxX - size.width - 8))
        origin.y = max(screen.minY + 8, min(origin.y, screen.maxY - size.height - 30))
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func close() { guard let p = panel else { return }; panel = nil; p.onClose = nil; p.orderOut(nil); p.contentView = nil }
}

struct FDFolderView: View {
    let url: URL
    let close: () -> Void
    private var style: FDFolderStyle { FDStore.shared.s.folderStyle }

    private static func items(_ url: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
    }

    var body: some View {
        let list = Array(Self.items(url).prefix(40))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Open in Finder") { NSWorkspace.shared.open(url); close() }.buttonStyle(.bordered).controlSize(.small)
            }
            if list.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary).padding(20) }
            ScrollView {
                switch style {
                case .grid:
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 6), count: 4), spacing: 8) {
                        ForEach(list, id: \.path) { f in
                            Button { open(f) } label: {
                                VStack(spacing: 3) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 48, height: 48)
                                    Text(f.lastPathComponent).font(.system(size: 10)).lineLimit(2).multilineTextAlignment(.center)
                                }.frame(width: 82).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                case .list:
                    VStack(spacing: 1) { ForEach(list, id: \.path) { row($0) } }
                case .accordion:
                    VStack(spacing: 1) {
                        ForEach(list, id: \.path) { f in
                            if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, f.pathExtension != "app" {
                                DisclosureGroup { VStack(spacing: 1) { ForEach(Array(Self.items(f).prefix(15)), id: \.path) { row($0).padding(.leading, 8) } } } label: { row(f) }
                            } else { row(f) }
                        }
                    }
                }
            }.frame(maxHeight: 360)
        }
        .padding(14).frame(width: 380)
        .fdPanel(22)
        .preferredColorScheme(FDStore.shared.s.panelScheme)
    }

    private func row(_ f: URL) -> some View {
        Button { open(f) } label: {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 22, height: 22)
                Text(f.lastPathComponent).font(.system(size: 12)).lineLimit(1)
                Spacer()
            }.padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func open(_ f: URL) { close(); NSWorkspace.shared.open(f) }
}

/// A status item in the menu bar with the dock's profiles and a way into its settings.
@MainActor
final class FDStatusItem: NSObject {
    private var item: NSStatusItem?

    func sync(_ on: Bool) {
        if on, item == nil {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            i.button?.image = NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "Fluence Dock")
            let menu = NSMenu()
            menu.delegate = self
            i.menu = menu
            item = i
        } else if !on, let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
    }
}

extension FDStatusItem: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = FDStore.shared
        for p in store.profiles where p.enabled {
            let mi = NSMenuItem(title: p.name, action: #selector(ProfileMenuTarget.pick(_:)), keyEquivalent: "")
            mi.target = FDController.shared.features.profileMenuTarget
            mi.representedObject = p.id
            mi.state = p.id == store.activeProfileID ? .on : .off
            mi.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let cc = NSMenuItem(title: "Control Center", action: #selector(openCC), keyEquivalent: ""); cc.target = self; menu.addItem(cc)
        let st = NSMenuItem(title: "Dock Settings…", action: #selector(ProfileMenuTarget.openSettings), keyEquivalent: ""); st.target = FDController.shared.features.profileMenuTarget; menu.addItem(st)
    }
    @objc private func openCC() { FDController.shared.toggleControlCenter() }
}
