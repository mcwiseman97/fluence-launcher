import AppKit
import Observation
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

enum FDTrayClick: String, FDChoice { case open, reveal, quickLook
    var title: String { switch self { case .open: "Open"; case .reveal: "Show in Finder"; case .quickLook: "Quick Look" } } }
enum FDDockDrop: String, FDChoice { case tray, pin
    var title: String { self == .tray ? "Open File Tray" : "Pin to Dock" } }

@MainActor
@Observable
final class FDTrayModel {
    var page = 0
    var thumbs: [String: NSImage] = [:]
    struct Listing { var items: [URL]; var denied: Bool }
    var folders: [String: Listing] = [:]

    /// Reads the shelf's folders off the main thread, so a macOS permission prompt never freezes the dock.
    func loadFolders(_ paths: [String]) {
        for path in paths {
            Task.detached(priority: .utility) {
                var items: [URL] = []
                var denied = false
                do {
                    let list = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
                    items = list.sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                    items = Array(items.prefix(4))
                } catch { denied = (error as NSError).code == NSFileReadNoPermissionError || (error as NSError).code == 257 }
                let result = Listing(items: items, denied: denied)
                await MainActor.run { FDController.shared.features.tray.model.folders[path] = result }
            }
        }
    }
}

/// The shelf: files staged from the dock, an AirDrop drop zone, pinned folders, and the open apps.
@MainActor
final class FDTray {
    let model = FDTrayModel()
    private var panel: FDPopupPanel?
    var isOpen: Bool { FDStore.shared.s.edge == .bottom ? FDController.shared.model.shelfOpen : (panel?.isVisible ?? false) }

    func stage(_ urls: [URL]) {
        let store = FDStore.shared
        for u in urls where u.isFileURL && !store.trayFiles.contains(u.path) { store.trayFiles.append(u.path) }
    }

    func toggle() { isOpen ? close() : show() }

    func show() {
        guard FDStore.shared.s.trayEnabled else { return }
        if FDStore.shared.s.edge == .bottom { FDController.shared.setShelf(true); return }
        guard panel == nil else { return }
        let p = FDPopupPanel()
        p.onClose = { [weak self] in self?.close() }
        let host = NSHostingView(rootView: FDTrayView(model: model, close: { [weak self] in self?.close() }))
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        let size = host.fittingSize
        let screen = FDScreens.dockFrame
        let dock = FDController.shared.dockFrame()
        var origin: NSPoint
        switch FDStore.shared.s.edge {
        case .bottom: origin = NSPoint(x: dock.midX - size.width / 2, y: dock.maxY + 10)
        case .left: origin = NSPoint(x: dock.maxX + 10, y: dock.midY - size.height / 2)
        case .right: origin = NSPoint(x: dock.minX - size.width - 10, y: dock.midY - size.height / 2)
        }
        origin.x = max(screen.minX + 8, min(origin.x, screen.maxX - size.width - 8))
        origin.y = max(screen.minY + 8, min(origin.y, screen.maxY - size.height - 30))
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    func close() {
        if FDController.shared.model.shelfOpen { FDController.shared.setShelf(false) }
        guard let p = panel else { return }
        panel = nil
        p.onClose = nil
        p.orderOut(nil)
        p.contentView = nil
        model.thumbs.removeAll()
    }

    func thumbnail(_ path: String) {
        guard model.thumbs[path] == nil, FDStore.shared.s.trayThumbnails else { return }
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 96, height: 96), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            guard let cg = rep?.cgImage else { return }
            let image = NSImage(cgImage: cg, size: NSSize(width: 48, height: 48))
            DispatchQueue.main.async { MainActor.assumeIsolated { FDController.shared.features.tray.model.thumbs[path] = image } }
        }
    }

    func perform(_ path: String) {
        let url = URL(fileURLWithPath: path)
        switch FDStore.shared.s.trayClick {
        case .open: NSWorkspace.shared.open(url)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .quickLook: NSWorkspace.shared.open(url)
        }
    }

    func trash(_ path: String) {
        let store = FDStore.shared
        if store.s.trayConfirmTrash {
            let alert = NSAlert()
            alert.messageText = "Move “\((path as NSString).lastPathComponent)” to the Trash?"
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        store.trayFiles.removeAll { $0 == path }
    }
}

