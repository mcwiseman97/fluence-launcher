import AppKit
import ApplicationServices

/// Keys for the capture tool's own windows (the overlay, the countdown, a preview card under the pointer).
///
/// Those windows don't activate Fluence, and macOS only gives the keyboard to a background app's window after a
/// click or a shortcut aimed at it, so a key like Esc could otherwise land in the app in front. While a handler is
/// registered, an event tap hands key presses to it first; a key it doesn't use goes on as usual. Without
/// Accessibility access the windows still get keys whenever they hold the keyboard themselves.
@MainActor
final class CaptureKeys {
    static let shared = CaptureKeys()

    typealias Handler = (NSEvent) -> Bool
    private var handlers: [(id: UUID, handle: Handler)] = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// Registers a handler that gets key presses before anything else; the newest one is asked first.
    @discardableResult
    func push(_ handle: @escaping Handler) -> UUID {
        let id = UUID()
        handlers.append((id, handle))
        startIfNeeded()
        return id
    }

    func remove(_ id: UUID?) {
        guard let id else { return }
        handlers.removeAll { $0.id == id }
        if handlers.isEmpty { stop() }
    }

    private func startIfNeeded() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else { NSLog("CaptureKeys: no Accessibility access; keys go to the window that holds the keyboard"); return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<CaptureKeys>.fromOpaque(info).takeUnretainedValue()
            let swallow = FeatureMeter.shared.time(.screenshot) { MainActor.assumeIsolated { keys.handle(type: type, event: event) } }
            return swallow ? nil : Unmanaged.passUnretained(event)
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
    }

    /// True when a handler used the key, so it goes no further.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == .keyDown, let key = NSEvent(cgEvent: event) else { return false }
        for handler in handlers.reversed() where handler.handle(key) { return true }
        return false
    }
}
