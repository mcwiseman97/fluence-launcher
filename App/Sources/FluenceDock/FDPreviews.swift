import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

@MainActor
@Observable
final class FDPreviewModel {
    var app: NSRunningApplication?
    var windows: [FDWindow] = []
    var images: [CGWindowID: NSImage] = [:]
    var selected: CGWindowID?
    var memoryMB = 0
    var cpu = 0.0
    var needsAccessibility = false
    var settings = FDSettings()
    var mode: Mode = .hover
    enum Mode { case hover, switcher, glance }
    var searchText = ""
    var apps: [FDSwitchEntry] = []
}

/// One row of the switcher or Glance: a window with its app.
struct FDSwitchEntry: Identifiable {
    var window: FDWindow
    var app: NSRunningApplication
    var id: CGWindowID { window.id }
}

final class FDPreviewPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        setAccessibilityLabel("Window previews")
    }
    override var canBecomeKey: Bool { false }
}

@MainActor
final class FDPreviews {
    let model = FDPreviewModel()
    /// One panel and one hosting view for the whole session: showing, switching apps and hiding only change what is in
    /// them, never create or destroy them, so switching between icons is instant and nothing flickers.
    private var panel: FDPreviewPanel?
    private var host: NSHostingView<FDPreviewView>?
    private var hideWork: DispatchWorkItem?
    private var captureTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var fadeGeneration = 0
    private var fadingOut = false
    var onClose: (() -> Void)?
    /// Told when the panel starts to appear (true) and starts to leave (false).
    var onVisibilityChange: ((Bool) -> Void)?
    var isOpen: Bool { (panel?.isVisible ?? false) && !fadingOut }
    var currentPID: pid_t? { model.app?.processIdentifier }

    func contains(_ p: NSPoint) -> Bool {
        guard let f = panel?.frame, isOpen else { return false }
        return f.insetBy(dx: -4, dy: -4).contains(p)
    }

    /// The panel's size for what the model holds right now. A reused hosting view lays out lazily, so its own size can still be
    /// the previous app's; a fresh probe view always answers for the current content.
    private func measuredSize() -> NSSize {
        let probe = NSHostingView(rootView: FDPreviewView(model: model, onHide: {}))
        probe.sizingOptions = [.intrinsicContentSize]
        return probe.fittingSize
    }

    private func ensurePanel() -> (FDPreviewPanel, NSHostingView<FDPreviewView>) {
        if let panel, let host { return (panel, host) }
        let p = FDPreviewPanel()
        let h = NSHostingView(rootView: FDPreviewView(model: model, onHide: { [weak self] in self?.hide() }))
        h.sizingOptions = [.intrinsicContentSize]
        p.contentView = h
        panel = p; host = h
        return (p, h)
    }

    /// Shows the windows of `app` above (or beside) `anchor`, a screen rect. Accessibility is read off the main thread;
    /// the panel appears as soon as the list is ready, and if the pointer has moved on by then nothing is shown.
    func show(app: NSRunningApplication, anchor: NSRect, edge: FDEdge, settings s: FDSettings) {
        cancelHide()
        if model.app?.processIdentifier == app.processIdentifier, isOpen { return }
        readTask?.cancel()
        guard FDWindowService.hasAccessibility else {
            model.needsAccessibility = true
            model.app = app
            model.windows = []
            present(anchor: anchor, edge: edge, settings: s)
            return
        }
        let pid = app.processIdentifier
        readTask = Task { [weak self] in
            let interval = FDSignpost.signposter.beginInterval("previewShow")
            defer { FDSignpost.signposter.endInterval("previewShow", interval) }
            var wins = await FDWindowService.windowsOffMain(for: app, settings: s)
            guard let self, !Task.isCancelled else { return }
            if s.ignoreSingleWindowApps, wins.count <= 1 { wins = [] }
            guard !wins.isEmpty || s.previewsPlaceholder else { self.hide(); return }
            self.model.needsAccessibility = false
            self.model.app = app
            self.model.windows = wins
            self.model.settings = s
            self.model.mode = .hover
            self.model.selected = nil
            self.model.images = Dictionary(uniqueKeysWithValues: wins.compactMap { w in FDWindowService.cached(w.id, maxAge: s.cacheDuration).map { (w.id, $0) } })
            self.model.memoryMB = FDWindowService.memoryMB(pid: pid)
            self.present(anchor: anchor, edge: edge, settings: s)
            self.capture(wins, settings: s)
        }
    }

