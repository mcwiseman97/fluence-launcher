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

    /// True while the notch's own screen assistant is taking a picture: it is looking at the screen, not at itself, so
    /// the notch stays out even when pinned.
    static var assistantCaptureInProgress = false

    static func chromeWindowIDs() -> Set<CGWindowID> {
        // A pinned notch is one the user is deliberately showing, so ordinary captures include it (Jarvis page,
        // documentation screenshots); resting and unpinned, it is left out like the other overlays.
        let keepNotch = NotchDisplays.anyPinned && !assistantCaptureInProgress
        return Set(NSApp.windows.filter { window in
            window.identifier == chromeIdentifier && window.windowNumber > 0 && window.isVisible
                && !(keepNotch && NotchDisplays.panels.contains { $0 === window })
        }.map { CGWindowID($0.windowNumber) })
    }

    static func requestPermission() {
        if !CGRequestScreenCaptureAccess(), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// The screen a global (AppKit-coordinate) point is on.
    static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
    }

    // MARK: Shareable content, fetched ahead

    /// Listing the windows is a round trip to the window server, so it starts when the overlay opens and the
    /// capture on mouse-up reuses it. A listing is good for a couple of seconds.
    private static var pending: (task: Task<ContentBox, Never>, started: Date)?

    /// ScreenCaptureKit's listing isn't marked Sendable; it is only ever read on the main actor here.
    private final class ContentBox: @unchecked Sendable {
        let content: SCShareableContent?
        init(_ content: SCShareableContent?) { self.content = content }
    }

    static func prefetchContent() {
        pending = (Task { ContentBox(try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) }, Date())
    }

    private static func content() async -> SCShareableContent? {
        if let pending, Date().timeIntervalSince(pending.started) < 2.5, let content = await pending.task.value.content { return content }
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        pending = nil
        return content
    }

    private static func displayFilter(for screen: NSScreen) async -> SCContentFilter? {
        guard let id = displayID(of: screen), var content = await content() else { return nil }
        let hidden = chromeWindowIDs()
        // A capture window shown after the listing was made (a countdown, a recording's controls) must be in the
        // listing to be left out of the picture, so the listing is made again then.
        if !hidden.isSubset(of: Set(content.windows.map(\.windowID))) {
            pending = nil
            guard let fresh = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
            content = fresh
        }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
        return SCContentFilter(display: display, excludingWindows: content.windows.filter { hidden.contains($0.windowID) })
    }

    /// The same, for code that streams (recording): its own windows are already on screen when this is called.
    static func freshDisplayFilter(for screen: NSScreen) async -> SCContentFilter? {
        pending = nil
        return await displayFilter(for: screen)
    }

    // MARK: Whole displays

    /// One display at its full pixel size, without Fluence's capture windows. Used to freeze the screen while an
    /// area is chosen, for the magnifier, and for the full-screen capture.
    static func snapshot(of screen: NSScreen) async -> DisplaySnapshot? {
        guard let filter = await displayFilter(for: screen) else { return nil }
        let scale = CGFloat(filter.pointPixelScale) > 0 ? CGFloat(filter.pointPixelScale) : screen.backingScaleFactor
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((screen.frame.width * scale).rounded()))
        configuration.height = max(1, Int((screen.frame.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.captureResolution = .best
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return DisplaySnapshot(image: cg, screenFrame: screen.frame, scale: scale)
    }

    // MARK: Areas

    /// A rectangle of one screen, in global AppKit coordinates.
    static func capture(rect: CGRect, on screen: NSScreen) async -> NSImage? {
        guard let filter = await displayFilter(for: screen) else { return nil }
        let configuration = SCStreamConfiguration()
        // The display's real pixels per point, which is what the picture has to match one for one.
        let scale = CGFloat(filter.pointPixelScale) > 0 ? CGFloat(filter.pointPixelScale) : screen.backingScaleFactor
        let rect = pixelAligned(rect, on: screen, scale: scale).intersection(screen.frame)
        guard rect.width > 0, rect.height > 0 else { return nil }
        // ScreenCaptureKit only takes a source in whole points; anything else it rounds and then stretches to fit,
        // which blurs the whole picture. So the whole points around the selection are captured one pixel for one
        // pixel, and the picture is cut down to the selection afterwards.
        let outer = rect.integral.intersection(screen.frame)
        // sourceRect is in display points with a top-left origin.
        configuration.sourceRect = CGRect(x: outer.minX - screen.frame.minX, y: screen.frame.maxY - outer.maxY,
                                          width: outer.width, height: outer.height)
        configuration.width = max(1, Int((outer.width * scale).rounded()))
        configuration.height = max(1, Int((outer.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.captureResolution = .best
        guard let captured = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        let inside = CGRect(x: ((rect.minX - outer.minX) * scale).rounded(), y: ((outer.maxY - rect.maxY) * scale).rounded(),
                            width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
        let cg = captured.cropping(to: inside) ?? captured
        return NSImage(cgImage: cg, scale: scale)
    }

    /// The rectangle grown to whole screen pixels, since a dragged selection lands between them.
    static func pixelAligned(_ rect: CGRect, on screen: NSScreen, scale: CGFloat? = nil) -> CGRect {
        let scale = scale ?? screen.backingScaleFactor
        let origin = screen.frame.origin
        // The small allowance keeps a rectangle that is already on the grid exactly where it is when snapped twice.
        let slack = 1e-6
        let minX = ((rect.minX - origin.x) * scale + slack).rounded(.down), minY = ((rect.minY - origin.y) * scale + slack).rounded(.down)
        let maxX = ((rect.maxX - origin.x) * scale - slack).rounded(.up), maxY = ((rect.maxY - origin.y) * scale - slack).rounded(.up)
        return CGRect(x: origin.x + minX / scale, y: origin.y + minY / scale, width: (maxX - minX) / scale, height: (maxY - minY) / scale)
    }

    static func captureFullScreen(_ screen: NSScreen) async -> NSImage? {
        guard let snapshot = await snapshot(of: screen) else { return nil }
        return NSImage(cgImage: snapshot.image, scale: snapshot.scale)
    }

    // MARK: Windows

    /// One window by its window-server id, without anything covering it. Its shadow is kept when that setting is on.
    static func capture(windowID: CGWindowID, shadow: Bool = ScreenshotSettings.windowShadow) async -> NSImage? {
        guard let content = await content(), let window = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        // The filter knows the window's size (with its shadow when that is wanted) and the pixel scale of its display.
        let scale = CGFloat(filter.pointPixelScale) > 0 ? CGFloat(filter.pointPixelScale) : (NSScreen.main?.backingScaleFactor ?? 2)
        configuration.ignoreShadowsSingleWindow = !shadow
        configuration.shouldBeOpaque = false
        configuration.width = max(1, Int((filter.contentRect.width.rounded(.up) * scale).rounded()))
        configuration.height = max(1, Int((filter.contentRect.height.rounded(.up) * scale).rounded()))
        configuration.showsCursor = false
        configuration.captureResolution = .best
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { return nil }
        return NSImage(cgImage: cg, scale: scale)
    }
}

/// A frozen picture of one display, and the arithmetic to cut areas out of it pixel for pixel.
struct DisplaySnapshot {
    let image: CGImage
    /// The screen's frame in global AppKit coordinates when the picture was taken.
    let screenFrame: CGRect
    /// Pixels per point.
    let scale: CGFloat

    /// The pixel rectangle (top-left origin) that a global AppKit rectangle covers.
    func pixelRect(for rect: CGRect) -> CGRect {
        CGRect(x: ((rect.minX - screenFrame.minX) * scale).rounded(), y: ((screenFrame.maxY - rect.maxY) * scale).rounded(),
               width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    func crop(_ rect: CGRect) -> NSImage? {
        let pixels = pixelRect(for: rect)
        guard pixels.width >= 1, pixels.height >= 1, let cg = image.cropping(to: pixels) else { return nil }
        return NSImage(cgImage: cg, scale: scale)
    }

    /// The colour of the pixel under a global point, as sRGB.
    func color(at point: CGPoint) -> NSColor? {
        let x = Int(((point.x - screenFrame.minX) * scale).rounded(.down)), y = Int(((screenFrame.maxY - point.y) * scale).rounded(.down))
        guard x >= 0, y >= 0, x < image.width, y < image.height, let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var data = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return NSColor(srgbRed: CGFloat(data[0]) / 255, green: CGFloat(data[1]) / 255, blue: CGFloat(data[2]) / 255, alpha: 1)
    }
}

/// A window on screen that can be picked in window mode.
struct PickableWindow {
    let id: CGWindowID
    /// Global AppKit coordinates.
    let frame: CGRect
    let owner: String
    var pid: pid_t = 0
    var title: String = ""

    @MainActor var appIcon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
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
                                         owner: info[kCGWindowOwnerName as String] as? String ?? "",
                                         pid: info[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                                         title: info[kCGWindowName as String] as? String ?? ""))
        }
        return result
    }

    /// The app and window under a global point (or the front app), for file names and per-app folders.
    static func context(at point: CGPoint?) -> ScreenshotSettings.NameContext {
        var context = ScreenshotSettings.NameContext()
        if let point, let window = windows().first(where: { $0.frame.contains(point) }) {
            context.app = window.owner
            context.window = window.title.isEmpty ? nil : window.title
        } else {
            context.app = NSWorkspace.shared.frontmostApplication?.localizedName
        }
        return context
    }
}
