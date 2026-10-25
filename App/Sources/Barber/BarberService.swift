import AppKit
import Observation

/// Barber: tidies the menu bar. A chevron and two invisible dividers sit in the bar; icons Command-dragged to the
/// left of the chevron are pushed out of sight until it is clicked.
///
/// How the hiding works on macOS 27: the bar is one window, so icons can't be moved one by one. Instead an
/// invisible status item is stretched wide. macOS then drops every icon to its left from the bar, and shrinking
/// the item brings them back. macOS ignores an item wider than about half the screen, so the width is kept to 40%
/// of the narrowest display. Hiding only ever lives in this process: if Fluence quits or crashes, its items
/// vanish with it and every icon is back.
@MainActor
@Observable
final class BarberService: NSObject {
    static let shared = BarberService()

    enum ChevronStyle: String, CaseIterable, Identifiable {
        case chevron, triangle, circle, ellipsis, eyeSlash
        var id: String { rawValue }
        var title: String {
            switch self {
            case .chevron: "Chevron"
            case .triangle: "Triangle"
            case .circle: "Circle"
            case .ellipsis: "Ellipsis"
            case .eyeSlash: "Eye"
            }
        }
        /// The picker's preview symbol.
        var previewSymbol: String { symbol(hidden: true) }
        /// Points at the hidden icons while they are hidden, away from them while shown.
        func symbol(hidden: Bool) -> String {
            switch self {
            case .chevron: hidden ? "chevron.left" : "chevron.right"
            case .triangle: hidden ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill"
            case .circle: hidden ? "circle.fill" : "circle"
            case .ellipsis: "ellipsis"
            case .eyeSlash: hidden ? "eye.slash" : "eye"
            }
        }
    }

    // MARK: Settings

    var enabled: Bool { didSet { defaults.set(enabled, forKey: "barberEnabled"); apply() } }
    var autoHide: Bool { didSet { defaults.set(autoHide, forKey: "barberAutoHide"); rescheduleAutoHide() } }
    var hideAfter: Double { didSet { defaults.set(hideAfter, forKey: "barberHideAfter"); rescheduleAutoHide() } }
    var showOnLargeDisplays: Bool { didSet { defaults.set(showOnLargeDisplays, forKey: "barberLargeDisplays"); apply() } }
    var largeDisplayWidth: Double { didSet { defaults.set(largeDisplayWidth, forKey: "barberLargeWidth"); apply() } }
    var checkInterval: Double { didSet { defaults.set(checkInterval, forKey: "barberCheckInterval"); startTimer() } }
    /// Seconds the pointer must rest on the menu bar to reveal the icons; 0 means off.
    var hoverDelay: Double { didSet { defaults.set(hoverDelay, forKey: "barberHoverDelay"); syncMonitors() } }
    var chevronStyle: ChevronStyle { didSet { defaults.set(chevronStyle.rawValue, forKey: "barberChevronStyle"); refreshChevron() } }
    var hideChevronWhenEmpty: Bool { didSet { defaults.set(hideChevronWhenEmpty, forKey: "barberHideChevronEmpty"); apply() } }
    /// Icon spacing in points; `defaultSpacing` (the top of the slider) means "leave macOS's own choice".
    /// When off, Barber never takes the pointer: icons are moved by hand with Command-drag.
    var movesIcons: Bool { didSet { defaults.set(movesIcons, forKey: "barberMovesIcons") } }
    var spacing: Double { didSet { defaults.set(spacing, forKey: "barberSpacing") } }

    static let defaultSpacing: Double = 16
    static let spacingRange: ClosedRange<Double> = 0...16

    // MARK: State

