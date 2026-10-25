import AppKit
import SwiftUI

/// The strip of window previews that opens above an app's tile when the pointer rests on it.
@MainActor
final class DockWindowPreviews {
    static let shared = DockWindowPreviews()

    /// How long the pointer rests on a tile before its windows show.
    private let delay: Duration = .milliseconds(450)
    private var pending: Task<Void, Never>?
    private var panel: TextActionsPanel?
    private var model: SwitcherModel?
    private var watcher: Timer?
    private var tileRect = NSRect.zero
    private var lastInside = Date()
    private weak var dock: FluenceDockModel?
    private(set) var tileID: UUID?
    /// Opened from the keyboard: the previews stay until closed, wherever the pointer is.
    private var keyboardDriven = false
    var isShowing: Bool { panel != nil }

    /// The title of the window the keyboard has chosen.
    var selectedTitle: String? {
        guard let model, model.windows.indices.contains(model.selection) else { return nil }
        let window = model.windows[model.selection]
        return window.title.isEmpty ? window.app : window.title
    }

    /// Estimated memory footprint in bytes of the preview panel and its thumbnails.
    var memoryFootprint: UInt64 {
        guard let panel, panel.isVisible else { return 0 }
        let scale = panel.backingScaleFactor > 0 ? panel.backingScaleFactor : 2.0
        let frame = panel.frame
        var bytes = UInt64(max(frame.width, 1) * scale * max(frame.height, 1) * scale * 4 * 2)
        if let model {
            for image in model.thumbnails.values {
                let w = max(image.size.width * scale, 1)
                let h = max(image.size.height * scale, 1)
                bytes += UInt64(w * h * 4)
            }
        }
        return bytes
    }

    /// The pointer came to rest on a running app's tile. `rect` is the tile on screen.
    func pointerEntered(_ tile: DockTile, in dock: FluenceDockModel, rect: NSRect, screen: NSRect) {
        FeatureMeter.shared.time(.fluenceDock) {
            guard tileID != tile.id else { lastInside = Date(); return }
            pending?.cancel()
            // Moving along the dock with previews already up swaps them at once, as the macOS Dock's menus do.
            let wait: Duration = panel == nil ? delay : .milliseconds(120)
            pending = Task { [weak self, weak dock] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, let dock, dock.hovered == tile.id else { return }
                self.show(tile, in: dock, rect: rect, screen: screen)
            }
        }
    }

    func pointerLeft(_ tile: DockTile) {
        if tileID != tile.id { pending?.cancel() }
    }

    func close() {
        keyboardDriven = false
        pending?.cancel()
        watcher?.invalidate()
        watcher = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        model = nil
        dock?.previewing = nil
        dock = nil
        tileID = nil
    }

    /// Shows an app's windows at once for keyboard control, with the first chosen. Returns how many there are.
    @discardableResult
    func showForKeyboard(_ tile: DockTile, in dock: FluenceDockModel, rect: NSRect, screen: NSRect) -> Int {
        show(tile, in: dock, rect: rect, screen: screen, keyboard: true)
        return model.map { min($0.windows.count, 6) } ?? 0
    }

    func moveSelection(_ delta: Int) {
        guard let model else { return }
        let count = min(model.windows.count, 6)
        guard count > 0 else { return }
        model.selection = ((model.selection + delta) % count + count) % count
    }

    /// Raises the chosen window. Returns false if there was none.
    func activateSelection() -> Bool {
        guard let model, model.windows.indices.contains(model.selection) else { return false }
        let window = model.windows[model.selection]
        close()
        WindowSwitcher.shared.activate(window)
        return true
    }

