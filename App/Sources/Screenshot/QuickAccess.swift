import AppKit
import Quartz
import SwiftUI

/// The small preview cards that slide in after a screenshot: copy, edit, save, and more behind a menu.
@MainActor
final class QuickAccessController {
    static let shared = QuickAccessController()

    @MainActor
    private final class Entry {
        let shot: ShotItem
        let panel: CardPanel
        let state: CardState
        var dismissal: DispatchWorkItem?
        init(shot: ShotItem, panel: CardPanel, state: CardState) { self.shot = shot; self.panel = panel; self.state = state }
        var height: CGFloat { panel.frame.height }
    }

    private var entries: [Entry] = []
    /// Keys go to the card under the pointer while it is there.
    private var hoverKeys: UUID?
    private var hoveredCard: UUID?
    static let width: CGFloat = 244
    private static let gap: CGFloat = 10
    private var combineBar: NSPanel?

    /// The picture's height on a card: follows the capture's shape, within limits, so tall and wide shots
    /// aren't letterboxed in a fixed box.
    static func pictureHeight(for shot: ShotItem) -> CGFloat {
        let size = shot.image.size
        guard size.width > 0, size.height > 0 else { return 140 }
        return min(max((width - 20) * size.height / size.width, 92), 232)
    }

    static func cardHeight(for shot: ShotItem) -> CGFloat { pictureHeight(for: shot) + 50 }

    private var screen: NSScreen? { ScreenGrabber.screen(containing: NSEvent.mouseLocation) }

    func show(_ shot: ShotItem, from origin: CGRect? = nil) {
        // Room for as many cards as the screen's height holds; the oldest unpinned one makes way first.
        let available = (screen?.dockClearFrame.height ?? 800) - 32
        while !entries.isEmpty, entries.reduce(Self.cardHeight(for: shot), { $0 + $1.height + Self.gap }) > available {
            let victim = entries.first { !$0.shot.isPinned } ?? entries[0]
            close(victim.shot.id, animated: false)
        }
        let size = NSSize(width: Self.width, height: Self.cardHeight(for: shot))
        let panel = CardPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.setAccessibilityLabel("Screenshot preview")
        let id = shot.id
        let state = CardState()
        let actions = CardActions(
            hover: { [weak self] hovering in self?.hover(id, hovering) },
            close: { [weak self] in self?.close(id) },
            finish: { [weak self] in if !shot.isPinned { self?.close(id) } },
            pinChanged: { [weak self] pinned in if pinned { self?.cancelDismissal(id) } else { self?.scheduleDismissal(id) } },
            edit: { AnnotationEditor.open(shot) },
            delete: { [weak self] in
                if let url = shot.fileURL {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    ScreenshotService.shared.forget(url)
                }
                self?.close(id)
            },
            float: { [weak self] in
                FloatingPin.show(shot.image, near: self?.entries.first { $0.shot.id == id }?.panel.frame)
                self?.close(id)
            },
            pickChanged: { [weak self] in self?.updateCombineBar() },
            quickLook: { [weak self] in self?.quickLook(id) }
        )
        let hosting = NSHostingView(rootView: QuickAccessCard(shot: shot, state: state, actions: actions))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.onSwipeAway = { [weak self] in self?.close(id, slideOut: true) }
        panel.onKey = { [weak self] event in self?.handleKey(event, for: id) ?? false }
        let entry = Entry(shot: shot, panel: panel, state: state)
        entries.append(entry)
        layout(animatingIn: entry, from: origin)
        scheduleDismissal(id)
    }

    private func targetFrames() -> [UUID: NSRect] {
        guard let screen else { return [:] }
        let area = screen.dockClearFrame
        var y = area.minY + 16
        var frames: [UUID: NSRect] = [:]
        for entry in entries {
            frames[entry.shot.id] = NSRect(x: area.maxX - Self.width - 16, y: y, width: Self.width, height: entry.height)
            y += entry.height + Self.gap
        }
        return frames
    }

