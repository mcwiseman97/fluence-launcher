import AppKit
import SwiftUI

/// The small preview cards that slide in after a screenshot: copy, edit, pin, save, drag out, close.
@MainActor
final class QuickAccessController {
    static let shared = QuickAccessController()

    private struct Entry {
        let shot: ShotItem
        let panel: NSPanel
        var dismissal: DispatchWorkItem?
    }

    private var entries: [Entry] = []
    private static let size = NSSize(width: 244, height: 196)
    private static let maxCards = 4

    func show(_ shot: ShotItem) {
        while entries.count >= Self.maxCards { close(entries[0].shot.id) }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let id = shot.id
        let card = QuickAccessCard(
            shot: shot,
            onHover: { [weak self] hovering in self?.hover(id, hovering) },
            onClose: { [weak self] in self?.close(id) },
            onFinish: { [weak self] in self?.close(id) },
            onEdit: { AnnotationEditor.open(shot) },
            onDelete: { [weak self] in
                if let url = shot.fileURL { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                self?.close(id)
            }
        )
        let hosting = NSHostingView(rootView: card)
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = hosting
        entries.append(Entry(shot: shot, panel: panel))
        layout(animatingIn: panel)
        panel.orderFrontRegardless()
        scheduleDismissal(id)
    }

    private func layout(animatingIn newPanel: NSPanel? = nil) {
        guard let screen = ScreenGrabber.screen(containing: NSEvent.mouseLocation) else { return }
        let area = screen.visibleFrame
        for (index, entry) in entries.enumerated() {
            let target = NSRect(x: area.maxX - Self.size.width - 16,
                                y: area.minY + 16 + CGFloat(index) * (Self.size.height + 10),
                                width: Self.size.width, height: Self.size.height)
            if entry.panel === newPanel {
                entry.panel.setFrame(target.offsetBy(dx: 60, dy: 0), display: false)
                entry.panel.alphaValue = 0
                entry.panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.22
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    entry.panel.animator().setFrame(target, display: true)
                    entry.panel.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    entry.panel.animator().setFrame(target, display: true)
                }
            }
        }
    }

    private func hover(_ id: UUID, _ hovering: Bool) {
        if hovering { cancelDismissal(id) } else { scheduleDismissal(id) }
    }

    private func cancelDismissal(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.shot.id == id }) else { return }
        entries[index].dismissal?.cancel()
        entries[index].dismissal = nil
    }

    private func scheduleDismissal(_ id: UUID) {
        cancelDismissal(id)
        guard let index = entries.firstIndex(where: { $0.shot.id == id }) else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close(id) } }
        entries[index].dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ScreenshotSettings.quickAccessSeconds, execute: work)
    }

    func close(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.shot.id == id }) else { return }
        let entry = entries.remove(at: index)
        entry.dismissal?.cancel()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            entry.panel.animator().alphaValue = 0
        }, completionHandler: { entry.panel.orderOut(nil) })
        layout()
    }
}

private struct QuickAccessCard: View {
    let shot: ShotItem
    let onHover: (Bool) -> Void
    let onClose: () -> Void
    /// Called after Copy or Save, the two actions that finish with the card.
    let onFinish: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var note: String?

    var body: some View {
        ZStack {
            FrostedSurface(cornerRadius: 18)
            VStack(spacing: 8) {
                ZStack {
                    Image(nsImage: shot.image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onDrag { dragProvider() }

                    if hovering {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.42)).allowsHitTesting(false)
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                action("doc.on.doc", "Copy") { ScreenshotService.copy(shot.image); onFinish() }
                                action("pencil.tip.crop.circle", "Edit", onEdit)
                                action("pin", "Pin to screen") { PinnedImage.pin(shot.image) }
                            }
                            HStack(spacing: 8) {
                                action("text.viewfinder", "Copy text") { copyText() }
                                action(shot.fileURL == nil ? "square.and.arrow.down" : "folder", shot.fileURL == nil ? "Save" : "Show in Finder") { saveOrReveal() }
                                action("trash", "Delete", onDelete)
                            }
                        }
                    }
                }
                .frame(height: 140)

                HStack {
                    Text("\(Int(shot.pixelSize.width)) × \(Int(shot.pixelSize.height))")
                        .monospacedDigit()
                    Spacer()
                    Text(note ?? (shot.fileURL.map { "Saved to \($0.deletingLastPathComponent().lastPathComponent)" } ?? "Not saved"))
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 4)
            }
            .padding(10)

            if hovering {
                VStack {
                    HStack {
                        Button(action: onClose) {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(.black.opacity(0.6)))
                                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .accessibilityLabel("Close preview")
                        Spacer()
                    }
                    Spacer()
                }
                .padding(14)
            }
        }
        .frame(width: 244, height: 196)
        .onHover { inside in
            hovering = inside
            onHover(inside)
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private func action(_ symbol: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 34, height: 34)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .help(label)
        .accessibilityLabel(label)
    }

    private func flash(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { note = nil }
    }

    private func saveOrReveal() {
        if let url = shot.fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let url = ScreenshotService.shared.save(shot.image) {
            shot.fileURL = url
            onFinish()
        } else {
            flash("Couldn't save")
        }
    }

    private func copyText() {
        flash("Reading…")
        let image = shot.image
        Task {
            if let text = await TextGrab.recognize(image) {
                copyToPasteboard(text)
                flash("Text copied")
            } else {
                flash("No text found")
            }
        }
    }

    /// Dragging the card out gives a real file, so it can be dropped into a message, a document or a folder.
    private func dragProvider() -> NSItemProvider {
        if let url = shot.fileURL, let provider = NSItemProvider(contentsOf: url) { return provider }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(ScreenshotSettings.newFileName())
        if let data = ScreenshotSettings.encode(shot.image, as: ScreenshotSettings.format), (try? data.write(to: url)) != nil,
           let provider = NSItemProvider(contentsOf: url) { return provider }
        return NSItemProvider(object: shot.image)
    }
}

/// A picture kept above everything else on screen, for reference while working.
@MainActor
enum PinnedImage {
    private static var panels: [NSPanel] = []

    static func pin(_ image: NSImage) {
        let maxWidth: CGFloat = 520
        var size = image.size
        if size.width > maxWidth { size = NSSize(width: maxWidth, height: size.height * maxWidth / size.width) }
        let panel = PinnedPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentAspectRatio = size
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.masksToBounds = true
        let menu = NSMenu()
        let close = NSMenuItem(title: "Close", action: #selector(PinnedPanel.closePin), keyEquivalent: "")
        close.target = panel
        let copy = NSMenuItem(title: "Copy", action: #selector(PinnedPanel.copyImage), keyEquivalent: "")
        copy.target = panel
        menu.addItem(copy)
        menu.addItem(close)
        view.menu = menu
        panel.pinned = image
        panel.contentView = view
        if let screen = ScreenGrabber.screen(containing: NSEvent.mouseLocation) {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2))
        }
        panel.orderFrontRegardless()
        panels.append(panel)
    }

    fileprivate static func forget(_ panel: NSPanel) { panels.removeAll { $0 === panel } }
}

private final class PinnedPanel: NSPanel {
    var pinned: NSImage?
    override var canBecomeKey: Bool { true }

    @objc func closePin() {
        orderOut(nil)
        MainActor.assumeIsolated { PinnedImage.forget(self) }
    }

    @objc func copyImage() {
        if let pinned { MainActor.assumeIsolated { ScreenshotService.copy(pinned) } }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { closePin() } else { super.mouseDown(with: event) }
    }
}
