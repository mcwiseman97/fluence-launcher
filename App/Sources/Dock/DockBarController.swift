import AppKit
import Observation
import SwiftUI

/// The widget bar that sits beside the macOS Dock. It follows the Dock's position and size, so when apps are added
/// or removed it moves to make room, and it hides while the Dock is auto-hidden.
///
/// macOS has no way to add to the Dock itself, so this is a pair of glass panels placed against its left and right
/// edges at the Dock's height. Widgets on the left sit before the Dock, widgets on the right after it.
@MainActor
@Observable
final class DockBarController {
    static let shared = DockBarController()

    static let enabledKey = "dockBarEnabled"
    static let sidesKey = "dockWidgetSides"
    static let disabledKey = "dockWidgetDisabled"
    static let foldersKey = "dockFolders"
    static let orderKey = "dockWidgetOrder"
    static let folderOptionsKey = "dockFolderOptions"

    enum Status: Equatable {
        case off
        case needsAccessibility
        case unsupportedOrientation(String)
        case dockUnavailable
        case active
        case hiddenWithDock
    }

    private(set) var status = Status.off
    @ObservationIgnored private var panels: [DockWidget.Side: DockBarPanel] = [:]
    @ObservationIgnored private var popover: DockPopoverPanel?
    @ObservationIgnored private var openWidgetID: String?
    /// Where each widget's tile last was, so a widget can ask for its own popup.
    @ObservationIgnored private var placements: [String: (panelFrame: NSRect, centerOffset: CGFloat)] = [:]

    /// How long a tile takes to open out and close back.
    static let expandDuration: Double = 0.3

    private let gap: CGFloat = 8
    private let tileSpacing: CGFloat = 6
    private let padding: CGFloat = 8

