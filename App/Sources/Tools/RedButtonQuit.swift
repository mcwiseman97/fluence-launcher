import AppKit
import ApplicationServices

/// Makes a click on a window's red close button quit the app when that was the app's last window.
///
/// Follows the same rule as "Quit apps when their last window closes": while the app has other windows (any Space,
/// minimized included) the click only closes the window; closing the last one asks the app to quit politely, so
/// "Save changes?" still appears. Protected apps and the Exceptions list are respected. The click itself is never
/// swallowed, and nothing runs between clicks: a passive mouse monitor looks only at the press and the release.
@MainActor
final class RedButtonQuit {
    static let shared = RedButtonQuit()

    nonisolated static let enabledKey = "redButtonQuits"

    private var monitor: Any?
    /// The app and the button's screen rectangle (top-left origin) from the press, checked again on release.
    private var pending: (app: NSRunningApplication, frame: CGRect)?

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func sync() {
        if isEnabled, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
                let down = event.type == .leftMouseDown
                let point = Self.topLeftLocation()
                MainActor.assumeIsolated { RedButtonQuit.shared.handle(down: down, at: point) }
            }
        } else if !isEnabled, let existing = monitor {
            NSEvent.removeMonitor(existing)
            monitor = nil
            pending = nil
        }
    }

    nonisolated private static func topLeftLocation() -> CGPoint {
        let p = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: p.x, y: height - p.y)
    }

    private func handle(down: Bool, at point: CGPoint) {
        if down {
            pending = Self.closeButton(at: point)
            Self.trace(String(format: "press at %@ -> %@", NSStringFromPoint(point), pending.map { "\($0.app.bundleIdentifier ?? "?") \(NSStringFromRect($0.frame))" } ?? "not a close button"))
            return
        }
        guard let target = pending else { return }
        pending = nil
        Self.trace(String(format: "release at %@ inside=%d", NSStringFromPoint(point), target.frame.contains(point) ? 1 : 0))
        guard target.frame.contains(point), !target.app.isTerminated else { return }
        // The window closes with this click, but some apps (Cursor's Agents window) take a second or two to let go of it.
        // The app is checked a few times, each a single delayed look and never a loop; any window left over means it is
        // not at its last window.
        checkLater(target.app, after: Self.checkDelays)
    }

    private static let checkDelays: [TimeInterval] = [0.5, 1.0, 2.0]

    private func checkLater(_ app: NSRunningApplication, after delays: [TimeInterval]) {
        guard let delay = delays.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                let pid = app.processIdentifier
                guard RedButtonQuit.shared.isEnabled, !app.isTerminated else { return }
                let ax = Self.axWindowCount(pid: pid), listed = Self.listedWindowCount(pid: pid)
                Self.trace("check \(app.bundleIdentifier ?? "?") ax=\(ax) listed=\(listed)")
                guard max(ax, listed) == 0 else { RedButtonQuit.shared.checkLater(app, after: Array(delays.dropFirst())); return }
                let quit = QuitOnLastWindow.shared.shouldQuit(app)
                Self.trace("shouldQuit=\(quit)")
                if quit { let ok = app.terminate(); Self.trace("terminate -> \(ok)") }
            }
        }
    }

    /// The app and button frame when `point` is on the red button of the last window of an ordinary app.
    private static func closeButton(at point: CGPoint) -> (app: NSRunningApplication, frame: CGRect)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let element = hit else {
            return cornerFallback(at: point)
        }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
        var role: CFTypeRef?, subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        // Apps built on web engines don't always expose their title-bar buttons: the window's corner stands in.
        guard (role as? String) == kAXButtonRole, (subrole as? String) == kAXCloseButtonSubrole else { return cornerFallback(at: point) }
        guard windowCount(pid: pid) <= 1 else { return nil }
        var position: CFTypeRef?, size: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position)
        AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size)
        var origin = CGPoint.zero, extent = CGSize.zero
        guard let position, let size,
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return (app, CGRect(origin: origin, size: extent))
    }

    /// For a click in the top-left corner of the topmost window of an ordinary app, where the red button sits when the
    /// app doesn't describe it. A click that doesn't close the window changes nothing: the quit still needs the app
    /// to have no windows afterwards.
    private static func cornerFallback(at point: CGPoint) -> (app: NSRunningApplication, frame: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"],
                  CGRect(x: x, y: y, width: w, height: h).contains(point) else { continue }
            // The topmost window under the pointer decides.
            guard (info[kCGWindowLayer as String] as? Int) == 0, w >= 100, h >= 100,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
            let corner = CGRect(x: x, y: y, width: 70, height: 34)
            guard corner.contains(point), windowCount(pid: pid) <= 1 else { return nil }
            return (app, corner)
        }
        return nil
    }

    /// The larger of what the app reports and what the window server shows, so neither a web-engine app's hidden helper
    /// windows nor an app that doesn't describe its windows can make the count wrong.
    /// Temporary diagnostics: one line per step to /tmp/fluence-redbutton.log.
    private static func trace(_ line: String) {
        let path = "/tmp/fluence-redbutton.log"
        let text = "\(Date()) \(line)\n"
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { FileManager.default.createFile(atPath: path, contents: Data(text.utf8)) }
    }

    private static func windowCount(pid: pid_t) -> Int { max(axWindowCount(pid: pid), listedWindowCount(pid: pid)) }

    /// Windows the window server shows for the app: on screen, or named (minimized, other Spaces). Unnamed windows that
    /// are off screen, like the hidden helpers of web-engine apps, don't count.
    private static func listedWindowCount(pid: pid_t) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        return list.filter {
            guard ($0[kCGWindowOwnerPID as String] as? pid_t) == pid, ($0[kCGWindowLayer as String] as? Int) == 0,
                  let b = $0[kCGWindowBounds as String] as? [String: CGFloat], (b["Width"] ?? 0) >= 100, (b["Height"] ?? 0) >= 100 else { return false }
            return ($0[kCGWindowIsOnscreen as String] as? Bool) == true || !(($0[kCGWindowName as String] as? String) ?? "").isEmpty
        }.count
    }

    private static func axWindowCount(pid: pid_t) -> Int {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
              let list = windows as? [AXUIElement] else { return 0 }
        return list.filter {
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue($0, kAXSubroleAttribute as CFString, &subrole)
            let sub = subrole as? String
            return sub == kAXStandardWindowSubrole || sub == kAXDialogSubrole || sub == nil
        }.count
    }

    private static func hasWindows(pid: pid_t) -> Bool { windowCount(pid: pid) > 0 }
}
