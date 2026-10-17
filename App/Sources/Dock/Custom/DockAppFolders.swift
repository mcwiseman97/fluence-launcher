import AppKit
import SwiftUI

// App folders on the Fluence Dock, drawn the way iOS draws them: the tile is a rounded plate of the apps inside it
// (a 2×2 up to four apps, a 3×3 beyond), and opening it shows the apps large, under the folder's name.

enum DockAppFolderLayout {
    static func columns(_ count: Int) -> Int { count > 4 ? 3 : 2 }
    static let shownOnTile = 9
    /// How much of a tile a macOS app icon's artwork fills, and how round its corners are relative to that.
    static let artRatio: CGFloat = 824.0 / 1024.0
    static let cornerRatio: CGFloat = 0.225

    static let columnsOpen = 3
    static let cell = CGSize(width: 100, height: 104)
    static let padding: CGFloat = 22
    static let titleHeight: CGFloat = 58
    static let visibleRows = 3

    static func size(count: Int) -> CGSize {
        let rows = max(1, min(visibleRows, Int((Double(count) / Double(columnsOpen)).rounded(.up))))
        return CGSize(width: CGFloat(columnsOpen) * cell.width + 2 * padding,
                      height: titleHeight + CGFloat(rows) * cell.height + padding)
    }
}

extension FluenceDockController {
    /// The popup a folder opens, as a widget so the dock's own popup placement, closing and tooltip rules apply.
    static func appFolderWidget(_ item: DockItem, in profile: UUID) -> DockWidget {
        let count = item.children?.count ?? 0
        var widget = DockWidget(
            id: "appfolder:" + item.id.uuidString, title: item.name ?? "Folder", symbol: "folder",
            tile: { AnyView(DockAppFolderFace(itemID: item.id, profileID: profile)) },
            detail: { AnyView(DockAppFolderPreview(itemID: item.id, profileID: profile)) },
            detailSize: DockAppFolderLayout.size(count: count)
        )
        widget.bare = true
        widget.popupShadow = true
        return widget
    }
}

// MARK: Tile

/// The folder on the dock: a plate with its apps' icons laid out on it.
struct DockAppFolderFace: View {
    let itemID: UUID
    let profileID: UUID
    @Environment(\.dockTileSide) private var side
    @State private var apps = DockAppsModel.shared
    @State private var store = DockProfileStore.shared

    var body: some View {
        let children = store.profile(profileID)?.items.first { $0.id == itemID }?.children ?? []
        let shown = Array(children.prefix(DockAppFolderLayout.shownOnTile))
        let columns = DockAppFolderLayout.columns(shown.count)
        // The plate is the size of a macOS app icon's artwork, which sits inside the tile with a margin around it.
        let plate = side * DockAppFolderLayout.artRatio
        let radius = plate * DockAppFolderLayout.cornerRatio
        let pad = plate * 0.11
        let gap = plate * 0.045
        let cell = (plate - 2 * pad - CGFloat(columns - 1) * gap) / CGFloat(columns)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.white.opacity(0.14)))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                .frame(width: plate, height: plate)
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, child in
                Image(nsImage: apps.icon(for: child)).resizable().interpolation(.high).scaledToFit()
                    .frame(width: cell, height: cell)
                    .offset(x: pad + CGFloat(index % columns) * (cell + gap), y: pad + CGFloat(index / columns) * (cell + gap))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: plate, height: plate, alignment: .topLeading)
        .frame(width: side, height: side)
        .animation(FluenceMotion.resize, value: shown.map(\.id))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.profile(profileID)?.items.first { $0.id == itemID }?.name ?? "Folder")
    }
}

// MARK: Opened folder

/// An opened folder: a rounded glass square growing out of the tile, the name above, the apps in a grid.
struct DockAppFolderPreview: View {
    let itemID: UUID
    let profileID: UUID
    @State private var apps = DockAppsModel.shared
    @State private var store = DockProfileStore.shared
    @State private var shown = false
    @State private var hovered: UUID?
    @State private var name = ""
    @FocusState private var renaming: Bool
    @Environment(\.dockEdge) private var edge
    @Environment(\.dockAnchorOffset) private var offset
    @Environment(\.dismissDockPopover) private var dismiss

