import AppKit
import Combine
import QuickLookThumbnailing
import SwiftUI

// A folder on the dock, as the macOS Dock shows one: a tile (the folder, or a stack of its newest items) that opens
// its contents as a fan, a grid or a list, sorted as chosen. The options are on the tile's right-click menu.

extension BuiltInDockWidgets {
    static func folder(_ url: URL) -> DockWidget {
        let registry = DockBarController.shared
        let options = registry.options(for: url)
        /// Automatic is settled when the popup opens, by what the folder holds then.
        func effective() -> FolderView {
            options.view == .automatic
                ? FolderContents.resolved(.automatic, count: FolderContents.items(in: url, sort: .name).count)
                : options.view
        }
        var widget = DockWidget(
            id: "folder:" + url.path, title: url.lastPathComponent, symbol: "folder", defaultSide: .right,
            tile: { AnyView(FolderTile(url: url, options: options)) },
            detail: {
                switch effective() {
                case .fan: AnyView(FolderFan(url: url, sort: options.sort))
                case .list: AnyView(FolderList(url: url, sort: options.sort))
                default: AnyView(FolderGrid(url: url, sort: options.sort))
                }
            },
            detailSize: CGSize(width: 760, height: 820),
            inline: { AnyView(FolderInline(url: url)) },
            inlineWidth: 190
        )
        widget.fittedSize = {
            let items = FolderContents.items(in: url, sort: .name).count
            switch effective() {
            case .fan:
                return CGSize(width: 640, height: 820)
            case .list:
                return CGSize(width: 290, height: CGFloat(min(items, 22)) * FolderList.row + 74)
            default:
                let columns = max(1, min(FolderGrid.columns, items + 1))
                let rows = max(1, min(4, Int((Double(items + 1) / Double(FolderGrid.columns)).rounded(.up))))
                // Cells, the folder's name above them, padding and the caret.
                return CGSize(width: CGFloat(max(columns, 3)) * FolderGrid.cell.width + 36,
                              height: CGFloat(rows) * FolderGrid.cell.height + 78)
            }
        }
        widget.bare = true
        // Dropping files on the tile puts them in the folder: moved, or copied with Option held.
        widget.acceptsFileDrops = { urls in FolderDrop.transfer(urls, into: url) }
        // The window's shadow suits a bubble; around a fan's loose items it draws a dark halo.
        widget.popupShadow = options.view == .grid || options.view == .list
        widget.contextMenu = {
            AnyView(FolderMenu(url: url))
        }
        return widget
    }
}

// MARK: Right-click menu

/// Sort by, Display as and View content as, with checkmarks, as the Dock's folder menu has them.
private struct FolderMenu: View {
    let url: URL

    private func binding<V>(_ keyPath: WritableKeyPath<FolderOptions, V>) -> Binding<V> {
        let registry = DockBarController.shared
        let url = url
        return Binding(get: { registry.options(for: url)[keyPath: keyPath] },
                       set: { value in
                           var updated = registry.options(for: url)
                           updated[keyPath: keyPath] = value
                           registry.setOptions(updated, for: url)
                       })
    }

