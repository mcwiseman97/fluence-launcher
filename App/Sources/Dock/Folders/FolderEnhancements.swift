import AppKit
import CoreServices
import Observation
import QuickLookUI
import SwiftUI

// What the stacks on the Fluence Dock add to the folder views: a source that need not be a folder (Recents), files
// that can be dragged out of a fan, grid or list, Quick Look on Space, and the Recents tile itself.

/// Where a fan, grid or list gets its items.
struct FolderSource {
    let title: String
    /// What "Open in Finder" opens; nil leaves that row out (Recents has no folder to open).
    let openURL: URL?
    let items: () -> [URL]

    static func folder(_ url: URL, sort: FolderSort) -> FolderSource {
        FolderSource(title: url.lastPathComponent, openURL: url, items: { FolderContents.items(in: url, sort: sort) })
    }
}

// MARK: - Dragging files out

extension View {
    /// Lets the file be dragged out of a stack into Finder, a message, a web page. The stack stays open for the
    /// drag and closes once the file has been let go.
    func dockFileDrag(_ url: URL, dismiss: @escaping @MainActor () -> Void) -> some View {
        onDrag {
            Task { @MainActor in
                while NSEvent.pressedMouseButtons != 0 { try? await Task.sleep(for: .milliseconds(60)) }
                try? await Task.sleep(for: .milliseconds(250))
                dismiss()
            }
            return NSItemProvider(object: url as NSURL)
        } preview: {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 28, height: 28)
                Text(url.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
        }
    }
}

// MARK: - Quick Look on Space

/// A Quick Look window that never takes the keyboard, so the stack under it stays open and keeps hearing Space.
@MainActor
final class DockQuickLook {
    static let shared = DockQuickLook()

    private final class Panel: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isFloatingPanel = true
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            hidesOnDeactivate = false
            isReleasedWhenClosed = false
            setAccessibilityLabel("Quick Look")
        }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: Panel?
    private(set) var url: URL?
    var isShowing: Bool { panel != nil }

    func toggle(_ file: URL) {
        if url == file, panel != nil { close(); return }
        show(file)
    }

    func show(_ file: URL) {
        close()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: min(720, visible.width - 80), height: min(560, visible.height - 120))
        let panel = Panel()
        let host = NSHostingView(rootView: QuickLookCard(url: file, close: { [weak self] in self?.close() }).padding(24))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + 30, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        url = file
    }

    func close() {
        guard let panel else { return }
        if let root = panel.contentView { QLPreviewView.closeAll(in: root) }
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        url = nil
    }
}

/// Space previews the item under the pointer; Escape closes the preview before it closes the stack.
private struct DockQuickLookModifier: ViewModifier {
    let hovered: URL?
    @State private var box = Box()

    final class Box {
        var url: URL?
        var monitor: Any?
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: hovered) { _, new in box.url = new }
            .onAppear {
                box.url = hovered
                guard box.monitor == nil else { return }
                let box = box
                box.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    let code = event.keyCode
                    let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                    let taken = MainActor.assumeIsolated { () -> Bool in
                        if code == 49, plain {
                            if let url = box.url { DockQuickLook.shared.toggle(url) } else { DockQuickLook.shared.close() }
                            return true
                        }
                        if code == 53, DockQuickLook.shared.isShowing {
                            DockQuickLook.shared.close()
                            return true
                        }
                        return false
                    }
                    return taken ? nil : event
                }
            }
            .onDisappear {
                if let monitor = box.monitor { NSEvent.removeMonitor(monitor) }
                box.monitor = nil
                DockQuickLook.shared.close()
            }
    }
}

extension View {
    func dockQuickLook(hovered: URL?) -> some View { modifier(DockQuickLookModifier(hovered: hovered)) }
}

// MARK: - Recents

/// The files opened most lately, from Spotlight: the last fortnight, in the home folder, newest first.
@MainActor
@Observable
final class RecentFiles {
    static let shared = RecentFiles()

    private(set) var items: [URL] = []
    private(set) var loadedAt = Date.distantPast
    @ObservationIgnored private var loading = false

    func refresh(force: Bool = false) {
        guard !loading, force || Date().timeIntervalSince(loadedAt) > 25 else { return }
        loading = true
        let home = NSHomeDirectory()
        Task.detached(priority: .utility) {
            let found = Self.query(home: home)
            await MainActor.run {
                let shared = RecentFiles.shared
                if found != shared.items { shared.items = found }
                shared.loadedAt = Date()
                shared.loading = false
            }
        }
    }

