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
        detailSize: CGSize(width: 440, height: 560),
        fittedSize: {
            let rows = max(1, Int((Double(min(ShelfModel.shared.items.count, 24)) / 4).rounded(.up)))
            return CGSize(width: 440, height: CGFloat(ShelfModel.shared.items.isEmpty ? 260 : 430 + rows * 104))
        },
        inline: { AnyView(ShelfInline()) },
        inlineWidth: 180,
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
    static let clearAfterKey = "shelfClearAfterDrag"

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

    // MARK: File actions

    /// What the shelf is doing, or what it last did. Shown under the action buttons.
    private(set) var status: String?
    private(set) var statusIsProblem = false
    private(set) var isWorking = false

    /// Swaps the files an action used for the ones it made, keeping their place on the shelf.
    private func replace(_ used: [URL], with made: [URL]) {
        let usedPaths = Set(used.map { $0.standardizedFileURL.path })
        let place = items.firstIndex { usedPaths.contains($0.path) } ?? 0
        items.removeAll { usedPaths.contains($0.path) }
        let fresh = made.map { ShelfItem(path: $0.standardizedFileURL.path) }.filter { item in !items.contains { $0.path == item.path } }
        items.insert(contentsOf: fresh, at: min(place, items.count))
        save()
    }

    /// Runs an action away from the main thread and reports how it went.
    private func perform(_ working: String, _ work: @escaping @Sendable () throws -> (used: [URL], made: [URL], done: String)) {
        guard !isWorking else { return }
        isWorking = true
        statusIsProblem = false
        status = working
        Task {
            let outcome: Result<(used: [URL], made: [URL], done: String), Error> = await Task.detached(priority: .userInitiated) {
                Result { try work() }
            }.value
            isWorking = false
            switch outcome {
            case .success(let result):
                if !result.used.isEmpty || !result.made.isEmpty { replace(result.used, with: result.made) }
                status = result.done
            case .failure(let error):
                statusIsProblem = true
                status = error.localizedDescription
            }
        }
    }

    func compress() {
        let urls = items.map(\.url)
        perform("Compressing…") {
            let archive = try FileActions.compress(urls)
            return (urls, [archive], "Made \(archive.lastPathComponent), beside the original\(urls.count == 1 ? "" : "s").")
        }
    }

    func extract() {
        let urls = items.map(\.url).filter(FileActions.isArchive)
        perform("Extracting…") {
            let folders = try FileActions.extract(urls)
            return (urls, folders, folders.count == 1 ? "Extracted to \(folders[0].lastPathComponent)." : "Extracted \(folders.count) archives.")
        }
    }

    func convertImages(to format: FileActions.ImageFormat) {
        let urls = items.map(\.url).filter(FileActions.isImage)
        perform("Converting…") {
            let made = try FileActions.remakeImages(urls, format: format, longestSide: nil)
            return (urls, made, "Made \(made.count) \(format.rawValue) file\(made.count == 1 ? "" : "s"). The originals are untouched.")
        }
    }

    func shrinkImages() {
        let urls = items.map(\.url).filter(FileActions.isImage)
        perform("Shrinking…") {
            let made = try FileActions.remakeImages(urls, format: nil, longestSide: 1600)
            return (urls, made, "Made \(made.count) smaller cop\(made.count == 1 ? "y" : "ies"). The originals are untouched.")
        }
    }

    func mergePDFs() {
        let urls = items.map(\.url).filter(FileActions.isPDF)
        perform("Merging…") {
            let merged = try FileActions.mergePDFs(urls)
            return (urls, [merged], "Made \(merged.lastPathComponent) from \(urls.count) PDFs.")
        }
    }

    func rename(to base: String) {
        let urls = items.map(\.url)
        perform("Renaming…") {
            let pairs = try FileActions.rename(urls, to: base)
            return (pairs.map(\.old), pairs.map(\.new), "Renamed \(pairs.count) file\(pairs.count == 1 ? "" : "s").")
        }
    }

    func sendToPhone() {
        let urls = items.map(\.url)
        perform("Sending…") {
            let count = try FileActions.sendToPhone(urls)
            return ([], [], "Copied \(count) file\(count == 1 ? "" : "s") to iCloud Drive › Fluence Files.")
        }
    }
}

private struct ShelfInline: View {
    @State private var model = ShelfModel.shared
    var body: some View {
        DockInlineLabel(symbol: "tray.and.arrow.down", title: "Shelf",
                        detail: model.items.isEmpty ? "Drop files here" : "\(model.items.count) file\(model.items.count == 1 ? "" : "s")")
    }
}

