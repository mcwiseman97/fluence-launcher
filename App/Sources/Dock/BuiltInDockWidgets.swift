import AppKit
import SwiftUI

/// The widgets that ship with the app. Each is a tile for the bar plus a detail view, drawn with the shared containers.
@MainActor
enum BuiltInDockWidgets {}

// MARK: Closing the popover from inside a widget

private struct DismissDockPopoverKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

private struct DockEdgeKey: EnvironmentKey {
    static let defaultValue = DockProfile.Edge.bottom
}

private struct DockAnchorOffsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// How far along the popup's edge (from the left for a dock at the bottom, from the top at the sides) the tile
    /// it opened from is.
    var dockAnchorOffset: CGFloat {
        get { self[DockAnchorOffsetKey.self] }
        set { self[DockAnchorOffsetKey.self] = newValue }
    }

    /// The screen edge of the dock a widget's popup opened from.
    var dockEdge: DockProfile.Edge {
        get { self[DockEdgeKey.self] }
        set { self[DockEdgeKey.self] = newValue }
    }

    var dismissDockPopover: @MainActor @Sendable () -> Void {
        get { self[DismissDockPopoverKey.self] }
        set { self[DismissDockPopoverKey.self] = newValue }
    }
}

private struct DockOpenPopupKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    /// Opens (or closes) the popup of the widget whose face this is. Set by the Fluence Dock for faces that are
    /// `inlineInteractive`.
    var dockOpenPopup: @MainActor @Sendable () -> Void {
        get { self[DockOpenPopupKey.self] }
        set { self[DockOpenPopupKey.self] = newValue }
    }
}
