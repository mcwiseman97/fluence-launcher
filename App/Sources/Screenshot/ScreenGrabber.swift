import AppKit
import ScreenCaptureKit

/// Takes the actual pictures, with ScreenCaptureKit. Fluence's own windows (the selection overlay, the
/// preview cards) are left out of every capture.
@MainActor
enum ScreenGrabber {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// Marks the capture tool's own windows (selection overlay, preview cards, countdown) so they are left out of
    /// pictures. Every other Fluence window (launcher, settings, Dock bar, menu bar panel) is captured like any app's.
    static let chromeIdentifier = NSUserInterfaceItemIdentifier("fluence.capture-chrome")

    static func chromeWindowIDs() -> Set<CGWindowID> {
        Set(NSApp.windows.filter { $0.identifier == chromeIdentifier && $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }

    static func requestPermission() {
        if !CGRequestScreenCaptureAccess(), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The screen a global (AppKit-coordinate) point is on.
    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    /// A rectangle of one screen, in global AppKit coordinates.
    static func capture(rect: CGRect, on screen: NSScreen) async -> NSImage? {
        guard let id = displayID(of: screen),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
        let hidden = chromeWindowIDs()
        let left = content.windows.filter { hidden.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: left)
        let configuration = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        // sourceRect is in display points with a top-left origin.
        configuration.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                          width: rect.width, height: rect.height)
        configuration.width = max(1, Int((rect.width * scale).rounded()))
        configuration.height = max(1, Int((rect.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.captureResolution = .best
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return NSImage(cgImage: cg, size: rect.size)
    }

    static func captureFullScreen(_ screen: NSScreen) async -> NSImage? {
        await capture(rect: screen.frame, on: screen)
    }

    /// One window by its window-server id, without its shadow or anything covering it.
    static func capture(windowID: CGWindowID) async -> NSImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = NSScreen.screens.first { $0.frame.intersects(CGRect(x: window.frame.minX, y: 0, width: window.frame.width, height: 1e5)) }?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor ?? 2
        configuration.width = max(1, Int((window.frame.width * scale).rounded()))
        configuration.height = max(1, Int((window.frame.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.captureResolution = .best
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return NSImage(cgImage: cg, size: window.frame.size)
    }
}

/// A window on screen that can be picked in window mode.
struct PickableWindow {
    let id: CGWindowID
    /// Global AppKit coordinates.
    let frame: CGRect
    let owner: String
}

enum WindowCatalog {
    /// On-screen, ordinary windows, front to back. Bounds are available without any permission.
    static func windows() -> [PickableWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let chrome = MainActor.assumeIsolated { ScreenGrabber.chromeWindowIDs() }
        var result: [PickableWindow] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  !chrome.contains(number), w > 40, h > 40 else { continue }
            result.append(PickableWindow(id: number, frame: CGRect(x: x, y: mainHeight - y - h, width: w, height: h),
                                         owner: info[kCGWindowOwnerName as String] as? String ?? ""))
        }
        return result
    }
}
