import AppKit
import ApplicationServices
import Observation
import SwiftData
import SwiftUI

/// One tile as the dock draws it: the saved item, plus what it resolved to.
struct DockTile: Identifiable {
    let item: DockItem
    var widget: DockWidget?
    /// A running app that isn't kept in the dock; it leaves when the app quits.
    var transient = false
    var id: UUID { item.id }
}

/// The sizes of a dock. The controller uses them to place the window and its popups, and the view uses the same
/// numbers to draw, so the two always agree.
struct DockMetrics {
    static let pad: CGFloat = 8
    static let groupGap: CGFloat = 10
    /// Clear space beside the bar for labels, magnified tiles and edit badges.
    static let headroom: CGFloat = 46

    let profile: DockProfile
    let tile: CGFloat
    let editing: Bool

    var spacing: CGFloat { profile.spacing }
    var vertical: Bool { profile.edge.isVertical }
    var thickness: CGFloat { tile + 2 * Self.pad }
    /// How far the bar floats off the screen edge.
    var margin: CGFloat { profile.style == .edge ? 0 : 6 }
    var panelThickness: CGFloat { thickness + margin + Self.headroom }

    func length(_ tile: DockTile) -> CGFloat {
        switch tile.item.kind {
        case .app, .trash, .folder: self.tile
        case .running: (self.tile * 0.75).rounded()
        case .widget: tile.item.wide && !vertical ? self.tile * 2 + spacing : self.tile
        case .spacer: (self.tile / 2).rounded()
        case .divider: 9
        }
    }

    /// Islands break into a capsule per group at each divider. While editing, every style shows one plain row so
    /// dividers can be picked up and removed.
    func groups(_ tiles: [DockTile]) -> [[DockTile]] {
        guard profile.style == .islands, !editing else { return tiles.isEmpty ? [] : [tiles] }
        var groups: [[DockTile]] = [[]]
        for tile in tiles {
            if tile.item.kind == .divider { groups.append([]) } else { groups[groups.count - 1].append(tile) }
        }
        return groups.filter { !$0.isEmpty }
    }

    private func groupLength(_ group: [DockTile]) -> CGFloat {
        group.map(length).reduce(0, +) + CGFloat(max(0, group.count - 1)) * spacing + 2 * Self.pad
    }

    /// A page with nothing on it keeps a slim bar, so there is still a dock to right-click and edit.
    var emptyLength: CGFloat { max(tile * 3, 150) }

    func total(_ tiles: [DockTile]) -> CGFloat {
        if tiles.isEmpty { return emptyLength }
        let groups = groups(tiles)
        return groups.map(groupLength).reduce(0, +) + CGFloat(max(0, groups.count - 1)) * Self.groupGap
    }

    /// Each tile's centre, measured along the dock from where its content starts.
    func centers(_ tiles: [DockTile]) -> [UUID: CGFloat] {
        var result: [UUID: CGFloat] = [:]
        var cursor: CGFloat = 0
        for group in groups(tiles) {
            cursor += Self.pad
            for tile in group {
                let length = length(tile)
                result[tile.id] = cursor + length / 2
                cursor += length + spacing
            }
            cursor += -spacing + Self.pad + Self.groupGap
        }
        return result
    }
}

/// What one dock window shows. The view observes it, so changes animate instead of rebuilding the dock.
@MainActor
@Observable
final class FluenceDockModel {
    var profile: DockProfile
    var tiles: [DockTile] = []
    var tile: CGFloat = 48
    var editing = false
    /// Auto-hide has tucked the dock away.
    var tuckedAway = false
    var openWidgetID: String?
    /// The tile under the pointer.
    var hovered: UUID?
    /// The app tile whose window previews are showing; its name label steps aside for them.
    var previewing: UUID?
    /// Where the content starts along the window, for the full-width style.
    var contentInset: CGFloat = 0
    /// The monitor this dock is on.
    var displayID = ""
    /// The page in view, how many there are, and which way the last turn went (1 for forward, -1 back).
    var page = 0
    var pageCount = 1
    var pageDirection = 1
    /// The length of the dock's glass along its edge, which eases to a new length as pages of different widths swap.
    var barLength: CGFloat = 0
    /// The scheme the dock's content takes to suit the wallpaper behind it; nil keeps the system's.
    var contentScheme: ColorScheme?
    @ObservationIgnored var scrollTotal: CGFloat = 0
    @ObservationIgnored var scrollFired = false
    @ObservationIgnored var lastNotch = Date.distantPast
    /// The tile being carried, while one is.
    var drag: DockDrag?
    /// Where each tile sits in the dock's own coordinate space; read while dragging to see what is under the pointer.
    @ObservationIgnored var frames: [UUID: CGRect] = [:]
    @ObservationIgnored var press: DockPress?
    @ObservationIgnored var dwell: DockDwell?
    @ObservationIgnored var reorderedAt = Date.distantPast
    @ObservationIgnored var lastDragEnd = Date.distantPast
    /// Keyboard control is on this dock, and the tile it is on.
    var keyboardActive = false
    var keyFocus: UUID?
    /// How far along the dock (in `DockSpace`) the pointer is, for the tiles that swell towards it; nil when away.
    var pointerAlong: CGFloat?
    /// Where files held over the dock would land: a position along the dock in `DockSpace`.
    var dropLine: DockDropLine?
    @ObservationIgnored var pointerAppliedAt = Date.distantPast
    @ObservationIgnored var pointerTrailing: DispatchWorkItem?
    @ObservationIgnored var typeAhead = ""
    @ObservationIgnored var typeAheadAt = Date.distantPast

    init(profile: DockProfile) { self.profile = profile }

    var metrics: DockMetrics { DockMetrics(profile: profile, tile: tile, editing: editing) }
}

/// The Fluence Dock: a dock of the user's own apps and widgets on each monitor, drawn from that monitor's profile.
@MainActor
@Observable
final class FluenceDockController {
    static let shared = FluenceDockController()
    static let enabledKey = "fluenceDockEnabled"

