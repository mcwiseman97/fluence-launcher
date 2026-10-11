import AppKit
import FluenceData
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// A shelf for the file you are carrying from one place to another: drop it on the tile (or in the popup), go to
/// the app that needs it, and drag it back out. The shelf keeps references, never copies, and forgets files that
/// have since been moved or deleted.
extension BuiltInDockWidgets {
    static let shelf = DockWidget(
        id: "shelf", title: "Shelf", symbol: "tray.and.arrow.down",
        tile: { AnyView(ShelfTile()) },
        detail: { AnyView(ShelfPopup()) },
        detailSize: CGSize(width: 440, height: 440),
        fittedSize: {
            let rows = max(1, Int((Double(min(ShelfModel.shared.items.count, 24)) / 4).rounded(.up)))
            return CGSize(width: 440, height: CGFloat(170 + rows * 104))
        },
        staysOpen: true,
        acceptsFileDrops: { ShelfModel.shared.add($0) }
    )
}

struct ShelfItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var added = Date()
    var url: URL { URL(fileURLWithPath: path) }
}

@MainActor
@Observable
final class ShelfModel {
    static let shared = ShelfModel()
    static let limit = 60

    private(set) var items: [ShelfItem] = []

    private init() {
        items = DockWidgetStore.load([ShelfItem].self, widget: "shelf", file: "items.json") ?? []
        prune()
    }

    func add(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path), !items.contains(where: { $0.path == path }) else { continue }
            items.insert(ShelfItem(path: path), at: 0)
        }
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    /// Forgets files that no longer exist.
    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept.count != items.count { items = kept; save() }
    }

    private func save() { DockWidgetStore.save(items, widget: "shelf", file: "items.json") }
}

private struct ShelfTile: View {
    @State private var model = ShelfModel.shared

    var body: some View {
        DockTileLabel(symbol: "tray.and.arrow.down",
                      value: model.items.isEmpty ? "Shelf" : "\(model.items.count)",
                      caption: model.items.isEmpty ? "drop" : "files")
    }
}

private struct ShelfPopup: View {
    @State private var model = ShelfModel.shared
    @State private var targeted = false
    @AppStorage(ShelfShake.enabledKey) private var shake = true
    @Environment(\.dismissDockPopover) private var dismissPopover

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Shelf", systemImage: "tray.and.arrow.down").font(.headline)
                Spacer()
                if !model.items.isEmpty {
                    Button("Clear") { model.clear() }
                        .controlSize(.small)
                        .accessibilityIdentifier("shelf-clear")
                }
                Button { dismissPopover() } label: { Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(.rect) }
                    .buttonStyle(DockRowButtonStyle())
                    .help("Close the shelf")
                    .accessibilityLabel("Close the shelf")
                    .accessibilityIdentifier("shelf-close")
            }
            if model.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("Drop files here").font(.subheadline.weight(.medium))
                    Text("Then drag them out into any app or folder.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(model.items) { item in cell(item) }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 8) {
            Toggle("Shake a file you're dragging to open the shelf", isOn: $shake)
                .toggleStyle(.switch).controlSize(.small).font(.caption)
                .accessibilityIdentifier("shelf-shake")
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .padding(6)
                .allowsHitTesting(false)
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            FileDrop.urls(from: providers) { model.add($0) }
            return true
        }
        .onAppear { model.prune() }
    }

    private func cell(_ item: ShelfItem) -> some View {
        let url = item.url
        return VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 40, height: 40)
            Text(url.lastPathComponent)
                .font(.caption).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8).padding(.horizontal, 4)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onDrag { NSItemProvider(object: url as NSURL) }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .help(url.path)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Divider()
            Button("Remove from Shelf") { model.remove(item.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityIdentifier("shelf-item-" + item.id.uuidString)
        .accessibilityAction(named: "Remove from Shelf") { model.remove(item.id) }
    }
}


// MARK: - Shake to open

/// Watches for a file being dragged and shaken. A shake opens the shelf next to the pointer (or its Dock popup),
/// so a file that is already in your hand can be set down without going anywhere first.
@MainActor
final class ShelfShake {
    static let shared = ShelfShake()
    static let enabledKey = "shelfShakeEnabled"

    private var monitors: [Any] = []
    private var downCount = 0
    private var samples: [(time: TimeInterval, x: CGFloat)] = []
    private var lastTrigger: TimeInterval = 0
    private var floating: DockPopoverPanel?

    /// Dock widgets and the bar can be off; the shake only works while the shelf is available.
    private var available: Bool {
        UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func start() {
        guard monitors.isEmpty else { return }
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            MainActor.assumeIsolated { ShelfShake.shared.began() }
        }
        let drag = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { event in
            let time = event.timestamp
            MainActor.assumeIsolated { ShelfShake.shared.dragged(x: NSEvent.mouseLocation.x, time: time) }
        }
        monitors = [down, drag].compactMap { $0 }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        floating?.orderOut(nil)
        floating = nil
    }

    private func began() {
        downCount = NSPasteboard(name: .drag).changeCount
        samples.removeAll()
    }

    private func dragged(x: CGFloat, time: TimeInterval) {
        guard available else { return }
        let pasteboard = NSPasteboard(name: .drag)
        // Only a drag that put files on the drag pasteboard counts, not text selection or window moves.
        guard pasteboard.changeCount != downCount,
              pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return }
        samples.append((time, x))
        samples.removeAll { time - $0.time > 0.8 }
        guard time - lastTrigger > 1.5, Self.isShake(samples.map(\.x)) else { return }
        lastTrigger = time
        samples.removeAll()
        present()
    }

    /// Three or more back-and-forth reversals, each at least 35 points wide, within the window of samples.
    nonisolated static func isShake(_ xs: [CGFloat]) -> Bool {
        guard xs.count >= 6 else { return false }
        var reversals = 0
        var direction: CGFloat = 0
        var anchor = xs[0]
        for x in xs.dropFirst() {
            let delta = x - anchor
            guard abs(delta) >= 35 else { continue }
            let sign: CGFloat = delta > 0 ? 1 : -1
            if direction != 0, sign != direction { reversals += 1 }
            direction = sign
            anchor = x
        }
        return reversals >= 3
    }

    private func present() {
        let bar = DockBarController.shared
        if bar.isEnabled, bar.isWidgetEnabled("shelf") {
            bar.setPopup(true, for: "shelf")
            if bar.isPopupOpen("shelf") { return }
        }
        showFloating()
    }

    /// A shelf beside the pointer, for when the Dock bar is off.
    private func showFloating() {
        floating?.orderOut(nil)
        let size = CGSize(width: 440, height: 300)
        let panel = DockPopoverPanel(size: size)
        panel.staysOpen = true
        panel.hasShadow = true
        panel.onClose = { [weak self] in self?.floating = nil }
        let content = ShelfFloatingContent()
            .environment(\.dismissDockPopover, { [weak self] in self?.floating?.orderOut(nil); self?.floating = nil })
            .modelContainer(AppDelegate.shared?.dataContainer ?? (try! FluenceStore.makeContainer(inMemory: true)))
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        panel.contentView = host
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        var x = mouse.x + 40
        if x + size.width > visible.maxX - 8 { x = mouse.x - 40 - size.width }
        let y = min(max(mouse.y - size.height / 2, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        floating = panel
    }
}

private struct ShelfFloatingContent: View {
    var body: some View {
        ShelfPopup()
            .background { DockGlassSurface(cornerRadius: 22, blurRadius: 24, scrim: 0.62) }
    }
}
