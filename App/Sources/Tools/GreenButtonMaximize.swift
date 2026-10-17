import AppKit
import ApplicationServices
import FluenceTools
import os

/// Makes a click on a window's green button maximize the window instead of entering full screen.
///
/// The click is caught before the app sees it (a click tap, which needs the Accessibility access window
/// management already uses), checked against the element under the pointer, and, if it is the green button of a
/// window that isn't already full screen, swallowed and answered with a Maximize. Hold ⇧ to get the normal
/// full-screen behaviour. Every other click is passed through untouched.
@MainActor
final class GreenButtonMaximize {
    static let shared = GreenButtonMaximize()

    nonisolated static let enabledKey = "greenButtonMaximizes"

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var pending: (window: AXUIElement, pid: Int32)?
    private var routed = false
    private var tapRunning: Bool { routed || tap != nil }
    /// The window whose green button was pressed, held between mouse-down and mouse-up. Touched from the router thread.
    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (window: AXUIElement, pid: Int32)?
        func set(_ new: (window: AXUIElement, pid: Int32)?) { lock.lock(); value = new; lock.unlock() }
        func take() -> (window: AXUIElement, pid: Int32)? { lock.lock(); defer { lock.unlock() }; let v = value; value = nil; return v }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value != nil }
    }
    private let held = Pending()
    private let heldOwn = Pending()

    /// Whether the window under the pointer belongs to this app. Reads only the event and the window server's list, so
    /// it is safe on any thread.
    nonisolated static func enabledAndPlain(_ event: CGEvent) -> Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true) && !event.flags.contains(.maskShift)
    }

    nonisolated static func isOwnWindow(_ event: CGEvent) -> Bool {
        // The window the event says is under the pointer...
        if let field = CGEventField(rawValue: 91) {
            let number = event.getIntegerValueField(field)
            if number > 0,
               let info = CGWindowListCreateDescriptionFromArray([NSNumber(value: number)] as CFArray) as? [[String: Any]],
               let pid = info.first?[kCGWindowOwnerPID as String] as? Int32, pid == getpid() { return true }
        }
        // ...and, separately, the frontmost window that contains the point, so a window the first check misses (one of
        // this app's overlays or panels) can never be looked up from the router's thread.
        return topWindowOwner(at: event.location) == getpid()
    }

    /// The process that owns the frontmost on-screen window containing `point` (top-left origin), if any.
    nonisolated static func topWindowOwner(at point: CGPoint) -> Int32? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  CGRect(x: x, y: y, width: w, height: h).contains(point) else { continue }
            return info[kCGWindowOwnerPID as String] as? Int32
        }
        return nil
    }

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func sync() {
        if isEnabled, !tapRunning { start() } else if !isEnabled, tapRunning { stop() }
    }

    private func start() {
        guard AXIsProcessTrusted() else { return }
        if InputRouter.isEnabled {
            let held = held
            let heldOwn = heldOwn
            // Clicks on other apps' windows: the Accessibility lookup runs on the router's own thread (cut off after
            // 150 ms). It must never run there for this app's own windows: answering would build SwiftUI views off the
            // main thread, so those clicks are handled by a second client on the main thread.
            let others = InputRouter.Client(
                id: "green-button", priority: 40,
                wants: { type, event in
                    switch type {
                    case .leftMouseDown: return Self.enabledAndPlain(event) && !Self.isOwnWindow(event)
                    case .leftMouseUp: return held.isSet
                    default: return false
                    }
                },
                handle: { _, _ in true },
                inline: { type, event in
                    FeatureMeter.shared.time(.greenButton) {
                        switch type {
                        case .leftMouseDown:
                            // Only ever ask another process: if the window under the pointer isn't clearly someone
                            // else's, the click is left alone.
                            guard let owner = GreenButtonMaximize.topWindowOwner(at: event.location), owner != getpid(),
                                  let target = GreenButtonMaximize.greenButtonWindow(at: event.location, owner: owner) else { return true }
                            held.set(target)
                            return false
                        case .leftMouseUp:
                            guard let target = held.take() else { return true }
                            nonisolated(unsafe) let window = target.window
                            let pid = target.pid
                            DispatchQueue.main.async { MainActor.assumeIsolated { WindowManager.apply(.maximize, to: window, pid: pid) } }
                            return false
                        default:
                            return true
                        }
                    }
                },
                tapWasDisabled: { FeatureMeter.shared.noteTapDisabled(.greenButton); held.set(nil); heldOwn.set(nil) })
            let own = InputRouter.Client(
                id: "green-button-own", priority: 41,
                wants: { type, event in
                    switch type {
                    case .leftMouseDown: return Self.enabledAndPlain(event) && Self.isOwnWindow(event)
                    case .leftMouseUp: return heldOwn.isSet
                    default: return false
                    }
                },
                handle: { type, event in
                    FeatureMeter.shared.time(.greenButton) {
                        switch type {
                        case .leftMouseDown:
                            guard let target = GreenButtonMaximize.greenButtonWindow(at: event.location) else { return true }
                            heldOwn.set(target)
                            return false
                        case .leftMouseUp:
                            guard let target = heldOwn.take() else { return true }
                            WindowManager.apply(.maximize, to: target.window, pid: target.pid)
                            return false
                        default:
                            return true
                        }
                    }
                },
                tapWasDisabled: {})
            if InputRouter.shared.register(others), InputRouter.shared.register(own) { routed = true }
            return
        }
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
        if routed { InputRouter.shared.unregister("green-button"); InputRouter.shared.unregister("green-button-own"); routed = false }
        held.set(nil)
        heldOwn.set(nil)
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
            FeatureMeter.shared.noteTapDisabled(.greenButton)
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
    /// `owner`: when the lookup runs off the main thread, the one process whose window is under the pointer. The question
    /// is then put to that process alone, so it can never be answered by this app's own views from the wrong thread.
    nonisolated static func greenButtonWindow(at point: CGPoint, owner: Int32? = nil) -> (window: AXUIElement, pid: Int32)? {
        var hit: AXUIElement?
        // A hung app must not hold up the click: give up on the lookup after a fraction of a second.
        let target = owner.map { AXUIElementCreateApplication($0) } ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(target, 0.15)
        guard AXUIElementCopyElementAtPosition(target, Float(point.x), Float(point.y), &hit) == .success,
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