    private func layout(animatingIn newEntry: Entry? = nil, from origin: CGRect? = nil) {
        let frames = targetFrames()
        for entry in entries {
            guard let target = frames[entry.shot.id] else { continue }
            if entry === newEntry {
                if let origin, origin.width > 8, origin.height > 8 {
                    fly(entry.shot, from: origin, to: target) {
                        entry.panel.setFrame(target, display: true)
                        entry.panel.alphaValue = 0
                        entry.panel.orderFrontRegardless()
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0.12
                            entry.panel.animator().alphaValue = 1
                        }
                    }
                } else {
                    entry.panel.setFrame(target.offsetBy(dx: 60, dy: 0), display: false)
                    entry.panel.alphaValue = 0
                    entry.panel.orderFrontRegardless()
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.22
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        entry.panel.animator().setFrame(target, display: true)
                        entry.panel.animator().alphaValue = 1
                    }
                }
            } else {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    entry.panel.animator().setFrame(target, display: true)
                }
            }
        }
        updateCombineBar()
    }

    /// The picture shrinks from where it was taken into its card.
    private func fly(_ shot: ShotItem, from origin: CGRect, to card: NSRect, done: @escaping @MainActor () -> Void) {
        let panel = NSPanel(contentRect: origin, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        let view = NSImageView(image: shot.thumbnail ?? shot.image)
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.masksToBounds = true
        panel.contentView = view
        panel.orderFrontRegardless()
        let picture = Self.pictureHeight(for: shot)
        let size = shot.image.size
        let fit = min((Self.width - 20) / max(size.width, 1), picture / max(size.height, 1))
        let landing = NSRect(x: card.midX - size.width * fit / 2, y: card.maxY - 10 - picture / 2 - size.height * fit / 2,
                             width: size.width * fit, height: size.height * fit)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            panel.animator().setFrame(landing, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated {
                done()
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 },
                                                     completionHandler: { MainActor.assumeIsolated { panel.orderOut(nil) } })
            }
        })
    }

    // MARK: Dismissal

    private func hover(_ id: UUID, _ hovering: Bool) {
        guard let entry = entries.first(where: { $0.shot.id == id }) else { return }
        CaptureKeys.shared.remove(hoverKeys)
        hoverKeys = nil
        hoveredCard = hovering ? id : nil
        if hovering {
            cancelDismissal(id)
            // Keys work while the pointer is over a card: ⌘C, ⌘E, ⌘S, Delete, Space, Esc.
            hoverKeys = CaptureKeys.shared.push { [weak self] event in self?.handleKey(event, for: id) ?? false }
        } else if !entry.shot.isPinned {
            scheduleDismissal(id)
        }
    }

    private func cancelDismissal(_ id: UUID) {
        guard let entry = entries.first(where: { $0.shot.id == id }) else { return }
        entry.dismissal?.cancel()
        entry.dismissal = nil
        entry.state.dismissAt = nil
    }

    private func scheduleDismissal(_ id: UUID) {
        cancelDismissal(id)
        guard let entry = entries.first(where: { $0.shot.id == id }), !entry.shot.isPinned, !entry.shot.isPickedForCombining else { return }
        let seconds = ScreenshotSettings.quickAccessSeconds
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.close(id) } }
        entry.dismissal = work
        entry.state.dismissAt = Date().addingTimeInterval(seconds)
        entry.state.dismissDuration = seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func close(_ id: UUID, animated: Bool = true, slideOut: Bool = false) {
        guard let index = entries.firstIndex(where: { $0.shot.id == id }) else { return }
        let entry = entries.remove(at: index)
        entry.dismissal?.cancel()
        entry.shot.isPickedForCombining = false
        let panel = entry.panel
        if hoveredCard == id {
            CaptureKeys.shared.remove(hoverKeys)
            hoverKeys = nil
            hoveredCard = nil
        }
        let shot = entry.shot
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = slideOut ? 0.2 : 0.18
                if slideOut { panel.animator().setFrame(panel.frame.offsetBy(dx: Self.width + 40, dy: 0), display: true) }
                panel.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { Self.dispose(panel, shot) } })
        } else {
            Self.dispose(panel, shot)
        }
        layout()
    }

    private static func dispose(_ panel: NSPanel, _ shot: ShotItem) {
        panel.orderOut(nil)
        panel.contentView = nil
        ScreenshotService.removeTemporaryFiles(for: shot)
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent, for id: UUID) -> Bool {
        guard let entry = entries.first(where: { $0.shot.id == id }) else { return false }
        let shot = entry.shot
        let command = event.modifierFlags.contains(.command)
        switch (command, event.charactersIgnoringModifiers?.lowercased() ?? "", event.keyCode) {
        case (true, "c", _):
            ScreenshotService.copy(shot.image)
            entry.state.flash("Copied")
            if !shot.isPinned { close(id) }
        case (true, "e", _):
            AnnotationEditor.open(shot)
        case (true, "s", _):
            if let url = shot.fileURL {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                ScreenshotService.shared.saveInBackground(shot) { [weak self] url in
                    if url != nil, !shot.isPinned { self?.close(id) } else if url == nil { entry.state.flash("Couldn't save") }
                }
            }
        case (false, _, 51), (false, _, 117):                    // Delete, Forward Delete
            if let url = shot.fileURL {
                try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                ScreenshotService.shared.forget(url)
            }
            close(id)
        case (false, _, 53):                                     // Esc
            close(id)
        case (false, " ", _):
            quickLook(id)
        default:
            return false
        }
        return true
    }

    // MARK: Quick Look

    private var lookingAt: URL?

    private func quickLook(_ id: UUID) {
        guard let entry = entries.first(where: { $0.shot.id == id }) else { return }
        guard let url = entry.shot.fileURL ?? ScreenshotService.temporaryFile(for: entry.shot) else { NSSound.beep(); return }
        lookingAt = url
        entry.panel.previewURL = url
        guard let preview = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && preview.isVisible {
            preview.orderOut(nil)
        } else {
            preview.dataSource = entry.panel
            preview.reloadData()
            preview.orderFrontRegardless()
        }
    }

    // MARK: Combining

    private var picked: [ShotItem] { entries.map(\.shot).filter(\.isPickedForCombining) }

    private func updateCombineBar() {
        let picked = picked
        for entry in entries where entry.shot.isPickedForCombining { cancelDismissal(entry.shot.id) }
        guard picked.count >= 2, let screen else {
            combineBar?.orderOut(nil)
            combineBar = nil
            return
        }
        let bar = combineBar ?? {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 44), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.identifier = ScreenGrabber.chromeIdentifier
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            return panel
        }()
        let hosting = NSHostingView(rootView: CombineBar(count: picked.count,
            combine: { [weak self] stacked in self?.combine(stacked: stacked) },
            cancel: { [weak self] in
                self?.entries.forEach { $0.shot.isPickedForCombining = false }
                self?.entries.forEach { self?.scheduleDismissal($0.shot.id) }
                self?.updateCombineBar()
            }))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.frame = NSRect(x: 0, y: 0, width: Self.width, height: 44)
        bar.contentView = hosting
        let top = targetFrames().values.map(\.maxY).max() ?? screen.dockClearFrame.minY + 16
        bar.setFrame(NSRect(x: screen.dockClearFrame.maxX - Self.width - 16, y: top + Self.gap, width: Self.width, height: 44), display: true)
        bar.orderFrontRegardless()
        combineBar = bar
    }

    private func combine(stacked: Bool) {
        let shots = picked
        guard shots.count >= 2, let image = Combiner.combine(shots.map(\.image), stacked: stacked) else { return }
        for shot in shots { close(shot.id, animated: true) }
        var context = shots.first?.context ?? .init()
        context.window = nil
        ScreenshotService.shared.deliver(image, from: nil, context: context)
    }
}