/// The shelf drawn inside the dock's own glass, laid out like DockDoor's. It fills exactly the width of the app row:
/// one shared leading column (the tray glyph sits under the home glyph) and sections that scale to fit.
struct FDShelfView: View {
    let model: FDTrayModel
    /// Width of the app row's content, edge padding excluded.
    let width: CGFloat
    private let store = FDStore.shared
    @State private var targeted = false

    private static let lead: CGFloat = 28
    private static let gap: CGFloat = 12

    private var folders: [String] {
        let defaults = [NSHomeDirectory() + "/Documents", NSHomeDirectory() + "/Downloads"]
        return Array((store.s.trayPinnedFolders.isEmpty ? defaults : store.s.trayPinnedFolders).prefix(3))
    }

    /// Sections that fit at a readable scale, with the scale that fills the width.
    private var plan: (airdrop: Bool, folders: Int, k: CGFloat) {
        let air = store.s.trayAirDrop
        func scale(_ f: Int) -> CGFloat {
            let fixed = Self.lead + Self.gap + (air ? Self.gap : 0) + CGFloat(f) * Self.gap
            let scaled: CGFloat = 184 + (air ? 100 : 0) + CGFloat(f) * 150
            return (width - fixed) / scaled
        }
        var f = folders.count
        while f > 0, scale(f) < 0.62 { f -= 1 }
        return (air, f, min(1.25, max(0.5, scale(f))))
    }