    @MainActor final class Instance {
        let panel = FluenceDockPanel()
        let model: FluenceDockModel
        var screenFrame = NSRect.zero
        var visibleFrame = NSRect.zero
        var lastInside = Date()
        /// A new panel already has an empty content view, so whether ours is in place is tracked here.
        var hosted = false
        /// The window in front on this screen is full screen, so the dock is away until the pointer asks for it.
        var fullScreen = false
        /// While the dock turns to another page its window is as wide as both pages need; this is where it settles.
        var settling: (frame: NSRect, inset: CGFloat, token: UUID)?
        var autoHides: Bool { model.profile.features.autoHide || fullScreen }
        init(profile: DockProfile) { model = FluenceDockModel(profile: profile) }
    }

    /// The profile being edited on the dock itself, if any.
    private(set) var editingProfile: UUID?
    /// The monitors connected now, with the profile each shows. Settings lists these.
    private(set) var connected: [DockDisplay] = []
    @ObservationIgnored var instances: [String: Instance] = [:]
    var firstDockModel: FluenceDockModel? { instances.values.first?.model }
    func dockModel(forProfile id: UUID) -> FluenceDockModel? { instances.values.first { $0.model.profile.id == id }?.model }
    @ObservationIgnored private var popover: DockPopoverPanel?
    @ObservationIgnored var openWidgetID: String?
    @ObservationIgnored private var tray: DockEditTrayPanel?
    @ObservationIgnored private var transientIDs: [String: UUID] = [:]
    @ObservationIgnored var keyboard = DockKeyboardState()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var fullScreenTick = 0
    @ObservationIgnored private var mouseMonitors: [Any] = []
    @ObservationIgnored private var edgeTriggers: [String: EdgeTrigger] = [:]
    @ObservationIgnored private var trackingWanted = false
    /// Off falls back to watching every mouse move on the Mac, as before.
    static let edgeTriggerKey = "dockEdgeTrigger"
    private var usesEdgeTrigger: Bool { UserDefaults.standard.object(forKey: Self.edgeTriggerKey) as? Bool ?? true }
    @ObservationIgnored private var hideTimer: Timer?
    @ObservationIgnored private var fullScreenTimer: Timer?

    private let store = DockProfileStore.shared
    let apps = DockAppsModel.shared

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// Set when the macOS Dock's settings couldn't be changed, for Settings to show.
    private(set) var appleDockProblem: String?
    /// `--keep-apple-dock` leaves the macOS Dock alone, so a test copy never changes system settings.
    private var managesAppleDock: Bool { !CommandLine.arguments.contains("--keep-apple-dock") }

    /// Estimated memory footprint in bytes for the Fluence Dock feature alone:
    /// window backing stores across all connected displays, popovers, edit tray, preview panels,
    /// SwiftUI view hosting structures, and cached application icons.
    var memoryFootprint: UInt64 {
        guard isEnabled else { return 0 }
        var bytes: UInt64 = 0

        // 1. Panel surfaces for each connected monitor
        for instance in instances.values {
            let panel = instance.panel
            let scale = panel.backingScaleFactor > 0 ? panel.backingScaleFactor : (NSScreen.main?.backingScaleFactor ?? 2.0)
            let frame = panel.frame
            // RGBA 32-bit (4 bytes per pixel) double-buffered surface
            let surfaceBytes = UInt64(max(frame.width, 1) * scale * max(frame.height, 1) * scale * 4 * 2)
            // CoreAnimation layer tree and SwiftUI hosting view tree baseline (~3 MB per active dock)
            let layerAndHostingBytes: UInt64 = instance.hosted ? 3 * 1024 * 1024 : 512 * 1024
            bytes += surfaceBytes + layerAndHostingBytes
        }

        // 2. Open popover panel surface
        if let popover, popover.isVisible {
            let scale = popover.backingScaleFactor > 0 ? popover.backingScaleFactor : 2.0
            let frame = popover.frame
            let popoverSurface = UInt64(max(frame.width, 1) * scale * max(frame.height, 1) * scale * 4 * 2)
            bytes += popoverSurface + (1024 * 1024)
        }

        // 3. Edit tray panel surface
        if let tray, tray.isVisible {
            let scale = tray.backingScaleFactor > 0 ? tray.backingScaleFactor : 2.0
            let frame = tray.frame
            let traySurface = UInt64(max(frame.width, 1) * scale * max(frame.height, 1) * scale * 4 * 2)
            bytes += traySurface + (1024 * 1024)
        }

        // 4. Window previews panel and cached preview images
        bytes += DockWindowPreviews.shared.memoryFootprint

        // 5. App icon bitmap cache
        bytes += apps.memoryFootprint

        // 6. Base controller, model, tile data structures (~1 MB)
        bytes += 1024 * 1024

        return bytes
    }

    // MARK: Lifecycle