    var body: some View {
        Section("Sort by") {
            Picker("Sort by", selection: binding(\.sort)) {
                ForEach(FolderSort.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        Section("Display as") {
            Picker("Display as", selection: binding(\.display)) {
                ForEach(FolderDisplay.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        Section("View content as") {
            Picker("View content as", selection: binding(\.view)) {
                ForEach(FolderView.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
    }
}

// MARK: Tile

struct FolderInline: View {
    let url: URL
    var body: some View {
        let count = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                  options: [.skipsHiddenFiles]))?.count ?? 0
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(count) item\(count == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
    }
}

/// The folder's icon, or, as a stack, its newest items piled up.
private struct FolderTile: View {
    let url: URL
    let options: FolderOptions
    @State private var items: [URL] = []
    private let refresh = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    @Environment(\.dockTileSide) private var side

    var body: some View {
        // The folder's picture fills the tile like an app's icon does, and its name is the tooltip.
        Group {
            if options.display == .stack, !items.isEmpty {
                ZStack {
                    ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.element) { index, item in
                        FileThumbnail(url: item, size: 64)
                            .frame(width: side * 0.8, height: side * 0.8)
                            .rotationEffect(.degrees([0, -7, 6][index]))
                            .offset(x: CGFloat([0, -2, 2][index]), y: CGFloat([0, -1, -2][index]))
                            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    }
                }
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high).scaledToFit()
            }
        }
        .frame(width: side, height: side)
        .onAppear(perform: load)
        .onReceive(refresh) { _ in load() }
    }

    private func load() {
        guard options.display == .stack else { return }
        let found = Array(FolderContents.items(in: url, sort: options.sort).prefix(3))
        if found != items { items = found }
    }
}

// MARK: Thumbnails

/// A file's Quick Look thumbnail (a photo's picture, a PDF's first page), with its icon until that arrives or when
/// there is nothing to show, as in the Dock's folder views.
struct FileThumbnail: View {
    let url: URL
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable().interpolation(.high).scaledToFit()
            .task(id: url) {
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: 2,
                                                           representationTypes: .all)
                if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    image = representation.nsImage
                }
            }
    }
}

// MARK: Bubble

/// A rounded panel with a caret on the side that faces the dock, pointing at the tile it opened from.
struct BubbleShape: Shape {
    let edge: DockProfile.Edge
    let offset: CGFloat
    var radius: CGFloat = 18
    static let caret = CGSize(width: 22, height: 10)

    func path(in rect: CGRect) -> Path {
        var body = rect
        switch edge {
        case .bottom: body.size.height -= Self.caret.height
        case .left: body.origin.x += Self.caret.height; body.size.width -= Self.caret.height
        case .right: body.size.width -= Self.caret.height
        }
        var path = Path(roundedRect: body, cornerRadius: radius, style: .continuous)
        let half = Self.caret.width / 2
        switch edge {
        case .bottom:
            let x = min(max(offset, radius + half), rect.width - radius - half)
            path.move(to: CGPoint(x: x - half, y: body.maxY - 0.5))
            path.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: x - 3, y: rect.maxY - 1))
            path.addQuadCurve(to: CGPoint(x: x + half, y: body.maxY - 0.5), control: CGPoint(x: x + 3, y: rect.maxY - 1))
            path.closeSubpath()
        case .left:
            let y = min(max(offset, radius + half), rect.height - radius - half)
            path.move(to: CGPoint(x: body.minX + 0.5, y: y - half))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: y), control: CGPoint(x: rect.minX + 1, y: y - 3))
            path.addQuadCurve(to: CGPoint(x: body.minX + 0.5, y: y + half), control: CGPoint(x: rect.minX + 1, y: y + 3))
            path.closeSubpath()
        case .right:
            let y = min(max(offset, radius + half), rect.height - radius - half)
            path.move(to: CGPoint(x: body.maxX - 0.5, y: y - half))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: y), control: CGPoint(x: rect.maxX - 1, y: y - 3))
            path.addQuadCurve(to: CGPoint(x: body.maxX - 0.5, y: y + half), control: CGPoint(x: rect.maxX - 1, y: y + 3))
            path.closeSubpath()
        }
        return path
    }
}

