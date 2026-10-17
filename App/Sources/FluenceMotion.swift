import SwiftUI

/// The motion vocabulary of the whole app. Every animation picks one of these instead of writing its own curve, so
/// things that move together share timing and things that mean the same thing move the same way.
enum FluenceMotion {
    /// A surface growing open (the notch dashboard, a popover). Slightly lively.
    static let open: Animation = .spring(response: 0.42, dampingFraction: 0.82)
    /// The same surface folding away: quicker and without overshoot, so it never lingers.
    static let close: Animation = .spring(response: 0.34, dampingFraction: 0.9)
    /// Layout changes: tiles added or removed, a bar resizing, a panel changing page.
    static let resize: Animation = .smooth(duration: 0.3)
    /// Switching what a surface shows (a module, a page) while the surface itself stays put.
    static let swap: Animation = .smooth(duration: 0.22)
    /// Something arriving with a touch of life: drops, merges, badges, activities.
    static let pop: Animation = .spring(duration: 0.3, bounce: 0.3)
    /// Hover and selection feedback.
    static let hover: Animation = .easeOut(duration: 0.12)
    /// A control being pressed.
    static let press: Animation = .easeOut(duration: 0.08)
    /// Progress and value changes (rings, bars, meters).
    static let value: Animation = .smooth(duration: 0.4)

    /// How long content takes to leave when its container is changing size: short, so nothing is left behind.
    static let exit: Animation = .easeOut(duration: 0.1)
    /// How content arrives once its container has begun to move: a beat after, so it never races the glass.
    static let enter: Animation = .easeOut(duration: 0.22).delay(0.06)
}
