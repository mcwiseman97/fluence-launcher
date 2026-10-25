import AppKit
import ApplicationServices
import Observation

// What the Fluence Dock knows about a running app beyond its icon: its windows (and the Spaces they are on), the
// File-menu actions it offers (New Window, Open Recent) and how to force it to quit. Windows come from the public
// window list; the menu from the app's menu bar through accessibility. Which Space a window is on has no public
// interface, so that part uses the system's private Spaces calls, and only when the user has switched them on.

// MARK: - Spaces (private interface, opt-in)

/// The system's private Spaces calls, looked up by name at run time. Nothing is called unless the setting is on and
/// every symbol resolved; a result that doesn't look as expected is treated as "no information".
enum DockSpaces {
    static let privateKey = "dockSpacesPrivateAPI"
    static var privateEnabled: Bool { UserDefaults.standard.bool(forKey: privateKey) }

    struct Space: Equatable {
        let id: UInt64
        /// 1, 2, 3… among the display's desktops; nil for a full-screen app's Space.
        let number: Int?
        let display: String
    }

    struct Layout: Equatable {
        /// Display identifier ("Main" or the display's UUID) → its Spaces in order.
        var byDisplay: [String: [Space]] = [:]
        var current: Set<UInt64> = []

        func spaces(for screen: NSScreen) -> [Space] {
            let uuid = (CGDisplayCreateUUIDFromDisplayID(screen.displayID)?.takeRetainedValue())
                .flatMap { CFUUIDCreateString(nil, $0) as String? }?.lowercased()
            if let uuid, let match = byDisplay.first(where: { $0.key.lowercased() == uuid }) { return match.value }
            if screen == NSScreen.screens.first, let main = byDisplay["Main"] { return main }
            // Displays that share their Spaces report one list.
            if byDisplay.count == 1, let only = byDisplay.values.first { return only }
            return []
        }
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyWindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SetSpace = @convention(c) (Int32, CFString, UInt64) -> Void