    private func show(_ tile: DockTile, in dock: FluenceDockModel, rect: NSRect, screen: NSRect, keyboard: Bool = false) {
        FeatureMeter.shared.time(.fluenceDock) {
            close()
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: tile.item.ref).first else { return }
            let model = SwitcherModel()
            model.load(only: app.processIdentifier, startOnSecond: false)
            model.selection = keyboard ? 0 : -1
            // An app with no window on this desktop has nothing to preview; its tile keeps its plain label.
            guard !model.windows.isEmpty else { return }
            let shown = Array(model.windows.prefix(6))
            let card = CGSize(width: 196, height: 158)
            let size = CGSize(width: CGFloat(shown.count) * card.width + CGFloat(shown.count - 1) * 8 + 20, height: card.height + 20)

        var origin: CGPoint
        switch dock.profile.edge {
        case .bottom: origin = CGPoint(x: rect.midX - size.width / 2, y: rect.maxY + 14)
        case .left: origin = CGPoint(x: rect.maxX + 14, y: rect.midY - size.height / 2)
        case .right: origin = CGPoint(x: rect.minX - 14 - size.width, y: rect.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)

        let view = DockWindowPreviewStrip(model: model, windows: shown, card: card,
                                          choose: { [weak self] window in
                                              self?.close()
                                              WindowSwitcher.shared.activate(window)
                                          },
                                          closed: { [weak self] in if model.windows.isEmpty { self?.close() } })
        let panel = TextActionsPanel(canBecomeKey: false)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.model = model
        self.dock = dock
        tileID = tile.id
        tileRect = rect
        dock.previewing = tile.id
        lastInside = Date()
        keyboardDriven = keyboard

        // The previews stay while the pointer is on the tile, on them, or crossing between the two.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
        }
    }

    private func check() {
        guard let panel, !keyboardDriven, !DockMenuTracking.active else { return }
        let pointer = NSEvent.mouseLocation
        // On the tile, on the previews, or in the gap between them.
        let inside = panel.frame.insetBy(dx: -4, dy: -4).contains(pointer) || tileRect.insetBy(dx: -2, dy: -2).contains(pointer)
            || panel.frame.union(tileRect).insetBy(dx: -4, dy: -4).contains(pointer)
        if inside {
            lastInside = Date()
        } else if Date().timeIntervalSince(lastInside) > 0.25 {
            close()
        }
    }
}

/// One row of an app's windows: a picture of each, its title, and close and minimise buttons under the pointer.
private struct DockWindowPreviewStrip: View {
    @State var model: SwitcherModel
    let windows: [SwitchWindow]
    let card: CGSize
    let choose: (SwitchWindow) -> Void
    let closed: () -> Void
    @State private var hovered: CGWindowID?

    var body: some View {
        let live = Set(model.windows.map(\.id))
        HStack(spacing: 8) {
            ForEach(windows.filter { live.contains($0.id) }) { window in
                let chosen = model.windows.indices.contains(model.selection) && model.windows[model.selection].id == window.id
                Button { choose(window) } label: { face(window, chosen: chosen) }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        if inside { hovered = window.id } else if hovered == window.id { hovered = nil }
                    }
                    .accessibilityLabel(window.title.isEmpty ? window.app : window.title)
                    .accessibilityIdentifier("fdock-preview-\(window.id)")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 18) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Windows")
    }

    private func face(_ window: SwitchWindow, chosen: Bool) -> some View {
        let isHovered = hovered == window.id || chosen
        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(0.35))
                if let image = model.thumbnails[window.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(4)
                } else if let icon = window.icon {
                    Image(nsImage: icon).resizable().frame(width: 40, height: 40).opacity(0.85)
                }
            }
            .frame(height: card.height - 34)
            .overlay(alignment: .topLeading) {
                if isHovered {
                    HStack(spacing: 5) {
                        control("xmark", "Close") {
                            WindowSwitcher.closeWindow(window)
                            model.remove { $0.id == window.id }
                            closed()
                        }
                        control("minus", "Minimise") {
                            WindowSwitcher.minimizeWindow(window)
                            model.remove { $0.id == window.id }
                            closed()
                        }
                    }
                    .padding(6)
                }
            }
            Text(window.title.isEmpty ? window.app : window.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 4)
        }
        .padding(6)
        .frame(width: card.width, height: card.height)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(.white.opacity(isHovered ? 0.16 : 0.05))
        }
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color(white: 0.2).opacity(0.95), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