private struct ShelfTile: View {
    @State private var model = ShelfModel.shared

    var body: some View {
        DockTileLabel(symbol: "tray.and.arrow.down",
                      caption: model.items.isEmpty ? "Shelf" : "\(model.items.count) file\(model.items.count == 1 ? "" : "s")")
    }
}

private struct ShelfPopup: View {
    /// True for the window a shake opens: everything is laid out at its natural height with nothing scrolling,
    /// so the window can be exactly as tall as the shelf.
    var showsAll = false
    @State private var model = ShelfModel.shared
    @State private var targeted = false
    @AppStorage(ShelfShake.enabledKey) private var shake = true
    @AppStorage(ShelfModel.clearAfterKey) private var clearAfter = true
    @Environment(\.dismissDockPopover) private var dismissPopover
    @State private var shareItems: [Any]?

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
                // The pile and the file list scroll together, so a window shorter than its content (a small screen,
                // a long list) never cuts anything off or lays the list under the toggles.
                if showsAll {
                    shelfBody
                } else {
                    ScrollView { shelfBody }
                        .scrollIndicators(.hidden)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Empty the shelf after dragging the stack out", isOn: $clearAfter)
                    .accessibilityIdentifier("shelf-clear-after")
                Toggle("Shake a file you're dragging to open the shelf", isOn: $shake)
                    .accessibilityIdentifier("shelf-shake")
            }
            .toggleStyle(.switch).controlSize(.small).font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private var shelfBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            stack
            Text("IN THE STACK").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(model.items) { item in cell(item) }
            }
        }
    }

    /// Everything on the shelf as one pile. Dragging the pile moves every file together.
    private var stack: some View {
        let urls = model.items.map(\.url)
        return VStack(spacing: 8) {
            ZStack {
                ForEach(Array(urls.prefix(4).enumerated().reversed()), id: \.offset) { index, url in
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 64, height: 64)
                        .rotationEffect(.degrees(Double(index) * 5 * (index.isMultiple(of: 2) ? 1 : -1)))
                        .offset(x: CGFloat(index) * 3, y: CGFloat(index) * -3)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                }
                if urls.count > 1 {
                    Text("\(urls.count)")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                        .background(Color.accentColor, in: Capsule())
                        .offset(x: 34, y: -30)
                }
                ShelfStackDragSource(
                    urls: { model.items.map(\.url) },
                    onFinished: { moved in if moved && clearAfter { model.clear() } }
                )
            }
            .frame(width: 130, height: 84)
            Text(urls.count == 1 ? "Drag to move it" : "Drag to move all \(urls.count) files together")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Reveal All") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    .accessibilityIdentifier("shelf-reveal")
                Button("Copy Paths") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
                }
                .accessibilityIdentifier("shelf-copy-paths")
            }
            .controlSize(.small)
            // Send the whole pile straight to someone, without dragging it anywhere.
            HStack(spacing: 8) {
                shareButton("AirDrop", "wifi", service: .sendViaAirDrop, urls: urls)
                shareButton("Mail", "envelope", service: .composeEmail, urls: urls)
                shareButton("Messages", "message", service: .composeMessage, urls: urls)
                Button { shareItems = urls } label: { Label("More…", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("shelf-share-more")
            }
            .controlSize(.small)
            .labelStyle(.titleOnly)
            actions(urls)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background { ShareAnchor(items: $shareItems) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-stack")
    }

    /// Things to do to the pile itself: the ones that fit what is on the shelf are offered.
    @ViewBuilder
    private func actions(_ urls: [URL]) -> some View {
        let images = urls.filter(FileActions.isImage).count
        let pdfs = urls.filter(FileActions.isPDF).count
        let archives = urls.filter(FileActions.isArchive).count
        HStack(spacing: 8) {
            Button("Compress") { model.compress() }
                .accessibilityIdentifier("shelf-compress")
            if archives > 0 {
                Button("Extract") { model.extract() }
                    .accessibilityIdentifier("shelf-extract")
            }
            Menu("More Actions") {
                if images > 0 {
                    Menu("Convert \(images == 1 ? "Image" : "\(images) Images") To") {
                        ForEach(FileActions.ImageFormat.allCases) { format in
                            Button(format.rawValue) { model.convertImages(to: format) }
                        }
                    }
                    Button("Shrink \(images == 1 ? "Image" : "\(images) Images") for Sharing") { model.shrinkImages() }
                }
                if pdfs > 1 { Button("Merge \(pdfs) PDFs") { model.mergePDFs() } }
                Button(urls.count == 1 ? "Rename…" : "Rename All…") { askForName(count: urls.count) }
                Divider()
                Button("Send to Phone") { model.sendToPhone() }
            }
            .fixedSize()
            .accessibilityIdentifier("shelf-more-actions")
        }
        .controlSize(.small)
        .disabled(model.isWorking)
        if let status = model.status {
            HStack(spacing: 6) {
                if model.isWorking { ProgressView().controlSize(.mini) }
                Text(status)
                    .font(.caption)
                    .foregroundStyle(model.statusIsProblem ? Color.orange : Color.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 12)
            .accessibilityIdentifier("shelf-status")
        }
    }

    /// Asks for the new name with a standard sheet-style alert.
    private func askForName(count: Int) {
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Rename this file" : "Rename \(count) files"
        alert.informativeText = count == 1 ? "The file keeps its extension and stays where it is."
            : "They become “Name 1”, “Name 2” and so on, keep their extensions and stay where they are."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.rename(to: field.stringValue)
    }

    /// A button for one macOS sharing service. Hidden when this Mac doesn't offer it (no Mail account, no AirDrop).
    @ViewBuilder
    private func shareButton(_ title: String, _ symbol: String, service: NSSharingService.Name, urls: [URL]) -> some View {
        if let sharing = NSSharingService(named: service), sharing.canPerform(withItems: urls) {
            Button {
                sharing.perform(withItems: urls)
                dismissPopover()
            } label: { Label(title, systemImage: symbol) }
            .accessibilityIdentifier("shelf-share-" + title.lowercased())
        }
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
            Button("AirDrop…") { NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [url]) }
            Button("Share…") { shareItems = [url] }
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
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.dockClearFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        // As tall as the shelf's content is, so every file shows at once; only a shelf taller than the screen scrolls.
        let width: CGFloat = 440
        let maxHeight = visible.height - 16
        let measure = NSHostingView(rootView: ShelfFloatingContent(showsAll: true)
            .modelContainer(AppDelegate.shared?.dataContainer ?? (try! FluenceStore.makeContainer(inMemory: true))))
        measure.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        measure.layoutSubtreeIfNeeded()
        let natural = measure.fittingSize.height
        let fits = natural > 0 && natural <= maxHeight
        let size = CGSize(width: min(width, visible.width - 16), height: fits ? natural : maxHeight)
        let panel = DockPopoverPanel(size: size)
        panel.staysOpen = true
        panel.hasShadow = true
        panel.onClose = { [weak self] in self?.floating = nil }
        let content = ShelfFloatingContent(showsAll: fits)
            .environment(\.dismissDockPopover, { [weak self] in self?.floating?.orderOut(nil); self?.floating = nil })
            .modelContainer(AppDelegate.shared?.dataContainer ?? (try! FluenceStore.makeContainer(inMemory: true)))
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        panel.contentView = host
        var x = mouse.x + 40
        if x + size.width > visible.maxX - 8 { x = mouse.x - 40 - size.width }
        let y = min(max(mouse.y - size.height / 2, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        floating = panel
    }
}

private struct ShelfFloatingContent: View {
    var showsAll = false
    var body: some View {
        ShelfPopup(showsAll: showsAll)
            .background { FrostedSurface(cornerRadius: 22) }
    }
}


// MARK: - Dragging the whole stack

/// A transparent layer over the pile that starts one drag carrying every file, so they land together.
private struct ShelfStackDragSource: NSViewRepresentable {
    let urls: () -> [URL]
    let onFinished: (Bool) -> Void

    func makeNSView(context: Context) -> StackView {
        let view = StackView()
        view.urls = urls
        view.onFinished = onFinished
        return view
    }

    func updateNSView(_ view: StackView, context: Context) {
        view.urls = urls
        view.onFinished = onFinished
    }

    final class StackView: NSView, NSDraggingSource {
        var urls: () -> [URL] = { [] }
        var onFinished: (Bool) -> Void = { _ in }
        private var downPoint: NSPoint?
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard !dragging, let start = downPoint,
                  hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
            let files = urls().filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !files.isEmpty else { return }
            dragging = true
            let local = convert(event.locationInWindow, from: nil)
            let items = files.enumerated().map { index, url -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let offset = CGFloat(min(index, 5)) * 4
                item.setDraggingFrame(NSRect(x: local.x - 28 + offset, y: local.y - 28 - offset, width: 56, height: 56),
                                      contents: NSWorkspace.shared.icon(forFile: url.path))
                return item
            }
            let session = beginDraggingSession(with: items, event: event, source: self)
            session.draggingFormation = .pile
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic, .move] : [.copy, .generic]
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
            downPoint = nil
            onFinished(!operation.isEmpty)
        }
    }
}
