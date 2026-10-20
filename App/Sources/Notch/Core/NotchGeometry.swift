import AppKit

/// Where the notch is on a screen. On a display with a camera housing it is the housing itself; on any other display
/// Fluence draws its own notch, the height of the menu bar, at the top center.
struct NotchMetrics: Equatable {
    var screenFrame: CGRect
    var hasHardwareNotch: Bool
    /// The notch (real or drawn) in its resting size.
    var notchSize: CGSize
    var displayID: CGDirectDisplayID
    /// Moves everything sideways from the screen's center, from the alignment settings.
    var centerOffset: CGFloat = 0
    /// A display with no camera housing gets a floating pill instead of a drawn notch.
    var isPill = false
    /// How far below the top edge of the screen the pill floats (always 0 for a notch).
    var topOffset: CGFloat = 0
    /// Identifies the display across reconnects, for the per-display alignment settings.
    var displayKey = ""

    var centerX: CGFloat { screenFrame.midX + centerOffset }

    /// The fixed canvas the notch window covers. The black shape grows and shrinks inside it.
    static let canvasSize = CGSize(width: 780, height: 480)
    /// The size of the open dashboard.
    static let expandedSize = CGSize(width: 700, height: 360)
    /// The navigation pill that floats just under the open notch, and the gap between them.
    static let pillHeight: CGFloat = 40
    static let pillGap: CGFloat = 6
    /// How far the collapsed strip reaches past each side of the notch when it has something to show.
    static let wingWidth: CGFloat = 78
    /// The extra height the strip grows by when the pointer rests on it.
    static let peekHeight: CGFloat = 54

    var notchRectOnScreen: CGRect {
        CGRect(x: centerX - notchSize.width / 2, y: screenFrame.maxY - topOffset - notchSize.height,
               width: notchSize.width, height: notchSize.height)
    }

    /// The window's frame: centered on the notch, flush with the top of the screen.
    var canvasFrame: CGRect {
        CGRect(x: (centerX - Self.canvasSize.width / 2).rounded(), y: screenFrame.maxY - Self.canvasSize.height,
               width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    /// A rectangle of `size` hanging from the top center of the screen.
    func topCenteredRect(_ size: CGSize) -> CGRect {
        CGRect(x: centerX - size.width / 2, y: screenFrame.maxY - topOffset - size.height, width: size.width, height: size.height)
    }

    /// The measured notch with the alignment settings applied.
    @MainActor
    static func measure(_ screen: NSScreen) -> NotchMetrics {
        var metrics = measureRaw(screen)
        let prefs = NotchPreferences.shared
        metrics.isPill = !metrics.hasHardwareNotch && prefs.data.pillOnFlatDisplays
        metrics.displayKey = displayKey(for: metrics.displayID)
        let alignment = prefs.alignment(forDisplay: metrics.displayKey, isPill: metrics.isPill)
        if metrics.isPill {
            // A small floating capsule: a clock's width, a little shorter than the menu bar.
            let band = metrics.notchSize.height
            let pillHeight = max(min(band - 2, 30), 22)
            metrics.notchSize = CGSize(width: pillRestingWidth, height: pillHeight)
            // Unless the user chose a distance, the pill sits centered in the menu bar band, clear of window content.
            metrics.topOffset = (alignment.vertical ?? max((band - pillHeight) / 2, 0)).rounded()
        }
        metrics.notchSize.width = max((metrics.notchSize.width + alignment.width).rounded(), 60)
        metrics.notchSize.height = max((metrics.notchSize.height + alignment.height).rounded(), 16)
        metrics.centerOffset = alignment.center.rounded()
        return metrics
    }

    /// The pill's resting width, before the alignment setting.
    static let pillRestingWidth: CGFloat = 92

    /// A stable name for a display, so its alignment survives reconnecting it.
    static func displayKey(for id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) as String? else { return String(id) }
        return string
    }

    @MainActor
    static func measureRaw(_ screen: NSScreen) -> NotchMetrics {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let top = screen.safeAreaInsets.top
        if top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            if width > 40 {
                return NotchMetrics(screenFrame: screen.frame, hasHardwareNotch: true,
                                    notchSize: CGSize(width: width.rounded(), height: top.rounded()), displayID: displayID)
            }
        }
        // No housing: match the menu bar's height so the drawn notch lines up with it.
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let height = max(min(menuBar > 0 ? menuBar : NSStatusBar.system.thickness, 38), 24)
        return NotchMetrics(screenFrame: screen.frame, hasHardwareNotch: false,
                            notchSize: CGSize(width: 190, height: height.rounded()), displayID: displayID)
    }

    /// The screen the notch belongs on for `choice`.
    @MainActor
    static func screen(for choice: NotchDisplayChoice) -> NSScreen? {
        let screens = NSScreen.screens
        switch choice {
        case .automatic:
            return screens.first { $0.safeAreaInsets.top > 0 } ?? screens.first
        case .main:
            return screens.first
        case .pointer:
            let point = NSEvent.mouseLocation
            return screens.first { $0.frame.contains(point) } ?? screens.first
        }
    }
}