/// The Dock's own popover material: dark, translucent, blurred. The blur is masked natively (`maskImage`) because a
/// SwiftUI clip doesn't follow the backdrop blur while the bubble is scaling, which squared its corners mid-spring.
private struct HUDMaterial: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var edge: DockProfile.Edge?
    var offset: CGFloat = 0
    var radius: CGFloat = 18

    final class Effect: NSVisualEffectView {
        var maskPath: ((CGSize) -> CGPath)?
        private var maskedSize = CGSize.zero
        override func layout() {
            super.layout()
            guard let maskPath, bounds.size != maskedSize, bounds.width > 0, bounds.height > 0 else { return }
            maskedSize = bounds.size
            let size = bounds.size
            let path = maskPath(size)
            maskImage = NSImage(size: size, flipped: false) { _ in
                guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
                // The path is in SwiftUI's top-left space; the image is bottom-left.
                ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
                ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
                return true
            }
        }
    }

    func makeNSView(context: Context) -> Effect {
        let view = Effect()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        configure(view)
        return view
    }
    func updateNSView(_ view: Effect, context: Context) { configure(view) }

    private func configure(_ view: Effect) {
        let edge = edge, offset = offset, radius = radius
        view.maskPath = { size in
            if let edge { return BubbleShape(edge: edge, offset: offset).path(in: CGRect(origin: .zero, size: size)).cgPath }
            return Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius, style: .continuous).cgPath
        }
        view.needsLayout = true
    }
}

/// How far the popup's scale starts from, so it grows out of the tile it points at.
private func unitAnchor(edge: DockProfile.Edge, offset: CGFloat, size: CGSize) -> UnitPoint {
    switch edge {
    case .bottom: UnitPoint(x: size.width > 0 ? min(max(offset / size.width, 0), 1) : 0.5, y: 1)
    case .left: UnitPoint(x: 0, y: size.height > 0 ? min(max(offset / size.height, 0), 1) : 0.5)
    case .right: UnitPoint(x: 1, y: size.height > 0 ? min(max(offset / size.height, 0), 1) : 0.5)
    }
}

// MARK: Grid

/// A folder's items in a grid on a frosted bubble that springs out of the tile: thumbnails with names under them,
/// a highlight under the pointer, and a way to open the folder.
struct FolderGrid: View {
    let url: URL
    let sort: FolderSort
    static let columns = 7
    static let cell = CGSize(width: 100, height: 100)

    @State private var items: [URL] = []
    @State private var shown = false
    @State private var hovered: URL?
    @Environment(\.dockEdge) private var edge
    @Environment(\.dockAnchorOffset) private var offset
    @Environment(\.dismissDockPopover) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            let shape = BubbleShape(edge: edge, offset: offset)
            let caret = BubbleShape.caret.height
            ZStack {
                HUDMaterial(edge: edge, offset: offset)
                shape.fill(Color.white.opacity(0.04))
                content
                    .padding(EdgeInsets(top: 12, leading: (edge == .left ? caret : 0) + 12,
                                        bottom: 10 + (edge == .bottom ? caret : 0), trailing: (edge == .right ? caret : 0) + 12))
            }
            // The bubble is exactly the window and is clipped as a whole, so every corner is round however few
            // items there are (a grid wider than the window can't push the bubble's edges out of it).
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(shape)
            .scaleEffect(shown ? 1 : 0.5, anchor: unitAnchor(edge: edge, offset: offset, size: proxy.size))
            .opacity(shown ? 1 : 0)
        }
        .onAppear {
            items = Array(FolderContents.items(in: url, sort: sort).prefix(120))
            withAnimation(.spring(duration: 0.34, bounce: 0.22)) { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(url.lastPathComponent) folder")
    }

    private var content: some View {
        VStack(spacing: 6) {
            Text(url.lastPathComponent)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 0),
                                         count: max(1, min(Self.columns, items.count + 1))), spacing: 0) {
                    ForEach(items, id: \.self) { item in cell(item) }
                    openCell
                }
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
        }
    }

    private func cell(_ item: URL) -> some View {
        let isHovered = hovered == item
        return Button {
            NSWorkspace.shared.open(item)
            dismiss()
        } label: {
            VStack(spacing: 4) {
                FileThumbnail(url: item, size: 60)
                    .frame(width: 60, height: 60)
                    .padding(5)
                    .background(isHovered ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                name(item.lastPathComponent, highlighted: isHovered)
            }
            .frame(width: Self.cell.width, height: Self.cell.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .accessibilityLabel(item.lastPathComponent)
    }

    /// The last cell, as in the Dock: a ringed arrow that opens the folder in Finder.
    private var openCell: some View {
        let isHovered = hovered == url
        return Button {
            NSWorkspace.shared.open(url)
            dismiss()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "arrowshape.turn.up.right.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                    .padding(5)
                    .background(isHovered ? Color.white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                name("Open in Finder", highlighted: isHovered)
            }
            .frame(width: Self.cell.width, height: Self.cell.height, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? url : (hovered == url ? nil : hovered) }
        .accessibilityLabel("Open in Finder")
    }

    /// One line, shortened in the middle so the extension stays visible, as the Dock does.
    private func name(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 12))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(highlighted ? Color.accentColor : .clear, in: Capsule())
            .frame(maxWidth: Self.cell.width - 4)
    }
}

// MARK: List

/// A folder's items as a menu-like list: icon and name, the row under the pointer in the accent colour.
struct FolderList: View {
    let url: URL
    let sort: FolderSort
    static let row: CGFloat = 26

    @State private var items: [URL] = []
    @State private var shown = false
    @State private var hovered: URL?
    @Environment(\.dockEdge) private var edge
    @Environment(\.dockAnchorOffset) private var offset
    @Environment(\.dismissDockPopover) private var dismiss

    var body: some View {
        GeometryReader { proxy in
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            ZStack {
                HUDMaterial(material: .menu, radius: 12).clipShape(shape)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items, id: \.self) { item in row(item.lastPathComponent, icon: NSWorkspace.shared.icon(forFile: item.path), target: item) }
                        Divider().padding(.vertical, 4).opacity(0.4)
                        row("Open in Finder", icon: nil, target: url)
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
            }
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .scaleEffect(shown ? 1 : 0.6, anchor: unitAnchor(edge: edge, offset: offset, size: proxy.size))
            .opacity(shown ? 1 : 0)
        }
        .onAppear {
            items = Array(FolderContents.items(in: url, sort: sort).prefix(60))
            withAnimation(.spring(duration: 0.26, bounce: 0.12)) { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(url.lastPathComponent) list")
    }

    private func row(_ name: String, icon: NSImage?, target: URL) -> some View {
        let isHovered = hovered == target
        return Button {
            NSWorkspace.shared.open(target)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18) }
                Text(name).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: Self.row - 2)
            .background(isHovered ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? target : (hovered == target ? nil : hovered) }
    }
}

