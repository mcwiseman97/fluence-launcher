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

/// The compact face of a widget: a symbol, a value and a caption, in the same layout for every widget.
struct DockTileLabel: View {
    let symbol: String
    var value: String?
    var caption: String?
    var tint: Color = .primary
    /// Symbol size; widgets whose symbol is visually heavy use a smaller one so the text keeps its room.
    var iconSize: CGFloat = 19

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(tint)
            if let value {
                Text(value)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if let caption {
                Text(caption)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(4)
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
