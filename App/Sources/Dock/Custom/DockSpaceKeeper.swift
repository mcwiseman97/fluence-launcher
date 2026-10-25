import AppKit
import ApplicationServices

extension NSScreen {
    /// The area windows should fill: the system's own, less the strip the Fluence Dock occupies on this screen.
    @MainActor var dockClearFrame: NSRect {
        var area = FluenceDockController.shared.usableFrame(of: self)
        guard let hold = FluenceDockController.shared.reservation(for: self) else { return area }
        switch hold.edge {
        case .bottom:
            let lift = max(0, frame.minY + hold.depth - area.minY)
            area.origin.y += lift
            area.size.height -= lift
        case .left:
            let shift = max(0, frame.minX + hold.depth - area.minX)
            area.origin.x += shift
            area.size.width -= shift
        case .right:
            area.size.width -= max(0, area.maxX - (frame.maxX - hold.depth))
        }
        return area
    }
}

/// Keeps other apps' windows out from under the Fluence Dock.
///
/// macOS only keeps windows clear of its own Dock, and with that hidden a zoomed or tiled window runs to the screen
/// edge, underneath this one. So this looks at the front window through accessibility, and when a window that
/// fills the screen towards the dock reaches into the dock's strip, it is trimmed back to stop just short of the
/// dock. Windows placed anywhere else, full-screen windows and windows being dragged are left alone.
@MainActor
final class DockSpaceKeeper {
    static let shared = DockSpaceKeeper()

    private var activation: NSObjectProtocol?
    private var lifecycle: [NSObjectProtocol] = []
    /// One accessibility observer per running app, told the moment one of its windows moves or resizes.
    private var observers: [pid_t: AXObserver] = [:]
    private var quiet: [pid_t: Date] = [:]
    private var timer: Timer?
    private(set) var isRunning = false

    /// How close to a screen edge a window's own edge must be to count as anchored to that edge.
    private let reach: CGFloat = 14