    private static func symbol<T>(_ name: String, _: T.Type) -> T? {
        // RTLD_DEFAULT: the symbol is looked up in what the app already has loaded (CoreGraphics re-exports it).
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    private static let connection: Int32? = symbol("CGSMainConnectionID", MainConnection.self).map { $0() }
    /// Whether the calls this feature needs are present on this macOS.
    static var isAvailable: Bool {
        connection != nil && symbol("CGSCopyManagedDisplaySpaces", CopyDisplays.self) != nil
            && symbol("CGSCopySpacesForWindows", CopyWindowSpaces.self) != nil
    }

    static func layout() -> Layout? {
        guard privateEnabled, let connection, let copy = symbol("CGSCopyManagedDisplaySpaces", CopyDisplays.self),
              let raw = copy(connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        var result = Layout()
        for display in raw {
            guard let identifier = display["Display Identifier"] as? String, let list = display["Spaces"] as? [[String: Any]] else { continue }
            var number = 0
            var spaces: [Space] = []
            for entry in list {
                guard let id = (entry["id64"] as? NSNumber)?.uint64Value ?? (entry["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                let user = ((entry["type"] as? NSNumber)?.intValue ?? 0) == 0
                if user { number += 1 }
                spaces.append(Space(id: id, number: user ? number : nil, display: identifier))
            }
            result.byDisplay[identifier] = spaces
            if let current = display["Current Space"] as? [String: Any],
               let id = (current["id64"] as? NSNumber)?.uint64Value ?? (current["ManagedSpaceID"] as? NSNumber)?.uint64Value {
                result.current.insert(id)
            }
        }
        return result.byDisplay.isEmpty ? nil : result
    }

    /// The Spaces each window is on (a window on every desktop lists them all).
    static func spaces(ofWindows ids: [CGWindowID]) -> [CGWindowID: [UInt64]] {
        guard privateEnabled, let connection, let copy = symbol("CGSCopySpacesForWindows", CopyWindowSpaces.self) else { return [:] }
        var result: [CGWindowID: [UInt64]] = [:]
        for id in ids {
            // 7: every kind of Space (current, other, full-screen).
            if let list = copy(connection, 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [NSNumber] {
                result[id] = list.map(\.uint64Value)
            }
        }
        return result
    }

    @discardableResult
    static func switchTo(_ space: Space) -> Bool {
        guard privateEnabled, let connection, let set = symbol("CGSManagedDisplaySetCurrentSpace", SetSpace.self) else { return false }
        set(connection, space.display as CFString, space.id)
        return true
    }
}

/// Which desktops an app has windows on, for one display.
struct DockAppSpaces: Equatable {
    var desktops: [Int] = []
    var onCurrent = false
    var current: Int?
    var hasFullScreen = false
}

// MARK: - App intel

@MainActor
@Observable
final class DockAppIntel {
    static let shared = DockAppIntel()

    struct Window: Identifiable, Equatable {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        /// AppKit coordinates, like `SwitchWindow.frame`.
        let frame: CGRect
        let onScreen: Bool
        var spaces: [UInt64] = []
    }

    struct MenuEntry: Identifiable, Equatable, Sendable {
        let title: String
        /// The titles from the menu bar down to the item.
        let path: [String]
        var id: String { path.joined(separator: "›") }
    }

    struct Menus: Equatable, Sendable {
        var new: MenuEntry?
        var recents: [MenuEntry] = []
        var fetched = Date.distantPast
    }

    private(set) var windows: [String: [Window]] = [:] { didSet { windowsSnapshot = windows } }
    private(set) var menus: [String: Menus] = [:] { didSet { menusSnapshot = menus } }
    /// The same data, read without being observed: a menu built from these isn't rebuilt (and its highlight reset)
    /// each time a window's title or position changes while it is open.
    @ObservationIgnored private(set) var windowsSnapshot: [String: [Window]] = [:]
    @ObservationIgnored private(set) var menusSnapshot: [String: Menus] = [:]
    private(set) var spaceLayout: DockSpaces.Layout?
    @ObservationIgnored private var refreshedAt = Date.distantPast
    @ObservationIgnored private var scanning: Set<String> = []
    @ObservationIgnored private var readingWindows = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// A dock asked for Space marks: windows are re-read on a timer while this is set.
    @ObservationIgnored var wantsSpaces = false {
        didSet { if wantsSpaces != oldValue { wantsSpaces ? start() : stop() } }
    }

    // MARK: Reading windows

    func refreshWindows(force: Bool = false) {
        guard !DockMenuTracking.active, !readingWindows else { return }
        guard force || Date().timeIntervalSince(refreshedAt) > 1.5 else { return }
        refreshedAt = Date()
        readingWindows = true
        var bundleByPID: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { bundleByPID[app.processIdentifier] = id }
        }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let own = ProcessInfo.processInfo.processIdentifier
        let usePrivate = DockSpaces.privateEnabled
        // The window list covers every window on the machine, so it is read away from the main thread, where it
        // would otherwise hold up the pointer's hover and a menu's highlight.
        Task.detached(priority: .userInitiated) {
            let read = Self.readWindows(mainHeight: mainHeight, own: own, bundleByPID: bundleByPID, usePrivate: usePrivate)
            await MainActor.run {
                let intel = DockAppIntel.shared
                intel.readingWindows = false
                guard let read else { return }
                if usePrivate {
                    if read.layout != intel.spaceLayout { intel.spaceLayout = read.layout }
                } else if intel.spaceLayout != nil {
                    intel.spaceLayout = nil
                }
                if read.windows != intel.windows { intel.windows = read.windows }
            }
        }
    }

    private nonisolated static func readWindows(mainHeight: CGFloat, own: pid_t, bundleByPID: [pid_t: String],
                                                usePrivate: Bool) -> (windows: [String: [Window]], layout: DockSpaces.Layout?)? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var result: [String: [Window]] = [:]
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != own,
                  let bundle = bundleByPID[pid],
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"], w > 80, h > 60 else { continue }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let onScreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            result[bundle, default: []].append(Window(id: number, pid: pid, title: title,
                                                      frame: CGRect(x: x, y: mainHeight - y - h, width: w, height: h), onScreen: onScreen))
        }
        var layout: DockSpaces.Layout?
        // Which Spaces each window is on, in one pass, only when the private interface is on.
        if usePrivate {
            layout = DockSpaces.layout()
            let ids = result.values.flatMap { $0.map(\.id) }
            let spaces = DockSpaces.spaces(ofWindows: ids)
            for key in result.keys {
                for index in result[key]!.indices { result[key]![index].spaces = spaces[result[key]![index].id] ?? [] }
            }
            // A window that is on no Space and not on screen is a helper the app keeps out of sight, not one to list.
            for key in result.keys { result[key] = result[key]!.filter { $0.onScreen || !$0.spaces.isEmpty } }
        } else {
            // Without the Spaces calls, a window that isn't on screen is listed only when it has a title (a
            // minimised or hidden one); untitled ones are mostly helpers.
            for key in result.keys { result[key] = result[key]!.filter { $0.onScreen || !$0.title.isEmpty } }
        }
        return (result, layout)
    }

