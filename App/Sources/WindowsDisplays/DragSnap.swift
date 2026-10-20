import AppKit
import ApplicationServices
import FluenceTools
import SwiftUI

/// Drag a window by its title bar to a screen edge or corner and a preview shows where it will land; letting go
/// snaps it there. Left and right edges make halves, the top edge maximizes, corners make quarters.
@MainActor
final class DragSnap {
    static let shared = DragSnap()
    static let enabledKey = "dragSnapEnabled"

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    private var monitors: [Any] = []
    private var window: AXUIElement?
    private var pid: pid_t = 0
    private var startPoint = NSPoint.zero
    private var moved = false
    private var zone: WindowLayout?
    private var targetFrame: NSRect = .zero
    private var preview: NSPanel?

    func sync() {
        let wanted = isEnabled && AXIsProcessTrusted()
        if wanted, monitors.isEmpty { install() } else if !wanted, !monitors.isEmpty { uninstall() }
    }

    private func install() {
        let down = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            FeatureMeter.shared.time(.dragSnap) { MainActor.assumeIsolated { self?.mouseDown() } }
        }
        let drag = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            FeatureMeter.shared.time(.dragSnap) { MainActor.assumeIsolated { self?.mouseDragged() } }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            FeatureMeter.shared.time(.dragSnap) { MainActor.assumeIsolated { self?.mouseUp() } }
        }
        monitors = [down, drag, up].compactMap { $0 }
    }

    private func uninstall() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        reset()
    }

    private func reset() {
        window = nil
        moved = false
        zone = nil
        hidePreview()
    }

    // MARK: Events

    /// Remembers the window when the press lands on a title bar (the top strip of a standard window).
    private func mouseDown() {
        reset()
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(mouse.x), Float(primaryHeight - mouse.y), &hit) == .success,
              var element = hit else { return }
        // Climb to the window that owns whatever was hit.
        for _ in 0..<12 {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXWindowRole as String { break }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success, let next = parent else { return }
            element = next as! AXUIElement
        }
        var role: CFTypeRef?, subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (role as? String) == kAXWindowRole as String, (subrole as? String) == kAXStandardWindowSubrole as String else { return }
        var positionRef: CFTypeRef?
        var position = CGPoint.zero
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              let value = positionRef, AXValueGetValue(value as! AXValue, .cgPoint, &position) else { return }
        // The press has to be in the title bar strip.
        guard (primaryHeight - mouse.y) - position.y <= 40 else { return }
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        guard owner != ProcessInfo.processInfo.processIdentifier else { return }
        window = element
        pid = owner
        startPoint = mouse
    }

    private func mouseDragged() {
        guard window != nil else { return }
        let mouse = NSEvent.mouseLocation
        if !moved {
            guard hypot(mouse.x - startPoint.x, mouse.y - startPoint.y) > 8 else { return }
            moved = true
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = screen.frame
        let edge: CGFloat = 6, corner: CGFloat = 90
        let nearLeft = mouse.x <= frame.minX + edge, nearRight = mouse.x >= frame.maxX - edge
        let nearTop = mouse.y >= frame.maxY - edge
        let inTopBand = mouse.y >= frame.maxY - corner, inBottomBand = mouse.y <= frame.minY + corner
        var layout: WindowLayout?
        if nearLeft || nearRight {
            let left = nearLeft
            if inTopBand { layout = left ? .topLeft : .topRight }
            else if inBottomBand { layout = left ? .bottomLeft : .bottomRight }
            else { layout = left ? .leftHalf : .rightHalf }
        } else if nearTop {
            let inLeft = mouse.x <= frame.minX + corner, inRight = mouse.x >= frame.maxX - corner
            layout = inLeft ? .topLeft : (inRight ? .topRight : .maximize)
        }
        guard layout != zone else { return }
        zone = layout
        if let layout {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let visible = screen.dockClearFrame
            let area = CGRect(x: visible.minX, y: primaryHeight - visible.maxY, width: visible.width, height: visible.height)
            let target = layout.frame(in: area)
            // Back to AppKit coordinates for the preview.
            targetFrame = NSRect(x: target.minX, y: primaryHeight - target.maxY, width: target.width, height: target.height)
            showPreview(targetFrame)
        } else {
            hidePreview()
        }
    }

    private func mouseUp() {
        defer { reset() }
        guard moved, let window, let layout = zone else { return }
        // The system finishes its own drag first; then the window goes where the preview showed.
        let target = window
        let owner = pid
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            MainActor.assumeIsolated { WindowManager.apply(layout, to: target, pid: owner) }
        }
    }

    // MARK: Preview

    private func showPreview(_ frame: NSRect) {
        let inset = frame.insetBy(dx: 6, dy: 6)
        if preview == nil {
            let panel = NSPanel(contentRect: inset, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            let host = NSHostingView(rootView:
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.16))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.65), lineWidth: 2))
                    .padding(1)
                    .ignoresSafeArea())
            host.frame = NSRect(origin: .zero, size: inset.size)
            panel.contentView = host
            panel.alphaValue = 0
            panel.setFrame(inset, display: false)
            panel.orderFrontRegardless()
            preview = panel
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; panel.animator().alphaValue = 1 }
        } else if let preview {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                preview.animator().setFrame(inset, display: true)
            }
        }
    }

    private func hidePreview() {
        guard let panel = preview else { return }
        preview = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }
}