    func start() {
        guard !isRunning else { return sweep() }
        isRunning = true
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier ?? 0
            MainActor.assumeIsolated { self?.trim(pid, focusedOnly: false) }
        }
        startObserving()
        // The window in front is looked at every couple of seconds as a safety net behind the accessibility observers. Apps don't reliably announce a zoom or a resize to
        // other apps. The loose tolerance lets the system fold these wake-ups in with others.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.8
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sweep()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        timer?.invalidate()
        timer = nil
        lifecycle.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        lifecycle = []
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers = [:]
    }

    // MARK: Observing

    private static let notifications = [kAXWindowResizedNotification, kAXWindowMovedNotification,
                                        kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification,
                                        kAXApplicationActivatedNotification]

    private func startObserving() {
        guard AXIsProcessTrusted() else { return }
        let center = NSWorkspace.shared.notificationCenter
        for app in NSWorkspace.shared.runningApplications { observe(app) }
        lifecycle.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated { self?.observe(app) }
        })
        lifecycle.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                guard let self, let observer = self.observers.removeValue(forKey: app.processIdentifier) else { return }
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
                self.quiet[app.processIdentifier] = nil
            }
        })
    }

    private func observe(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        let own = ProcessInfo.processInfo.processIdentifier
        guard observers[pid] == nil, app.activationPolicy == .regular || pid == own else { return }
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let keeper = Unmanaged<DockSpaceKeeper>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { keeper.windowChanged(element) }
        }
        var created: AXObserver?
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        let element = AXUIElementCreateApplication(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications { AXObserverAddNotification(observer, element, name as CFString, context) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    /// A window moved or resized, or an app came forward: that window is trimmed at once, not at the next tick.
    private func windowChanged(_ element: AXUIElement) {
        guard isRunning, NSEvent.pressedMouseButtons == 0, !DockMenuTracking.active else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if let until = quiet[pid], Date() < until { return }
        let holds = FluenceDockController.shared.reservations()
        guard !holds.isEmpty else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        if string(element, kAXRoleAttribute) == (kAXWindowRole as String) {
            apply(to: [element], holds: holds, primaryHeight: primaryHeight)
        } else {
            // An app-level event (it came forward, or its focused window changed): its windows are looked at.
            trim(pid, focusedOnly: false)
        }
    }

    /// Checks every app's windows once: when the dock appears, moves, or changes size.
    func sweep() {
        guard isRunning, AXIsProcessTrusted() else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        // This app has no Dock icon of its own, but its Settings window is a window like any other.
        for app in NSWorkspace.shared.runningApplications where (app.activationPolicy == .regular || app.processIdentifier == own) && !app.isHidden {
            trim(app.processIdentifier, focusedOnly: false)
        }
    }

    /// A window in the middle of a drag is never fought: nothing happens until the mouse button is up.
    private func tick() {
        guard NSEvent.pressedMouseButtons == 0, !DockMenuTracking.active, let front = NSWorkspace.shared.frontmostApplication else { return }
        trim(front.processIdentifier, focusedOnly: true)
        trimBackgroundWindows(frontmost: front.processIdentifier)
    }

    /// Apps that aren't in front are looked at too: a window zoomed by the system fills the whole screen, since the
    /// system doesn't know this dock is there, and it would sit under the dock until its app came forward. One
    /// window-list call finds those windows without asking any app; only an app that has one is trimmed.
    private var lastTrimmed: [pid_t: Date] = [:]

    private func trimBackgroundWindows(frontmost: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let holds = FluenceDockController.shared.reservations()
        guard !holds.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var offenders = Set<pid_t>()
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != frontmost,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w >= 200, h >= 120 else { continue }
            let frame = CGRect(x: x, y: y, width: w, height: h)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let hold = holds.first(where: { hold in
                CGRect(x: hold.screen.minX, y: primaryHeight - hold.screen.maxY, width: hold.screen.width, height: hold.screen.height).contains(center)
            }) else { continue }
            let screen = CGRect(x: hold.screen.minX, y: primaryHeight - hold.screen.maxY, width: hold.screen.width, height: hold.screen.height)
            // A window exactly the size of the screen is a full-screen one (or a video), which is left alone.
            guard frame != screen else { continue }
            let area = CGRect(x: hold.visible.minX, y: primaryHeight - hold.visible.maxY, width: hold.visible.width, height: hold.visible.height)
            if intrudes(frame.origin, frame.size, hold: hold, screen: screen, area: area) { offenders.insert(pid) }
        }
        let now = Date()
        lastTrimmed = lastTrimmed.filter { now.timeIntervalSince($0.value) < 30 }
        for pid in offenders {
            // An app that won't take a smaller window isn't asked again every half second.
            if let last = lastTrimmed[pid], now.timeIntervalSince(last) < 2 { continue }
            lastTrimmed[pid] = now
            trim(pid, focusedOnly: false)
        }
    }

    /// Whether a window reaches into the dock's strip while anchored to a screen edge, as `trim` decides it.
    private func intrudes(_ position: CGPoint, _ size: CGSize, hold: FluenceDockController.Reservation,
                          screen: CGRect, area: CGRect) -> Bool {
        switch hold.edge {
        case .bottom:
            let bottom = position.y + size.height
            return bottom > screen.maxY - hold.depth + 1 && bottom <= screen.maxY + 2
                && (bottom >= screen.maxY - reach || position.y <= area.minY + reach)
        case .left:
            let right = position.x + size.width
            return position.x < screen.minX + hold.depth - 1 && position.x >= screen.minX - 2
                && (position.x <= screen.minX + reach || right >= area.maxX - reach)
        case .right:
            let right = position.x + size.width
            return right > screen.maxX - hold.depth + 1 && right <= screen.maxX + 2
                && (right >= screen.maxX - reach || position.x <= area.minX + reach)
        }
    }

    // MARK: Trimming

    private func trim(_ pid: pid_t, focusedOnly: Bool) {
        guard pid != 0, AXIsProcessTrusted() else { return }
        let holds = FluenceDockController.shared.reservations()
        guard !holds.isEmpty else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var value: CFTypeRef?
        let windows: [AXUIElement]
        if focusedOnly {
            guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
            windows = [value as! AXUIElement]
        } else {
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                  let all = value as? [AXUIElement] else { return }
            windows = all
        }

        apply(to: Array(windows.prefix(40)), holds: holds, primaryHeight: primaryHeight)
    }

    /// Trims each window in the list that reaches into a dock's strip.
    private func apply(to windows: [AXUIElement], holds: [FluenceDockController.Reservation], primaryHeight: CGFloat) {
        for window in windows {
            guard string(window, kAXSubroleAttribute) == (kAXStandardWindowSubrole as String),
                  bool(window, "AXFullScreen") != true, bool(window, kAXMinimizedAttribute) != true,
                  var position = point(window, kAXPositionAttribute), var size = self.size(window, kAXSizeAttribute) else { continue }
            let center = CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
            // Screens in accessibility coordinates: origin at the top left of the primary screen.
            guard let hold = holds.first(where: { hold in
                CGRect(x: hold.screen.minX, y: primaryHeight - hold.screen.maxY, width: hold.screen.width, height: hold.screen.height).contains(center)
            }) else { continue }
            let screen = CGRect(x: hold.screen.minX, y: primaryHeight - hold.screen.maxY, width: hold.screen.width, height: hold.screen.height)
            let area = CGRect(x: hold.visible.minX, y: primaryHeight - hold.visible.maxY, width: hold.visible.width, height: hold.visible.height)
            let original = (position, size)
            // A window is trimmed when it reaches into the dock's strip and is anchored to a screen edge: either
            // the one the dock is on (tiled against it) or the opposite one (filling the screen towards it).
            switch hold.edge {
            case .bottom:
                let bottom = position.y + size.height
                let limit = screen.maxY - hold.depth
                guard bottom > limit + 1, bottom <= screen.maxY + 2,
                      bottom >= screen.maxY - reach || position.y <= area.minY + reach else { continue }
                size.height = limit - position.y
            case .left:
                let right = position.x + size.width
                let limit = screen.minX + hold.depth
                guard position.x < limit - 1, position.x >= screen.minX - 2,
                      position.x <= screen.minX + reach || right >= area.maxX - reach else { continue }
                position.x = limit
                size.width = right - limit
            case .right:
                let right = position.x + size.width
                let limit = screen.maxX - hold.depth
                guard right > limit + 1, right <= screen.maxX + 2,
                      right >= screen.maxX - reach || position.x <= area.minX + reach else { continue }
                size.width = limit - position.x
            }
            guard size.width >= 200, size.height >= 120 else { continue }
            var pid: pid_t = 0
            AXUIElementGetPid(window, &pid)
            // Our own change comes back as a notification; it is not answered.
            quiet[pid] = Date().addingTimeInterval(0.15)
            if position != original.0, let made = AXValueCreate(.cgPoint, &position) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, made)
            }
            if size != original.1, let made = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, made)
            }
        }
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }

    private func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? Bool
    }

    private func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &result) ? result : nil
    }

    private func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &result) ? result : nil
    }
}
