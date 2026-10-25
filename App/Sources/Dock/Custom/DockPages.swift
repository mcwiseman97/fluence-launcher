import AppKit
import SwiftUI

// Pages on the Fluence Dock: a two-finger swipe up or down over the dock turns to another dock of tiles, like a
// carousel. The glass eases to the new page's width as the tiles swap.

/// The dock's hosting view, which hears two-finger scrolling over the dock.
final class FluenceDockHost: NSHostingView<FluenceDockView> {
    /// Returns whether the event was taken.
    var onScroll: ((NSEvent) -> Bool)?
    /// The pointer's place in the view (from the top left), or nil once it has left. Fed from a tracking area that
    /// works while Fluence isn't the active app, which SwiftUI's own hover does only on entering.
    var onPointer: ((CGPoint?) -> Void)?
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    private func report(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPointer?(CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y))
    }

    override func mouseMoved(with event: NSEvent) { report(event); super.mouseMoved(with: event) }
    override func mouseEntered(with event: NSEvent) { report(event); super.mouseEntered(with: event) }
    override func mouseExited(with event: NSEvent) { onPointer?(nil); super.mouseExited(with: event) }

    override func scrollWheel(with event: NSEvent) {
        if onScroll?(event) != true { super.scrollWheel(with: event) }
    }
}

extension FluenceDockController {
    /// Turns the dock to the page a swipe asks for. A swipe is read once, however long the fingers stay down.
    func scrolled(_ event: NSEvent, in model: FluenceDockModel) -> Bool {
        guard model.pageCount > 1, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) || model.scrollTotal != 0 else { return false }
        if !event.hasPreciseScrollingDeltas {
            // A wheel notch turns one page, with a pause so a spin doesn't run through them all.
            guard abs(event.scrollingDeltaY) > 0, Date().timeIntervalSince(model.lastNotch) > 0.45 else { return true }
            model.lastNotch = Date()
            changePage(fingersUp: event.isDirectionInvertedFromDevice ? event.scrollingDeltaY < 0 : event.scrollingDeltaY > 0, in: model)
            return true
        }
        if event.phase == .began || event.phase == .mayBegin {
            model.scrollTotal = 0
            model.scrollFired = false
        }
        // Momentum after the fingers lift doesn't count.
        guard event.momentumPhase.isEmpty else { return true }
        model.scrollTotal += event.scrollingDeltaY
        if !model.scrollFired, abs(model.scrollTotal) > 26 {
            model.scrollFired = true
            let up = event.isDirectionInvertedFromDevice ? model.scrollTotal < 0 : model.scrollTotal > 0
            changePage(fingersUp: up, in: model)
        }
        if event.phase == .ended || event.phase == .cancelled {
            model.scrollTotal = 0
            model.scrollFired = false
        }
        return true
    }

    /// Fingers up goes to the next page, down to the one before, and either wraps round.
    func changePage(fingersUp: Bool, in model: FluenceDockModel) {
        step(fingersUp ? 1 : -1, in: model)
    }

    /// Moves `delta` pages on, wrapping.
    func step(_ delta: Int, in model: FluenceDockModel) {
        let profile = model.profile.id
        guard let current = DockProfileStore.shared.profile(profile), current.pages.count > 1 else { return }
        let count = current.pages.count
        let next = ((current.page + delta) % count + count) % count
        guard next != current.page else { return }
        closePopover()
        DockWindowPreviews.shared.close()
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        // The direction is drawn first, so the page that leaves already knows which way to go.
        model.pageDirection = delta > 0 ? 1 : -1
        DispatchQueue.main.async { DockProfileStore.shared.setPage(profile, next) }
    }

    func step(_ delta: Int, profile: UUID) {
        if let model = dockModel(forProfile: profile) { step(delta, in: model) }
    }
}

/// How a page leaves and arrives: it slides along the swipe and fades, so the pages read as a stack that turns.
struct DockPageShift: ViewModifier {
    let offset: CGFloat
    let visible: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: visible ? 0 : offset)
            .opacity(visible ? 1 : 0)
            .scaleEffect(visible ? 1 : 0.94)
    }
}

extension AnyTransition {
    /// The old page is gone in a moment, while the glass is only starting to change length, so its icons never hang
    /// over a shrinking bar; the new page follows once the glass has begun to move.
    static func dockPage(direction: Int, travel: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: AnyTransition.modifier(active: DockPageShift(offset: CGFloat(direction) * travel, visible: false),
                                              identity: DockPageShift(offset: 0, visible: true))
                .animation(FluenceMotion.enter),
            removal: AnyTransition.modifier(active: DockPageShift(offset: CGFloat(-direction) * travel, visible: false),
                                            identity: DockPageShift(offset: 0, visible: true))
                .animation(FluenceMotion.exit))
    }
}
