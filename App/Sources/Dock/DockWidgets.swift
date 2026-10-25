import AppKit
import SwiftUI

/// One thing the Dock bar can show: a compact tile in the bar, and a larger view that opens above it.
/// Every widget draws inside the shared `DockTile` / `DockPopoverContent` containers, so they look like a family
/// while each decides what is inside.
struct DockWidget: Identifiable {
    enum Side: String { case left, right }

    let id: String
    let title: String
    let symbol: String
    var defaultSide: Side = .left
    /// What shows in the bar. Keep it to a symbol and a line or two of text.
    let tile: @MainActor () -> AnyView
    /// What opens when the tile is clicked.
    let detail: @MainActor () -> AnyView
    var detailSize = CGSize(width: 340, height: 360)
    /// When set, the popup is sized to what it holds (up to `detailSize`), asked each time it opens.
    var fittedSize: (@MainActor () -> CGSize)?
    /// A wider tile with room for a line of live values. Widgets that have one can be switched to it in Settings.
    var inline: (@MainActor () -> AnyView)?
    var inlineWidth: CGFloat = 240
    /// The wide face has controls of its own (transport buttons, say), so the Fluence Dock draws it without wrapping
    /// it in the tile's button; the face opens the popup itself through `dockOpenPopup`.
    var inlineInteractive = false
    /// What VoiceOver reads after the tile's name: its live state ("Playing Song by Artist").
    var accessibilityValue: (@MainActor () -> String)?
    /// How wide the tile grows while its popup is open. Widgets without their own wide face get a standard one.
    var expandedWidth: CGFloat { inline == nil ? 176 : inlineWidth }
    /// Called when the app quits, so a widget can release anything it holds (audio routes, devices).
    var close: (@MainActor () -> Void)?
    /// Entries for the tile's right-click menu, and what to do when one is chosen.
    var menuActions: [DockMenuAction] = []
    var performAction: (@MainActor (String) -> Void)?
    /// A badge a widget can show on its tile.
    var badge: DockBadgeState?
    /// Keeps the popup open when focus moves elsewhere, until it is closed from the widget or the tile.
    /// For widgets you work with while using other apps, such as a shelf you drag files to and from.
    var staysOpen = false
    /// Draws no frosted panel behind the popup, for widgets that lay their own items out (a folder's fan).
    var bare = false
    /// A bare popup that still wants the window's own soft shadow (a bubble with a caret, like the Dock's grid).
    var popupShadow = false
    /// Extra entries for the tile's right-click menu, drawn by the widget (sections with checkmarks, say).
    var contextMenu: (@MainActor () -> AnyView)?
    /// Makes the tile a drop target for files. While one is held over the tile the popup opens beneath it.
    var acceptsFileDrops: (@MainActor ([URL]) -> Void)?
}

struct DockMenuAction: Identifiable {
    let id: String
    let title: String
    let symbol: String?
}

/// The text and color of a tile's badge. Observable, so the bar updates the moment a widget changes it.
@MainActor
@Observable
final class DockBadgeState {
    var text: String?
    var tint: Color = .red
}

// MARK: Tile face

/// The sizes every compact tile is drawn at, worked out from the tile's side so all widgets match at any dock size.
/// At 48pt that is a 20pt symbol in a 23pt box and a 10pt caption; small docks drop the caption and show the symbol.
struct DockTileMetrics: Equatable {
    let side: CGFloat

    /// Below this the caption can't be read, so tiles show their symbol alone.
    static let captionThreshold: CGFloat = 40

    var showsCaption: Bool { side >= Self.captionThreshold }
    var iconSize: CGFloat { (side * (showsCaption ? 0.42 : 0.5)).rounded() }
    /// Every symbol sits in a box this tall, so captions line up across tiles whatever the glyph's shape.
    var iconBox: CGFloat { (iconSize * 1.15).rounded() }
    var captionSize: CGFloat { min(max((side * 0.21).rounded(), 9), 13) }
    var captionHeight: CGFloat { (captionSize * 1.25).rounded() }
    var spacing: CGFloat { (side * 0.05).rounded() }
    /// Room left and right of the caption before it truncates.
    var inset: CGFloat { max((side * 0.04).rounded(), 2) }