    /// True while the icons left of the chevron are hidden.
    private(set) var isCollapsed = true
    private(set) var inventory: [BarberItem] = []
    private(set) var zones: [String: BarberZone] = [:]
    private(set) var inventoryDate: Date?
    private(set) var isScanning = false
    private(set) var accessibilityTrusted = AXIsProcessTrusted()
    /// A note for the settings page when something could not be done (nil when all is well).
    private(set) var notice: String?
    private(set) var spacingNote: String?
    private(set) var isApplyingSpacing = false

    var hiddenCount: Int { zones.values.filter { $0 != .shown }.count }
    var alwaysHiddenItems: [BarberItem] { inventory.filter { zones[$0.id] == .alwaysHidden } }
    func items(in zone: BarberZone) -> [BarberItem] { inventory.filter { zones[$0.id] == zone } }

    // MARK: Internals

    @ObservationIgnored private let defaults = UserDefaults.standard
    /// The two primary items are interchangeable: whichever sits right of the other is the chevron, the left one
    /// is stretched to hide icons. Which is which is read from their places, so no order can strand the chevron.
    @ObservationIgnored private var chevronItem: NSStatusItem?
    @ObservationIgnored private var swapped = UserDefaults.standard.bool(forKey: "barberSwapped")
    @ObservationIgnored private var generation = UserDefaults.standard.integer(forKey: "barberGeneration")
    /// Everything is showing until the next toggle, whatever the always-hidden divider says.
    @ObservationIgnored private var showingAll = false
    @ObservationIgnored private var repairing = false
    private var glyphItem: NSStatusItem? { swapped ? dividerItem : chevronItem }
    private var spanItem: NSStatusItem? { swapped ? chevronItem : dividerItem }
    @ObservationIgnored private var dividerItem: NSStatusItem?
    @ObservationIgnored private var alwaysItem: NSStatusItem?
    @ObservationIgnored private var holds = 0
    @ObservationIgnored private var peeking = false
    @ObservationIgnored private var revealedAt = Date()
    @ObservationIgnored private var revealedByHover = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var commandDown = false
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var creatingAlways = false

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private static let narrow: CGFloat = 1

