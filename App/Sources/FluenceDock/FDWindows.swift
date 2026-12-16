import AppKit
import ApplicationServices
import Darwin
import ScreenCaptureKit

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

struct FDWindow: Identifiable, @unchecked Sendable {
    let id: CGWindowID
    let pid: pid_t
    var title: String
    let ax: AXUIElement
    var minimized: Bool
    var frame: CGRect
    var fullscreen: Bool
    var onScreen: Bool
}

/// Reads and drives other apps' windows through Accessibility, and captures thumbnails with ScreenCaptureKit.
@MainActor
enum FDWindowService {
    nonisolated static var hasAccessibility: Bool { AXIsProcessTrusted() }
    nonisolated static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// The inputs the window read needs from the main thread (screens and the pointer), so the read itself can run anywhere.
    struct ReadContext: Sendable {
        var pid: pid_t
        var bundleID: String?
        var appName: String
        var appHidden: Bool
        var settings: FDSettings
        var pointerScreenFrame: CGRect?
        var primaryHeight: CGFloat
    }

    static func context(for app: NSRunningApplication, settings s: FDSettings) -> ReadContext {
        ReadContext(pid: app.processIdentifier, bundleID: app.bundleIdentifier, appName: app.localizedName ?? "", appHidden: app.isHidden, settings: s,
                    pointerScreenFrame: NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.frame,
                    primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
    }

    /// Reads on the calling thread; use `windowsOffMain` from the main actor so Accessibility never blocks the UI.
    static func windows(for app: NSRunningApplication, settings s: FDSettings) -> [FDWindow] {
        readWindows(context(for: app, settings: s))
    }

    static func windowsOffMain(for app: NSRunningApplication, settings s: FDSettings) async -> [FDWindow] {
        let ctx = context(for: app, settings: s)
        return await Task.detached(priority: .userInitiated) { readWindows(ctx) }.value
    }

    nonisolated static func readWindows(_ c: ReadContext) -> [FDWindow] {
        let s = c.settings
        guard hasAccessibility, !(c.bundleID.map(s.isolatedApps.contains) ?? false) else { return [] }
        let el = AXUIElementCreateApplication(c.pid)
        AXUIElementSetMessagingTimeout(el, 0.4)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &value) == .success, let list = value as? [AXUIElement] else { return [] }
        let onscreen = onScreenIDs()
        var out: [FDWindow] = []
        for w in list {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &role)
            let sub = role as? String ?? ""
            guard sub == kAXStandardWindowSubrole as String || sub == kAXDialogSubrole as String || sub.isEmpty else { continue }
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(w, &wid) == .success, wid != 0 else { continue }
            let minimized = bool(w, kAXMinimizedAttribute)
            var title = string(w, kAXTitleAttribute)
            if title.isEmpty { title = c.appName }
            let frame = rect(w)
            let isOn = onscreen.contains(wid)
            if s.windowsCurrentSpaceOnly, !isOn, !minimized { continue }
            if !s.windowsIncludeHidden, minimized || c.appHidden { continue }
            if s.windowsCurrentMonitorOnly, let screenFrame = c.pointerScreenFrame {
                let flipped = CGRect(x: frame.minX, y: c.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
                if !screenFrame.intersects(flipped) { continue }
            }
            out.append(FDWindow(id: wid, pid: c.pid, title: title, ax: w, minimized: minimized, frame: frame,
                                fullscreen: bool(w, "AXFullScreen"), onScreen: isOn))
        }
        // The window in front first.
        if let focused = focusedID(el), let i = out.firstIndex(where: { $0.id == focused }), i > 0 { out.insert(out.remove(at: i), at: 0) }
        return out
    }

