import Combine
import SwiftUI

/// How much room a screen asks the launcher panel for. The standard size is also the minimum.
struct LauncherPanelSize: Hashable {
    var width: CGFloat
    var height: CGFloat

    static let standard = LauncherPanelSize(width: 720, height: 460)
    static let slight = LauncherPanelSize(width: 780, height: 580)
    static let medium = LauncherPanelSize(width: 800, height: 600)
    static let document = LauncherPanelSize(width: 760, height: 620)
    static let wide = LauncherPanelSize(width: 960, height: 640)
    /// The clipboard's six columns: much wider than tall, so the panel grows left and right.
    static let columns = LauncherPanelSize(width: 1240, height: 560)
    static let large = LauncherPanelSize(width: 1000, height: 680)

    var cgSize: NSSize { NSSize(width: width, height: height) }
}

/// The size the launcher surface is drawn at. The panel's window changes size in one step; this moves the surface
/// between the two so the change is one smooth animation.
@MainActor
final class LauncherPanelSizing: ObservableObject {
    @Published private(set) var size = LauncherPanel.contentSize
    @Published private(set) var offset = CGSize.zero

    /// Jumps to a size with no animation.
    func snap(to size: NSSize) {
        withAnimation(nil) { self.size = size; offset = .zero }
    }

    /// Places the surface at `offset` from the middle of the (already resized) window without animating.
    func begin(from offset: CGSize) {
        withAnimation(nil) { self.offset = offset }
    }

    /// Animates the surface to `size` and `offset` (zero unless the window is staying larger for now), then calls
    /// `completion` once the motion has finished.
    func animate(to size: NSSize, offset: CGSize = .zero, completion: @escaping @MainActor () -> Void = {}) {
        withAnimation(.smooth(duration: 0.3), completionCriteria: .logicallyComplete) {
            self.size = size
            self.offset = offset
        } completion: {
            MainActor.assumeIsolated { completion() }
        }
    }
}

/// Draws its content at the panel's current size, following `LauncherPanelSizing`.
struct LauncherSurfaceSize: ViewModifier {
    @ObservedObject var sizing: LauncherPanelSizing

    func body(content: Content) -> some View {
        content
            .frame(width: sizing.size.width, height: sizing.size.height)
            .offset(sizing.offset)
    }
}