/// What a card shows that the controller changes: the auto-dismiss deadline and short notes.
@MainActor
@Observable
final class CardState {
    var dismissAt: Date?
    var dismissDuration: Double = 8
    var note: String?

    func flash(_ text: String) {
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in if self?.note == text { self?.note = nil } }
    }
}

struct CardActions {
    let hover: (Bool) -> Void
    let close: () -> Void
    /// Called after Copy or Save, the two actions that finish with the card.
    let finish: () -> Void
    let pinChanged: (Bool) -> Void
    let edit: () -> Void
    let delete: () -> Void
    let float: () -> Void
    let pickChanged: () -> Void
    let quickLook: () -> Void
}

/// The card's window: takes keys while the pointer is over it (without activating Fluence), turns a sideways
/// two-finger swipe into dismissing the card, and serves Quick Look.
final class CardPanel: NSPanel {
    var onKey: ((NSEvent) -> Bool)?
    var onSwipeAway: (() -> Void)?
    var previewURL: URL?
    private var swipe: CGFloat = 0
    private var restingX: CGFloat?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        if event.type == .scrollWheel, event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || swipe != 0 {
            trackSwipe(event)
            return
        }
        super.sendEvent(event)
    }

    private func trackSwipe(_ event: NSEvent) {
        if restingX == nil { restingX = frame.minX }
        // The finger's own direction, whatever the scrolling direction setting.
        let fingerRight = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        swipe = max(0, swipe + fingerRight)
        if let restingX { setFrameOrigin(NSPoint(x: restingX + swipe, y: frame.minY)) }
        alphaValue = max(0.3, 1 - swipe / 220)
        if event.phase == .ended || event.phase == .cancelled || (event.phase == [] && event.momentumPhase == .ended) {
            let distance = swipe
            swipe = 0
            if distance > 70 {
                onSwipeAway?()
            } else if let restingX {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    animator().setFrameOrigin(NSPoint(x: restingX, y: frame.minY))
                    animator().alphaValue = 1
                }
            }
            restingX = nil
        }
    }

    // Quick Look
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { previewURL != nil } }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.reloadData()
        }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panel.dataSource = nil } }
}