    var body: some View {
        let p = plan
        let k = p.k
        HStack(alignment: .top, spacing: Self.gap) {
            Button { model.page = (model.page + 1) % 3 } label: {
                Image(systemName: ["tray.and.arrow.down", "app.dashed", "square.grid.2x2"][model.page]).font(.system(size: 17)).foregroundStyle(.primary.opacity(0.65))
                    .frame(width: Self.lead, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Switch page: File Tray, Open Apps, Widgets").frame(width: Self.lead).padding(.top, 14 + 66 * k / 2 - 14)

            switch model.page {
            case 0: trayRow(p.airdrop, p.folders, k)
            case 1: appsRow
            default: widgetsRow
            }
        }
        .frame(width: width, alignment: .leading)
        .preferredColorScheme(store.s.panelScheme)
    }

    // MARK: File Tray page

    private func trayRow(_ air: Bool, _ folderCount: Int, _ k: CGFloat) -> some View {
        let h = 66 * k
        return HStack(alignment: .top, spacing: Self.gap) {
            section("File Tray", width: 184 * k, h: h) {
                let files = store.trayFiles
                let slotW = (184 * k - 16 * k) / 3
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8 * k) {
                        ForEach(files, id: \.self) { path in slot(slotW, h) { fileSlot(path, k) } }
                        ForEach(0..<max(0, 3 - files.count), id: \.self) { _ in slot(slotW, h) { Color.clear } }
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                    FDDrops.collect(providers) { FDController.shared.features.tray.stage($0) }
                    return true
                }
                .overlay(alignment: .center) { if targeted { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) } }
            }
            if air {
                section("AirDrop", width: 100 * k, h: h) {
                    VStack(spacing: 6 * k) {
                        Image(systemName: "airplayaudio").font(.system(size: 22 * k))
                        Text("AirDrop").font(.system(size: 12 * k, weight: .semibold))
                    }
                    .frame(width: 100 * k, height: h)
                    .background(dashed)
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        FDDrops.collect(providers) { urls in NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls) }
                        return true
                    }
                }
            }
            ForEach(Array(folders.prefix(folderCount).enumerated()), id: \.offset) { _, f in folder(f, k, h) }
        }
    }

    private var dashed: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private func slot<C: View>(_ w: CGFloat, _ h: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        content().frame(width: w, height: h).background(dashed)
    }

    private func fileSlot(_ path: String, _ k: CGFloat) -> some View {
        VStack(spacing: 2) {
            Image(nsImage: model.thumbs[path] ?? NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit().frame(width: 36 * k, height: 36 * k)
            Text((path as NSString).lastPathComponent).font(.system(size: 8 * k)).lineLimit(1).foregroundStyle(.secondary).frame(width: 50 * k)
        }
        .contentShape(Rectangle())
        .onTapGesture { FDController.shared.features.tray.perform(path) }
        .onAppear { FDController.shared.features.tray.thumbnail(path) }
        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider() } preview: {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 40, height: 40)
        }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button("Remove from Tray") { store.trayFiles.removeAll { $0 == path } }
            Divider()
            Button("Move to Trash") { FDController.shared.features.tray.trash(path) }
        }
    }

    private func folder(_ path: String, _ k: CGFloat, _ h: CGFloat) -> some View {
        let url = URL(fileURLWithPath: path)
        let listing = model.folders[path]
        let denied = listing?.denied ?? false
        let items = listing?.items ?? []
        return section(url.lastPathComponent, width: 150 * k, h: h) {
            HStack(spacing: 6 * k) {
                ForEach(items, id: \.path) { f in
                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().scaledToFit().frame(width: 32 * k, height: 32 * k)
                        .contentShape(Rectangle()).help(f.lastPathComponent)
                        .onTapGesture { NSWorkspace.shared.open(f) }
                        .onDrag { NSItemProvider(contentsOf: f) ?? NSItemProvider() } preview: {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 40, height: 40)
                        }
                }
                if denied {
                    Button { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!) } label: {
                        Text("Allow access in Settings").font(.system(size: 10)).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                } else if listing == nil { ProgressView().controlSize(.small) } else if items.isEmpty { Text("Empty").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .frame(width: 150 * k, height: h).background(dashed)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                FDDrops.move(providers: providers, intoFolder: path)
                return true
            }
        }
    }

    private func section<C: View>(_ title: String, width: CGFloat, h: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content().frame(width: width, height: h)
            HStack(spacing: 4) {
                Circle().fill(Color.white.opacity(0.5)).frame(width: 4, height: 4)
                Text(title).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }.padding(.leading, 4).frame(width: width, alignment: .leading)
        }
        .padding(.top, 8)
    }

    // MARK: Open Apps / Widgets pages

    private var restWidth: CGFloat { max(120, width - Self.lead - Self.gap) }

    private var appsRow: some View {
        let pinned = Set(store.active.items.compactMap(\.bundleID))
        let apps = FDApps.shared.running.filter { !(store.s.trayHidePinned && ($0.bundleIdentifier.map(pinned.contains) ?? false)) }
        return section("Open Apps", width: restWidth, h: 66) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(apps, id: \.processIdentifier) { app in
                        VStack(spacing: 3) {
                            Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 36, height: 36)
                            Text(app.localizedName ?? "").font(.system(size: 9)).lineLimit(1).foregroundStyle(.secondary).frame(width: 52)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { app.unhide(); app.activate(options: [.activateAllWindows]); FDController.shared.setShelf(false) }
                    }
                }.padding(.horizontal, 8)
            }.background(dashed)
        }
    }

    private var widgetsRow: some View {
        section("Widgets", width: restWidth, h: 66) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if store.stacks.isEmpty { Text("Add widget stacks in dock settings.").font(.system(size: 11)).foregroundStyle(.secondary) }
                    ForEach(store.stacks) { st in
                        VStack(spacing: 2) {
                            Image(systemName: "square.grid.3x3.fill").font(.system(size: 20))
                            Text(st.name).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                            Text(st.widgetIDs.compactMap { FDWidgetCatalog.shared.widget($0)?.title }.joined(separator: ", ")).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 110, height: 58).background(dashed)
                    }
                }.padding(.horizontal, 8)
            }.background(dashed)
        }
    }
}

struct FDTrayView: View {
    let model: FDTrayModel
    let close: () -> Void
    var embedded = false
    private let store = FDStore.shared
    @State private var dropping = false