    private override init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: "barberEnabled")
        autoHide = d.object(forKey: "barberAutoHide") as? Bool ?? true
        hideAfter = d.object(forKey: "barberHideAfter") as? Double ?? 10
        showOnLargeDisplays = d.object(forKey: "barberLargeDisplays") as? Bool ?? true
        largeDisplayWidth = d.object(forKey: "barberLargeWidth") as? Double ?? 1800
        checkInterval = d.object(forKey: "barberCheckInterval") as? Double ?? 1
        hoverDelay = d.object(forKey: "barberHoverDelay") as? Double ?? 0
        chevronStyle = ChevronStyle(rawValue: d.string(forKey: "barberChevronStyle") ?? "") ?? .chevron
        hideChevronWhenEmpty = d.bool(forKey: "barberHideChevronEmpty")
        movesIcons = d.object(forKey: "barberMovesIcons") as? Bool ?? true
        spacing = d.object(forKey: "barberSpacing") as? Double ?? Self.defaultSpacing
        super.init()
        if let saved = d.dictionary(forKey: "barberZones") as? [String: String] {
            zones = saved.compactMapValues(BarberZone.init(rawValue:))
        }
    }

    // MARK: Lifecycle

    /// Called once at launch.
    func launch() {
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BarberService.shared.apply() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BarberService.shared.shutdown() }
        })
        apply()
        if enabled { Task { await refreshInventory() } }
        if let index = CommandLine.arguments.firstIndex(of: "--barber-script"), CommandLine.arguments.indices.contains(index + 1) {
            let steps = CommandLine.arguments[index + 1]
            Task { await runScript(steps) }
        }
    }

    /// Test runs: `--barber-script "wait:3;inventory;move:<id>:<zone>;collapse;reveal;press:<id>"` drives Barber and logs the result.
    private func runScript(_ script: String) async {
        for step in script.split(separator: ";") {
            let parts = step.split(separator: ":", maxSplits: 2).map(String.init)
            switch parts[0] {
            case "wait": try? await Task.sleep(for: .seconds(Double(parts[1]) ?? 1))
            case "inventory":
                await refreshInventory()
                for item in inventory { NSLog("barber: %@ [%@] x=%.0f zone=%@", item.id, item.name, item.frame.minX, zones[item.id]?.rawValue ?? "?") }
            case "move":
                if let item = inventory.first(where: { $0.id == parts[1] }), let zone = BarberZone(rawValue: parts[2]) {
                    await move(item, to: zone)
                    NSLog("barber: moved %@ to %@ -> now %@, notice %@", item.id, zone.rawValue, zones[item.id]?.rawValue ?? "?", notice ?? "none")
                } else { NSLog("barber: move: unknown item or zone %@", step as CVarArg) }
            case "menuopen": NSLog("barber: menu open = %d, collapsed = %d", BarberScanner.menuIsOpen() ? 1 : 0, isCollapsed ? 1 : 0)
            case "showall": showAllNow(); NSLog("barber: showing all")
            case "collapse": collapse(); NSLog("barber: collapsed")
            case "reveal": reveal(); NSLog("barber: revealed")
            case "press":
                if let item = inventory.first(where: { $0.id == parts[1] }) { await open(item); NSLog("barber: pressed %@", item.id) }
            default: NSLog("barber: unknown step %@", step as CVarArg)
            }
        }
    }

    /// Puts every icon back. The items disappear with the process, so nothing is left pushing anything out of the
    /// bar. They are not removed here on purpose: removing a status item makes macOS forget where it sat, and the
    /// next launch would put the chevron and divider back at the far left of the bar.
    func shutdown() {
        timer?.invalidate()
        spanItem?.length = Self.narrow
        alwaysItem?.length = Self.narrow
    }

    // MARK: Showing and hiding

    func toggle() {
        guard enabled else { openSettings(); return }
        if isCollapsed && !showingAll { reveal() } else { collapse() }
    }

    /// Brings every icon back, always-hidden ones included, and keeps them there until the next toggle.
    func showAllNow() {
        guard enabled else { return }
        showingAll = true
        isCollapsed = false
        revealedAt = Date()
        apply()
    }

    /// Starts Barber over: new items with no saved places, no remembered zones, everything showing. Icons that
    /// were hidden to the left of the old chevron are shown again.
    func resetBarber() {
        removeItems()
        generation += 1
        defaults.set(generation, forKey: "barberGeneration")
        swapped = false
        defaults.set(false, forKey: "barberSwapped")
        zones = [:]; inventory = []; inventoryDate = nil
        defaults.removeObject(forKey: "barberZones")
        showingAll = true
        isCollapsed = false
        notice = nil
        apply()
        Task { await refreshInventory() }
    }

    func reveal(byHover: Bool = false) {
        guard enabled, isCollapsed else { return }
        showingAll = false
        isCollapsed = false
        revealedAt = Date()
        revealedByHover = byHover
        apply()
        // The first reveal also learns which icons are where.
        if inventoryDate == nil { Task { await refreshInventory(arranged: false) } }
    }

    func collapse() {
        guard enabled, !isCollapsed || showingAll else { return }
        showingAll = false
        isCollapsed = true
        revealedByHover = false
        apply()
    }

    /// Settings holds the icons open while its page is on screen, so it can list them accurately.
    func holdOpen() {
        holds += 1
        apply()
        Task { await refreshInventory() }
    }

    func releaseHold() {
        holds = max(0, holds - 1)
        apply()
    }

    /// True while Barber is paused: the display that carries the menu bar (every display, when each has its own bar)
    /// is at least as wide as the chosen size, so every icon is shown.
    private var largeDisplayActive: Bool {
        guard showOnLargeDisplays else { return false }
        let carrying = NSScreen.screensHaveSeparateSpaces ? NSScreen.screens : Array(NSScreen.screens.prefix(1))
        return carrying.contains { $0.frame.width >= largeDisplayWidth }
    }

    /// For the settings page: Barber is paused on the current display.
    var isPausedForLargeDisplay: Bool { enabled && largeDisplayActive }

    /// How wide the hiding divider is: 40% of the narrowest display, within 200 to 700 pt. macOS ignores a divider
    /// wider than about half the screen. On a very wide bar one divider can't cover the free space, which is why
    /// Barber stands down on large displays instead (see `largeDisplayActive`).
    private var dividerWidth: CGFloat {
        let narrowest = NSScreen.screens.map(\.frame.width).min() ?? 1440
        return min(max(narrowest * 0.4, 200), 700)
    }

    private var effectivelyCollapsed: Bool { isCollapsed && holds == 0 && !peeking && !busy && !largeDisplayActive }

    /// Brings the status items in line with the settings and the current state.
    func apply() {
        accessibilityTrusted = AXIsProcessTrusted()
        guard enabled else {
            removeItems()
            timer?.invalidate(); timer = nil
            syncMonitors()
            return
        }
        ensureItems()
        configureRoles()
        let collapsed = effectivelyCollapsed
        spanItem?.length = repairing ? 26 : (collapsed ? dividerWidth : Self.narrow)
        alwaysItem?.length = (alwaysItem != nil && !collapsed && !busy && !peeking && holds == 0 && !showingAll) ? dividerWidth : Self.narrow
        refreshChevron()
        startTimer()
        syncMonitors()
        rescheduleAutoHide()
    }

    private func ensureItems() {
        if chevronItem == nil {
            // Created first, so it sits rightmost; the dividers then land to its left.
            let suffix = generation == 0 ? "" : "\(generation)"
            let chevron = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            chevron.autosaveName = "BarberChevron" + suffix
            chevron.behavior = []
            chevron.button?.setAccessibilityIdentifier(BarberScanner.chevronIdentifier)
            chevronItem = chevron
            let divider = NSStatusBar.system.statusItem(withLength: Self.narrow)
            divider.autosaveName = "BarberDivider" + suffix
            divider.behavior = []
            divider.button?.setAccessibilityIdentifier(BarberScanner.dividerIdentifier)
            dividerItem = divider
        }
        let wantsAlways = zones.values.contains(.alwaysHidden) || creatingAlways
        if wantsAlways, alwaysItem == nil {
            let always = NSStatusBar.system.statusItem(withLength: Self.narrow)
            always.autosaveName = "BarberAlwaysHidden"
            always.behavior = []
            always.button?.setAccessibilityIdentifier(BarberScanner.alwaysIdentifier)
            always.button?.setAccessibilityLabel("Barber always-hidden divider")
            alwaysItem = always
        } else if !wantsAlways, let always = alwaysItem, !busy {
            NSStatusBar.system.removeStatusItem(always)
            alwaysItem = nil
        }
    }

    private func removeItems() {
        for item in [chevronItem, dividerItem, alwaysItem].compactMap({ $0 }) { NSStatusBar.system.removeStatusItem(item) }
        chevronItem = nil; dividerItem = nil; alwaysItem = nil
    }

    /// Gives the clickable chevron behaviour to whichever primary item is currently the right one.
    private func configureRoles() {
        for (item, isGlyph) in [(chevronItem, !swapped), (dividerItem, swapped)] {
            guard let button = item?.button else { continue }
            if isGlyph {
                button.target = self
                button.action = #selector(chevronClicked(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityLabel("Barber: show or hide menu bar icons")
            } else {
                button.target = nil
                button.action = nil
                button.image = nil
                button.toolTip = nil
                button.setAccessibilityLabel("Barber divider")
            }
        }
    }

    /// Draws the chevron. It is never taken out of the bar (macOS puts a returning item back at a new place); to
    /// hide it, it shrinks to nothing. While Barber is paused on a large display it stays as a dimmed marker.
    private func refreshChevron() {
        guard let glyph = glyphItem, let button = glyph.button else { return }
        let nothingHidden = hiddenCount == 0 && inventoryDate != nil
        let hideIt = hideChevronWhenEmpty && nothingHidden && !commandDown && !largeDisplayActive
        let paused = largeDisplayActive
        let hidden = isCollapsed && !paused
        glyph.length = hideIt ? Self.narrow : NSStatusItem.variableLength
        let image = hideIt ? nil : NSImage(systemSymbolName: chevronStyle.symbol(hidden: hidden), accessibilityDescription: "Barber")
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = paused
        button.toolTip = paused ? "Barber is paused on this large display, so every icon is showing."
            : (hidden ? "Barber: click to show hidden menu bar icons" : "Barber: click to hide menu bar icons")
    }

    /// Reads which primary item is on the right and gives it the chevron's job.
    private func adoptRoles(from snapshot: BarberSnapshot) {
        guard snapshot.chevron != nil, snapshot.divider != nil, snapshot.swapped != swapped else { return }
        swapped = snapshot.swapped
        defaults.set(swapped, forKey: "barberSwapped")
        apply()
    }

    // MARK: Chevron

    @objc private func chevronClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true || largeDisplayActive {
            showMenu(from: sender)
        } else {
            toggle()
        }
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: isCollapsed ? "Show Hidden Icons" : "Hide Icons", action: #selector(menuToggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        let always = alwaysHiddenItems
        if !always.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(title: "Always Hidden", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for item in always { menu.addItem(menuItem(for: item)) }
        }
        menu.addItem(.separator())
        let all = NSMenuItem(title: "Show All Icons Now", action: #selector(menuShowAll), keyEquivalent: "")
        all.target = self
        menu.addItem(all)
        let settings = NSMenuItem(title: "Barber Settings…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    /// The always-hidden icons as a menu, for the Command Palette's "Hidden Icons".
    func showHiddenIconsMenu() {
        let menu = NSMenu()
        let hidden = inventory.filter { zones[$0.id] == .alwaysHidden || zones[$0.id] == .byPosition }
        if hidden.isEmpty {
            let none = NSMenuItem(title: accessibilityTrusted ? "No hidden icons" : "Turn on Accessibility in Barber settings to list hidden icons", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for item in hidden { menu.addItem(menuItem(for: item)) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func menuItem(for item: BarberItem) -> NSMenuItem {
        let entry = NSMenuItem(title: item.name, action: #selector(menuOpen(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = item.id
        if let app = NSRunningApplication(processIdentifier: item.pid), let icon = app.icon {
            let small = icon.copy() as? NSImage ?? icon
            small.size = NSSize(width: 16, height: 16)
            entry.image = small
        }
        return entry
    }

    @objc private func menuToggle() { toggle() }
    @objc private func menuShowAll() { showAllNow() }
    @objc private func menuOpen(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = inventory.first(where: { $0.id == id }) else { return }
        Task { await open(item) }
    }
    @objc private func openSettings() {
        SettingsNavigator.shared.request = "barber"
        (NSApp.delegate as? AppDelegate)?.openSettings()
    }

    /// Shows an always-hidden icon for as long as its menu is open, clicks it, then hides it again.
    func open(_ item: BarberItem) async {
        guard enabled, !peeking else { return }
        peeking = true
        apply()
        try? await Task.sleep(for: .milliseconds(450))
        let fresh = await Task.detached { BarberScanner.scan() }.value
        let target = fresh.items.first { $0.id == item.id } ?? item
        if !BarberScanner.press(target) { notice = "Barber could not open \(item.name)." }
        // Wait for the menu to appear, then for it to close.
        try? await Task.sleep(for: .milliseconds(600))
        var waited = 0.0
        while BarberScanner.menuIsOpen(), waited < 60 { try? await Task.sleep(for: .milliseconds(300)); waited += 0.3 }
        peeking = false
        apply()
    }

    // MARK: Timer, hover, auto-hide

    private func startTimer() {
        timer?.invalidate()
        guard enabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: max(0.5, checkInterval), repeats: true) { _ in
            MainActor.assumeIsolated { BarberService.shared.tick() }
        }
    }

    private func tick() {
        let trusted = AXIsProcessTrusted()
        if trusted != accessibilityTrusted {
            accessibilityTrusted = trusted
            if trusted { Task { await refreshInventory() } }
        }
        if (dividerItem?.length ?? 0) != (effectivelyCollapsed ? dividerWidth : Self.narrow) { apply() }
        guard !isCollapsed, !showingAll, holds == 0, !peeking, !busy else { return }
        if autoHide, !revealedByHover || hoverDelay == 0, Date().timeIntervalSince(revealedAt) >= hideAfter, !BarberScanner.menuIsOpen() {
            collapse()
        }
    }

    private func rescheduleAutoHide() { revealedAt = Date() }

    private func syncMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        hoverTask?.cancel()
        guard enabled else { return }
        if let move = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { _ in
            MainActor.assumeIsolated { BarberService.shared.pointerMoved() }
        }), hoverDelay > 0 { monitors.append(move) } else if hoverDelay > 0 { notice = "Barber could not watch the pointer." }
        if let flags = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged], handler: { event in
            let down = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            MainActor.assumeIsolated { BarberService.shared.commandChanged(down) }
        }) { monitors.append(flags) }
    }

    private func commandChanged(_ down: Bool) {
        guard down != commandDown else { return }
        commandDown = down
        if hideChevronWhenEmpty { refreshChevron() }
    }

    private func pointerMoved() {
        guard hoverDelay > 0, enabled else { return }
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        let inBar = point.y >= screen.frame.maxY - barHeight
        if inBar {
            guard isCollapsed, hoverTask == nil else { return }
            hoverTask = Task { [delay = hoverDelay] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                BarberService.shared.hoverTask = nil
                let now = NSEvent.mouseLocation
                if let s = NSScreen.screens.first(where: { $0.frame.contains(now) }), now.y >= s.frame.maxY - barHeight { BarberService.shared.reveal(byHover: true) }
            }
        } else {
            hoverTask?.cancel(); hoverTask = nil
            if revealedByHover, !isCollapsed, !BarberScanner.menuIsOpen(), point.y < screen.frame.maxY - barHeight - 40 { collapse() }
        }
    }

    // MARK: Inventory

    /// Reads where every icon is. `arranged` first opens both dividers so that no icon is out of sight, which makes
    /// the positions reliable; the bar shows everything for a moment.
    func refreshInventory(arranged: Bool = true) async {
        accessibilityTrusted = AXIsProcessTrusted()
        guard enabled, accessibilityTrusted, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        if arranged { busy = true; apply(); try? await Task.sleep(for: .milliseconds(450)) }
        let snapshot = await Task.detached { BarberScanner.scan() }.value
        if arranged { busy = false; apply() }
        adoptRoles(from: snapshot)
        if arranged, await repairLayout(snapshot) { return }
        guard let chevron = snapshot.chevron else { return }
        notice = chevronHidden(chevron) ? "macOS has no room for Barber's chevron, so it is out of sight. Quit a menu bar app, or hold ⌘ and drag an icon away, to make room." : nil
        var result: [String: BarberZone] = [:]
        for item in snapshot.items {
            let x = item.frame.midX
            if x >= chevron.minX { result[item.id] = .shown }
            else if let always = snapshot.alwaysDivider, x < always.minX { result[item.id] = .alwaysHidden }
            else { result[item.id] = .byPosition }
        }
        // Icons that were not on screen keep the zone they had.
        if !arranged { for (id, zone) in zones where result[id] == nil { result[id] = zone } }
        inventory = snapshot.items
        zones = result
        inventoryDate = Date()
        defaults.set(result.mapValues(\.rawValue), forKey: "barberZones")
        refreshChevron()
    }

    /// The divider belongs right beside the chevron, with the hidden icons to its left. If other icons sit between the
    /// two (macOS forgot where the divider was), it is Command-dragged back, with the pointer hidden. Returns true
    /// when it moved something, after which the inventory is read again.
    private func repairLayout(_ snapshot: BarberSnapshot) async -> Bool {
        guard !repairing, accessibilityTrusted, let span = snapshot.divider, let glyph = snapshot.chevron else { return false }
        let between = snapshot.items.filter { $0.frame.minX >= span.maxX - 1 && $0.frame.maxX <= glyph.minX + 1 }
        guard !between.isEmpty else { return false }
        repairing = true
        defer { repairing = false }
        busy = true
        apply()   // while repairing, the divider is wide enough to grab
        try? await Task.sleep(for: .milliseconds(450))
        for attempt in 0..<2 {
            let now = await Task.detached { BarberScanner.scan() }.value
            guard let grab = now.divider, let target = now.chevron else { break }
            if now.items.filter({ $0.frame.minX >= grab.maxX - 1 && $0.frame.maxX <= target.minX + 1 }).isEmpty { break }
            await BarberScanner.commandDrag(from: CGPoint(x: grab.midX, y: grab.midY), to: CGPoint(x: target.minX - 2 - CGFloat(attempt) * 4, y: grab.midY))
            try? await Task.sleep(for: .milliseconds(450))
        }
        busy = false
        apply()
        await refreshInventory(arranged: false)
        return true
    }

    /// True when the chevron has been squeezed off the bar or sits behind the display's notch.
    private func chevronHidden(_ rect: CGRect) -> Bool {
        if rect.minX < 0 { return true }
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
               rect.midX > screen.frame.minX + left.maxX, rect.midX < screen.frame.minX + right.minX { return true }
        }
        return false
    }

    // MARK: Moving icons

    /// Moves every icon of `item`'s app to `zone` by Command-dragging it, as the user would.
    func move(_ item: BarberItem, to zone: BarberZone) async {
        guard enabled else { return }
        guard movesIcons else { notice = "Automatic moving is off. Hold ⌘ and drag \(item.name)'s icon in the menu bar to \(zone == .shown ? "the right of the chevron" : zone == .byPosition ? "the left of the chevron" : "the far left, left of Barber's second divider")."; return }
        guard accessibilityTrusted else { notice = "Moving icons needs Accessibility. Turn it on above, or Command-drag the icon yourself."; return }
        guard zones[item.id] != zone else { return }
        // The second divider is made on first use; it appears at the far left of the bar.
        creatingAlways = zone == .alwaysHidden
        busy = true
        apply()
        try? await Task.sleep(for: .milliseconds(450))
        var moved = false
        for attempt in 0..<2 where !moved {
            let snapshot = await Task.detached { BarberScanner.scan() }.value
            guard let chevron = snapshot.chevron, let divider = snapshot.divider,
                  let current = snapshot.items.first(where: { $0.id == item.id }) else { break }
            let target: CGFloat
            switch zone {
            case .shown: target = chevron.maxX + 8 + CGFloat(attempt) * 10
            case .byPosition: target = divider.minX - 3 - CGFloat(attempt) * 6
            case .alwaysHidden: target = (snapshot.alwaysDivider?.minX ?? divider.minX) - 3 - CGFloat(attempt) * 6
            }
            NSLog("barber: drag %@ from %.0f to %.0f (chevron %.0f-%.0f, divider %.0f-%.0f)", item.id, current.frame.midX, target, chevron.minX, chevron.maxX, divider.minX, divider.maxX)
            await BarberScanner.commandDrag(from: CGPoint(x: current.frame.midX, y: current.frame.midY), to: CGPoint(x: target, y: current.frame.midY))
            try? await Task.sleep(for: .milliseconds(350))
            let after = await Task.detached { BarberScanner.scan() }.value
            if let chevronAfter = after.chevron, let now = after.items.first(where: { $0.id == item.id }) {
                let x = now.frame.midX
                let actual: BarberZone = x >= chevronAfter.minX ? .shown : (after.alwaysDivider.map { x < $0.minX } == true ? .alwaysHidden : .byPosition)
                moved = actual == zone
                NSLog("barber: after drag %@ at %.0f -> %@", item.id, x, actual.rawValue)
            }
        }
        busy = false
        creatingAlways = false
        await refreshInventory()
        if !moved { notice = "macOS would not move \(item.name). Command-drag its icon in the menu bar instead." } else { notice = nil }
    }

    // MARK: Accessibility

    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        accessibilityTrusted = AXIsProcessTrusted()
    }

    func displaysDescription() -> String {
        NSScreen.screens.map { "\($0.localizedName): \(Int($0.frame.width)) pt" }.joined(separator: ", ")
    }

    // MARK: Spacing

    /// Writes the spacing for new launches of every app, then restarts the system's own icons and the menu bar apps
    /// that have no windows of their own. macOS 27 reads these values only when an app starts, and Apple's own icons
    /// partly ignore them, so the result can be partial.
    func applySpacing(confirming: Bool = false) async {
        guard !isApplyingSpacing else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let ownerPIDs = Set(inventory.filter { !$0.isSystem }.map(\.pid))
        let agents = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .accessory && $0.processIdentifier != me && ownerPIDs.contains($0.processIdentifier) && $0.bundleURL != nil
        }
        if confirming {
            let alert = NSAlert()
            alert.messageText = "Apply the new icon spacing?"
            let names = agents.compactMap(\.localizedName).sorted().joined(separator: ", ")
            alert.informativeText = "macOS only reads the spacing when an app opens, so Barber restarts the system's menu bar icons"
                + (names.isEmpty ? "." : " and these menu bar apps: \(names). Anything unsaved in them could be lost.")
            alert.addButton(withTitle: "Apply")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        isApplyingSpacing = true
        defer { isApplyingSpacing = false }
        let useDefault = spacing >= Self.defaultSpacing
        let padding = Int((spacing / 2).rounded())
        func defaultsCommand(_ args: [String]) async {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/defaults")
            process.arguments = args
            try? process.run()
            process.waitUntilExit()
        }
        for key in ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"] {
            if useDefault { await defaultsCommand(["-currentHost", "delete", "-g", key]) }
            else { await defaultsCommand(["-currentHost", "write", "-g", key, "-int", key == "NSStatusItemSpacing" ? "\(Int(spacing))" : "\(padding)"]) }
        }
        // The system's own icons.
        let kill = Process()
        kill.executableURL = URL(filePath: "/usr/bin/killall")
        kill.arguments = ["ControlCenter", "SystemUIServer"]
        try? kill.run()
        kill.waitUntilExit()
        // Menu bar apps with no Dock icon restart themselves; apps with windows pick the change up next launch.
        var restarted = 0
        for app in agents {
            guard let url = app.bundleURL else { continue }
            app.terminate()
            var waited = 0.0
            while !app.isTerminated, waited < 4 { try? await Task.sleep(for: .milliseconds(200)); waited += 0.2 }
            guard app.isTerminated else { continue }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            restarted += 1
        }
        spacingNote = "Applied. The system icons and \(restarted) menu bar app\(restarted == 1 ? "" : "s") restarted. Other apps, and Fluence itself, use the new spacing the next time they open."
        try? await Task.sleep(for: .seconds(1))
        await refreshInventory(arranged: false)
    }

    func resetSpacing() {
        spacing = Self.defaultSpacing
    }
}
