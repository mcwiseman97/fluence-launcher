import AppKit
import SwiftUI

/// The one motion system. Every animation in the dock, its panels and the settings window uses a token from here, so
/// the same kind of movement always feels the same. Reduce Motion (system setting) turns all of it off.
enum FDMotion {
    /// True when macOS asks apps to reduce motion.
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Durations (AppKit fades)
    /// A panel (preview, switcher, widget, Control Center) fading in.
    static let panelIn: TimeInterval = 0.14
    /// The same panel fading out: a touch quicker, so closing never feels slower than opening.
    static let panelOut: TimeInterval = 0.10
    /// An open panel moving and resizing for another app.
    static let panelMove: TimeInterval = 0.18
    /// Time the pointer must rest on an icon before its preview opens, and the grace period before it closes.
    static let hoverOpenDelay: TimeInterval = 0.12
    static let hoverCloseGrace: TimeInterval = 0.18

    // MARK: SwiftUI animations
    /// Magnification entering and leaving (speed scales it).
    static func magnify(speed: Double = 1) -> Animation? { reduced ? nil : .spring(response: 0.20 / max(0.4, speed), dampingFraction: 0.82) }
    /// The Bounce magnification mode.
    static func bounce(speed: Double = 1) -> Animation? { reduced ? nil : .spring(response: 0.34 / max(0.4, speed), dampingFraction: 0.52) }
    /// Tiles reordering, appearing or disappearing.
    static var reorder: Animation? { reduced ? nil : .spring(response: 0.30, dampingFraction: 0.80) }
    /// The shelf opening and closing.
    static var shelf: Animation? { reduced ? nil : .spring(response: 0.46, dampingFraction: 0.86) }
    /// A control being pressed or released.
    static var press: Animation? { reduced ? nil : .spring(response: 0.25, dampingFraction: 0.70) }
    /// A selection changing (a highlighted card or option).
    static var select: Animation? { reduced ? nil : .spring(response: 0.25, dampingFraction: 0.85) }
    /// Hover highlights.
    static var hover: Animation? { reduced ? nil : .easeOut(duration: 0.12) }
    /// An icon hopping when its app launches.
    static var launchBounce: Animation? { reduced ? nil : .interpolatingSpring(stiffness: 220, damping: 9) }
}

extension NSWindow {
    /// Fades the window in with the shared timing. Already-visible windows are left alone.
    func fdFadeIn(enabled: Bool = true) {
        guard !isVisible else { return }
        alphaValue = 0
        orderFrontRegardless()
        let d = (enabled && !FDMotion.reduced) ? FDMotion.panelIn : 0
        NSAnimationContext.runAnimationGroup { $0.duration = d; animator().alphaValue = 1 }
    }

    /// Fades the window out with the shared timing, then removes it from the screen.
    func fdFadeOut(enabled: Bool = true, completion: (@MainActor () -> Void)? = nil) {
        let d = (enabled && !FDMotion.reduced) ? FDMotion.panelOut : 0
        if d == 0 { orderOut(nil); completion?(); return }
        NSAnimationContext.runAnimationGroup { $0.duration = d; animator().alphaValue = 0 }
        // Removed on a timer rather than from the animation's completion handler, which is not guaranteed to run for
        // a non-key panel; a window that was shown again in the meantime (alpha back up) is left alone.
        DispatchQueue.main.asyncAfter(deadline: .now() + d + 0.03) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.alphaValue < 0.05 else { return }
                self.orderOut(nil)
                self.alphaValue = 1
                completion?()
            }
        }
    }
}