    private static let pages: [(String, String)] = [("File Tray", "tray.and.arrow.down"), ("Open Apps", "app.dashed"), ("Widgets", "square.grid.2x2")]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(Array(Self.pages.enumerated()), id: \.offset) { i, p in
                    Button { model.page = i } label: {
                        Label(p.0, systemImage: p.1).font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(model.page == i ? Color.white.opacity(0.18) : Color.clear))
                    }.buttonStyle(.plain)
                }
                Spacer()
            }
            switch model.page {
            case 0: trayPage
            case 1: openApps
            default: widgets
            }
        }
        .padding(embedded ? 0 : 14).frame(width: embedded ? nil : 600)
        .modifier(FDTrayChrome(embedded: embedded))
        .preferredColorScheme(store.s.panelScheme)
    }

    // MARK: File Tray page

    private var trayPage: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                label("FILE TRAY")
                let files = store.trayFiles
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 6), count: 4), spacing: 8) {
                        ForEach(files, id: \.self) { path in fileCell(path) }
                    }
                }
                .frame(height: 96)
                .overlay {
                    if files.isEmpty {
                        Text("Drop files on the dock to stage them here").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .padding(8).background(FDCardBackground(opacity: dropping ? 0.16 : 0.06))
                .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                    FDDrops.collect(providers) { FDController.shared.features.tray.stage($0) }
                    return true
                }
            }
            .frame(maxWidth: .infinity)
            if store.s.trayAirDrop {
                VStack(alignment: .leading, spacing: 6) {
                    label("AIRDROP")
                    VStack(spacing: 6) {
                        Image(systemName: "airplayaudio").font(.system(size: 26))
                        Text("Drop to send").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(width: 110, height: 96).background(FDCardBackground(opacity: 0.06))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        FDDrops.collect(providers) { urls in NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls) }
                        return true
                    }
                }
            }
            ForEach(Array(store.s.trayPinnedFolders.prefix(3).enumerated()), id: \.offset) { _, folder in folderSection(folder) }
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
    }

    private func fileCell(_ path: String) -> some View {
        Button { FDController.shared.features.tray.perform(path) } label: {
            VStack(spacing: 3) {
                Image(nsImage: model.thumbs[path] ?? NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit().frame(width: 44, height: 44)
                Text((path as NSString).lastPathComponent).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(width: 76).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { FDController.shared.features.tray.thumbnail(path) }
        .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button("Remove from Tray") { store.trayFiles.removeAll { $0 == path } }
            Divider()
            Button("Move to Trash") { FDController.shared.features.tray.trash(path) }
        }
    }

    private func folderSection(_ folder: String) -> some View {
        let url = URL(fileURLWithPath: folder)
        let items = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? [])
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .prefix(5)
        return VStack(alignment: .leading, spacing: 6) {
            label(url.lastPathComponent.uppercased())
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.prefix(3)), id: \.path) { f in
                    Button { NSWorkspace.shared.open(f) } label: {
                        HStack(spacing: 6) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 18, height: 18)
                            Text(f.lastPathComponent).font(.system(size: 11)).lineLimit(1)
                        }.frame(width: 130, alignment: .leading)
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(width: 146, height: 96, alignment: .topLeading).background(FDCardBackground(opacity: 0.06))
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                FDDrops.move(providers: providers, intoFolder: folder)
                return true
            }
        }
    }

    // MARK: Open Apps / Widgets

    private var openApps: some View {
        let profile = store.active
        let pinned = Set(profile.items.compactMap(\.bundleID))
        let apps = FDApps.shared.running.filter { !(store.s.trayHidePinned && ($0.bundleIdentifier.map(pinned.contains) ?? false)) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 10), spacing: 6) {
            ForEach(apps.prefix(20), id: \.processIdentifier) { app in
                Button { app.unhide(); app.activate(options: [.activateAllWindows]); close() } label: {
                    VStack(spacing: 3) {
                        Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 32, height: 32)
                        Text(app.localizedName ?? "").font(.system(size: 9)).lineLimit(1).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(8).frame(height: 112, alignment: .top).background(FDCardBackground(opacity: 0.06))
    }

    private var widgets: some View {
        VStack(alignment: .leading, spacing: 6) {
            if store.stacks.isEmpty {
                Text("Add widget stacks in dock settings and they are listed here.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(store.stacks) { st in
                HStack {
                    Image(systemName: "square.grid.3x3.fill")
                    Text(st.name).font(.system(size: 13, weight: .semibold))
                    Text(st.widgetIDs.compactMap { FDWidgetCatalog.shared.widget($0)?.title }.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                }.padding(8).background(FDCardBackground(opacity: 0.06))
            }
        }.frame(height: 112, alignment: .top)
    }
}

// MARK: - Settings rows

struct FDTrayFolders: View {
    private let store = FDStore.shared
    var body: some View {
        HStack(spacing: 6) {
            ForEach(store.s.trayPinnedFolders, id: \.self) { f in
                Button((f as NSString).lastPathComponent) { store.s.trayPinnedFolders.removeAll { $0 == f } }
                    .buttonStyle(.bordered).help("Click to remove")
            }
            if store.s.trayPinnedFolders.count < 3 {
                Button("Add Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    if panel.runModal() == .OK, let u = panel.url { store.s.trayPinnedFolders.append(u.path) }
                }.buttonStyle(.bordered)
            }
        }
    }
}

struct FDTrayChrome: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content } else { content.fdPanel(26) }
    }
}
