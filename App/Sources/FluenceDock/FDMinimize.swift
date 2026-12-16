import AppKit
import ApplicationServices
import QuartzCore

/// Minimize Into Dock: the window is captured, flies into its app's dock icon, and is minimized behind the animation.
@MainActor
final class FDMinimize {
    private var overlay: NSPanel?
    private var swallowUp = false
    private var flying = false
    var isAnimating: Bool { flying }

    private var s: FDSettings { FDStore.shared.s }
    var enabled: Bool { s.minimizeIntoDock }

    // MARK: Interception (called from the event tap)

    /// Command-M on the front app's focused window.
    func interceptKey(code: Int, flags: CGEventFlags) -> Bool {
        guard enabled, code == 46, flags.contains(.maskCommand), !flags.contains(.maskShift), !flags.contains(.maskAlternate),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let w = FDWindowService.focusedWindow(of: app), !w.minimized else { return false }
        minimize(w)
        return true
    }

    /// A click on a window's yellow button.
    func interceptMouseDown(at p: CGPoint) -> Bool {
        guard enabled else { return false }
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success, let el else { return false }
        var sub: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub)
        guard (sub as? String) == (kAXMinimizeButtonSubrole as String) else { return false }
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &win) == .success, let win,
              let w = FDWindowService.window(from: win as! AXUIElement) else { return false }
        swallowUp = true
        minimize(w)
        return true
    }

    func interceptMouseUp() -> Bool {
        if swallowUp { swallowUp = false; return true }
        return false
    }

    // MARK: Animation

    /// Minimizes `w`, flying it into its app's icon when that icon is on the dock.
    func minimize(_ w: FDWindow) {
        guard let icon = FDController.shared.iconRect(forPID: w.pid) else { FDWindowService.toggleMinimize(w); return }
        Task { @MainActor in
            let image = await FDWindowService.capture(w, scale: 1, quality: .medium) ?? FDWindowService.cached(w.id, maxAge: 3600)
            guard let image else { FDWindowService.toggleMinimize(w); return }
            fly(image: image, from: cocoaRect(w.frame), to: icon, reverse: false) { }
            flying = true
            FDWindowService.toggleMinimize(w)
            flying = false
        }
    }

    /// The window comes back out of its icon.
    func restore(_ w: FDWindow) {
        guard enabled, let icon = FDController.shared.iconRect(forPID: w.pid), let image = FDWindowService.cached(w.id, maxAge: 36000) else { return }
        fly(image: image, from: cocoaRect(w.frame), to: icon, reverse: true) { }
    }

    private func cocoaRect(_ r: CGRect) -> NSRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    private func fly(image: NSImage, from: NSRect, to icon: NSRect, reverse: Bool, done: @escaping () -> Void) {
        overlay?.orderOut(nil)
        let panel = NSPanel(contentRect: NSScreen.screens.first?.frame ?? .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 4)
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let host = NSView(frame: panel.frame)
        host.wantsLayer = true
        panel.contentView = host
        let screenH = panel.frame.height
        let layer = CALayer()
        layer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        layer.contentsGravity = .resize
        layer.bounds = CGRect(origin: .zero, size: from.size)
        layer.cornerRadius = 10
        layer.masksToBounds = true
        layer.position = CGPoint(x: from.midX, y: from.midY)
        host.layer?.addSublayer(layer)
        panel.orderFrontRegardless()
        overlay = panel

        let target = CGPoint(x: icon.midX, y: icon.midY)
        let start = CGPoint(x: from.midX, y: from.midY)
        let duration = 0.5 / max(0.4, s.animationSpeed)
        let curve = CAMediaTimingFunction(controlPoints: 0.55, 0.05, 0.75, 0.45)
        func anim(_ key: String, _ a: Any, _ b: Any) -> CABasicAnimation {
            let x = CABasicAnimation(keyPath: key)
            x.fromValue = reverse ? b : a
            x.toValue = reverse ? a : b
            x.duration = duration
            x.timingFunction = reverse ? CAMediaTimingFunction(name: .easeOut) : curve
            x.fillMode = .both
            x.isRemovedOnCompletion = false
            return x
        }
        let endScaleX = max(0.04, icon.width / max(from.width, 1))
        let endScaleY = max(0.04, icon.height / max(from.height, 1))
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                panel.orderOut(nil)
                if self?.overlay === panel { self?.overlay = nil }
                done()
            }
        }
        layer.add(anim("position", start, target), forKey: "p")
        layer.add(anim("transform.scale.x", 1, endScaleX), forKey: "sx")
        layer.add(anim("transform.scale.y", 1, endScaleY), forKey: "sy")
        layer.add(anim("opacity", 1, 0.25), forKey: "o")
        CATransaction.commit()
        _ = screenH
    }
}
