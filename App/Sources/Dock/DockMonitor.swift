import AppKit
import ApplicationServices
import Observation

/// Where the macOS Dock is, read from its accessibility list. The Dock changes size when apps are added or
/// removed, so this is polled while the Dock bar is on.
@MainActor
@Observable
final class DockMonitor {
    static let shared = DockMonitor()

    enum Orientation: String { case bottom, left, right }

    /// The Dock's tile area in screen coordinates (origin bottom-left), or nil when it can't be read.
    private(set) var frame: CGRect?
    private(set) var orientation = Orientation.bottom
    /// True while the Dock is auto-hidden and currently off screen.
    private(set) var isHiddenAway = false
    private(set) var needsAccessibility = false
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var interval: TimeInterval = 0.3
    @ObservationIgnored private var pollCount = 0

    /// The 60 Hz pace is only for a Dock that really slides in and out. When the Fluence Dock is on it hides the macOS
    /// Dock by turning auto-hide on, which must not leave this poll running flat out all day.
    private static var followsAutoHide: Bool {
        guard UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "autohide") ?? false else { return false }
        return !FluenceDockController.shared.isEnabled
    }

    func start() {
        guard timer == nil else { return }
        poll()
        scheduleTimer()
    }

    /// An auto-hiding Dock slides in and out, so the bar has to follow it frame by frame; a fixed Dock only
    /// changes when apps come and go.
    private func scheduleTimer() {
        timer?.invalidate()
        let autohides = Self.followsAutoHide
        interval = autohides ? 1.0 / 60.0 : 0.3
        timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            FeatureMeter.shared.time(.dockBar) { MainActor.assumeIsolated { self?.poll() } }
        }
        timer?.tolerance = interval * 0.2
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        pollCount += 1
        // Re-check the auto-hide setting about once a second so toggling it in System Settings takes effect.
        if pollCount % Int(max(1, 1 / interval)) == 0 {
            let autohides = Self.followsAutoHide
            if autohides != (interval < 0.1) { scheduleTimer() }
        }
        let defaults = UserDefaults(suiteName: "com.apple.dock")
        let newOrientation = Orientation(rawValue: defaults?.string(forKey: "orientation") ?? "bottom") ?? .bottom
        guard AXIsProcessTrusted() else {
            update(frame: nil, orientation: newOrientation, hidden: false, needsAccessibility: true)
            return
        }
        guard let dock = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.dock" }) else {
            update(frame: nil, orientation: newOrientation, hidden: false, needsAccessibility: false)
            return
        }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &children) == .success,
              let list = (children as? [AXUIElement])?.first(where: { element in
                  var role: CFTypeRef?
                  AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                  return (role as? String) == "AXList"
              })
        else {
            update(frame: nil, orientation: newOrientation, hidden: false, needsAccessibility: false)
            return
        }
        var position = CGPoint.zero, size = CGSize.zero
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(list, kAXPositionAttribute as CFString, &value) == .success, let value {
            AXValueGetValue(value as! AXValue, .cgPoint, &position)
        }
        if AXUIElementCopyAttributeValue(list, kAXSizeAttribute as CFString, &value) == .success, let value {
            AXValueGetValue(value as! AXValue, .cgSize, &size)
        }
        guard size.width > 0, size.height > 0 else {
            update(frame: nil, orientation: newOrientation, hidden: false, needsAccessibility: false)
            return
        }
        // Accessibility uses a top-left origin on the primary display; AppKit's is bottom-left.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appKit = CGRect(x: position.x, y: primaryHeight - position.y - size.height, width: size.width, height: size.height)
        // An auto-hidden Dock parks itself just past its screen edge.
        let screen = NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).intersects(appKit) } ?? NSScreen.main
        let visibleHeight = screen.map { appKit.intersection($0.frame).height } ?? appKit.height
        _ = visibleHeight
        update(frame: appKit, orientation: newOrientation, hidden: false, needsAccessibility: false)
    }

    private func update(frame new: CGRect?, orientation newOrientation: Orientation, hidden: Bool, needsAccessibility needs: Bool) {
        let changed = new != frame || newOrientation != orientation || hidden != isHiddenAway || needs != needsAccessibility
        frame = new
        orientation = newOrientation
        isHiddenAway = hidden
        needsAccessibility = needs
        if changed { onChange?() }
    }
}
