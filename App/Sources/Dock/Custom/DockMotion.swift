import AppKit
import SwiftUI

// The motion on the Fluence Dock's tiles: icons that swell towards the pointer and spring back, a bounce while an app
// opens, a hop when an app asks for attention. With Reduce Motion on, nothing travels: the swell is a small, plain
// ease and the bounces become a soft pulse of brightness.

extension FluenceDockModel {
    /// Called as the pointer moves over the dock. Every move of a point or more is taken as it arrives, so the swell
    /// follows the pointer closely; a still hand costs nothing.
    func pointerMoved(along value: CGFloat?) {
        guard let value else {
            if pointerAlong != nil { pointerAlong = nil }
            return
        }
        if let current = pointerAlong, abs(current - value) < 1 { return }
        pointerAlong = value
    }
}

/// Swells a tile by how near the pointer (or the keyboard's choice) is, with a spring, so the neighbours follow the
/// one under the pointer like the macOS Dock. It reads the pointer itself so that only this small modifier is
/// redone as the pointer moves, not the whole tile.
struct DockMagnify: ViewModifier {
    let model: FluenceDockModel
    let tileID: UUID
    let enabled: Bool
    let anchor: UnitPoint
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How much larger the tile directly under the pointer gets.
    private static let peak: CGFloat = 0.38

    func body(content: Content) -> some View {
        let scale = enabled ? factor() : 1
        content
            .scaleEffect(scale, anchor: anchor)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.14, dampingFraction: 0.78, blendDuration: 0.03), value: scale)
    }

    private func factor() -> CGFloat {
        let peak = reduceMotion ? Self.peak * 0.5 : Self.peak
        if model.keyboardActive { return model.keyFocus == tileID ? 1 + peak * 0.8 : 1 }
        guard model.drag == nil, !model.editing, let pointer = model.pointerAlong, let frame = model.frames[tileID] else { return 1 }
        let center = model.metrics.vertical ? frame.midY : frame.midX
        let sigma = size * 1.0
        let distance = center - pointer
        let swell = exp(-(distance * distance) / (2 * sigma * sigma))
        // Under a hair of swell isn't drawn: the tile settles flat instead of creeping.
        return swell < 0.02 ? 1 : ((1 + peak * swell) * 100).rounded() / 100
    }
}

extension DockTile {
    /// Whether the tile swells towards the pointer: not layout pieces, and not a two-tile-wide widget on a bottom dock.
    func magnifies(vertical: Bool) -> Bool {
        isInteractive && !(item.kind == .widget && item.wide && !vertical)
    }
}

/// An app tile's own motion: hops away from the screen edge while it opens, and again when it wants attention.
struct DockAppMotion: ViewModifier {
    let launching: Bool
    let attention: Int
    let edge: DockProfile.Edge
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Hop {
        var lift = 0.0
        var glow = 0.0
    }

    /// The direction away from the screen edge the dock sits on.
    private var away: CGSize {
        switch edge {
        case .bottom: CGSize(width: 0, height: -1)
        case .left: CGSize(width: 1, height: 0)
        case .right: CGSize(width: -1, height: 0)
        }
    }

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !launching)) { context in
            let phase = launching ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.86) / 0.86 : 0
            // A parabola per hop: up and back down, the same height each time, as the Dock's launch bounce.
            let height = reduceMotion ? 0 : size * 0.34 * (1 - pow(2 * phase - 1, 2))
            let pulse = reduceMotion && launching ? 0.22 * (0.5 + 0.5 * sin(phase * 2 * .pi)) : 0
            content
                .offset(x: away.width * height, y: away.height * height)
                .opacity(1 - pulse)
        }
        .keyframeAnimator(initialValue: Hop(), trigger: attention) { view, hop in
            // Reduce Motion keeps the tile still and pulses its brightness instead.
            let lift = reduceMotion ? 0 : hop.lift
            view
                .offset(x: away.width * lift * size * 0.36, y: away.height * lift * size * 0.36)
                .brightness((reduceMotion ? hop.glow : 0) * 0.18)
        } keyframes: { _ in
            KeyframeTrack(\.lift) {
                CubicKeyframe(1, duration: 0.16)
                CubicKeyframe(0, duration: 0.16)
                CubicKeyframe(0.7, duration: 0.14)
                CubicKeyframe(0, duration: 0.14)
                CubicKeyframe(0.4, duration: 0.12)
                CubicKeyframe(0, duration: 0.12)
            }
            KeyframeTrack(\.glow) {
                CubicKeyframe(1, duration: 0.18)
                CubicKeyframe(0, duration: 0.3)
                CubicKeyframe(1, duration: 0.18)
                CubicKeyframe(0, duration: 0.3)
            }
        }
    }
}

/// The marks on an app's tile that say which desktops it has windows on; a tap goes to that desktop.
struct DockSpaceMarks: View {
    let model: FluenceDockModel
    let bundleID: String
    let name: String
    private let intel = DockAppIntel.shared

    var body: some View {
        let screen = FluenceDockController.shared.screen(for: model)
        if let spaces = intel.spaces(for: bundleID, on: screen) {
            // A mark only when the app has windows beyond the desktop in front.
            let elsewhere = spaces.desktops.filter { $0 != spaces.current }
            if !elsewhere.isEmpty || spaces.hasFullScreen {
                HStack(spacing: 2) {
                    ForEach(elsewhere.prefix(4), id: \.self) { number in
                        Button {
                            intel.jump(toDesktop: number, bundleID: bundleID, on: screen)
                        } label: {
                            Text("\(number)")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(Color(white: 0.16).opacity(0.92), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(name) has windows on Desktop \(number)")
                        .accessibilityHint("Switches to that desktop")
                    }
                    if spaces.hasFullScreen {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(Color(white: 0.16).opacity(0.92), in: Circle())
                            .accessibilityLabel("\(name) has a full-screen window")
                    }
                }
                .offset(x: -3, y: -3)
            }
        }
    }
}

/// True while any menu is open (a tile's right-click menu). Everything the dock does on a timer that isn't needed
/// for the menu waits, so the main thread is free to highlight the item under the pointer.
@MainActor
enum DockMenuTracking {
    private(set) static var active = false
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                active = true
                DockWindowPreviews.shared.close()
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                active = false
                // What was put off catches up once the menu has closed.
                DockAppIntel.shared.refreshWindows(force: true)
                FluenceDockController.shared.layoutIfDeferred()
            }
        }
    }
}