    var captionFont: Font { .system(size: captionSize, weight: .semibold, design: .rounded) }
}

private struct DockTileSideKey: EnvironmentKey {
    static let defaultValue: CGFloat = 48
}

extension EnvironmentValues {
    /// The side of the square a compact tile is drawn in. Set by the bar and the Fluence Dock.
    var dockTileSide: CGFloat {
        get { self[DockTileSideKey.self] }
        set { self[DockTileSideKey.self] = newValue }
    }
}

extension View {
    /// Frames a widget's compact face at `side` and holds it to the shared tile style, so any text a widget draws
    /// (including widgets from other packages) stays on one line in the caption font.
    func dockTileFrame(_ side: CGFloat) -> some View {
        let metrics = DockTileMetrics(side: side)
        return environment(\.dockTileSide, side)
            .font(metrics.captionFont)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: side, height: side)
    }
}

/// The layout every compact tile shares: an icon in a fixed box, and one line of caption under it.
struct DockTileFace<Icon: View, Caption: View>: View {
    @Environment(\.dockTileSide) private var side
    @ViewBuilder var icon: (DockTileMetrics) -> Icon
    @ViewBuilder var caption: (DockTileMetrics) -> Caption

    var body: some View {
        let metrics = DockTileMetrics(side: side)
        VStack(spacing: metrics.spacing) {
            icon(metrics)
                .frame(width: side - 2 * metrics.inset, height: metrics.iconBox)
            if metrics.showsCaption {
                caption(metrics)
                    .frame(width: side - 2 * metrics.inset, height: metrics.captionHeight)
            }
        }
        .frame(width: side, height: side)
    }
}

/// The compact face of a widget: a symbol and one line of caption, in the same size and style for every widget.
struct DockTileLabel: View {
    let symbol: String
    let caption: String
    /// The symbol's color, for a state worth noticing (a low battery, a failing connection). Otherwise it takes the
    /// surrounding foreground style.
    var tint: Color?

    var body: some View {
        DockTileFace { metrics in
            DockTileSymbol(symbol: symbol, tint: tint, metrics: metrics)
        } caption: { metrics in
            DockTileCaption(text: caption, metrics: metrics)
        }
    }
}

/// A tile's symbol at the shared size and weight.
struct DockTileSymbol: View {
    let symbol: String
    var tint: Color?
    let metrics: DockTileMetrics

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: metrics.iconSize, weight: .medium))
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// A tile's one line of text, in the shared caption style.
struct DockTileCaption: View {
    let text: String
    let metrics: DockTileMetrics

    var body: some View {
        Text(text)
            .font(metrics.captionFont)
            .monospacedDigit()
            .foregroundStyle(.primary.opacity(0.8))
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.85)
    }
}

/// The popover chrome every widget's detail view sits in.
struct DockPopoverContent<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.headline)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A thin sparkline for live values.
struct DockSparkline: View {
    let values: [Double]
    var maximum: Double?
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { proxy in
            let top = max(maximum ?? (values.max() ?? 1), 0.0001)
            Path { path in
                guard values.count > 1 else { return }
                for (index, value) in values.enumerated() {
                    let x = proxy.size.width * CGFloat(index) / CGFloat(values.count - 1)
                    let y = proxy.size.height * (1 - CGFloat(min(value / top, 1)))
                    if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 28)
    }
}


/// The wide face of a tile: a symbol with a title and one line of detail. Used by widgets that don't draw their own.
struct DockInlineLabel: View {
    let symbol: String
    let title: String
    var detail: String?
    var tint: Color = .primary

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }
}