    /// The bar steps aside while the Fluence Dock is on: that dock shows the widgets itself.
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) && !FluenceDockController.shared.isEnabled }

    // MARK: Widgets

    /// Every widget that exists, in the order the user chose (new ones follow in their default order).
    func allWidgets() -> [DockWidget] {
        let base = defaultWidgets()
        guard let saved = UserDefaults.standard.stringArray(forKey: Self.orderKey), !saved.isEmpty else { return base }
        let rank = Dictionary(uniqueKeysWithValues: saved.enumerated().map { ($1, $0) })
        return base.enumerated().sorted { left, right in
            let a = rank[left.element.id] ?? (saved.count + left.offset)
            let b = rank[right.element.id] ?? (saved.count + right.offset)
            return a < b
        }.map(\.element)
    }

    /// Moves a widget one place earlier or later among the widgets on its own side of the Dock.
    func moveWidget(_ id: String, by offset: Int) {
        var ids = allWidgets().map(\.id)
        guard let widget = allWidgets().first(where: { $0.id == id }) else { return }
        let side = self.side(for: widget)
        let sameSide = allWidgets().filter { self.side(for: $0) == side }.map(\.id)
        guard let position = sameSide.firstIndex(of: id), sameSide.indices.contains(position + offset) else { return }
        let neighbour = sameSide[position + offset]
        guard let a = ids.firstIndex(of: id), let b = ids.firstIndex(of: neighbour) else { return }
        ids.swapAt(a, b)
        UserDefaults.standard.set(ids, forKey: Self.orderKey)
        layout()
    }

    private func defaultWidgets() -> [DockWidget] {
        [PortedDockWidgets.volumeMatrix, PortedDockWidgets.audioMatrix,
         PortedDockWidgets.peripheralMatrix, PortedDockWidgets.quickNote, BuiltInDockWidgets.askAI,
         BuiltInDockWidgets.scenes, BuiltInDockWidgets.shelf, BuiltInDockWidgets.ports,
         BuiltInDockWidgets.networkDoctor, BuiltInDockWidgets.focusLedger, BuiltInDockWidgets.lofi, BuiltInDockWidgets.calendar, BuiltInDockWidgets.battery, BuiltInDockWidgets.canvas]
            + [BuiltInDockWidgets.nowPlaying, BuiltInDockWidgets.notifications, BuiltInDockWidgets.recents]
            + ExternalDockWidgetHost.shared.widgets
            + folders().map(BuiltInDockWidgets.folder)
    }

    func folders() -> [URL] {
        let saved = UserDefaults.standard.stringArray(forKey: Self.foldersKey)
        let paths = saved ?? [FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path].compactMap { $0 }
        return paths.map { URL(fileURLWithPath: $0) }
    }

    static let optedInKey = "dockWidgetOptedIn"

    /// Widgets made for the Fluence Dock (see `BuiltInDockWidgets.dockOnlyIDs`) stay off in the widget bar until
    /// they are switched on there.
    func isWidgetEnabled(_ id: String) -> Bool {
        if (UserDefaults.standard.stringArray(forKey: Self.disabledKey) ?? []).contains(id) { return false }
        if BuiltInDockWidgets.dockOnlyIDs.contains(id) {
            return (UserDefaults.standard.stringArray(forKey: Self.optedInKey) ?? []).contains(id)
        }
        return true
    }

    func setWidget(_ id: String, enabled: Bool) {
        var disabled = Set(UserDefaults.standard.stringArray(forKey: Self.disabledKey) ?? [])
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
        UserDefaults.standard.set(disabled.sorted(), forKey: Self.disabledKey)
        if BuiltInDockWidgets.dockOnlyIDs.contains(id) {
            var opted = Set(UserDefaults.standard.stringArray(forKey: Self.optedInKey) ?? [])
            if enabled { opted.insert(id) } else { opted.remove(id) }
            UserDefaults.standard.set(opted.sorted(), forKey: Self.optedInKey)
        }
        layout()
    }

    func side(for widget: DockWidget) -> DockWidget.Side {
        let saved = (UserDefaults.standard.dictionary(forKey: Self.sidesKey) as? [String: String])?[widget.id]
        return saved.flatMap(DockWidget.Side.init(rawValue:)) ?? widget.defaultSide
    }

    /// A tile widens only while its own popup is open, to show its live values beside the Dock.
    func isWide(_ widget: DockWidget) -> Bool {
        openWidgetID == widget.id
    }

    /// Releases anything widgets hold, such as audio routes. Called when the app quits.
    func shutdown() {
        allWidgets().forEach { $0.close?() }
    }

    func setSide(_ side: DockWidget.Side, for widget: DockWidget) {
        var sides = (UserDefaults.standard.dictionary(forKey: Self.sidesKey) as? [String: String]) ?? [:]
        sides[widget.id] = side.rawValue
        UserDefaults.standard.set(sides, forKey: Self.sidesKey)
        layout()
    }

    func addFolder(_ url: URL) { _ = registerFolder(url) }

    /// The real folder behind a dropped or chosen URL: an alias or symlink is followed, and the path is
    /// standardized so the same folder always has the same path. Nil for files, packages (apps and the like) and
    /// anything that no longer exists.
    nonisolated static func folderURL(from url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        var target = url
        if (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true,
           let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI]) {
            target = resolved
        }
        target = target.standardizedFileURL.resolvingSymlinksInPath()
        guard let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true else { return nil }
        return target
    }

    /// Makes a folder one the dock knows, like Downloads, and returns its widget id: "folder:" and its path. A folder
    /// that is already registered, however it was reached, keeps the path it has. Nil if it isn't a folder.
    func registerFolder(_ url: URL) -> String? {
        guard let folder = Self.folderURL(from: url) else { return nil }
        let existing = folders()
        if let match = existing.first(where: { Self.folderURL(from: $0)?.path == folder.path }) { return "folder:" + match.path }
        UserDefaults.standard.set(existing.map(\.path) + [folder.path], forKey: Self.foldersKey)
        layout()
        return "folder:" + folder.path
    }

    func removeFolder(_ url: URL) {
        UserDefaults.standard.set(folders().map(\.path).filter { $0 != url.path }, forKey: Self.foldersKey)
        layout()
    }

    /// What each folder tile is set to: sort order, how its tile looks, and how its contents open.
    @ObservationIgnored private var folderOptions: [String: FolderOptions] = DockBarController.loadFolderOptions()

    func options(for url: URL) -> FolderOptions { folderOptions[url.path] ?? FolderOptions() }

    func setOptions(_ options: FolderOptions, for url: URL) {
        folderOptions[url.path] = options
        if let data = try? JSONEncoder().encode(folderOptions) {
            UserDefaults.standard.set(data, forKey: Self.folderOptionsKey)
        }
        layout()
        if FluenceDockController.shared.isEnabled { FluenceDockController.shared.layout() }
    }

    private static func loadFolderOptions() -> [String: FolderOptions] {
        guard let data = UserDefaults.standard.data(forKey: folderOptionsKey),
              let saved = try? JSONDecoder().decode([String: FolderOptions].self, from: data) else { return [:] }
        return saved
    }

    // MARK: Lifecycle

    /// Makes the bar match the setting. Safe to call at any time.
    func apply() {
        let monitor = DockMonitor.shared
        if isEnabled {
            monitor.onChange = { [weak self] in self?.layout() }
            monitor.start()
            layout()
        } else {
            monitor.stop()
            monitor.onChange = nil
            closePopover()
            panels.values.forEach { $0.orderOut(nil) }
            panels = [:]
            status = .off
        }
    }

    // MARK: Layout

    func layout() {
        guard isEnabled else {
            FluenceDockController.shared.layout()
            return
        }
        let monitor = DockMonitor.shared
        if monitor.needsAccessibility { return hideAll(.needsAccessibility) }
        guard let dock = monitor.frame else { return hideAll(.dockUnavailable) }
        guard monitor.orientation == .bottom else {
            return hideAll(.unsupportedOrientation(monitor.orientation.rawValue))
        }

        let enabled = allWidgets().filter { isWidgetEnabled($0.id) }
        // The Dock's visible background is as tall as its accessibility list, a few points lower on screen.
        let barHeight = dock.height - 1
        let drop = (dock.height * 0.07).rounded()
        let tileSize = barHeight - 2 * padding
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: dock.midX, y: dock.midY)) } ?? NSScreen.main

        for side in [DockWidget.Side.left, .right] {
            let widgets = enabled.filter { self.side(for: $0) == side }
            guard !widgets.isEmpty else {
                panels[side]?.orderOut(nil)
                continue
            }
            let widths = widgets.map { isWide($0) ? $0.expandedWidth : tileSize }
            let width = widths.reduce(0, +) + CGFloat(widgets.count - 1) * tileSpacing + 2 * padding
            var x = side == .left ? dock.minX - gap - width : dock.maxX + gap
            if let visible = screen?.frame { x = min(max(x, visible.minX + 4), visible.maxX - width - 4) }
            let finalFrame = NSRect(x: x, y: dock.minY - drop, width: width, height: barHeight)

            let panel = panels[side] ?? DockBarPanel()
            panels[side] = panel
            let created = panel.contentView == nil || panel.model == nil
            if created {
                let model = DockBarModel()
                panel.model = model
                let bar = NSHostingView(rootView: DockBarView(
                    model: model, alignment: side == .left ? .trailing : .leading,
                    select: { [weak self] widget, _ in self?.toggle(widget) }
                ))
                // The window is sized by the code below, never by the content, and has no safe area: otherwise a
                // layout pass can ask for another and the system stops the app.
                bar.sizingOptions = []
                bar.safeAreaRegions = []
                panel.contentView = bar
            }
            // The content animates its own width; the window only has to be big enough to hold it. It grows at
            // once and shrinks after the animation, so nothing is ever clipped or jumps.
            let wideNow = Set(widgets.filter { isWide($0) }.map(\.id))
            let widthChanged = panel.lastWide != wideNow
            if widthChanged { panel.lastWide = wideNow; panel.widthChangedAt = Date() }
            let animating = Date().timeIntervalSince(panel.widthChangedAt) < Self.expandDuration + 0.08
            var frame = finalFrame
            if animating, panel.frame.width > finalFrame.width, panel.isVisible, !created {
                // Keep the edge beside the Dock where it is while the content narrows.
                let keptWidth = panel.frame.width
                frame.size.width = keptWidth
                if side == .left { frame.origin.x = finalFrame.maxX - keptWidth }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.expandDuration + 0.1) { [weak self] in self?.layout() }
            }
            if let model = panel.model {
                let changed = model.widgets.map(\.id) != widgets.map(\.id) || model.tileSize != tileSize || model.wide != wideNow
                if changed {
                    let update = {
                        model.widgets = widgets
                        model.wide = wideNow
                        model.tileSize = tileSize
                        model.spacing = self.tileSpacing
                        model.padding = self.padding
                    }
                    // Not animated on first build or when the set of tiles changes; animated for open and close.
                    if created || model.widgets.map(\.id) != widgets.map(\.id) || model.tileSize != tileSize {
                        update()
                    } else {
                        withAnimation(FluenceMotion.resize) { update() }
                    }
                }
            }
            var offsets: [CGFloat] = []
            var running = padding
            for width in widths { offsets.append(running + width / 2); running += width + tileSpacing }
            for (index, widget) in widgets.enumerated() { placements[widget.id] = (finalFrame, offsets[index]) }
            // Follows the Dock exactly, including while it slides in and out; a Dock off screen takes the bar with it.
            if panel.frame != frame { panel.setFrame(frame, display: false) }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        status = .active
    }

    private func hideAll(_ new: Status) {
        panels.values.forEach { $0.orderOut(nil) }
        closePopover(relayout: false)
        status = new
    }

    // MARK: Popover

    private func toggle(_ widget: DockWidget) {
        if openWidgetID == widget.id {
            closePopover()
            return
        }
        closePopover(relayout: false)
        // The tile widens first, so the popup lines up with where the tile ends up.
        openWidgetID = widget.id
        layout()
        guard let place = placements[widget.id] else { openWidgetID = nil; return }
        let panelFrame = place.panelFrame
        let centerOffset = place.centerOffset
        let size = widget.fittedSize.map { fitted in CGSize(width: min(fitted().width, widget.detailSize.width), height: min(fitted().height, widget.detailSize.height)) } ?? widget.detailSize
        let tileCenter = panelFrame.minX + centerOffset
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: tileCenter, y: panelFrame.midY)) } ?? NSScreen.main
        var x = tileCenter - size.width / 2
        if let frame = screen?.frame { x = min(max(x, frame.minX + 8), frame.maxX - size.width - 8) }
        // Tall popovers are kept on screen.
        let room = (screen?.visibleFrame.maxY ?? panelFrame.maxY + size.height + 20) - (panelFrame.maxY + 10) - 8
        let rect = NSRect(x: x, y: panelFrame.maxY + 10, width: size.width, height: min(size.height, max(240, room)))

        let panel = DockPopoverPanel(size: rect.size)
        panel.staysOpen = widget.staysOpen
        panel.hasShadow = !widget.bare || widget.popupShadow
        if widget.bare { panel.animationBehavior = .none }
        panel.onClose = { [weak self] in self?.popoverClosed(widget.id) }
        let content = widget.detail()
            .environment(\.dismissDockPopover, { [weak self] in self?.closePopover() })
            .environment(\.dockEdge, .bottom)
            .environment(\.dockAnchorOffset, tileCenter - rect.minX)
            .modelContainer(AppDelegate.shared?.dataContainer ?? (try! FluenceStoreFallback.container()))
        let host = NSHostingView(rootView: DockPopoverShell(content: AnyView(content), bare: widget.bare))
        // The popup is exactly the size chosen above; the content fits it, never the other way round.
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(rect, display: true)
        panel.makeKeyAndOrderFront(nil)
        popover = panel
        // Scrolling stays; the scroll bars go. SwiftUI scroll views are handled by the environment above, and this
        // reaches AppKit scroll views, including ones inside a widget bundle's own hosting views.
        for delay in [0.05, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak panel] in
                guard let root = panel?.contentView else { return }
                Self.hideScrollers(in: root)
            }
        }
    }

    static func hideScrollers(in view: NSView) {
        if let scroll = view as? NSScrollView {
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
            scroll.scrollerStyle = .overlay
        }
        view.subviews.forEach(hideScrollers(in:))
    }

    /// Opens or closes a widget's popup on its own request.
    func setPopup(_ open: Bool, for widgetID: String) {
        if FluenceDockController.shared.isEnabled { return FluenceDockController.shared.setPopup(open, for: widgetID) }
        if !open {
            if openWidgetID == widgetID { closePopover() }
            return
        }
        guard openWidgetID != widgetID, let widget = allWidgets().first(where: { $0.id == widgetID }),
              placements[widgetID] != nil, isWidgetEnabled(widgetID) else { return }
        toggle(widget)
    }

    func isPopupOpen(_ widgetID: String) -> Bool {
        FluenceDockController.shared.isEnabled ? FluenceDockController.shared.isPopupOpen(widgetID) : openWidgetID == widgetID
    }

    func closePopover(relayout: Bool = true) {
        if FluenceDockController.shared.isEnabled { FluenceDockController.shared.closePopover() }
        let wasOpen = openWidgetID != nil
        popover?.onClose = nil
        popover?.orderOut(nil)
        popover = nil
        openWidgetID = nil
        // The tile shrinks back as the popup goes away.
        if wasOpen, relayout { layout() }
    }

    private func popoverClosed(_ id: String) {
        if openWidgetID == id {
            popover = nil
            openWidgetID = nil
            layout()
        }
    }
}

