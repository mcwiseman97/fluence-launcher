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
    private var maxCards: Int {
        let height = ScreenGrabber.screen(containing: NSEvent.mouseLocation)?.visibleFrame.height ?? 800
        return max(2, Int((height - 32) / (Self.size.height + 10)))
    }

    func show(_ shot: ShotItem) {
        // Room for as many cards as the screen's height holds; the oldest unpinned one makes way first.
        let capacity = maxCards
        while entries.count >= capacity {
            let victim = entries.first { !$0.shot.isPinned } ?? entries[0]
            close(victim.shot.id)
        }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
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
            onFinish: { [weak self] in if !shot.isPinned { self?.close(id) } },
            onPinChange: { [weak self] pinned in
                if pinned { self?.cancelDismissal(id) } else { self?.scheduleDismissal(id) }
            },
            onEdit: { AnnotationEditor.open(shot) },
            onDelete: { [weak self] in
                if let url = shot.fileURL { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                self?.close(id)
            }
        )
        let hosting = NSHostingView(rootView: card)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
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
        if hovering { cancelDismissal(id) } else if entries.first(where: { $0.shot.id == id })?.shot.isPinned != true { scheduleDismissal(id) }
    }

    private func cancelDismissal(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.shot.id == id }) else { return }
        entries[index].dismissal?.cancel()
        entries[index].dismissal = nil
    }

    private func scheduleDismissal(_ id: UUID) {
        cancelDismissal(id)
        guard let index = entries.firstIndex(where: { $0.shot.id == id }), !entries[index].shot.isPinned else { return }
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
    /// Called when the card is pinned or unpinned.
    let onPinChange: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var note: String?
    @State private var shareItems: [Any]?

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

                    if shot.isPinned && !hovering {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "pin.fill").font(.system(size: 10, weight: .bold))
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(.black.opacity(0.6)))
                                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .accessibilityLabel("Pinned")
                            }
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    if hovering {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.42)).allowsHitTesting(false)
                        VStack(spacing: 10) {
                            HStack(spacing: 10) {
                                action("doc.on.doc", "Copy") { ScreenshotService.copy(shot.image); onFinish() }
                                action("pencil.tip.crop.circle", "Edit", onEdit)
                                action("paintbrush.pointed", "Beautify") { beautify() }
                                action("square.and.arrow.up", "Share") { shareItems = [shareable()] }
                            }
                            HStack(spacing: 10) {
                                action(shot.isPinned ? "pin.slash" : "pin", shot.isPinned ? "Unpin" : "Pin to screen") {
                                    shot.isPinned.toggle()
                                    onPinChange(shot.isPinned)
                                }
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
        .background { ShareAnchor(items: $shareItems) }
        .onHover { inside in
            hovering = inside
            onHover(inside)
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private func action(_ symbol: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 32, height: 32)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Puts the picture on a soft background with a shadow, replacing the one on the card and copying it.
    private func beautify() {
        let styled = Beautifier.render(shot.image)
        shot.image = styled
        ScreenshotService.copy(styled)
        if shot.fileURL != nil, let url = ScreenshotService.shared.save(styled) { shot.fileURL = url }
        flash("Beautified")
    }

    /// The saved file when there is one (so shares carry a real name), else the picture itself.
    private func shareable() -> Any {
        if let url = shot.fileURL { return url }
        if let url = ScreenshotService.shared.save(shot.image) { shot.fileURL = url; return url }
        return shot.image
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
