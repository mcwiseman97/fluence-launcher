import AppKit
import QuartzCore
import SwiftUI

/// The material the Dock bar is drawn on, built to match the macOS Dock rather than the app's own glass.
///
/// The system's glass control blurs what is behind it heavily, which reads as frosted. The Dock instead shows the
/// wallpaper almost undisturbed, lifted a little and edged with a bright rim. This view reproduces that with a
/// backdrop layer that blurs lightly, plus a soft fill and a rim drawn in SwiftUI (`DockGlassSurface`).
///
/// It uses the window server's backdrop layer, which is not public API, and falls back to a plain translucent
/// fill if the class isn't there.
struct DockBackdrop: NSViewRepresentable {
    var blurRadius: CGFloat = 2
    var saturation: CGFloat = 1.25
    var cornerRadius: CGFloat = 13

    func makeNSView(context: Context) -> BackdropView {
        let view = BackdropView()
        view.configure(blurRadius: blurRadius, saturation: saturation, cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ view: BackdropView, context: Context) {
        view.configure(blurRadius: blurRadius, saturation: saturation, cornerRadius: cornerRadius)
    }

    final class BackdropView: NSView {
        override func makeBackingLayer() -> CALayer {
            if let backdrop = NSClassFromString("CABackdropLayer") as? CALayer.Type {
                let layer = backdrop.init()
                layer.setValue(true, forKey: "windowServerAware")
                layer.setValue("FluenceDockGlass", forKey: "groupName")
                return layer
            }
            return CALayer()
        }

        private var settings: (blur: CGFloat, saturation: CGFloat, corner: CGFloat)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        deinit { observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) } }

        /// The window server drops a backdrop layer's capture when the Space changes or the display wakes, which
        /// leaves the bar clear with only its rim showing. Building the layer afresh brings the frost back.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
            observers = []
            guard let window else { return }
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
                observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.rebuildSoon() }
                })
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.window?.occlusionState.contains(.visible) == true { self?.rebuild() } }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuildSoon() }
            })
        }

        private func rebuildSoon() {
            rebuild()
            // The Space animation is still running when the notification arrives, so rebuild once it has settled too.
            for delay in [0.15, 0.5, 1.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.rebuild() }
            }
        }

        private func rebuild() {
            guard let settings, window != nil else { return }
            layer = makeBackingLayer()
            wantsLayer = true
            configure(blurRadius: settings.blur, saturation: settings.saturation, cornerRadius: settings.corner)
            needsDisplay = true
        }

        func configure(blurRadius: CGFloat, saturation: CGFloat, cornerRadius: CGFloat) {
            settings = (blurRadius, saturation, cornerRadius)
            guard let layer else { return }
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            guard layer.responds(to: NSSelectorFromString("setWindowServerAware:")) || layer.value(forKey: "windowServerAware") != nil,
                  let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else {
                layer.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
                return
            }
            func filter(_ type: String, _ values: [String: Any]) -> Any? {
                let selector = NSSelectorFromString("filterWithType:")
                guard filterClass.responds(to: selector),
                      let made = filterClass.perform(selector, with: type)?.takeUnretainedValue() as? NSObject else { return nil }
                for (key, value) in values { made.setValue(value, forKey: key) }
                return made
            }
            let filters = [
                filter("gaussianBlur", ["inputRadius": blurRadius, "inputNormalizeEdges": true]),
                filter("colorSaturate", ["inputAmount": saturation]),
            ].compactMap { $0 }
            layer.setValue(filters, forKey: "filters")
        }
    }
}

/// Fill and rim that finish the Dock look over a `DockBackdrop`.
struct DockGlassSurface: View {
    var cornerRadius: CGFloat = 13
    /// How much the backdrop is blurred. Popups hold text, so they blur more than the bar.
    var blurRadius: CGFloat = 2
    /// A dark veil that deepens the glass the way the Dock's is, and keeps text legible over bright wallpaper.
    var scrim: Double = 0.05

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            DockBackdrop(blurRadius: blurRadius, cornerRadius: cornerRadius)
            shape.fill(.black.opacity(scrim))
            // A faint lift at the top so the bar reads against dark and light wallpapers alike.
            shape.fill(LinearGradient(colors: [.white.opacity(0.07), .white.opacity(0.01)], startPoint: .top, endPoint: .bottom))
            // The bright rim: strongest along the top edge, fading round the sides, with a hairline of shade inside it.
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.22)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
            shape.inset(by: 1).strokeBorder(.black.opacity(0.10), lineWidth: 0.5)
        }
    }
}


/// The frosted panel Apple uses for popups and HUDs: the system's own blur-and-vibrancy material, in its dark
/// appearance, with a soft rim and shadow. It keeps text readable by frosting what is behind it, rather than by
/// painting a dark veil over it, and it adapts to whatever sits underneath.
struct FrostedSurface: View {
    var cornerRadius: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            FrostedMaterial(cornerRadius: cornerRadius)
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.10), .white.opacity(0.18)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        }
        // The shadow is the window's own (it follows the rounded shape). One drawn here would be cut off at the
        // window's edge and show as dark lines along the sides and corners.
    }
}

struct FrostedMaterial: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = Self.material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        apply(cornerRadius: cornerRadius, to: view)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        apply(cornerRadius: cornerRadius, to: view)
    }

    /// Rounds the blur itself with a mask image. Clipping the layer alone leaves the material square, which shows
    /// as dark corners and edges outside the rounded shape.
    private func apply(cornerRadius: CGFloat, to view: NSVisualEffectView) {
        guard cornerRadius > 0 else { view.maskImage = nil; return }
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        view.maskImage = image
    }

    /// The system's popover material in its dark appearance: Apple's own frost, deep enough for white text.
    static let material: NSVisualEffectView.Material = .popover
}
