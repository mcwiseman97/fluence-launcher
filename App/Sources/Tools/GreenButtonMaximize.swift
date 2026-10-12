import AppKit
import ApplicationServices
import FluenceTools

/// Makes a click on a window's green button maximize the window instead of entering full screen.
///
/// The click is caught before the app sees it (a click tap, which needs the Accessibility access window
/// management already uses), checked against the element under the pointer, and, if it is the green button of a
/// window that isn't already full screen, swallowed and answered with a Maximize. Hold ⇧ to get the normal
/// full-screen behaviour. Every other click is passed through untouched.
@MainActor
final class GreenButtonMaximize {
    static let shared = GreenButtonMaximize()

    static let enabledKey = "greenButtonMaximizes"

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var pending: (window: AXUIElement, pid: Int32)?

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func sync() {
        if isEnabled, tap == nil { start() } else if !isEnabled, tap != nil { stop() }
    }

    private func start() {
        guard AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<GreenButtonMaximize>.fromOpaque(info).takeUnretainedValue()
            let pass = FeatureMeter.shared.time(.greenButton) { MainActor.assumeIsolated { service.handle(type: type, event: event) } }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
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
        pending = nil
    }

    /// Returns true to let the event through, false to swallow it.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        case .leftMouseDown:
            guard isEnabled, !event.flags.contains(.maskShift) else { return true }
            guard let target = Self.greenButtonWindow(at: event.location) else { return true }
            pending = target
            return false
        case .leftMouseUp:
            guard let target = pending else { return true }
            pending = nil
            WindowManager.apply(.maximize, to: target.window, pid: target.pid)
            return false
        default:
            return true
        }
    }

    /// The window whose green button is under `point` (top-left origin), unless it is already full screen.
    private static func greenButtonWindow(at point: CGPoint) -> (window: AXUIElement, pid: Int32)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let element = hit else { return nil }
        var role: CFTypeRef?, subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (role as? String) == kAXButtonRole,
              let sub = subrole as? String, sub == kAXFullScreenButtonSubrole || sub == kAXZoomButtonSubrole else { return nil }
        var parent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
              let window = parent else { return nil }
        let windowElement = window as! AXUIElement
        // Already full screen: the green button then leaves full screen, which is left alone.
        var fullScreen: CFTypeRef?
        if AXUIElementCopyAttributeValue(windowElement, "AXFullScreen" as CFString, &fullScreen) == .success,
           (fullScreen as? Bool) == true { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(windowElement, &pid)
        return (windowElement, pid)
    }
}