    /// The window switcher and Glance: a panel in the middle of the screen listing `wins`.
    func showList(_ wins: [FDWindow], settings s: FDSettings, mode: FDPreviewModel.Mode, selected: CGWindowID?, query: String = "") {
        cancelHide()
        model.needsAccessibility = false
        model.app = nil
        model.windows = wins
        model.settings = s
        model.mode = mode
        model.selected = selected
        model.searchText = query
        for w in wins where model.images[w.id] == nil {
            if let c = FDWindowService.cached(w.id, maxAge: s.cacheDuration) { model.images[w.id] = c }
        }
        let (p, _) = ensurePanel()
        let size = measuredSize()
        let screen = FDScreens.dockFrame
        let origin = mode == .glance
            ? NSPoint(x: screen.midX - size.width / 2, y: screen.minY + 110)
            : NSPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2 + 40)
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        reveal(p, settings: s)
        capture(wins, settings: s)
    }

    func select(_ id: CGWindowID?) { model.selected = id }

    /// Arrow, Return and Escape for a hover preview, only while the pointer is over the panel (so typing elsewhere is never taken).
    /// Returns true when the key was used.
    func handleHoverKey(_ code: Int) -> Bool {
        guard isOpen, model.mode == .hover, !model.windows.isEmpty, contains(NSEvent.mouseLocation) else { return false }
        let ids = model.windows.map(\.id)
        let current = model.selected.flatMap(ids.firstIndex(of:))
        switch code {
        case kVK_RightArrow, kVK_DownArrow: model.selected = ids[((current ?? -1) + 1) % ids.count]
        case kVK_LeftArrow, kVK_UpArrow: model.selected = ids[((current ?? ids.count) - 1 + ids.count) % ids.count]
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let current else { return false }
            FDWindowService.raise(model.windows[current]); hide()
        case kVK_Escape: hide()
        default: return false
        }
        return true
    }

    func presentDemo(anchor: NSRect, edge: FDEdge, settings s: FDSettings) { present(anchor: anchor, edge: edge, settings: s) }

    private func present(anchor: NSRect, edge: FDEdge, settings s: FDSettings) {
        model.settings = s
        let (p, _) = ensurePanel()
        let size = measuredSize()
        let screen = FDScreens.dockFrame
        var origin: NSPoint
        switch edge {
        case .bottom: origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + 8)
        case .left: origin = NSPoint(x: anchor.maxX + 8, y: anchor.midY - size.height / 2)
        case .right: origin = NSPoint(x: anchor.minX - size.width - 8, y: anchor.midY - size.height / 2)
        }
        origin.x = max(screen.minX + 8, min(origin.x, screen.maxX - size.width - 8))
        origin.y = max(screen.minY + 8, min(origin.y, screen.maxY - size.height - 30))
        let target = NSRect(origin: origin, size: size)
        if p.isVisible, !fadingOut, !FDMotion.reduced, s.animations {
            // Already open (moving from one app to the next): the panel glides to its new size and place, with no fade.
            NSAnimationContext.runAnimationGroup { $0.duration = FDMotion.panelMove; $0.timingFunction = CAMediaTimingFunction(name: .easeOut); p.animator().setFrame(target, display: true) }
        } else {
            p.setFrame(target, display: true)
        }
        reveal(p, settings: s)
    }

    /// Fades the panel in, or, if it is already up (or on its way out), keeps it fully visible.
    private func reveal(_ p: FDPreviewPanel, settings s: FDSettings) {
        fadeGeneration += 1
        if fadingOut { fadingOut = false; p.alphaValue = 1 }
        if !p.isVisible { p.fdFadeIn(enabled: s.animations && s.panelAnimation != .none) }
        onVisibilityChange?(true)
    }

    private func capture(_ wins: [FDWindow], settings s: FDSettings) {
        captureTask?.cancel()
        guard FDWindowService.hasScreenRecording else { return }
        captureTask = Task { [weak self] in
            // Card sizes come from each window's own shape, so a thumbnail arriving never changes the panel's size.
            for w in wins {
                if Task.isCancelled { return }
                if let img = await FDWindowService.capture(w, scale: s.imageScale, quality: s.captureQuality) {
                    self?.model.images[w.id] = img
                }
            }
            // Live previews refresh while the panel stays open.
            while s.livePreviews, !Task.isCancelled, self?.isOpen == true {
                try? await Task.sleep(for: .milliseconds(900))
                for w in wins where !w.minimized {
                    if Task.isCancelled { return }
                    if let img = await FDWindowService.capture(w, scale: s.imageScale, quality: .low) { self?.model.images[w.id] = img }
                }
            }
        }
    }

    func scheduleHide(after delay: TimeInterval) {
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD preview scheduleHide %.2f", delay) }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelHide() {
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD preview cancelHide") }
        hideWork?.cancel()
        hideWork = nil
        // Coming back before a fade-out finished keeps the panel.
        if fadingOut, let p = panel { fadeGeneration += 1; fadingOut = false; p.alphaValue = 1; onVisibilityChange?(true) }
    }

    /// Fades out with the same timing as the fade-in, then clears the content. The panel and its view are kept.
    func hide() {
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD preview hide visible=%d fading=%d", (panel?.isVisible ?? false) ? 1 : 0, fadingOut ? 1 : 0) }
        let closed = onClose
        defer { closed?() }
        hideWork?.cancel()
        captureTask?.cancel()
        readTask?.cancel()
        guard let p = panel, p.isVisible, !fadingOut else { return }
        fadingOut = true
        FDSignpost.signposter.emitEvent("previewHide")
        onVisibilityChange?(false)
        fadeGeneration += 1
        let gen = fadeGeneration
        p.fdFadeOut(enabled: model.settings.animations && model.settings.panelAnimation != .none) { [weak self] in
            guard let self, gen == self.fadeGeneration else { return }
            self.fadingOut = false
            self.model.app = nil
            self.model.windows = []
            self.model.images = [:]
        }
    }
}