import FluenceData

/// Used only if the app's own container were missing, so the popover still builds.
private enum FluenceStoreFallback {
    @MainActor static func container() throws -> ModelContainer { try FluenceStore.makeContainer(inMemory: true) }
}
import SwiftData

// MARK: - Windows

/// A borderless, non-activating strip that floats at the Dock's window level.
final class DockBarPanel: NSPanel {
    /// What the content shows. It is built once and updated, never rebuilt, so tiles can animate.
    var model: DockBarModel?
    var lastWide: Set<String> = []
    var widthChangedAt = Date.distantPast

    /// The bar must be able to follow the Dock below the screen edge when the Dock auto-hides.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        // One above the Dock, so the bar is never hidden behind it when they touch.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The window a widget's detail view opens in.
final class DockPopoverPanel: NSPanel {
    var onClose: (() -> Void)?

    init(size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }

    /// When true the popup is not dismissed by clicking elsewhere (Esc, or its tile, still closes it).
    var staysOpen = false
    /// Whether snippet keywords and ":" emoji search work in the text fields inside this panel.
    var allowsTypingAssist = true

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { onClose?(); orderOut(nil) }
    override func resignKey() {
        super.resignKey()
        guard !staysOpen, !MainActor.assumeIsolated({ ScreenshotService.shared.holdsWindowsOpen }) else { return }
        onClose?()
        orderOut(nil)
    }
}

// MARK: - Views

/// What a side of the bar shows. The view observes it, so changes animate instead of rebuilding the bar.
@MainActor
@Observable
final class DockBarModel {
    var widgets: [DockWidget] = []
    /// Widgets currently shown in their wide form.
    var wide: Set<String> = []
    var tileSize: CGFloat = 40
    var spacing: CGFloat = 6
    var padding: CGFloat = 8
}

struct DockBarView: View {
    let model: DockBarModel
    /// Which edge the glass hugs while the window is wider than it: the one beside the Dock.
    let alignment: Alignment
    let select: (DockWidget, Int) -> Void

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: model.spacing) {
                ForEach(Array(model.widgets.enumerated()), id: \.element.id) { index, widget in
                    let isWide = model.wide.contains(widget.id)
                    Button { select(widget, index) } label: {
                        ZStack(alignment: .leading) {
                            widget.tile()
                                .dockTileFrame(model.tileSize)
                                .opacity(isWide ? 0 : 1)
                            if isWide {
                                (widget.inline?() ?? AnyView(DockInlineLabel(symbol: widget.symbol, title: widget.title, detail: "Open")))
                                    .frame(width: widget.expandedWidth, height: model.tileSize, alignment: .leading)
                                    .transition(.opacity)
                            }
                        }
                        .frame(width: isWide ? widget.expandedWidth : model.tileSize, height: model.tileSize, alignment: .leading)
                        .clipped()
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(DockTileButtonStyle())
                    .modifier(DockTileDropModifier(widget: widget))
                    .overlay(alignment: .topTrailing) {
                        if let badge = widget.badge { DockBadgeView(state: badge) }
                    }
                    .contextMenu {
                        ForEach(widget.menuActions) { action in
                            Button {
                                widget.performAction?(action.id)
                            } label: {
                                if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                            }
                        }
                    }
                    .help(model.wide.contains { $0.hasPrefix("folder:") } ? "" : widget.title)
                    .accessibilityLabel(widget.title)
                    .accessibilityIdentifier("dock-tile-" + widget.id)
                }
            }
            .padding(model.padding)
            // The same clear Liquid Glass the Dock itself uses, so the bar reads as part of it.
            .background { DockGlassSurface(cornerRadius: 13) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
    }
}

/// Tiles have no plate of their own, like icons in the Dock; a soft highlight appears under the pointer and while pressed.
struct DockTileButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.22 : (hovering ? 0.12 : 0)))
            }
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(FluenceMotion.hover, value: hovering)
            .animation(FluenceMotion.press, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

struct DockBadgeView: View {
    let state: DockBadgeState
    var body: some View {
        if let text = state.text, !text.isEmpty {
            Text(text)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 16, minHeight: 16)
                .background(state.tint, in: Capsule())
                .offset(x: 4, y: -4)
        }
    }
}