extension CardPanel: @preconcurrency QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { previewURL as NSURL? }
}

private struct QuickAccessCard: View {
    let shot: ShotItem
    let state: CardState
    let actions: CardActions

    @State private var hovering = false
    @State private var shareItems: [Any]?
    @State private var hoveredAction: String?

    var body: some View {
        let picture = QuickAccessController.pictureHeight(for: shot)
        ZStack {
            FrostedSurface(cornerRadius: 18)
            if shot.isPickedForCombining {
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5)
            }
            VStack(spacing: 8) {
                ZStack {
                    Image(nsImage: shot.thumbnail ?? shot.image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityLabel("Screenshot, \(Int(shot.pixelSize.width)) by \(Int(shot.pixelSize.height))")

                    if shot.isPinned && !hovering {
                        badge("pin.fill", label: "Pinned")
                    }

                    if hovering {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.42))
                            .contentShape(Rectangle())
                            .onTapGesture { pickOrEdit() }
                            .accessibilityHidden(true)
                        VStack(spacing: 6) {
                            HStack(spacing: 12) {
                                action("doc.on.doc", "Copy", "⌘C") { ScreenshotService.copy(shot.image); actions.finish() }
                                action("pencil.tip.crop.circle", "Edit", "⌘E", actions.edit)
                                action(shot.fileURL == nil ? "square.and.arrow.down" : "folder", shot.fileURL == nil ? "Save" : "Show in Finder", "⌘S") { saveOrReveal() }
                                moreMenu
                            }
                            Text(hoveredAction ?? " ")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(height: 12)
                        }
                    }
                }
                .frame(height: picture)
                // Dragging the picture (or the dark layer over it) out gives a real file.
                .onDrag { dragProvider() }

                HStack(spacing: 6) {
                    Text("\(Int(shot.pixelSize.width)) × \(Int(shot.pixelSize.height))")
                        .monospacedDigit()
                    Spacer()
                    Text(state.note ?? status)
                        .lineLimit(1)
                    if let deadline = state.dismissAt, !hovering {
                        CountdownRing(deadline: deadline, duration: state.dismissDuration)
                            .frame(width: 11, height: 11)
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 4)
            }
            .padding(10)

            if hovering {
                VStack {
                    HStack {
                        Button(action: actions.close) {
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
        .frame(width: QuickAccessController.width, height: QuickAccessController.cardHeight(for: shot))
        .background { ShareAnchor(items: $shareItems) }
        .onHover { inside in
            hovering = inside
            if !inside { hoveredAction = nil }
            actions.hover(inside)
        }
        .animation(FluenceMotion.hover, value: hovering)
    }

    private var status: String {
        if shot.isSaving { return "Saving…" }
        return shot.fileURL.map { "Saved to \($0.deletingLastPathComponent().lastPathComponent)" } ?? "Not saved"
    }

    private func badge(_ symbol: String, label: String) -> some View {
        VStack {
            HStack {
                Spacer()
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(.black.opacity(0.6)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                    .foregroundStyle(.white)
                    .padding(6)
                    .accessibilityLabel(label)
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private func action(_ symbol: String, _ label: String, _ key: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 36, height: 36)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .onHover { inside in hoveredAction = inside ? "\(label)  \(key)" : (hoveredAction?.hasPrefix(label) == true ? nil : hoveredAction) }
        .help("\(label) (\(key))")
        .accessibilityLabel(label)
    }

    private var moreMenu: some View {
        Menu {
            Button("Beautify", systemImage: "paintbrush.pointed") { beautify() }
            Button("Share…", systemImage: "square.and.arrow.up") { shareItems = [shareable()] }
            Button("Send to Phone", systemImage: "iphone.and.arrow.forward") { sendToPhone() }
            Divider()
            Button("Float on Screen", systemImage: "rectangle.on.rectangle", action: actions.float)
            Button(shot.isPinned ? "Unpin Card" : "Keep Card on Screen", systemImage: shot.isPinned ? "pin.slash" : "pin") {
                shot.isPinned.toggle()
                actions.pinChanged(shot.isPinned)
            }
            Button(shot.isPickedForCombining ? "Don't Combine" : "Pick to Combine (⌘-click)", systemImage: "square.split.2x1") { togglePick() }
            Divider()
            Button("Copy Text", systemImage: "text.viewfinder") { copyText() }
            Button("Ask Jarvis About It", systemImage: "sparkles") { askJarvis() }
            Button("Quick Look (Space)", systemImage: "eye", action: actions.quickLook)
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive, action: actions.delete)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 36, height: 36)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .foregroundStyle(.white)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { inside in hoveredAction = inside ? "More" : (hoveredAction == "More" ? nil : hoveredAction) }
        .help("More")
        .accessibilityLabel("More actions")
    }

    /// A click on the picture opens the editor; ⌘-click picks it for combining.
    private func pickOrEdit() {
        if NSEvent.modifierFlags.contains(.command) { togglePick() } else { actions.edit() }
    }

    private func togglePick() {
        shot.isPickedForCombining.toggle()
        actions.pickChanged()
    }

    /// Puts the picture on a soft background with a shadow, replacing the one on the card and copying it.
    private func beautify() {
        let styled = Beautifier.render(shot.image)
        shot.image = styled
        ScreenshotService.copy(styled)
        if shot.fileURL != nil { ScreenshotService.shared.saveInBackground(shot) }
        state.flash("Beautified")
    }

    /// The saved file when there is one (so shares carry a real name), else a temporary file of the picture.
    private func shareable() -> Any {
        if let url = shot.fileURL { return url }
        return ScreenshotService.temporaryFile(for: shot) ?? shot.image
    }

    private func saveOrReveal() {
        if let url = shot.fileURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            ScreenshotService.shared.saveInBackground(shot) { url in
                if url != nil { actions.finish() } else { state.flash("Couldn't save") }
            }
        }
    }

    private func sendToPhone() {
        state.flash("Sending…")
        SendToPhoneService.shared.send(shot.image, context: shot.context) { ok in
            state.flash(ok ? "Sent to phone" : "Couldn't send")
        }
    }

    private func copyText() {
        state.flash("Reading…")
        let image = shot.image
        Task {
            if let text = await TextGrab.recognize(image) {
                copyToPasteboard(text)
                state.flash("Text copied")
            } else {
                state.flash("No text found")
            }
        }
    }

    /// Reads the text in the picture on this Mac and hands only that text to Jarvis; the picture itself is not sent.
    private func askJarvis() {
        guard !JarvisExtras.isPrivate else { state.flash("Jarvis is in private mode"); return }
        state.flash("Reading…")
        let image = shot.image
        Task {
            guard let text = await TextGrab.recognize(image) else { state.flash("No text to ask about"); return }
            JarvisAgent.shared.attachedCaptureText = text
            if JarvisAgent.shared.draft.isEmpty { JarvisAgent.shared.draft = "What does this screenshot say, and what should I do about it?" }
            if JarvisMode.current == .mini { JarvisMini.shared.focus() } else { JarvisController.shared.open() }
            state.flash("Sent the text to Jarvis")
        }
    }

    /// Dragging the card out gives a real file, so it can be dropped into a message, a document or a folder.
    private func dragProvider() -> NSItemProvider {
        if let url = shot.fileURL, let provider = NSItemProvider(contentsOf: url) { return provider }
        if let url = ScreenshotService.temporaryFile(for: shot), let provider = NSItemProvider(contentsOf: url) { return provider }
        return NSItemProvider(object: shot.image)
    }
}

/// A small ring that empties as the card's time on screen runs out.
private struct CountdownRing: View {
    let deadline: Date
    let duration: Double

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let left = max(0, min(1, deadline.timeIntervalSince(context.date) / max(duration, 0.1)))
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 1.5)
                Circle().trim(from: 0, to: left)
                    .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct CombineBar: View {
    let count: Int
    let combine: (Bool) -> Void
    let cancel: () -> Void

    var body: some View {
        ZStack {
            FrostedSurface(cornerRadius: 14)
            HStack(spacing: 8) {
                Text("Combine \(count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).fixedSize()
                Spacer(minLength: 0)
                Button { combine(false) } label: { Label("Side by side", systemImage: "square.split.2x1").labelStyle(.iconOnly) }
                    .help("Side by side")
                    .accessibilityLabel("Combine side by side")
                    .accessibilityIdentifier("combine-side")
                Button { combine(true) } label: { Label("Stacked", systemImage: "square.split.1x2").labelStyle(.iconOnly) }
                    .help("Stacked")
                    .accessibilityLabel("Combine stacked")
                    .accessibilityIdentifier("combine-stacked")
                Button { cancel() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.8))
                    .accessibilityLabel("Stop combining")
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
        }
        .frame(width: QuickAccessController.width, height: 44)
        .environment(\.colorScheme, .dark)
    }
}

/// Joins pictures into one: side by side at a shared height, or stacked at a shared width, at full resolution.
@MainActor
enum Combiner {
    static func combine(_ images: [NSImage], stacked: Bool) -> NSImage? {
        let bitmaps = images.compactMap(\.bestCGImage)
        guard bitmaps.count == images.count, !bitmaps.isEmpty else { return nil }
        let scale = images.map(\.pixelScale).max() ?? 1
        let gap = Int(12 * scale)
        // Every picture is brought to the largest shared side so none is enlarged past its own pixels more than needed.
        let side = stacked ? bitmaps.map(\.width).max()! : bitmaps.map(\.height).max()!
        let sizes = bitmaps.map { image -> CGSize in
            stacked ? CGSize(width: side, height: Int((CGFloat(image.height) * CGFloat(side) / CGFloat(image.width)).rounded()))
                    : CGSize(width: Int((CGFloat(image.width) * CGFloat(side) / CGFloat(image.height)).rounded()), height: side)
        }
        let width = stacked ? side : Int(sizes.map(\.width).reduce(0, +)) + gap * (bitmaps.count - 1)
        let height = stacked ? Int(sizes.map(\.height).reduce(0, +)) + gap * (bitmaps.count - 1) : side
        let space = bitmaps[0].colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        var offset = 0
        for (image, size) in zip(bitmaps, sizes) {
            if stacked {
                // Top to bottom, in the order picked.
                context.draw(image, in: CGRect(x: 0, y: height - offset - Int(size.height), width: Int(size.width), height: Int(size.height)))
                offset += Int(size.height) + gap
            } else {
                context.draw(image, in: CGRect(x: offset, y: 0, width: Int(size.width), height: Int(size.height)))
                offset += Int(size.width) + gap
            }
        }
        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, scale: scale)
    }
}