// MARK: - Views

struct FDPreviewView: View {
    let model: FDPreviewModel
    let onHide: () -> Void

    private var s: FDSettings { model.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.mode == .hover, s.showAppHeader, let app = model.app { header(app) }
            if model.mode != .hover { switcherHeader }
            if model.needsAccessibility {
                VStack(spacing: 6) {
                    Text("Window previews need Accessibility").font(.system(size: 13, weight: .semibold))
                    Text("Allow Fluence in System Settings > Privacy & Security > Accessibility.").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
                }.padding(12)
            } else if model.windows.isEmpty {
                VStack(spacing: 4) {
                    Image(nsImage: model.app?.icon ?? NSImage()).resizable().frame(width: 48, height: 48)
                    Text("No open windows").font(.system(size: 12)).foregroundStyle(.secondary)
                }.padding(14)
            } else if model.windows.count > s.compactThreshold {
                compactList
            } else {
                cards
            }
        }
        .padding(FDMetrics.panelPadding)
        .background {
            if s.showPreviewBackground {
                Color.clear.fdGlass(FDMetrics.panelRadius, clear: s.clearPanelGlass)
            }
        }
        .padding(18)
        .preferredColorScheme(s.panelScheme)
    }

    private var switcherHeader: some View {
        HStack(spacing: 8) {
            if let sel = model.windows.first(where: { $0.id == model.selected }), let app = NSRunningApplication(processIdentifier: sel.pid) {
                Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 20, height: 20)
                Text(app.localizedName ?? "").font(.system(size: CGFloat(s.panelTextSize), weight: .semibold))
            }
            Spacer()
            if model.mode == .switcher, s.switcherSearch {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(model.searchText.isEmpty ? "Type to search" : model.searchText).font(.system(size: CGFloat(s.panelTextSize))).foregroundStyle(model.searchText.isEmpty ? .secondary : .primary)
            }
        }
    }

    private func header(_ app: NSRunningApplication) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 20, height: 20)
            Text(app.localizedName ?? "").font(.system(size: CGFloat(s.panelTextSize), weight: .semibold))
            Text("CPU \(Int(model.cpu.rounded()))%  RAM \(model.memoryMB) MB").font(.system(size: CGFloat(s.panelTextSize) - 1)).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var cards: some View {
        let perRow = max(1, Int(((FDScreens.dockFrame.width * 0.85) / (CGFloat(s.previewWidth) + FDMetrics.cardGap))))
        let rows = stride(from: 0, to: model.windows.count, by: perRow).map { Array(model.windows[$0..<min($0 + perRow, model.windows.count)]) }
        // Each row is as tall as its tallest card; the panel shows `maxRows` rows and scrolls beyond that. The height is exact
        // (never a maximum), so the panel never has empty space under the cards.
        let rowHeights = rows.map { row in row.map { FDWindowCard(model: model, window: $0, onHide: onHide).cardHeight }.max() ?? 0 }
        let shown = rowHeights.prefix(max(1, s.maxRows))
        let visibleHeight = shown.reduce(0, +) + FDMetrics.cardGap * CGFloat(max(0, shown.count - 1))
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: FDMetrics.cardGap) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: FDMetrics.cardGap) {
                        ForEach(row) { w in FDWindowCard(model: model, window: w, onHide: onHide) }
                    }
                }
            }
        }
        .frame(height: visibleHeight)
    }

    private var compactList: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(model.windows) { w in
                    Button { FDWindowService.raise(w); onHide() } label: {
                        HStack {
                            Image(systemName: w.minimized ? "minus.circle" : "macwindow").foregroundStyle(.secondary)
                            Text(w.title).font(.system(size: CGFloat(s.panelTextSize))).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(width: CGFloat(s.previewWidth))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.frame(maxHeight: 360)
    }
}

struct FDWindowCard: View {
    let model: FDPreviewModel
    let window: FDWindow
    let onHide: () -> Void
    @State private var hovering = false
    private var s: FDSettings { model.settings }
    private var lit: Bool { hovering || model.selected == window.id }

    /// The card's height is fixed by its content: an optional row above the thumbnail (buttons and title), the thumbnail drawn
    /// aspect-fit at the window's own shape, and an optional row below. Nothing overlaps the picture.
    private var rowHeight: CGFloat { max(CGFloat(s.controlSize), 22) + 10 }
    private var showTitle: Bool { s.titleVisibility != .never }
    private var showControls: Bool { s.controlsVisibility != .never && !s.enabledActions.isEmpty }
    private func isTop(_ c: FDCardCorner) -> Bool { c == .topLeading || c == .topTrailing }
    private var hasTopRow: Bool { (showTitle && isTop(s.titlePosition)) || (showControls && isTop(s.controlsPosition)) }
    private var hasBottomRow: Bool { (showTitle && !isTop(s.titlePosition)) || (showControls && !isTop(s.controlsPosition)) }
    private var thumbWidth: CGFloat { width - FDMetrics.thumbnailInset * 2 }
    private var thumbHeight: CGFloat {
        let aspect = window.frame.width > 0 && window.frame.height > 0 ? window.frame.height / window.frame.width : 0.62
        return s.dynamicImageSizing ? min(max(thumbWidth * aspect, 60), width * 0.9) : thumbWidth * 0.62
    }
    var cardHeight: CGFloat {
        thumbHeight + FDMetrics.thumbnailInset * 2 + (hasTopRow ? rowHeight : 0) + (hasBottomRow ? rowHeight : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if hasTopRow { row(top: true) }
            ZStack {
                thumbnail
                if window.minimized && s.markHidden {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.white.opacity(0.85)).padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(width: thumbWidth, height: thumbHeight)
            .clipShape(RoundedRectangle(cornerRadius: FDMetrics.thumbnailRadius, style: .continuous))
            .padding(.vertical, FDMetrics.thumbnailInset)
            if hasBottomRow { row(top: false) }
        }
        .frame(width: width, height: cardHeight)
        .background(RoundedRectangle(cornerRadius: FDMetrics.cardRadius, style: .continuous).fill(Color.black.opacity(0.28)))
        .clipShape(RoundedRectangle(cornerRadius: FDMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FDMetrics.cardRadius, style: .continuous).inset(by: FDMetrics.cardBorder / 2).strokeBorder(s.accent.opacity(lit ? min(1, s.selectionOpacity + 0.4) : 0), lineWidth: FDMetrics.cardBorder))
        .background(RoundedRectangle(cornerRadius: FDMetrics.cardRadius, style: .continuous).fill(s.accent.opacity(lit ? s.selectionOpacity * 0.5 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { FDWindowService.raise(window); onHide() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(window.title))
        .accessibilityValue(Text(window.minimized ? "Minimized" : ""))
        .accessibilityHint(Text("Brings this window to the front"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Bring to front")) { FDWindowService.raise(window); onHide() }
        .accessibilityActions { ForEach(s.enabledActions, id: \.self) { a in Button(a.title) { run(a) } } }
        .animation(s.animations ? FDMotion.hover : nil, value: lit)
    }

    /// The picture, aspect-fit and filling its area. Until the capture arrives, the app icon on a soft backdrop of the same shape.
    @ViewBuilder private var thumbnail: some View {
        if let img = model.images[window.id] {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                .frame(width: thumbWidth, height: thumbHeight)
                .opacity(window.minimized && s.dimHiddenWindows ? 0.5 : 1)
        } else {
            ZStack {
                LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                Image(nsImage: NSRunningApplication(processIdentifier: window.pid)?.icon ?? NSImage()).resizable().scaledToFit()
                    .frame(width: thumbHeight * 0.42, height: thumbHeight * 0.42)
            }
        }
    }

    /// A row of buttons and title, above or below the picture. The title takes whatever room the buttons leave.
    private func row(top: Bool) -> some View {
        let titleHere = showTitle && isTop(s.titlePosition) == top
        let controlsHere = showControls && isTop(s.controlsPosition) == top
        let titleLeading = s.titlePosition == .topLeading || s.titlePosition == .bottomLeading
        let controlsLeading = s.controlsPosition == .topLeading || s.controlsPosition == .bottomLeading
        let titleVisible = s.titleVisibility == .always || hovering
        let controlsVisible = s.controlsVisibility == .always || hovering
        return HStack(spacing: 8) {
            if controlsHere && controlsLeading { controls.opacity(controlsVisible ? 1 : 0) }
            if titleHere && titleLeading { titlePill.opacity(titleVisible ? 1 : 0).layoutPriority(0) }
            Spacer(minLength: 0)
            if titleHere && !titleLeading { titlePill.opacity(titleVisible ? 1 : 0).layoutPriority(0) }
            if controlsHere && !controlsLeading { controls.opacity(controlsVisible ? 1 : 0) }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
    }

    private var titlePill: some View {
        Text(window.title).font(.system(size: CGFloat(s.panelTextSize), weight: .medium)).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(s.titlePill ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear), in: Capsule())
    }
    private var width: CGFloat { CGFloat(s.previewWidth) }

    /// Window buttons: translucent glass circles, each with a soft tint; the symbols show on hover.
    private var controls: some View {
        HStack(spacing: 6) {
            ForEach(s.enabledActions, id: \.self) { action in
                FDGlassControl(action: action, size: CGFloat(s.controlSize), monochrome: s.monochromeControls, cardHovered: hovering) { run(action) }
            }
        }
        .padding(s.controlsPill ? 5 : 0)
        .background { if s.controlsPill { Capsule().fill(.clear).glassEffect(.regular, in: Capsule()) } }
        .overlay { if s.controlsPill { Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 0.7) } }
    }

    private func run(_ a: FDWindowAction) {
        switch a {
        case .close: FDWindowService.close(window)
        case .minimize: FDWindowService.toggleMinimize(window)
        case .fullscreen: FDWindowService.toggleFullscreen(window)
        case .hideApp: model.app?.hide()
        case .quitApp: model.app?.terminate()
        case .newWindow: FDWindowService.newWindow(pid: window.pid)
        default: FDWindowService.tile(window, a)
        }
        onHide()
    }
}

/// One window button: a translucent glass circle with a tinted rim; its symbol appears when the card is hovered.
struct FDGlassControl: View {
    let action: FDWindowAction
    let size: CGFloat
    let monochrome: Bool
    let cardHovered: Bool
    let run: () -> Void
    @State private var hovering = false

    var body: some View {
        let tint: Color = monochrome ? .white : action.color
        Button(action: run) {
            ZStack {
                Circle().fill(.clear).glassEffect(.regular.tint(tint.opacity(monochrome ? 0.0 : 0.38)), in: Circle())
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.75), tint.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
                Image(systemName: action.symbol).font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95)).shadow(color: .black.opacity(0.35), radius: 0.5)
                    .opacity(hovering || cardHovered ? 1 : 0).scaleEffect(hovering ? 1.1 : 1)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(FDGlassButtonStyle())
        .onHover { hovering = $0 }
        .animation(FDMotion.press, value: hovering)
        .help(action.title)
        .accessibilityLabel(Text(action.title))
    }
}