struct DockPopoverShell: View {
    let content: AnyView
    var bare = false
    var body: some View {
        if bare {
            content.scrollIndicators(.hidden)
        } else {
            content
                .scrollIndicators(.hidden)
                .background { FrostedSurface(cornerRadius: 22) }
                .padding(2)
        }
    }
}

/// Makes a tile accept dropped files when its widget asks to, and opens the widget's popup if a drag lingers on it.
struct DockTileDropModifier: ViewModifier {
    let widget: DockWidget
    @State private var targeted = false
    @State private var opener: Task<Void, Never>?

    func body(content: Content) -> some View {
        if let accept = widget.acceptsFileDrops {
            content
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(targeted ? 0.95 : 0), lineWidth: 2)
                        .allowsHitTesting(false)
                }
                .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                    FileDrop.urls(from: providers) { urls in accept(urls) }
                    return true
                }
                .onChange(of: targeted) { _, isTargeted in
                    opener?.cancel()
                    guard isTargeted else { return }
                    opener = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        if !Task.isCancelled { DockBarController.shared.setPopup(true, for: widget.id) }
                    }
                }
        } else {
            content
        }
    }
}

/// Reads file URLs out of the item providers of a drop.
enum FileDrop {
    @MainActor
    static func urls(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let collected = LockedURLs()
        for provider in providers where provider.hasItemConformingToTypeIdentifier("public.file-url") {
            group.enter()
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { collected.add(url) }
                else if let url = item as? URL { collected.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collected.all
            MainActor.assumeIsolated { if !urls.isEmpty { completion(urls) } }
        }
    }
}

private final class LockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}