    private var item: DockItem? { store.profile(profileID)?.items.first { $0.id == itemID } }

    var body: some View {
        let children = item?.children ?? []
        let size = DockAppFolderLayout.size(count: children.count)
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
            ZStack {
                shape.fill(.regularMaterial)
                shape.fill(Color.white.opacity(0.06))
                shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                content(children)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment)
            .scaleEffect(shown ? 1 : 0.2, anchor: anchor(in: proxy.size))
            .opacity(shown ? 1 : 0)
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            name = item?.name ?? "Folder"
            withAnimation(FluenceMotion.pop) { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item?.name ?? "Folder") folder")
    }

    /// The folder sits against the side of its window that faces the dock.
    private var alignment: Alignment {
        switch edge {
        case .bottom: .bottom
        case .left: .leading
        case .right: .trailing
        }
    }

    private func anchor(in size: CGSize) -> UnitPoint {
        switch edge {
        case .bottom: UnitPoint(x: size.width > 0 ? min(max(offset / size.width, 0), 1) : 0.5, y: 1)
        case .left: UnitPoint(x: 0, y: size.height > 0 ? min(max(offset / size.height, 0), 1) : 0.5)
        case .right: UnitPoint(x: 1, y: size.height > 0 ? min(max(offset / size.height, 0), 1) : 0.5)
        }
    }

    private func content(_ children: [DockItem]) -> some View {
        VStack(spacing: 0) {
            TextField("Folder", text: $name)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .focused($renaming)
                .onSubmit(commitName)
                .onChange(of: renaming) { _, focused in if !focused { commitName() } }
                .onChange(of: name) { _, value in if value.count > 30 { name = String(value.prefix(30)) } }
                .frame(height: DockAppFolderLayout.titleHeight - 6)
                .padding(.horizontal, DockAppFolderLayout.padding)
                .accessibilityLabel("Folder name")
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(DockAppFolderLayout.cell.width), spacing: 0),
                                         count: DockAppFolderLayout.columnsOpen), spacing: 0) {
                    ForEach(children) { child in cell(child) }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, DockAppFolderLayout.padding / 2)
        }
        .padding(.top, 6)
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { name = item?.name ?? "Folder"; return }
        guard trimmed != item?.name else { return }
        FluenceDockController.shared.renameFolder(itemID, to: trimmed, in: profileID)
    }

    private func cell(_ child: DockItem) -> some View {
        let isHovered = hovered == child.id
        return Button {
            DockAppsModel.shared.activate(child, hideIfFront: false)
            dismiss()
        } label: {
            VStack(spacing: 6) {
                Image(nsImage: apps.icon(for: child)).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 62, height: 62)
                    .scaleEffect(isHovered ? 1.06 : 1)
                    .animation(FluenceMotion.hover, value: isHovered)
                Text(apps.name(for: child))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.white)
                    .frame(maxWidth: DockAppFolderLayout.cell.width - 8)
            }
            .frame(width: DockAppFolderLayout.cell.width, height: DockAppFolderLayout.cell.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? child.id : (hovered == child.id ? nil : hovered) }
        .contextMenu {
            Button("Open") { DockAppsModel.shared.activate(child, hideIfFront: false); dismiss() }
            Button("Show in Finder") { DockAppsModel.shared.revealInFinder(child) }
            Divider()
            Button("Remove from Folder") {
                let emptied = (item?.children?.count ?? 0) <= 1
                FluenceDockController.shared.removeFromFolder(child.id, folder: itemID, in: profileID)
                if emptied { dismiss() }
            }
        }
        .accessibilityLabel(apps.name(for: child))
        .accessibilityIdentifier("fdock-folder-app-" + child.ref)
    }
}
