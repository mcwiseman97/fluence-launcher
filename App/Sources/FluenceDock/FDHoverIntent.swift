import Foundation

/// What the pointer is resting on that can open a panel.
enum FDHoverTarget: Hashable {
    case preview(String)   // a running app's tile id
}

/// One hover-intent policy for every panel that opens from hovering the dock, so they all feel the same:
/// - resting on a target opens its panel after the open delay;
/// - once any such panel is open, moving to another target opens that one at once (no delay, nothing flickers);
/// - leaving every target closes the panel after the close grace period, and coming back before then cancels it.
@MainActor
final class FDHoverIntent {
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var pending: FDHoverTarget?

    func cancel() {
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
        pending = nil
    }

    /// Call whenever the pointer moves over the dock. `target` is nil when it rests on nothing that opens a panel.
    /// - Parameters:
    ///   - isOpen: whether any hover panel is currently showing.
    ///   - isCurrent: whether the panel showing is already this target's.
    func update(target: FDHoverTarget?, isOpen: Bool, isCurrent: (FDHoverTarget) -> Bool,
                openDelay: TimeInterval, closeGrace: TimeInterval,
                open: @escaping @MainActor (FDHoverTarget) -> Void, close: @escaping @MainActor () -> Void) {
        guard let target else {
            openWork?.cancel(); openWork = nil; pending = nil
            if isOpen, closeWork == nil {
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.closeWork = nil; close() } }
                closeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + closeGrace, execute: work)
            }
            return
        }
        closeWork?.cancel(); closeWork = nil
        if isCurrent(target) { openWork?.cancel(); openWork = nil; pending = nil; return }
        if pending == target { return }
        openWork?.cancel()
        pending = target
        let fire: @MainActor () -> Void = { [weak self] in self?.pending = nil; self?.openWork = nil; open(target) }
        if isOpen || openDelay <= 0 {
            fire()
        } else {
            let work = DispatchWorkItem { MainActor.assumeIsolated { fire() } }
            openWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + openDelay, execute: work)
        }
    }
}
