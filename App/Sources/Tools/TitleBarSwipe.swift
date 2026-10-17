import AppKit
import ApplicationServices
import FluenceTools
import Observation

/// Swipe with two fingers on a window's title bar and the window snaps the way you swiped: left and right to
/// halves, up to fill the screen, down to put it back. Each direction can be set to any layout.
///
/// The trackpad's scroll gesture is watched through a pass-through event tap (it needs the Accessibility access
/// window management already uses). A gesture only counts when it starts on a title bar; nothing is swallowed, so
/// scrolling everywhere else is untouched.
@MainActor
final class TitleBarSwipe {
    static let shared = TitleBarSwipe()

    static let enabledKey = "windowSwipeEnabled"

    enum Direction: String, CaseIterable, Identifiable {
        case left, right, up, down
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var storageKey: String { "windowSwipe." + rawValue }

        var defaultAction: String {
            switch self {
            case .left: "layout:" + WindowLayout.leftHalf.rawValue
            case .right: "layout:" + WindowLayout.rightHalf.rawValue
            case .up: "layout:" + WindowLayout.maximize.rawValue
            case .down: "minimize"
            }
        }
    }

    /// The pointer must be within this many points of the window's top edge.
    private static let titleBarHeight: CGFloat = 30
    /// How far the fingers travel (in scroll points) before the swipe counts.
    private static let threshold: CGFloat = 70

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var target: (window: AXUIElement, pid: Int32)?
    private var travelled = CGVector.zero
    private var fired = false

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    static func action(for direction: Direction) -> String {
        UserDefaults.standard.string(forKey: direction.storageKey) ?? direction.defaultAction
    }

    // MARK: Lifecycle

    func sync() {
        if isEnabled, tap == nil { start() } else if !isEnabled, tap != nil { stop() }
    }

    private func start() {
        guard AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            // Ordinary mouse-wheel scrolls (no gesture phase) and flick tails are dropped here, off the main actor's path.
            if type == .scrollWheel, event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0
                || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return Unmanaged.passUnretained(event) }
            let swipe = Unmanaged<TitleBarSwipe>.fromOpaque(info).takeUnretainedValue()
            FeatureMeter.shared.time(.windowSwipe) { MainActor.assumeIsolated { swipe.handle(type: type, event: event) } }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil
        tap = nil
        target = nil
    }

    // MARK: Gesture

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.windowSwipe)
            return
        }
        guard type == .scrollWheel, isEnabled, let ns = NSEvent(cgEvent: event) else { return }
        // Only the trackpad's own gesture phases: a mouse wheel or the tail of a flick is ignored.
        guard ns.momentumPhase.isEmpty, !ns.phase.isEmpty else { return }

        if ns.phase.contains(.began) || ns.phase.contains(.mayBegin) {
            travelled = .zero
            fired = false
            target = Self.titleBarWindow(at: event.location)
            return
        }
        if ns.phase.contains(.ended) || ns.phase.contains(.cancelled) {
            target = nil
            fired = false
            return
        }
        guard let target, !fired, ns.phase.contains(.changed) else { return }

        // Normalised to where the fingers went, whichever way "natural scrolling" is set.
        let inverted = ns.isDirectionInvertedFromDevice
        travelled.dx += inverted ? ns.scrollingDeltaX : -ns.scrollingDeltaX
        travelled.dy += inverted ? ns.scrollingDeltaY : -ns.scrollingDeltaY   // positive = fingers moved down

        let absX = abs(travelled.dx), absY = abs(travelled.dy)
        guard max(absX, absY) >= Self.threshold, max(absX, absY) >= 1.4 * min(absX, absY) else { return }
        fired = true
        let direction: Direction = absX > absY ? (travelled.dx > 0 ? .right : .left) : (travelled.dy > 0 ? .down : .up)
        perform(Self.action(for: direction), on: target.window, pid: target.pid)
    }

    private func perform(_ action: String, on window: AXUIElement, pid: Int32) {
        if action == "minimize" {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        } else if action == "restore" {
            WindowManager.restore(window: window, pid: pid)
        } else if action.hasPrefix("layout:"), let layout = WindowLayout(rawValue: String(action.dropFirst(7))) {
            WindowManager.apply(layout, to: window, pid: pid)
        }
    }

    /// The standard window whose title bar is under `point` (top-left origin), if any.
    private static func titleBarWindow(at point: CGPoint) -> (window: AXUIElement, pid: Int32)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        // Climb to the window that holds it.
        for _ in 0..<14 {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXWindowRole { break }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let next = parent else { return nil }
            element = next as! AXUIElement
        }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (subrole as? String) == kAXStandardWindowSubrole else { return nil }

        var position = CGPoint.zero, size = CGSize.zero
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success, let pv = p,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success, let sv = s else { return nil }
        AXValueGetValue(pv as! AXValue, .cgPoint, &position)
        AXValueGetValue(sv as! AXValue, .cgSize, &size)
        let frame = CGRect(origin: position, size: size)
        guard frame.contains(point), point.y - frame.minY <= titleBarHeight else { return nil }

        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return (element, pid)
    }
}