    static func focusedWindow(of app: NSRunningApplication) -> FDWindow? {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &v) == .success, let v else { return nil }
        return window(from: v as! AXUIElement)
    }

    static func window(from w: AXUIElement) -> FDWindow? {
        var pid: pid_t = 0
        AXUIElementGetPid(w, &pid)
        var wid: CGWindowID = 0
        guard pid != 0, _AXUIElementGetWindow(w, &wid) == .success, wid != 0 else { return nil }
        let title = string(w, kAXTitleAttribute)
        return FDWindow(id: wid, pid: pid, title: title, ax: w, minimized: bool(w, kAXMinimizedAttribute), frame: rect(w), fullscreen: bool(w, "AXFullScreen"), onScreen: true)
    }

    /// With "Quit After Last Window Closes" on, an app left with no windows quits.
    static func quitIfWindowless(pid: pid_t, after delay: TimeInterval = 0.6) {
        guard FDStore.shared.s.quitAfterLastWindow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
                var all = FDStore.shared.s
                all.windowsIncludeHidden = true; all.windowsCurrentSpaceOnly = false; all.windowsCurrentMonitorOnly = false
                if windows(for: app, settings: all).isEmpty { app.terminate() }
            }
        }
    }

    nonisolated private static func onScreenIDs() -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? Int).map { CGWindowID($0) } })
    }

    nonisolated private static func focusedID(_ app: AXUIElement) -> CGWindowID? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success, let w = v else { return nil }
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(w as! AXUIElement, &id) == .success ? id : nil
    }

    nonisolated private static func string(_ el: AXUIElement, _ attr: String) -> String {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, attr as CFString, &v)
        return v as? String ?? ""
    }
    nonisolated private static func bool(_ el: AXUIElement, _ attr: String) -> Bool {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, attr as CFString, &v)
        return (v as? Bool) ?? false
    }
    nonisolated private static func rect(_ el: AXUIElement) -> CGRect {
        var p: CFTypeRef?, s: CFTypeRef?
        var point = CGPoint.zero, size = CGSize.zero
        if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success, let p { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
        if AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success, let s { AXValueGetValue(s as! AXValue, .cgSize, &size) }
        return CGRect(origin: point, size: size)
    }

    // MARK: Actions

    static func raise(_ w: FDWindow) {
        if w.minimized { FDController.shared.features.minimize.restore(w) }
        if w.minimized { AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        NSRunningApplication(processIdentifier: w.pid)?.activate(options: [.activateAllWindows])
        AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w.ax, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    static func close(_ w: FDWindow) {
        var btn: CFTypeRef?
        if AXUIElementCopyAttributeValue(w.ax, kAXCloseButtonAttribute as CFString, &btn) == .success, let b = btn {
            AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
            quitIfWindowless(pid: w.pid)
        }
    }

    static func toggleMinimize(_ w: FDWindow) {
        if !w.minimized, FDStore.shared.s.minimizeIntoDock, !FDController.shared.features.minimize.isAnimating { FDController.shared.features.minimize.minimize(w); return }
        AXUIElementSetAttributeValue(w.ax, kAXMinimizedAttribute as CFString, (w.minimized ? kCFBooleanFalse : kCFBooleanTrue))
    }

    /// Moves a window into part of its display: halves, quarters, maximized or centered.
    static func tile(_ w: FDWindow, _ action: FDWindowAction) {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let cocoa = CGRect(x: w.frame.minX, y: primaryH - w.frame.maxY, width: w.frame.width, height: w.frame.height)
        let screen = NSScreen.screens.first { $0.frame.intersects(cocoa) } ?? FDScreens.dock
        let v = screen.visibleFrame
        // visibleFrame is bottom-left based; windows use top-left based coordinates.
        let area = CGRect(x: v.minX, y: primaryH - v.maxY, width: v.width, height: v.height)
        let hw = area.width / 2, hh = area.height / 2
        var r: CGRect
        switch action {
        case .maximize: r = area
        case .tileLeft: r = CGRect(x: area.minX, y: area.minY, width: hw, height: area.height)
        case .tileRight: r = CGRect(x: area.minX + hw, y: area.minY, width: hw, height: area.height)
        case .tileTop: r = CGRect(x: area.minX, y: area.minY, width: area.width, height: hh)
        case .tileBottom: r = CGRect(x: area.minX, y: area.minY + hh, width: area.width, height: hh)
        case .tileTopLeft: r = CGRect(x: area.minX, y: area.minY, width: hw, height: hh)
        case .tileTopRight: r = CGRect(x: area.minX + hw, y: area.minY, width: hw, height: hh)
        case .tileBottomLeft: r = CGRect(x: area.minX, y: area.minY + hh, width: hw, height: hh)
        case .tileBottomRight: r = CGRect(x: area.minX + hw, y: area.minY + hh, width: hw, height: hh)
        case .center: r = CGRect(x: area.midX - min(w.frame.width, area.width) / 2, y: area.midY - min(w.frame.height, area.height) / 2, width: min(w.frame.width, area.width), height: min(w.frame.height, area.height))
        default: return
        }
        var size = r.size, pos = r.origin
        if let sv = AXValueCreate(.cgSize, &size), let pv = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w.ax, kAXSizeAttribute as CFString, sv)
            AXUIElementSetAttributeValue(w.ax, kAXPositionAttribute as CFString, pv)
            AXUIElementSetAttributeValue(w.ax, kAXSizeAttribute as CFString, sv)
        }
        raise(w)
    }

    static func newWindow(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.activate(options: [])
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0x2D, keyDown: down)
            e?.flags = .maskCommand
            e?.postToPid(pid)
        }
    }

    static func toggleFullscreen(_ w: FDWindow) {
        AXUIElementSetAttributeValue(w.ax, "AXFullScreen" as CFString, (w.fullscreen ? kCFBooleanFalse : kCFBooleanTrue))
    }

    // MARK: Capture

    private static var cache: [CGWindowID: (image: NSImage, at: Date)] = [:]

    static func cached(_ id: CGWindowID, maxAge: TimeInterval) -> NSImage? {
        guard let c = cache[id], Date().timeIntervalSince(c.at) < maxAge else { return nil }
        return c.image
    }

    static func clearCache() { cache.removeAll() }

    static func capture(_ w: FDWindow, scale: Double, quality: FDCaptureQuality) async -> NSImage? {
        guard hasScreenRecording else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let sc = content.windows.first(where: { $0.windowID == w.id }) else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: sc)
            let config = SCStreamConfiguration()
            // The window's own pixel size (points times the screen's pixel scale) is the sharpest picture there is; the
            // requested quality only scales it down. Asking for a larger canvas than the content makes ScreenCaptureKit
            // place the picture unscaled in a corner of it, which is what a bigger-than-native size used to do here.
            let native = CGSize(width: filter.contentRect.width * CGFloat(filter.pointPixelScale), height: filter.contentRect.height * CGFloat(filter.pointPixelScale))
            let factor = min(1, scale * (quality == .high ? 1 : quality == .medium ? 0.5 : 0.25))
            config.width = max(40, Int((native.width * factor).rounded()))
            config.height = max(40, Int((native.height * factor).rounded()))
            config.scalesToFit = true
            config.showsCursor = false
            let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            // Sized in points: the picture's pixels divided by the capture's pixel scale.
            let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / CGFloat(filter.pointPixelScale), height: CGFloat(cg.height) / CGFloat(filter.pointPixelScale)))
            cache[w.id] = (image, Date())
            return image
        } catch {
            return nil
        }
    }

    // MARK: Process stats

    nonisolated static func memoryMB(pid: pid_t) -> Int {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Int(info.ri_phys_footprint / 1_048_576) : 0
    }
}
