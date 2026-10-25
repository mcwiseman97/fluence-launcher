import AppKit
import ApplicationServices

/// One menu bar icon, as Accessibility reports it. macOS 27 draws the whole bar as a single window, so the
/// owning app's own `AXExtrasMenuBar` is the only place an icon, its owner and its position can be read together.
struct BarberItem: Identifiable, Hashable, Sendable {
    /// The owning app's bundle identifier, with `#2`, `#3`… for an app that has several icons.
    let id: String
    let bundleID: String
    let name: String
    let pid: pid_t
    /// Where the icon was when it was read (screen points, origin top-left). Only trustworthy while the icon is shown.
    let frame: CGRect
    let isSystem: Bool
}

/// Where an icon sits relative to Barber's own items.
enum BarberZone: String, CaseIterable, Identifiable, Sendable {
    case shown, byPosition, alwaysHidden
    var id: String { rawValue }
}

struct BarberSnapshot: Sendable {
    var items: [BarberItem] = []
    var chevron: CGRect?
    var divider: CGRect?
    var alwaysDivider: CGRect?
    /// True when the item made as the chevron sits left of the one made as the divider. `chevron` and `divider` above
    /// are by position (the right one is the chevron), so either order works.
    var swapped = false
}

/// Reads and rearranges the menu bar through Accessibility.
enum BarberScanner {
    static let chevronIdentifier = "barber-chevron"
    static let dividerIdentifier = "barber-divider"
    static let alwaysIdentifier = "barber-always-divider"

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of element: AXUIElement) -> CGRect {
        var point = CGPoint.zero, size = CGSize.zero
        if let value = attribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            AXValueGetValue(value as! AXValue, .cgPoint, &point)
        }
        if let value = attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            AXValueGetValue(value as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: point, size: size)
    }

    /// Every icon of every running app, plus Barber's own three items. Needs Accessibility; empty without it.
    static func scan() -> BarberSnapshot {
        var snapshot = BarberSnapshot()
        guard AXIsProcessTrusted() else { return snapshot }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy != .prohibited || app.bundleIdentifier == "com.apple.MenuBarAgent" {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.3)
            guard let bar = attribute(element, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
                  let kids = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            let bundleID = app.bundleIdentifier ?? "pid.\(app.processIdentifier)"
            for (index, kid) in kids.enumerated() {
                let rect = frame(of: kid)
                let identifier = attribute(kid, kAXIdentifierAttribute) as? String ?? ""
                if app.processIdentifier == ownPID {
                                        func leftmost(_ current: CGRect?) -> CGRect { current.map { $0.minX <= rect.minX ? $0 : rect } ?? rect }
                    if identifier == chevronIdentifier { snapshot.chevron = rect; continue }
                    if identifier.hasPrefix(dividerIdentifier) { snapshot.divider = leftmost(snapshot.divider); continue }
                    if identifier.hasPrefix(alwaysIdentifier) { snapshot.alwaysDivider = leftmost(snapshot.alwaysDivider); continue }
                }
                guard rect.width > 0 else { continue }
                let isSystem = bundleID == "com.apple.MenuBarAgent" || bundleID == "com.apple.controlcenter" || bundleID == "com.apple.systemuiserver"
                var name = app.localizedName ?? bundleID
                var id = index == 0 ? bundleID : "\(bundleID)#\(index + 1)"
                if isSystem {
                    // Apple's own icons are hosting views; the icon itself is the child inside.
                    let inner = (attribute(kid, kAXChildrenAttribute) as? [AXUIElement])?.first
                    func text(_ name: String) -> String? {
                        for element in [kid, inner].compactMap({ $0 }) {
                            if let value = attribute(element, name) as? String, !value.isEmpty { return value }
                        }
                        return nil
                    }
                    guard let label = text(kAXDescriptionAttribute) ?? text(kAXTitleAttribute) ?? text(kAXIdentifierAttribute) else { continue }
                    name = label
                    id = "system:" + (text(kAXIdentifierAttribute) ?? label)
                }
                // An icon macOS has dropped from the bar (no room) reports a position off the screen's left edge.
                guard rect.minX >= 0 else { continue }
                snapshot.items.append(BarberItem(id: id, bundleID: bundleID, name: name, pid: app.processIdentifier, frame: rect, isSystem: isSystem))
            }
        }
        if let made = snapshot.chevron, let other = snapshot.divider, other.minX >= 0, made.minX >= 0 {
            snapshot.swapped = made.minX < other.minX
            if snapshot.swapped { snapshot.chevron = other; snapshot.divider = made }
        }
        snapshot.items.sort { $0.frame.minX < $1.frame.minX }
        return snapshot
    }

    /// Clicks an icon through Accessibility; the app opens its own menu under it.
    static func press(_ item: BarberItem) -> Bool {
        let element = AXUIElementCreateApplication(item.pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        guard let bar = attribute(element, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let kids = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        let target = kids.first { abs(frame(of: $0).minX - item.frame.minX) < 3 || abs(frame(of: $0).midX - item.frame.midX) < 3 }
            ?? kids.first { frame(of: $0).width > 0 }
        guard let target else { return false }
        if AXUIElementPerformAction(target, kAXPressAction as CFString) == .success { return true }
        // Apple's icons take the press on the item inside their hosting view.
        if let inner = (attribute(target, kAXChildrenAttribute) as? [AXUIElement])?.first {
            return AXUIElementPerformAction(inner, kAXPressAction as CFString) == .success
        }
        return false
    }

    /// Command-drags an icon so it lands where the pointer is let go: the way macOS itself reorders menu bar icons.
    @MainActor static func commandDrag(from start: CGPoint, to end: CGPoint) async {
        let saved = CGEvent(source: nil)?.location ?? start
        // The pointer has to travel along the bar for macOS to treat this as a drag. Hide it for the half second this
        // takes and put it back exactly where it was, so nothing is seen to move.
        NSCursor.hide()
        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            CGWarpMouseCursorPosition(saved)
            CGAssociateMouseAndMouseCursorPosition(1)
            CGDisplayShowCursor(CGMainDisplayID())
            NSCursor.unhide()
        }
        func post(_ type: CGEventType, _ point: CGPoint) {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
        }
        post(.leftMouseDown, start)
        try? await Task.sleep(for: .milliseconds(60))
        let steps = 24
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y))
            try? await Task.sleep(for: .milliseconds(14))
        }
        try? await Task.sleep(for: .milliseconds(80))
        post(.leftMouseUp, end)
        try? await Task.sleep(for: .milliseconds(120))
    }

    /// True while any app's menu is open under the menu bar (menus sit at the pop-up window level).
    static func menuIsOpen() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowLayer as String] as? Int) == 101 }
    }
}