    /// Makes the docks match the setting. Safe to call at any time.
    func apply() {
        // The new Fluence Dock replaces this one: both never run together (each would hide the macOS Dock and magnify).
        if isEnabled, FDController.shared.isEnabled { UserDefaults.standard.set(false, forKey: Self.enabledKey) }
        FeatureMeter.shared.time(.fluenceDock) {
            if isEnabled {
                if !started {
                    started = true
                    store.onChange = { [weak self] in self?.layout() }
                    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.layout() }
                    }
                    // The screen's usable area can be reported wrongly for a while after any of these, so the docks are
                    // placed again each time.
                    let workspace = NSWorkspace.shared.notificationCenter
                    for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
                        workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                            MainActor.assumeIsolated { self?.layout(); self?.relayoutAfterAppleDockChange() }
                        }
                    }
                    // A change of front app or Space is when a full-screen window can appear or go.
                    for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
                        workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                            MainActor.assumeIsolated { self?.checkFullScreen(force: true) }
                        }
                    }
                    trackApps()
                }
                DockMenuTracking.install()
                apps.start()
                layout()
                runMergeSelfTestIfAsked()
                runDragSelfTestIfAsked()
                runPageSelfTestIfAsked()
                runFolderDropSelfTestIfAsked()
                runFeatureSelfTestIfAsked()
                seedFocusShortcut()
                ShortcutStore.shared.onChange?()
                if fullScreenTimer == nil {
                    let timer = Timer(timeInterval: 1.6, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkFullScreen() } }
                    timer.tolerance = 0.5
                    RunLoop.main.add(timer, forMode: .common)
                    fullScreenTimer = timer
                }
                // One switch for both: this dock on means the macOS Dock is hidden away.
                if managesAppleDock, !AppleDockHider.isHidden() {
                    appleDockProblem = AppleDockHider.hide() ? nil : "The macOS Dock's settings couldn't be changed, so it is still showing."
                    relayoutAfterAppleDockChange()
                }
            } else {
                setEditing(nil)
                exitKeyboard(restoring: false)
                closePopover(relayout: false)
                instances.values.forEach { $0.panel.orderOut(nil) }
                instances = [:]
                NowPlayingService.shared.setDockLease(false)
                NotificationHub.shared.setDockLease(false)
                DockAppIntel.shared.wantsSpaces = false
                ShortcutStore.shared.onChange?()
                apps.stop()
                stopMouseTracking()
                fullScreenTimer?.invalidate()
                fullScreenTimer = nil
                DockSpaceKeeper.shared.stop()
                if managesAppleDock, AppleDockHider.isHidden() {
                    appleDockProblem = AppleDockHider.restore() ? nil : "The macOS Dock's settings couldn't be put back."
                }
            }
            // The widget bar beside the macOS Dock steps aside while this dock is on, and comes back after.
            DockBarController.shared.apply()
        }
    }

    /// Called when the app quits. The macOS Dock comes back, so the Mac is never left without a dock; it is hidden
    /// again the next time the app starts with this dock on.
    func shutdown() {
        store.saveNow()
        if managesAppleDock, AppleDockHider.isHidden() { AppleDockHider.restore() }
    }

    /// The screen's usable area changes a moment after the macOS Dock leaves or returns.
    private func relayoutAfterAppleDockChange() {
        for delay in [1.0, 2.5, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.layout() }
        }
    }

    /// Lays the docks out again whenever an app starts or quits, since running apps can add tiles.
    /// When the service last reported no track at all; nil while there is one (playing or paused).
    @ObservationIgnored private var noTrackSince: Date?

    /// Nothing is loaded and has been for a couple of seconds, so a change of song doesn't make the tile blink.
    private var nowPlayingIsGone: Bool {
        guard NowPlayingService.shared.track == nil else { noTrackSince = nil; return false }
        if noTrackSince == nil {
            noTrackSince = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) { [weak self] in self?.layout() }
        }
        return Date().timeIntervalSince(noTrackSince ?? Date()) > 2
    }

    private func trackApps() {
        withObservationTracking {
            _ = apps.running
            _ = NowPlayingService.shared.track != nil
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.layout()
                self?.trackApps()
            }
        }
    }

    /// Notes the connected monitors, so Settings can list them before the dock is switched on.
    func layoutForSettings() {
        let displays = DockDisplayIdentity.current().map(\.display)
        store.remember(displays)
        if connected != displays { connected = displays }
    }

    /// The profiles showing on a connected monitor right now.
    var connectedProfiles: Set<UUID> { Set(connected.compactMap { store.profile(forDisplay: $0.id)?.id }) }

    // MARK: Layout

    /// A layout asked for while a menu was open, run once it has closed.
    @ObservationIgnored private var layoutDeferred = false

    func layoutIfDeferred() {
        guard layoutDeferred else { return }
        layoutDeferred = false
        layout()
    }

    func layout() {
        FeatureMeter.shared.time(.fluenceDock) {
            guard isEnabled else { return }
            // Laying out hands every tile fresh state, which rebuilds an open right-click menu under the pointer.
            guard !DockMenuTracking.active else { layoutDeferred = true; return }
            let screens = DockDisplayIdentity.current()
            store.remember(screens.map(\.display))
            if connected != screens.map(\.display) { connected = screens.map(\.display) }
            let widgets = Dictionary(DockBarController.shared.allWidgets().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var live = Set<String>()
            var anyBadges = false
            var anyAutoHide = false

            for (screen, display) in screens {
                guard let profile = store.profile(forDisplay: display.id) else { continue }
                live.insert(display.id)
                anyBadges = anyBadges || profile.features.badges
                let instance = instances[display.id] ?? Instance(profile: profile)
                instances[display.id] = instance
                anyAutoHide = anyAutoHide || profile.features.autoHide || instance.fullScreen
                let model = instance.model
                let editing = editingProfile == profile.id

                var tiles = profile.items.compactMap { item -> DockTile? in
                    switch item.kind {
                    case .widget:
                        guard let widget = widgets[item.ref] else { return nil }
                        // Now Playing is there only while something is loaded: a paused track stays, nothing playing goes.
                        if item.ref == "nowplaying", !editing, nowPlayingIsGone { return nil }
                        return DockTile(item: item, widget: widget)
                    case .folder:
                        return DockTile(item: item, widget: Self.appFolderWidget(item, in: profile.id))
                    default:
                        return DockTile(item: item)
                    }
                }
                if profile.features.showRunningApps, !editing, profile.page == 0 {
                    let pinned = Set(profile.items.flatMap { item -> [DockItem] in
                        item.kind == .folder ? item.children ?? [] : (item.kind == .app ? [item] : [])
                    }.map(\.ref))
                    let extra = apps.running.filter { !pinned.contains($0.bundleID) && $0.bundleID != Bundle.main.bundleIdentifier }
                    if !extra.isEmpty {
                        let running = extra.map {
                            DockTile(item: DockItem(id: transientID($0.bundleID), kind: .app, ref: $0.bundleID, path: $0.path), transient: true)
                        }
                        @MainActor func divider(_ key: String) -> DockTile {
                            DockTile(item: DockItem(id: transientID(key), kind: .divider), transient: true)
                        }
                        if let slot = tiles.firstIndex(where: { $0.item.kind == .running }) {
                            // At the slot the user placed, with a divider on each side unless one is already there.
                            var group = running
                            if slot > 0, tiles[slot - 1].item.kind != .divider { group.insert(divider("divider-before"), at: 0) }
                            if slot + 1 < tiles.count, tiles[slot + 1].item.kind != .divider { group.append(divider("divider-after")) }
                            tiles.replaceSubrange(slot...slot, with: group)
                        } else if profile.features.runningPlacement == .afterApps,
                                  let last = tiles.lastIndex(where: { $0.item.kind == .app }) {
                            var group = [divider("divider-before")] + running
                            if last + 1 < tiles.count, tiles[last + 1].item.kind != .divider { group.append(divider("divider-after")) }
                            tiles.insert(contentsOf: group, at: last + 1)
                        } else {
                            tiles.append(divider("divider-before"))
                            tiles += running
                        }
                    }
                }
                // The slot itself only shows while the dock is being edited.
                if !editing { tiles.removeAll { $0.item.kind == .running } }

                // Too many tiles for the screen: everything shrinks together until it fits.
                let visible = usableFrame(of: screen)
                let room = (profile.edge.isVertical ? visible.height : visible.width) - 24
                var size = CGFloat(profile.tileSize)
                var metrics = DockMetrics(profile: profile, tile: size, editing: editing)
                while metrics.total(tiles) > room, size > 24 {
                    size -= 2
                    metrics = DockMetrics(profile: profile, tile: size, editing: editing)
                }
                let total = metrics.total(tiles)
                let fills = profile.style == .edge
                let along = fills ? (profile.edge.isVertical ? visible.height : visible.width) : total
                let inset: CGFloat = {
                    guard fills else { return 0 }
                    switch profile.alignment {
                    case .start: return 8
                    case .center: return max(8, ((along - total) / 2).rounded())
                    case .end: return max(8, along - total - 8)
                    }
                }()
                func place(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
                    if fills { return start }
                    switch profile.alignment {
                    case .start: return start + 8
                    case .center: return (start + (end - start - total) / 2).rounded()
                    case .end: return end - total - 8
                    }
                }
                let thick = metrics.panelThickness
                let frame: NSRect
                switch profile.edge {
                case .bottom:
                    frame = NSRect(x: place(visible.minX, visible.maxX), y: visible.minY, width: along, height: thick)
                case .left:
                    // Vertical docks read from the top down, so "start" is the top.
                    let y = fills ? visible.minY : visible.minY + visible.maxY - place(visible.minY, visible.maxY) - total
                    frame = NSRect(x: visible.minX, y: y, width: thick, height: along)
                case .right:
                    let y = fills ? visible.minY : visible.minY + visible.maxY - place(visible.minY, visible.maxY) - total
                    frame = NSRect(x: visible.maxX - thick, y: y, width: thick, height: along)
                }

                let update = { (inset: CGFloat) in
                    model.profile = profile
                    model.tiles = tiles
                    model.tile = size
                    model.editing = editing
                    model.contentInset = inset
                    model.displayID = display.id
                    model.page = profile.page
                    model.pageCount = profile.pages.count
                    model.barLength = total
                    model.openWidgetID = self.openWidgetID
                    if !(profile.features.autoHide || instance.fullScreen) || editing { model.tuckedAway = false }
                }
                let panel = instance.panel
                // A change of page that was in flight lands first.
                if let pending = instance.settling {
                    instance.settling = nil
                    panel.setFrame(pending.frame, display: true)
                    model.contentInset = pending.inset
                }
                var turningPage = false
                if !instance.hosted {
                    instance.hosted = true
                    update(inset)
                    let host = FluenceDockHost(rootView: FluenceDockView(model: model))
                    // The window is sized here, never by its content, and has no safe area.
                    host.sizingOptions = []
                    host.safeAreaRegions = []
                    host.onScroll = { [weak self, weak model] event in
                        guard let self, let model else { return false }
                        return self.scrolled(event, in: model)
                    }
                    host.onPointer = { [weak model, weak host] point in
                        guard let model, let host, model.profile.features.magnify else { return }
                        let metrics = model.metrics
                        let edge = model.profile.edge
                        // The swell answers only to the pointer on the bar itself (and a little beyond it, more once
                        // it is swollen, so the raised part of an icon still holds it), never the clear space around.
                        var inside = false
                        if let point {
                            let slack: CGFloat = model.pointerAlong == nil ? 4 : 22
                            switch edge {
                            case .bottom:
                                let bottom = host.bounds.height - metrics.margin
                                inside = point.y >= bottom - metrics.thickness - slack && point.y <= bottom + slack
                            case .left:
                                inside = point.x >= metrics.margin - slack && point.x <= metrics.margin + metrics.thickness + slack
                            case .right:
                                let right = host.bounds.width - metrics.margin
                                inside = point.x >= right - metrics.thickness - slack && point.x <= right + slack
                            }
                        }
                        model.pointerMoved(along: inside ? point.map { metrics.vertical ? $0.y : $0.x } : nil)
                    }
                    panel.contentView = host
                } else if model.page != profile.page, model.pageCount > 1 || profile.pages.count > 1 {
                    turningPage = true
                    // The window grows to hold both pages, the glass eases from one width to the other inside it, and
                    // the window then shrinks to fit the new page.
                    let old = panel.frame
                    let union = old.union(frame)
                    let vertical = profile.edge.isVertical
                    func offset(of rect: NSRect, _ lead: CGFloat) -> CGFloat {
                        vertical ? union.maxY - rect.maxY + lead : rect.minX - union.minX + lead
                    }
                    let token = UUID()
                    instance.settling = (frame, inset, token)
                    panel.setFrame(union, display: true)
                    model.contentInset = offset(of: old, model.contentInset)
                    withAnimation(FluenceMotion.resize) { update(offset(of: frame, inset)) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak instance] in
                        guard let instance, let settling = instance.settling, settling.token == token else { return }
                        instance.settling = nil
                        instance.panel.setFrame(settling.frame, display: true)
                        instance.model.contentInset = settling.inset
                    }
                } else if model.tiles.map(\.id) != tiles.map(\.id) {
                    withAnimation(FluenceMotion.resize) { update(inset) }
                } else {
                    update(inset)
                }
                instance.screenFrame = screen.frame
                instance.visibleFrame = visible
                if profile.features.adaptContrast, profile.glass == .clear {
                    DockContrast.shared.resolve(displayID: display.id, screen: screen, dockFrame: frame) { [weak model] scheme in
                        if model?.contentScheme != scheme { model?.contentScheme = scheme }
                    }
                } else if model.contentScheme != nil {
                    model.contentScheme = nil
                }
                if !turningPage, panel.frame != frame { panel.setFrame(frame, display: true) }
                panel.ignoresMouseEvents = model.tuckedAway
                panel.orderFrontRegardless()
            }

            for (key, instance) in instances where !live.contains(key) {
                instance.panel.orderOut(nil)
                instances[key] = nil
            }
            if reservations().isEmpty { DockSpaceKeeper.shared.stop() } else { DockSpaceKeeper.shared.start() }
            apps.wantsBadges = anyBadges
            // The notch's now-playing and notification services are held open for the tiles that read them.
            let widgetRefs = Set(instances.values.flatMap { $0.model.profile.allItems.filter { $0.kind == .widget }.map(\.ref) })
            NowPlayingService.shared.setDockLease(widgetRefs.contains("nowplaying"))
            NotificationHub.shared.setDockLease(widgetRefs.contains("notifications"))
            DockAppIntel.shared.wantsSpaces = DockSpaces.privateEnabled && instances.values.contains { $0.model.profile.features.spaceIndicators }
            if anyAutoHide { startMouseTracking() } else { stopMouseTracking() }
            positionTray()
        }
    }

    private func transientID(_ key: String) -> UUID {
        if let id = transientIDs[key] { return id }
        let id = UUID()
        transientIDs[key] = id
        return id
    }

    // MARK: Room for the dock

    /// The part of a screen the dock and windows can use. While this dock has the macOS Dock hidden, the system's
    /// own figure can go on leaving room for it for a long time, so the screen is measured here instead: all of
    /// it below the menu bar.
    func usableFrame(of screen: NSScreen) -> NSRect {
        guard managesAppleDock, AppleDockHider.isHidden() else { return screen.visibleFrame }
        let frame = screen.frame
        return NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: screen.visibleFrame.maxY - frame.minY)
    }

    /// The strip of a screen a dock occupies and windows should stay out of.
    struct Reservation {
        let screen: NSRect
        /// The screen less the menu bar (and the macOS Dock, if that is showing).
        let visible: NSRect
        let edge: DockProfile.Edge
        let depth: CGFloat
    }

    /// One entry per dock that asks windows to keep clear. A dock that hides itself asks for nothing.
    func reservations() -> [Reservation] {
        guard isEnabled else { return [] }
        return instances.values.compactMap { instance in
            let profile = instance.model.profile
            guard profile.features.keepWindowsClear, !instance.autoHides else { return nil }
            let metrics = instance.model.metrics
            return Reservation(screen: instance.screenFrame, visible: instance.visibleFrame, edge: profile.edge, depth: metrics.margin + metrics.thickness + 6)
        }
    }

    func reservation(for screen: NSScreen) -> Reservation? {
        reservations().first { $0.screen == screen.frame }
    }

    // MARK: Auto-hide

    private func startMouseTracking() {
        trackingWanted = true
        updateEdgeTracking()
    }

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { event in handler(event); return event }) {
            mouseMonitors.append(local)
        }
    }

    private func removeMouseMonitors() {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
    }

    /// Mouse moves anywhere on the Mac are only watched while an auto-hiding dock is showing (or a popup is open).
    /// While every one of them is tucked away, a thin tracking window along its screen edge wakes the app instead.
    private func updateEdgeTracking() {
        guard trackingWanted else { return }
        let hiding = instances.filter { $0.value.autoHides }
        let needsMoves = !usesEdgeTrigger || openWidgetID != nil
            || hiding.values.contains { !$0.model.tuckedAway || $0.model.editing }
        if needsMoves {
            installMouseMonitors()
            edgeTriggers.values.forEach { $0.hide() }
        } else {
            removeMouseMonitors()
            for key in edgeTriggers.keys where hiding[key] == nil { edgeTriggers[key]?.hide() }
            for (key, instance) in hiding {
                let screen = instance.screenFrame
                let frame = instance.panel.frame
                let rect: NSRect
                switch instance.model.profile.edge {
                case .bottom: rect = NSRect(x: max(frame.minX - 40, screen.minX), y: screen.minY, width: min(frame.width + 80, screen.width), height: 3)
                case .left: rect = NSRect(x: screen.minX, y: max(frame.minY - 40, screen.minY), width: 3, height: min(frame.height + 80, screen.height))
                case .right: rect = NSRect(x: screen.maxX - 3, y: max(frame.minY - 40, screen.minY), width: 3, height: min(frame.height + 80, screen.height))
                }
                let trigger = edgeTriggers[key] ?? EdgeTrigger(onEnter: { [weak self] in self?.edgeEntered() })
                edgeTriggers[key] = trigger
                trigger.show(over: rect, level: instance.panel.level)
            }
        }
        updateHideTimer()
    }

    private func edgeEntered() {
        edgeTriggers.values.forEach { $0.hide() }
        installMouseMonitors()
        pointerMoved()
        updateEdgeTracking()
    }

    /// The tuck-away delay needs a tick only while an auto-hiding dock is showing; a tucked dock is revealed by the
    /// pointer monitor alone, so nothing wakes while it is out of the way.
    private func updateHideTimer() {
        let needed = !mouseMonitors.isEmpty && instances.values.contains { $0.autoHides && !$0.model.tuckedAway && !$0.model.editing }
        if needed, hideTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            hideTimer = timer
        } else if !needed, hideTimer != nil {
            hideTimer?.invalidate()
            hideTimer = nil
        }
    }

    private func stopMouseTracking() {
        trackingWanted = false
        removeMouseMonitors()
        edgeTriggers.values.forEach { $0.hide() }
        hideTimer?.invalidate()
        hideTimer = nil
    }

    /// Shows a tucked-away dock when the pointer reaches its screen edge, and tucks it away again shortly after
    /// the pointer leaves, unless something is open or being edited.
    private func pointerMoved() {
        guard !DockMenuTracking.active else { return }
        FeatureMeter.shared.time(.fluenceDock) {
            let point = NSEvent.mouseLocation
            for instance in instances.values {
                let model = instance.model
                guard instance.autoHides, !model.editing, !model.keyboardActive else { continue }
                let frame = instance.panel.frame
                let screen = instance.screenFrame
                let atEdge: Bool
                switch model.profile.edge {
                case .bottom: atEdge = point.y <= screen.minY + 2 && point.x >= frame.minX - 40 && point.x <= frame.maxX + 40 && screen.contains(CGPoint(x: point.x, y: screen.minY + 1))
                case .left: atEdge = point.x <= screen.minX + 2 && point.y >= frame.minY - 40 && point.y <= frame.maxY + 40
                case .right: atEdge = point.x >= screen.maxX - 2 && point.y >= frame.minY - 40 && point.y <= frame.maxY + 40
                }
                let metrics = model.metrics
                var body = frame
                // Only the bar itself keeps the dock up, not the clear space beside it.
                switch model.profile.edge {
                case .bottom: body.size.height = metrics.margin + metrics.thickness + 14
                case .left: body.size.width = metrics.margin + metrics.thickness + 14
                case .right: body.origin.x = frame.maxX - (metrics.margin + metrics.thickness + 14); body.size.width = metrics.margin + metrics.thickness + 14
                }
                let inside = body.insetBy(dx: -8, dy: -8).contains(point)
                if model.tuckedAway {
                    if atEdge { setTucked(false, instance) }
                } else if inside || atEdge || openWidgetID != nil {
                    instance.lastInside = Date()
                } else if Date().timeIntervalSince(instance.lastInside) > 0.6 {
                    setTucked(true, instance)
                }
            }
            updateHideTimer()
        }
    }

    /// Like the macOS Dock, this one leaves the screen while a full-screen window is in front on it, and comes back
    /// when the pointer reaches its edge. macOS shows panels like this one in full-screen Spaces whatever they ask
    /// for, so the front window is asked directly.
    private func checkFullScreen(force: Bool = false) {
        FeatureMeter.shared.time(.fluenceDock) {
            guard isEnabled, !instances.isEmpty, !DockMenuTracking.active else { return }
            fullScreenTick &+= 1
            // A panel that is never the active window isn't always told the pointer has left a tile, which would
            // leave that tile's label and magnification on. The pointer's place settles it.
            let pointer = NSEvent.mouseLocation
            for instance in instances.values where instance.model.hovered != nil && !instance.panel.frame.contains(pointer) {
                instance.model.hovered = nil
            }
            // Asking another app about its window is an IPC round trip, so it happens about every 1.6 s, and at
            // once when the front app or the Space changes. The pointer check above is free and runs every tick.
                        var fullScreenAt: CGPoint?
            if AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication {
                let app = AXUIElementCreateApplication(front.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.3)
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
                   CFGetTypeID(value) == AXUIElementGetTypeID() {
                    let window = value as! AXUIElement
                    var flag: CFTypeRef?, place: CFTypeRef?, extent: CFTypeRef?
                    AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &flag)
                    AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &place)
                    AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &extent)
                    if (flag as? Bool) == true, let place, let extent,
                       CFGetTypeID(place) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID() {
                        var position = CGPoint.zero, size = CGSize.zero
                        AXValueGetValue(place as! AXValue, .cgPoint, &position)
                        AXValueGetValue(extent as! AXValue, .cgSize, &size)
                        // Accessibility measures from the top left of the primary screen; AppKit from its bottom left.
                        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                        fullScreenAt = CGPoint(x: position.x + size.width / 2, y: primaryHeight - (position.y + size.height / 2))
                    }
                }
            }
            var changed = false
            for instance in instances.values {
                let now = fullScreenAt.map { instance.screenFrame.contains($0) } ?? false
                guard now != instance.fullScreen else { continue }
                instance.fullScreen = now
                changed = true
                if now {
                    closePopover(relayout: false)
                    setTucked(true, instance)
                } else if !instance.model.profile.features.autoHide {
                    setTucked(false, instance)
                }
            }
            if changed {
                if instances.values.contains(where: \.autoHides) { startMouseTracking() } else { stopMouseTracking() }
                DockSpaceKeeper.shared.sweep()
            }
        }
    }

    func setTucked(_ tucked: Bool, _ instance: Instance) {
        guard instance.model.tuckedAway != tucked else { return }
        instance.lastInside = Date()
        withAnimation(FluenceMotion.resize) { instance.model.tuckedAway = tucked }
        instance.panel.ignoresMouseEvents = tucked
        updateHideTimer()
        updateEdgeTracking()
    }

    // MARK: Editing

    var isEditing: Bool { editingProfile != nil }

    /// Starts or ends editing a profile on the dock itself.
    func setEditing(_ profile: UUID?) {
        guard editingProfile != profile else { return }
        closePopover(relayout: false)
        DockWindowPreviews.shared.close()
        // Pages left empty while editing are dropped as it ends.
        if profile == nil, let editing = editingProfile { store.pruneEmptyPages(editing) }
        editingProfile = profile
        if profile == nil {
            tray?.orderOut(nil)
            tray = nil
        }
        layout()
    }

    private func positionTray() {
        guard let editing = editingProfile, let profile = store.profile(editing),
              let instance = instances.values.first(where: { $0.model.profile.id == editing }) else {
            tray?.orderOut(nil)
            tray = nil
            return
        }
        let panel = tray ?? DockEditTrayPanel()
        if tray == nil {
            let host = NSHostingView(rootView: DockEditTray(profileID: profile.id))
            host.sizingOptions = []
            host.safeAreaRegions = []
            panel.contentView = host
            tray = panel
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak host] in
                if let host { DockBarController.hideScrollers(in: host) }
            }
        }
        let size = CGSize(width: 560, height: 172)
        let dock = instance.panel.frame
        let screen = instance.screenFrame
        let metrics = instance.model.metrics
        var origin: CGPoint
        switch profile.edge {
        case .bottom: origin = CGPoint(x: screen.midX - size.width / 2, y: dock.minY + metrics.margin + metrics.thickness + 34)
        case .left: origin = CGPoint(x: dock.minX + metrics.margin + metrics.thickness + 34, y: screen.midY - size.height / 2)
        case .right: origin = CGPoint(x: dock.maxX - metrics.margin - metrics.thickness - 34 - size.width, y: screen.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.orderFrontRegardless()
    }

    // MARK: Popups

    func toggle(_ widget: DockWidget, in model: FluenceDockModel) {
        if openWidgetID == widget.id {
            closePopover()
            return
        }
        closePopover(relayout: false)
        DockWindowPreviews.shared.close()
        guard let instance = instances.values.first(where: { $0.model === model }),
              let tile = model.tiles.first(where: { $0.widget?.id == widget.id }),
              let center = model.metrics.centers(model.tiles)[tile.id] else { return }
        openWidgetID = widget.id
        model.openWidgetID = widget.id

        let metrics = model.metrics
        let dock = instance.panel.frame
        let screen = NSScreen.screens.first { $0.frame == instance.screenFrame } ?? NSScreen.main
        let visible = screen.map(usableFrame) ?? dock
        let wanted = widget.fittedSize.map { fitted in
            CGSize(width: min(fitted().width, widget.detailSize.width), height: min(fitted().height, widget.detailSize.height))
        } ?? widget.detailSize
        let reach = metrics.margin + metrics.thickness + 10
        // Where the popup may sit: the usable part of the screen (clear of the menu bar and the macOS Dock), less the
        // strip this dock fills, so it opens beside the bar and never under it or off the screen.
        var area = visible
        switch model.profile.edge {
        case .bottom:
            let floor = max(visible.minY, dock.minY + reach)
            area.size.height = max(0, visible.maxY - floor)
            area.origin.y = floor
        case .left:
            let floor = max(visible.minX, dock.minX + reach)
            area.size.width = max(0, visible.maxX - floor)
            area.origin.x = floor
        case .right:
            area.size.width = max(0, min(visible.maxX, dock.maxX - reach) - visible.minX)
        }
        let margin: CGFloat = 8
        let fitted = CGSize(width: min(wanted.width, max(0, visible.width - margin * 2)),
                            height: min(wanted.height, max(0, area.height - (model.profile.edge == .bottom ? margin : margin * 2))))
        var rect: NSRect
        switch model.profile.edge {
        case .bottom:
            let x = dock.minX + model.contentInset + center - fitted.width / 2
            rect = NSRect(x: x, y: area.minY, width: fitted.width, height: fitted.height)
        case .left:
            let y = dock.maxY - model.contentInset - center - fitted.height / 2
            rect = NSRect(x: area.minX, y: y, width: fitted.width, height: fitted.height)
        case .right:
            let y = dock.maxY - model.contentInset - center - fitted.height / 2
            rect = NSRect(x: area.maxX - fitted.width, y: y, width: fitted.width, height: fitted.height)
        }
        rect.origin.x = min(max(rect.origin.x, visible.minX + margin), max(visible.minX + margin, visible.maxX - rect.width - margin))
        if model.profile.edge == .bottom {
            rect.origin.y = min(max(rect.origin.y, area.minY), max(area.minY, area.maxY - rect.height - margin))
        } else {
            rect.origin.y = min(max(rect.origin.y, area.minY + margin), max(area.minY + margin, area.maxY - rect.height - margin))
        }

        let panel = DockPopoverPanel(size: rect.size)
        panel.staysOpen = widget.staysOpen
        panel.hasShadow = !widget.bare || widget.popupShadow
        // Bare popups animate themselves (they spring out of the tile), so the system's own fade is off.
        if widget.bare { panel.animationBehavior = .none }
        // Where along the popup's edge the tile is, so a bubble's caret can point at it.
        let anchorOffset: CGFloat
        switch model.profile.edge {
        case .bottom: anchorOffset = dock.minX + model.contentInset + center - rect.minX
        case .left, .right: anchorOffset = rect.maxY - (dock.maxY - model.contentInset - center)
        }
        panel.onClose = { [weak self] in self?.popoverClosed(widget.id) }
        let content = widget.detail()
            .environment(\.dismissDockPopover, { [weak self] in self?.closePopover() })
            .environment(\.dockEdge, model.profile.edge)
            .environment(\.dockAnchorOffset, anchorOffset)
        let shell: AnyView
        if let container = AppDelegate.shared?.dataContainer {
            shell = AnyView(DockPopoverShell(content: AnyView(content.modelContainer(container)), bare: widget.bare))
        } else {
            shell = AnyView(DockPopoverShell(content: AnyView(content), bare: widget.bare))
        }
        let host = NSHostingView(rootView: shell)
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(rect, display: true)
        panel.makeKeyAndOrderFront(nil)
        popover = panel
        for delay in [0.05, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak panel] in
                guard let root = panel?.contentView else { return }
                DockBarController.hideScrollers(in: root)
            }
        }
    }

    /// Opens or closes a widget's popup on its own request.
    func setPopup(_ open: Bool, for widgetID: String) {
        if !open {
            if openWidgetID == widgetID { closePopover() }
            return
        }
        guard openWidgetID != widgetID, !isEditing else { return }
        for instance in instances.values {
            if let widget = instance.model.tiles.first(where: { $0.widget?.id == widgetID })?.widget {
                if instance.model.tuckedAway { setTucked(false, instance) }
                toggle(widget, in: instance.model)
                return
            }
        }
    }

    func isPopupOpen(_ widgetID: String) -> Bool { openWidgetID == widgetID }

    func closePopover(relayout: Bool = true) {
        popover?.onClose = nil
        popover?.orderOut(nil)
        popover = nil
        openWidgetID = nil
        instances.values.forEach { $0.model.openWidgetID = nil; $0.lastInside = Date() }
    }

    private func popoverClosed(_ id: String) {
        guard openWidgetID == id else { return }
        popover = nil
        openWidgetID = nil
        instances.values.forEach { $0.model.openWidgetID = nil; $0.lastInside = Date() }
    }

    // MARK: Window previews

    /// A running app's tile gained or lost the pointer.
    func appHover(_ tile: DockTile, in model: FluenceDockModel, hovering: Bool) {
        FeatureMeter.shared.time(.fluenceDock) {
            let previews = DockWindowPreviews.shared
            let running = apps.isRunning(tile.item.ref)
            // What the right-click menu will list is read as the pointer arrives, so it is ready when asked for.
            guard !DockMenuTracking.active else { return }
            if hovering, running, !model.editing {
                DockAppIntel.shared.refreshWindows()
                DockAppIntel.shared.refreshMenus(for: tile.item.ref)
            }
            guard hovering, model.drag == nil, model.profile.features.windowPreviews, !model.editing, openWidgetID == nil, !model.tuckedAway,
                  !model.keyboardActive, running,
                  let instance = instances.values.first(where: { $0.model === model }),
                  let rect = tileScreenRect(tile, in: model) else {
                previews.pointerLeft(tile)
                return
            }
            previews.pointerEntered(tile, in: model, rect: rect, screen: instance.visibleFrame)
        }
    }

    /// A tile's place on the screen.
    func tileScreenRect(_ tile: DockTile, in model: FluenceDockModel) -> NSRect? {
        guard let instance = instances.values.first(where: { $0.model === model }),
              let center = model.metrics.centers(model.tiles)[tile.id] else { return nil }
        let metrics = model.metrics
        let dock = instance.panel.frame
        let length = metrics.length(tile)
        switch model.profile.edge {
        case .bottom:
            return NSRect(x: dock.minX + model.contentInset + center - length / 2, y: dock.minY + metrics.margin, width: length, height: metrics.thickness)
        case .left:
            return NSRect(x: dock.minX + metrics.margin, y: dock.maxY - model.contentInset - center - length / 2, width: metrics.thickness, height: length)
        case .right:
            return NSRect(x: dock.maxX - metrics.margin - metrics.thickness, y: dock.maxY - model.contentInset - center - length / 2, width: metrics.thickness, height: length)
        }
    }

    /// The screen a dock is on.
    func screen(for model: FluenceDockModel) -> NSScreen? {
        guard let instance = instances.values.first(where: { $0.model === model }) else { return nil }
        return NSScreen.screens.first { $0.frame == instance.screenFrame }
    }

    /// Where a small floating message (an undo toast) goes: beside the dock under the pointer, or the first dock.
    func toastFrame(size: CGSize) -> NSRect {
        let pointer = NSEvent.mouseLocation
        let instance = instances.values.first { $0.screenFrame.contains(pointer) } ?? instances.values.first
        guard let instance else {
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            return NSRect(x: visible.midX - size.width / 2, y: visible.minY + 90, width: size.width, height: size.height)
        }
        let dock = instance.panel.frame
        let screen = instance.visibleFrame
        let metrics = instance.model.metrics
        var origin: CGPoint
        switch instance.model.profile.edge {
        case .bottom: origin = CGPoint(x: pointer.x - size.width / 2, y: dock.minY + metrics.margin + metrics.thickness + 14)
        case .left: origin = CGPoint(x: dock.minX + metrics.margin + metrics.thickness + 14, y: pointer.y - size.height / 2)
        case .right: origin = CGPoint(x: dock.maxX - metrics.margin - metrics.thickness - 14 - size.width, y: pointer.y - size.height / 2)
        }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
        return NSRect(origin: origin, size: size)
    }

    // MARK: Changes made from the dock

    func remove(_ item: DockItem, from profile: UUID) {
        store.update(profile) { $0.items.removeAll { $0.id == item.id } }
    }

    func setWide(_ wide: Bool, item: DockItem, in profile: UUID) {
        store.update(profile) { profile in
            if let index = profile.items.firstIndex(where: { $0.id == item.id }) { profile.items[index].wide = wide }
        }
    }

    /// Keeps a running app in the dock, after the last pinned app.
    func pin(_ item: DockItem, in profile: UUID) {
        store.update(profile) { profile in
            guard !profile.items.contains(where: { $0.kind == .app && $0.ref == item.ref }) else { return }
            let place = (profile.items.lastIndex { $0.kind == .app }).map { $0 + 1 } ?? profile.items.count
            profile.items.insert(.app(bundleID: item.ref, path: item.path), at: place)
        }
    }

    /// Moves one tile to where another is, as tiles are dragged over each other while editing.
    func move(_ id: UUID, onto target: UUID, in profile: UUID) {
        guard id != target else { return }
        withAnimation(FluenceMotion.swap) {
            store.update(profile) { profile in
                guard let from = profile.items.firstIndex(where: { $0.id == id }),
                      let to = profile.items.firstIndex(where: { $0.id == target }) else { return }
                let item = profile.items.remove(at: from)
                profile.items.insert(item, at: to)
            }
        }
    }

    func openSettings() {
        SettingsNavigator.shared.request = SettingsPane.fluenceDock.id
        AppDelegate.shared?.openSettings()
    }
}

// MARK: - Windows

/// The dock's own window: borderless, never key, and at the level of the macOS Dock.
final class FluenceDockPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        // Transient, not stationary: macOS always brings its own Dock back in Mission Control and App Exposé, so
        // this dock steps out of those views rather than sit on top of it. And not a full-screen auxiliary: like
        // the macOS Dock, it stays out of full-screen Spaces.
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        setAccessibilityLabel("Fluence Dock")
    }

    /// Only while keyboard control is on: the dock never takes the keyboard otherwise.
    var allowsKey = false
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

/// The panel of things to add that floats beside the dock while it is being edited.
final class DockEditTrayPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        setAccessibilityLabel("Edit Dock")
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { FluenceDockController.shared.setEditing(nil) } }
}
