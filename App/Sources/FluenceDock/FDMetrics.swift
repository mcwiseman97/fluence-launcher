import SwiftUI

/// Every measurement the dock's panels share, in one place. Corner radii are concentric: an inner shape's radius is its
/// parent's radius minus the padding between them, so nested rounded shapes keep an even gap.
enum FDMetrics {
    // Preview, switcher and Glance panels
    static let panelRadius: CGFloat = 22
    static let panelPadding: CGFloat = 12
    static let cardGap: CGFloat = 12
    /// A window card sits inside the panel padding.
    static var cardRadius: CGFloat { panelRadius - panelPadding }
    /// A thumbnail sits inset inside its card.
    static let thumbnailInset: CGFloat = 4
    static var thumbnailRadius: CGFloat { max(2, cardRadius - thumbnailInset) }
    static let cardBorder: CGFloat = 2.5

    // The dock bar
    static let dockMaxRadius: CGFloat = 22
    static let dockRadiusFactor: CGFloat = 0.32

    // Control Center (column widths are settings; 225 + 195 + gaps is DockDoor's 435)
    static let controlCenterLeftColumn: Double = 225
    static let controlCenterRightColumn: Double = 195
    static let controlButton: CGFloat = 34

    // Shelf: the second row inside the dock bar
    static let shelfHeight: CGFloat = 108
    static let shelfContentInset: CGFloat = 14
    static let shelfContentBottom: CGFloat = 6

    // Shelf and tooltips
    static let tooltipPadding = EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
}