    /// The desktops an app has windows on, as seen from one display. Nil when the private interface is off.
    func spaces(for bundleID: String, on screen: NSScreen?) -> DockAppSpaces? {
        guard let layout = spaceLayout, let screen else { return nil }
        let own = layout.spaces(for: screen)
        guard !own.isEmpty else { return nil }
        let byID = Dictionary(own.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var found = DockAppSpaces()
        found.current = own.first { layout.current.contains($0.id) }?.number
        var desktops = Set<Int>()
        for window in windows[bundleID] ?? [] {
            let here = window.spaces.compactMap { byID[$0] }
            // A window on every desktop says nothing about where the app is.
            guard !here.isEmpty, here.count < max(own.count, 2) || own.count == 1 else { continue }
            for space in here {
                if let number = space.number { desktops.insert(number) } else { found.hasFullScreen = true }
                if layout.current.contains(space.id) { found.onCurrent = true }
            }
        }
        found.desktops = desktops.sorted()
        return found
    }

    func space(withNumber number: Int, on screen: NSScreen?) -> DockSpaces.Space? {
        guard let layout = spaceLayout, let screen else { return nil }
        return layout.spaces(for: screen).first { $0.number == number }
    }

    func start() {
        guard timer == nil else { return }
        refreshWindows(force: true)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DockAppIntel.shared.refreshWindows(force: true) }
            })
        }
        // Mission Control moves windows between Spaces without telling anyone, so the list is read now and then.
        let timer = Timer(timeInterval: 4, repeats: true) { _ in
            MainActor.assumeIsolated { DockAppIntel.shared.refreshWindows() }
        }
        timer.tolerance = 1.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        if spaceLayout != nil { spaceLayout = nil }
    }

    // MARK: Menu bar actions

    /// Reads an app's File menu (New Window, Open Recent) in the background. At most once every few seconds per app.
    func refreshMenus(for bundleID: String) {
        guard AXIsProcessTrusted(), !scanning.contains(bundleID),
              Date().timeIntervalSince(menus[bundleID]?.fetched ?? .distantPast) > 6,
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier else { return }
        scanning.insert(bundleID)
        Task.detached(priority: .utility) {
            let scanned = Self.scanMenus(pid: pid)
            await MainActor.run {
                let intel = DockAppIntel.shared
                intel.scanning.remove(bundleID)
                if intel.menus[bundleID] != scanned { intel.menus[bundleID] = scanned }
            }
        }
    }

    private nonisolated static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private nonisolated static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private nonisolated static func title(_ element: AXUIElement) -> String {
        (attribute(element, kAXTitleAttribute) as? String) ?? ""
    }

    private nonisolated static func menuBarItems(_ app: AXUIElement) -> [AXUIElement] {
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return children(bar as! AXUIElement)
    }

    /// The items of a menu-bar item's menu, or of a menu item's submenu.
    private nonisolated static func submenuItems(_ element: AXUIElement) -> [AXUIElement] {
        guard let menu = children(element).first(where: { (attribute($0, kAXRoleAttribute) as? String) == kAXMenuRole as String }) else { return [] }
        return children(menu)
    }

    private nonisolated static func scanMenus(pid: pid_t) -> Menus {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var result = Menus()
        result.fetched = Date()
        let bar = menuBarItems(app)
        // The Apple menu and the app's own come first; File is the next.
        guard bar.count > 2 else { return result }
        let file = bar[2]
        let fileTitle = title(file)
        guard !fileTitle.isEmpty else { return result }
        let items = submenuItems(file)
        func enabled(_ item: AXUIElement) -> Bool { (attribute(item, kAXEnabledAttribute) as? Bool) ?? true }
        func plain(_ item: AXUIElement) -> Bool { submenuItems(item).isEmpty }
        let news = items.filter { title($0).hasPrefix("New") && enabled($0) && plain($0) }
        if let pick = news.first(where: { title($0).contains("Window") }) ?? news.first {
            result.new = MenuEntry(title: title(pick), path: [fileTitle, title(pick)])
        }
        if let recent = items.first(where: { title($0).hasPrefix("Open Recent") }) {
            let name = title(recent)
            for item in submenuItems(recent).prefix(14) {
                let text = title(item)
                guard !text.isEmpty, enabled(item), !text.hasPrefix("Clear"), !text.hasPrefix("More") else { continue }
                result.recents.append(MenuEntry(title: text, path: [fileTitle, name, text]))
                if result.recents.count == 8 { break }
            }
        }
        return result
    }

    /// Chooses a menu item of a running app, after bringing it forward.
    func press(_ entry: MenuEntry, in bundleID: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        let pid = app.processIdentifier
        app.activate()
        Task.detached(priority: .userInitiated) {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.6)
            guard var current = Self.menuBarItems(root).first(where: { Self.title($0) == entry.path[0] }) else { return }
            for step in entry.path.dropFirst() {
                guard let next = Self.submenuItems(current).first(where: { Self.title($0) == step }) else { return }
                current = next
            }
            AXUIElementPerformAction(current, kAXPressAction as CFString)
        }
    }

    // MARK: Acting on windows

    func switchWindow(_ window: Window) -> SwitchWindow {
        SwitchWindow(id: window.id, pid: window.pid, app: "", title: window.title, frame: window.frame)
    }

    /// Raises a window, first moving to its Space when the private interface knows it (and is on).
    func raise(_ window: Window, from screen: NSScreen?) {
        if !window.onScreen, let screen, let layout = spaceLayout,
           let target = window.spaces.compactMap({ id in layout.spaces(for: screen).first { $0.id == id } }).first,
           DockSpaces.switchTo(target) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [self] in WindowSwitcher.shared.activate(switchWindow(window)) }
            return
        }
        WindowSwitcher.shared.activate(switchWindow(window))
    }

    func jump(toDesktop number: Int, bundleID: String, on screen: NSScreen?) {
        guard let space = space(withNumber: number, on: screen) else { return }
        DockSpaces.switchTo(space)
        let target = windows[bundleID]?.first { $0.spaces.contains(space.id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [self] in
            if let target { WindowSwitcher.shared.activate(switchWindow(target)) }
            else { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate() }
        }
    }

    /// Moves a window onto a screen, kept inside the area the dock leaves free. Returns false if the window can't be reached.
    @discardableResult
    func move(_ window: Window, to screen: NSScreen) -> Bool {
        guard AXIsProcessTrusted(), let element = WindowSwitcher.element(for: switchWindow(window)) else { return false }
        let area = screen.dockClearFrame.insetBy(dx: 12, dy: 12)
        var size = CGSize(width: min(window.frame.width, area.width), height: min(window.frame.height, area.height))
        let originX = (area.midX - size.width / 2).rounded()
        let originY = (area.midY - size.height / 2).rounded()
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        var origin = CGPoint(x: originX, y: mainHeight - (originY + size.height))
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) }
        if let value = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) }
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) }
        WindowSwitcher.shared.activate(switchWindow(window))
        return true
    }

    func screen(of window: Window) -> NSScreen? {
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
    }

    // MARK: Force quit

    /// Asks first (unsaved work is lost), then ends the app's processes without letting them clean up.
    func forceQuit(_ bundleID: String, name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force quit \(name)?"
        alert.informativeText = "\(name) will close at once, and anything you haven't saved is lost."
        alert.addButton(withTitle: "Force Quit")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.forceTerminate() }
    }
}