    private nonisolated static func query(home: String) -> [URL] {
        let text = "kMDItemLastUsedDate >= $time.today(-14) && kMDItemContentTypeTree != 'public.folder'cd && kMDItemContentTypeTree != 'com.apple.application'cd"
        guard let query = MDQueryCreate(kCFAllocatorDefault, text as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [home] as CFArray, 0)
        MDQuerySetMaxCount(query, 400)
        guard MDQueryExecute(query, CFOptionFlags(1)) else { return [] }   // 1: kMDQuerySynchronous
        var rows: [(url: URL, date: Date)] = []
        let manager = FileManager.default
        for index in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date,
                  !path.contains("/Library/"), !path.contains("/."), !path.hasPrefix(home + "/.Trash"),
                  manager.fileExists(atPath: path) else { continue }
            rows.append((URL(fileURLWithPath: path), date))
        }
        return rows.sorted { $0.date > $1.date }.prefix(60).map(\.url)
    }
}

extension BuiltInDockWidgets {
    static var recents: DockWidget {
        let source = FolderSource(title: "Recents", openURL: nil, items: { RecentFiles.shared.items })
        var widget = DockWidget(
            id: "recents", title: "Recents", symbol: "clock", defaultSide: .right,
            tile: { AnyView(RecentsTile()) },
            detail: { AnyView(RecentsPopup(source: source)) },
            detailSize: CGSize(width: 760, height: 820),
            inline: { AnyView(RecentsInline()) },
            inlineWidth: 190
        )
        widget.fittedSize = {
            let count = RecentFiles.shared.items.count
            let columns = max(1, min(FolderGrid.columns, count))
            let rows = max(1, min(4, Int((Double(count) / Double(FolderGrid.columns)).rounded(.up))))
            return CGSize(width: CGFloat(max(columns, 3)) * FolderGrid.cell.width + 36, height: CGFloat(rows) * FolderGrid.cell.height + 78)
        }
        widget.bare = true
        widget.popupShadow = true
        widget.accessibilityValue = {
            let count = RecentFiles.shared.items.count
            return count == 0 ? "No recent files" : "\(count) recent file\(count == 1 ? "" : "s"), newest \(RecentFiles.shared.items[0].lastPathComponent)"
        }
        return widget
    }
}

/// Reloads the list when it arrives, so a popup opened a moment before Spotlight answered fills in.
private struct RecentsPopup: View {
    let source: FolderSource
    private let recents = RecentFiles.shared

    var body: some View {
        FolderGrid(source: source)
            .id(recents.loadedAt)
            .task { recents.refresh(force: true) }
    }
}

/// The newest three files piled up, as a Downloads stack shows them.
private struct RecentsTile: View {
    private let recents = RecentFiles.shared
    @Environment(\.dockTileSide) private var side

    var body: some View {
        Group {
            if recents.items.isEmpty {
                DockTileLabel(symbol: "clock", caption: "Recents")
            } else {
                ZStack {
                    ForEach(Array(recents.items.prefix(3).enumerated().reversed()), id: \.element) { index, item in
                        FileThumbnail(url: item, size: 64)
                            .frame(width: side * 0.8, height: side * 0.8)
                            .rotationEffect(.degrees([0, -7, 6][index]))
                            .offset(x: CGFloat([0, -2, 2][index]), y: CGFloat([0, -1, -2][index]))
                            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    }
                }
                .frame(width: side, height: side)
            }
        }
        .task {
            while !Task.isCancelled {
                recents.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

private struct RecentsInline: View {
    private let recents = RecentFiles.shared

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "clock").font(.system(size: 22, weight: .medium))
            VStack(alignment: .leading, spacing: 1) {
                Text("Recents").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(recents.items.first?.lastPathComponent ?? "Nothing yet").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .task { recents.refresh() }
    }
}

// MARK: - Undo toast

/// A small floating "Moved 3 items to Downloads · Undo" that stays a few seconds.
@MainActor
final class DockToast {
    static let shared = DockToast()
    private var panel: NSPanel?
    private var work: DispatchWorkItem?

    private final class Panel: NSPanel {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            isFloatingPanel = true
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            hidesOnDeactivate = false
            isReleasedWhenClosed = false
        }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    func show(_ message: String, actionTitle: String? = nil, duration: TimeInterval = 8, action: (@MainActor () -> Void)? = nil) {
        dismiss()
        let view = DockToastView(message: message, actionTitle: actionTitle) { [weak self] in
            action?()
            self?.dismiss()
        }
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        host.sizingOptions = []
        host.safeAreaRegions = []
        let panel = Panel()
        panel.setAccessibilityLabel(message)
        panel.contentView = host
        panel.setFrame(FluenceDockController.shared.toastFrame(size: size), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: message + (actionTitle.map { ". \($0) available." } ?? ""), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss() {
        work?.cancel()
        work = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

private struct DockToastView: View {
    let message: String
    let actionTitle: String?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(.system(size: 13, weight: .medium)).lineLimit(1)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("fdock-toast-action")
            }
        }
        .padding(.horizontal, 16).frame(height: 38)
        .foregroundStyle(.white)
        .background { FrostedSurface(cornerRadius: 19) }
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}