// MARK: Fan

/// A folder's items fanned out from its tile along a curve, as the Dock does: the folder first, then the items in
/// the order chosen, each with its name on a tilted pill, and "N More in Finder" at the end when they don't all fit.
struct FolderFan: View {
    let url: URL
    let sort: FolderSort

    private enum Entry: Hashable {
        case folder
        case item(URL)
        case more(Int)
    }

    @State private var all: [URL] = []
    @State private var shown = false
    @State private var hovered: Entry?
    @Environment(\.dockEdge) private var edge
    @Environment(\.dockAnchorOffset) private var offset
    @Environment(\.dismissDockPopover) private var dismiss

    /// The longest a name's pill, its gap and half an icon can reach beside the fan.
    private static let labelReach: CGFloat = 232
    private static let step: CGFloat = 54
    private static let icon: CGFloat = 44

    var body: some View {
        GeometryReader { proxy in
            // Along the way out; at the sides the names need room too.
            let span = edge.isVertical ? proxy.size.width - Self.labelReach : proxy.size.height
            // Rows that fit along the way out, less the folder itself and the "more" row.
            let rows = max(3, Int((span - 24) / Self.step))
            let fitsAll = all.count + 1 <= rows
            let visible = fitsAll ? all : Array(all.prefix(max(rows - 2, 1)))
            let hidden = all.count - visible.count
            let anchor = anchorPoint(in: proxy.size)
            ZStack {
                row(.folder, index: 0, anchor: anchor)
                ForEach(Array(visible.enumerated()), id: \.element) { index, item in
                    row(.item(item), index: index + 1, anchor: anchor)
                }
                if hidden > 0 { row(.more(hidden), index: visible.count + 1, anchor: anchor) }
            }
        }
        .onAppear {
            all = FolderContents.items(in: url, sort: sort)
            withAnimation { shown = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(url.lastPathComponent) fan")
    }

    /// Where the fan starts: beside the tile it came from.
    private func anchorPoint(in size: CGSize) -> CGPoint {
        switch edge {
        // Over the tile itself, but never so near the window's edge that a name is cut off.
        case .bottom: CGPoint(x: min(max(offset, Self.labelReach), size.width - 130), y: size.height - Self.icon / 2 - 4)
        case .left: CGPoint(x: Self.icon / 2 + 4, y: size.height / 2)
        case .right: CGPoint(x: size.width - Self.icon / 2 - 4, y: size.height / 2)
        }
    }

    /// The Nth item's place: out along the dock's normal, bent sideways a little more with each step.
    private func place(_ index: Int, from anchor: CGPoint) -> CGPoint {
        let along = CGFloat(index) * Self.step
        let bend = CGFloat(index * index) * 1.3
        switch edge {
        case .bottom: return CGPoint(x: anchor.x + bend, y: anchor.y - along)
        case .left: return CGPoint(x: anchor.x + along, y: anchor.y - bend)
        case .right: return CGPoint(x: anchor.x - along, y: anchor.y - bend)
        }
    }

    /// How far the curve has turned at the Nth item; the pills lean with it, more than the icons.
    private func tilt(_ index: Int) -> Double {
        atan(Double(index) * 2.6 / Double(Self.step)) * 180 / .pi
    }

    @ViewBuilder
    private func row(_ entry: Entry, index: Int, anchor: CGPoint) -> some View {
        let target = place(index, from: anchor)
        let current = shown ? target : anchor
        let isHovered = hovered == entry
        let labelOnLeading = edge != .left
        let name: String = switch entry {
        case .folder: url.lastPathComponent
        case .item(let item): item.lastPathComponent
        case .more(let count): "\(count) More in Finder"
        }
        Button {
            switch entry {
            case .item(let item): NSWorkspace.shared.open(item)
            default: NSWorkspace.shared.open(url)
            }
            dismiss()
        } label: {
            face(entry)
                .frame(width: Self.icon, height: Self.icon)
                .rotationEffect(.degrees((labelOnLeading ? 1 : -1) * tilt(index) * 0.7))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                .overlay(alignment: labelOnLeading ? .leading : .trailing) {
                    Text(name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 9)
                        .frame(height: 21)
                        .frame(maxWidth: 190)
                        .foregroundStyle(isHovered ? Color.white : Color.black.opacity(0.85))
                        .background {
                            Capsule().fill(isHovered ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(white: 0.96).opacity(0.86)))
                        }
                        .overlay { Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                        .fixedSize()
                        // The text follows the curve the files are on: it leans toward the icon, as in the Dock.
                        .rotationEffect(.degrees((labelOnLeading ? 1 : -1) * tilt(index) * 0.7), anchor: labelOnLeading ? .trailing : .leading)
                        .alignmentGuide(labelOnLeading ? .leading : .trailing) { d in
                            labelOnLeading ? d[.trailing] + 9 : d[.leading] - 9
                        }
                }
                .scaleEffect(isHovered ? 1.1 : 1)
                .animation(.spring(duration: 0.2, bounce: 0.3), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? entry : (hovered == entry ? nil : hovered) }
        .scaleEffect(shown ? 1 : 0.35)
        .opacity(shown ? 1 : 0)
        .position(current)
        .animation(.spring(duration: 0.4, bounce: 0.28).delay(Double(index) * 0.018), value: shown)
        .accessibilityLabel(name)
    }

    @ViewBuilder
    private func face(_ entry: Entry) -> some View {
        switch entry {
        case .folder:
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().interpolation(.high).scaledToFit()
        case .item(let item):
            FileThumbnail(url: item, size: Self.icon)
        case .more:
            Image(systemName: "arrowshape.turn.up.right.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color(white: 0.2))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color(white: 0.84)))
        }
    }
}
