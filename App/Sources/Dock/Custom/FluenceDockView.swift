import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The glass a dock, or one of its islands, is drawn on. None of these draw a shadow: the dock's window hugs the
/// bar, so a shadow here is clipped at the window's edge and, over the live backdrop, outlines only the rim, which
/// shows as a dark band round the corners.
struct DockSurface: View {
    let glass: DockProfile.Glass
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        switch glass {
        case .clear:
            DockGlassSurface(cornerRadius: cornerRadius)
        case .frosted:
            FrostedSurface(cornerRadius: cornerRadius)
        case .dark:
            ZStack {
                shape.fill(Color(white: 0.07).opacity(0.92))
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.08), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
            }
        }
    }
}

/// One dock: its groups of tiles on their glass, hugging the screen edge the profile chose.
struct FluenceDockView: View {
    let model: FluenceDockModel
    @State private var appsTargeted = false
    var body: some View {
        let metrics = model.metrics
        let profile = model.profile
        let vertical = metrics.vertical
        let groups = metrics.groups(model.tiles)
        let outer = vertical ? AnyLayout(VStackLayout(spacing: DockMetrics.groupGap)) : AnyLayout(HStackLayout(spacing: DockMetrics.groupGap))
        let tuck = metrics.thickness + metrics.margin + 12

        ZStack(alignment: vertical ? .top : .leading) {
            if profile.style == .edge {
                DockSurface(glass: profile.glass, cornerRadius: 0)
                    .frame(width: vertical ? metrics.thickness : nil, height: vertical ? nil : metrics.thickness)
                    .contextMenu { dockMenu }
            }
            if profile.style == .bar {
                // One piece of glass for the whole page; it eases to the length of the page that comes in.
                DockSurface(glass: profile.glass, cornerRadius: metrics.thickness * 0.30)
                    .frame(width: vertical ? metrics.thickness : model.barLength, height: vertical ? model.barLength : metrics.thickness)
                    .padding(vertical ? .top : .leading, model.contentInset)
                    .contextMenu { dockMenu }
            }
            ZStack(alignment: vertical ? .top : .leading) {
                outer {
                    if groups.isEmpty {
                        emptyPage(metrics: metrics)
                    }
                    ForEach(groups, id: \.first?.id) { group in
                        groupView(group, metrics: metrics)
                    }
                }
                .id(model.page)
                .transition(.dockPage(direction: model.pageDirection, travel: 26))
            }
            .padding(vertical ? .top : .leading, model.contentInset)
            .overlay {
                // Apps dropped from Finder are added to the dock; the outline says the dock is taking them.
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(appsTargeted ? 0.9 : 0), lineWidth: 2)
                    .allowsHitTesting(false)
                    .animation(FluenceMotion.hover, value: appsTargeted)
            }
            .onDrop(of: [.fileURL], delegate: DockAppsDropDelegate(model: model, targeted: $appsTargeted))
        }
        .padding(profile.edge == .bottom ? .bottom : (profile.edge == .left ? .leading : .trailing), metrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: profile.edge == .bottom ? .bottomLeading : (profile.edge == .left ? .topLeading : .topTrailing))
        .offset(x: model.tuckedAway ? (profile.edge == .left ? -tuck : (profile.edge == .right ? tuck : 0)) : 0,
                y: model.tuckedAway && profile.edge == .bottom ? tuck : 0)
        .opacity(model.tuckedAway ? 0 : 1)
        .environment(\.colorScheme, profile.glass == .clear ? (model.contentScheme ?? currentScheme) : .dark)
        .environment(\.dockContentScheme, profile.glass == .clear ? model.contentScheme : nil)
        .animation(.easeInOut(duration: 0.25), value: model.contentScheme)
        .overlay {
            // Where files held over the dock would land.
            if let line = model.dropLine {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: vertical ? line.length : 3, height: vertical ? 3 : line.length)
                    .shadow(color: Color.accentColor.opacity(0.6), radius: 4)
                    .position(line.center)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .animation(FluenceMotion.hover, value: model.dropLine)
        .coordinateSpace(name: DockSpace.name)
        .onPreferenceChange(DockTileFramesKey.self) { model.frames = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fluence Dock, \(profile.name)")
    }

    @Environment(\.colorScheme) private var currentScheme

    /// What a page with no tiles shows, so the dock stays visible and can be edited or turned to another page.
    @ViewBuilder
    private func emptyPage(metrics: DockMetrics) -> some View {
        let profile = model.profile
        let label = VStack(spacing: 2) {
            Image(systemName: "square.dashed").font(.system(size: 16, weight: .medium))
            Text("Empty page").font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .frame(width: metrics.vertical ? metrics.thickness : metrics.emptyLength,
               height: metrics.vertical ? metrics.emptyLength : metrics.thickness)
        .contentShape(Rectangle())
        .accessibilityIdentifier("fdock-empty-page")
        .contextMenu { dockMenu }
        if profile.style == .islands {
            label.background { DockSurface(glass: profile.glass, cornerRadius: metrics.thickness * 0.42) }
        } else {
            label
        }
    }

    @ViewBuilder
    private func groupView(_ group: [DockTile], metrics: DockMetrics) -> some View {
        let profile = model.profile
        let inner = metrics.vertical ? AnyLayout(VStackLayout(spacing: metrics.spacing)) : AnyLayout(HStackLayout(spacing: metrics.spacing))
        let radius: CGFloat = profile.style == .islands ? metrics.thickness * 0.42 : metrics.thickness * 0.30
        inner {
            ForEach(group) { tile in
                DockTileView(model: model, tile: tile)
            }
        }
        .padding(DockMetrics.pad)
        // The group holding the carried tile draws over the others.
        .zIndex(group.contains { $0.id == model.drag?.id } ? 5 : 0)
        .background {
            if profile.style == .islands {
                DockSurface(glass: profile.glass, cornerRadius: radius).contextMenu { dockMenu }
            }
        }
    }

    @ViewBuilder
    private var dockMenu: some View {
        DockCommonMenu(model: model)
    }
}

/// The entries every right-click on the dock ends with: edit, switch profile, settings.
struct DockCommonMenu: View {
    let model: FluenceDockModel

    var body: some View {
        let controller = FluenceDockController.shared
        let store = DockProfileStore.shared
        if model.editing {
            Button("Done Editing") { controller.setEditing(nil) }
        } else {
            Button("Edit Dock…") { controller.setEditing(model.profile.id) }
        }
        Menu("Profile on This Display") {
            ForEach(store.profiles) { profile in
                Button {
                    store.assign(profile.id.uuidString, toDisplay: model.displayID)
                } label: {
                    if profile.id == model.profile.id { Label(profile.name, systemImage: "checkmark") } else { Text(profile.name) }
                }
            }
        }
        Button("Dock Settings…") { controller.openSettings() }
    }
}

/// One tile: an app, a widget, the Trash, or a piece of layout.
private struct DockTileView: View {
    let model: FluenceDockModel
    let tile: DockTile
    @State private var apps = DockAppsModel.shared
    @State private var dropTargeted = false

    private var item: DockItem { tile.item }
    private var controller: FluenceDockController { .shared }

    private var title: String { tile.title }

    var body: some View {
        let metrics = model.metrics
        let dragged = model.drag?.id == tile.id
        let merging = model.drag?.mergeTarget == tile.id
        let size = metrics.tile
        let length = metrics.length(tile)
        let art = size * DockAppFolderLayout.artRatio
        let shape = RoundedRectangle(cornerRadius: art * DockAppFolderLayout.cornerRatio, style: .continuous)
        ZStack {
            // Where the carried tile will land.
            if dragged {
                shape.fill(.white.opacity(model.drag?.mergeTarget == nil ? 0.16 : 0.05))
                    .overlay(shape.strokeBorder(.white.opacity(model.drag?.mergeTarget == nil ? 0.4 : 0.12), lineWidth: 1))
                    .overlay(alignment: metrics.vertical ? .top : .leading) {
                        // The drop line: the tile goes in here.
                        if model.drag?.mergeTarget == nil {
                            Capsule().fill(Color.accentColor)
                                .frame(width: metrics.vertical ? art * 0.8 : 3, height: metrics.vertical ? 3 : art * 0.8)
                                .shadow(color: Color.accentColor.opacity(0.6), radius: 3)
                                .offset(x: metrics.vertical ? 0 : -(metrics.spacing / 2 + 1.5), y: metrics.vertical ? -(metrics.spacing / 2 + 1.5) : 0)
                        }
                    }
                    .frame(width: tile.item.kind == .widget ? length : art, height: tile.item.kind == .widget ? size : art)
                    .transition(.opacity)
            }
            tileBody
                .opacity(dragged ? 0.98 : 1)
                .scaleEffect(dragged ? (model.drag?.mergeTarget == nil ? 1.14 : 0.78) : (merging ? 1.1 : 1))
                .shadow(color: .black.opacity(dragged ? 0.35 : 0), radius: dragged ? 10 : 0, y: dragged ? 5 : 0)
                .overlay {
                    // Dark under the carried tile: it will make a folder.
                    if merging { shape.fill(.black.opacity(0.5)).frame(width: art, height: art).allowsHitTesting(false) }
                }
                .offset(dragOffset)
                .animation(FluenceMotion.pop, value: merging)
        }
        .frame(width: length, height: size)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: DockTileFramesKey.self, value: [tile.id: proxy.frame(in: .named(DockSpace.name))])
            }
        }
        .zIndex(dragged ? 100 : (model.hovered == tile.id ? 2 : 0))
        .simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(DockSpace.name))
                .onChanged { controller.pointerMoved(tile, to: $0.location, in: model) }
                .onEnded { _ in controller.pointerUp(tile, in: model) },
            including: tile.transient || item.kind == .running ? .subviews : .all
        )
    }

    /// Where the carried tile is drawn, from its slot to under the pointer.
    private var dragOffset: CGSize {
        guard let drag = model.drag, drag.id == tile.id, let frame = model.frames[tile.id] else { return .zero }
        return CGSize(width: drag.pointer.x - drag.grab.width - frame.midX, height: drag.pointer.y - drag.grab.height - frame.midY)
    }

    @ViewBuilder private var tileBody: some View {
        let metrics = model.metrics
        let features = model.profile.features
        let edge = model.profile.edge
        let size = metrics.tile
        let length = metrics.length(tile)
        let focused = model.keyboardActive && model.keyFocus == tile.id
        let isHovered = (model.hovered == tile.id && !model.editing && model.drag == nil && !model.keyboardActive) || focused
        let interactive = item.kind == .app || item.kind == .widget || item.kind == .trash || item.kind == .folder
        let motionApp = item.kind == .app
        let mine = apps.attention(for: item)
        // An open folder's preview already shows its name, so no icon shows a hover name until it closes.
        let folderOpen = model.openWidgetID.map { $0.hasPrefix("folder:") || $0.hasPrefix("appfolder:") } == true
        let anchor: UnitPoint = edge == .bottom ? .bottom : (edge == .left ? .leading : .trailing)

        content(size: size, length: length)
            .frame(width: metrics.vertical ? size : length, height: metrics.vertical ? length : size)
            .background {
                if model.profile.style == .bare, interactive {
                    DockSurface(glass: model.profile.glass, cornerRadius: size * 0.26)
                }
            }
            .allowsHitTesting(!model.editing)
            .modifier(DockAppMotion(launching: motionApp && model.profile.features.launchBounce && apps.launching.contains(item.ref),
                                    attention: motionApp && model.profile.features.attentionBounce ? mine : 0,
                                    edge: edge, size: size))
            .modifier(DockMagnify(model: model, tileID: tile.id, enabled: features.magnify && tile.magnifies(vertical: metrics.vertical),
                                  anchor: anchor, size: size))
            .overlay(alignment: edge == .bottom ? .bottom : (edge == .left ? .leading : .trailing)) {
                if item.kind == .app, features.runningIndicators, apps.isRunning(item.ref) {
                    Circle().fill(.primary.opacity(0.85)).frame(width: 4, height: 4)
                        .offset(x: edge == .left ? -6 : (edge == .right ? 6 : 0), y: edge == .bottom ? 6 : 0)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topTrailing) { badge(features) }
            .overlay(alignment: .topLeading) {
                if item.kind == .app, features.spaceIndicators, !model.editing, apps.isRunning(item.ref) {
                    DockSpaceMarks(model: model, bundleID: item.ref, name: title)
                }
            }
            .overlay {
                // The keyboard's choice, and the digit that jumps to it.
                if model.keyboardActive, interactive {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: focused ? 3 : 0)
                            .padding(-2)
                        if let slot = slotNumber {
                            Text(slot)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(focused ? Color.accentColor : Color(white: 0.16).opacity(0.92), in: Circle())
                                .offset(x: -4, y: -4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if isHovered, interactive, features.hoverLabels, edge == .bottom, model.previewing != tile.id, !folderOpen {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .foregroundStyle(.white)
                        .background(Color(white: 0.13).opacity(0.94), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                        .fixedSize()
                        .offset(y: -(features.magnify ? 36 + size * 0.38 : 36))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay { if model.editing { editChrome(metrics: metrics) } }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { model.hovered = tile.id } else if model.hovered == tile.id { model.hovered = nil }
                if item.kind == .app { controller.appHover(tile, in: model, hovering: inside) }
            }
            .help(folderOpen || (features.hoverLabels && edge == .bottom && interactive) ? "" : title)
            .contextMenu { menu }
            .accessibilityElement(children: model.editing ? .contain : .combine)
            .accessibilityLabel(title)
            .accessibilityValue(accessibilityState)
            .accessibilityHint(slotHint)
            .accessibilityAddTraits(focused ? .isSelected : [])
            .modifier(WidgetAccessibilityActions(widget: tile.widget))
            .accessibilityIdentifier("fdock-" + item.kind.rawValue + (item.ref.isEmpty ? "" : "-" + item.ref))
    }

    // MARK: Accessibility and keyboard

    /// "1"–"9" and "0" for the first ten tiles the keyboard can reach.
    private var slotNumber: String? {
        guard let index = model.tiles.filter(\.isInteractive).firstIndex(where: { $0.id == tile.id }), index < 10 else { return nil }
        return index == 9 ? "0" : "\(index + 1)"
    }

    private var slotHint: String {
        let all = model.tiles.filter(\.isInteractive)
        guard let index = all.firstIndex(where: { $0.id == tile.id }) else { return "" }
        return "\(index + 1) of \(all.count)"
    }

    /// Running state or the widget's live value, read after the name.
    private var accessibilityState: String {
        switch item.kind {
        case .app: apps.isRunning(item.ref) ? "Running" : ""
        case .widget: tile.widget?.accessibilityValue?() ?? ""
        default: ""
        }
    }

    // MARK: Faces

    @ViewBuilder
    private func content(size: CGFloat, length: CGFloat) -> some View {
        switch item.kind {
        case .app:
            Button {
                guard controller.clickAllowed(in: model) else { return }
                DockWindowPreviews.shared.close()
                apps.activate(item, hideIfFront: model.profile.features.clickFrontAppHides)
            } label: {
                Image(nsImage: apps.icon(for: item)).resizable().interpolation(.high).scaledToFit()
            }
            .buttonStyle(DockAppButtonStyle())
            .modifier(DockAppDropModifier(item: item, model: model, enabled: model.profile.features.dropOnApps && !model.editing))
        case .widget, .folder:
            if let widget = tile.widget {
                let wide = item.wide && !model.metrics.vertical
                if wide, widget.inlineInteractive, let inline = widget.inline {
                    // Controls of its own on the face (transport buttons): drawn at the tile's true size and not
                    // wrapped in the tile's button, which would swallow their clicks.
                    inline()
                        .environment(\.dockTileSide, size)
                        .environment(\.dockOpenPopup, { if controller.clickAllowed(in: model) { controller.toggle(widget, in: model) } })
                        .frame(width: length, height: size)
                        .clipped()
                        .modifier(DockTileDropModifier(widget: widget))
                } else {
                Button { if controller.clickAllowed(in: model) { controller.toggle(widget, in: model) } } label: {
                    Group {
                        if wide {
                            // Wide faces are drawn for a roomier tile than two small ones; below that they are
                            // drawn at the width they need and scaled to fit, rather than cut off.
                            let natural = max(length, min(widget.expandedWidth, 150))
                            let scale = length / natural
                            (widget.inline?() ?? AnyView(DockInlineLabel(symbol: widget.symbol, title: widget.title)))
                                .frame(width: natural, height: size / scale, alignment: .leading)
                                .scaleEffect(scale)
                                .frame(width: length, height: size)
                        } else {
                            widget.tile().dockTileFrame(size)
                        }
                    }
                    .clipped()
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .modifier(FolderPlate(plain: item.kind == .folder || widget.id.hasPrefix("folder:")))
                .modifier(DockTileDropModifier(widget: widget))
                }
            }
        case .trash:
            TrashFace(apps: apps, targeted: dropTargeted, size: size)
                .overlay {
                    // The whole tile takes the drop, not only the picture.
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { apps.openTrash() }
                        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                            FileDrop.urls(from: providers) { urls in apps.moveToTrash(urls) }
                            return true
                        }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(apps.trashCount == 0 ? "Empty" : "\(apps.trashCount) item\(apps.trashCount == 1 ? "" : "s")")
                .accessibilityAction { apps.openTrash() }
        case .running:
            // Only drawn while editing: where apps that aren't kept in the dock will appear.
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .overlay { Image(systemName: "square.stack").font(.system(size: size * 0.32)).foregroundStyle(Color.accentColor) }
                .padding(4)
        case .spacer:
            if model.editing {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .padding(.vertical, 6)
            } else {
                Color.clear
            }
        case .divider:
            Capsule().fill(.primary.opacity(0.28))
                .frame(width: model.metrics.vertical ? size * 0.6 : 1.5, height: model.metrics.vertical ? 1.5 : size * 0.6)
        }
    }

    @ViewBuilder
    private func badge(_ features: DockProfile.Features) -> some View {
        if item.kind == .app, features.badges, let text = apps.badge(for: item) {
            Text(text)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 17, minHeight: 17)
                .background(.red, in: Capsule())
                .offset(x: 4, y: -4)
                .accessibilityLabel("\(text) new")
        } else if item.kind == .widget, let state = tile.widget?.badge {
            DockBadgeView(state: state)
        }
    }

    /// The controls shown on a tile while the dock is being edited.
    @ViewBuilder
    private func editChrome(metrics: DockMetrics) -> some View {
        ZStack {
            Color.clear
            if !tile.transient {
                Button { controller.remove(item, from: model.profile.id) } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(white: 0.25))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -6, y: -6)
                .accessibilityLabel("Remove \(title)")
                .accessibilityIdentifier("fdock-remove-" + item.kind.rawValue + (item.ref.isEmpty ? "" : "-" + item.ref))
            }
            if item.kind == .widget, !metrics.vertical {
                Button { controller.setWide(!item.wide, item: item, in: model.profile.id) } label: {
                    Image(systemName: item.wide ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.line.vertical.and.arrow.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 6, y: 6)
                .accessibilityLabel(item.wide ? "Make \(title) standard width" : "Make \(title) wide")
                .accessibilityIdentifier("fdock-size-" + item.ref)
            }
        }
    }

    // MARK: Menu

    @ViewBuilder
    private var menu: some View {
        let profile = model.profile.id
        switch item.kind {
        case .app:
            DockAppMenu(model: model, tile: tile)
        case .widget:
            if let widget = tile.widget {
                ForEach(widget.menuActions) { action in
                    Button {
                        widget.performAction?(action.id)
                    } label: {
                        if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                    }
                }
                if let extra = widget.contextMenu { extra() }
                if !widget.menuActions.isEmpty || widget.contextMenu != nil { Divider() }
                if !model.metrics.vertical {
                    Button(item.wide ? "Standard Width" : "Wide (Two Tiles)") { controller.setWide(!item.wide, item: item, in: profile) }
                }
                Button("Remove from Dock") { controller.remove(item, from: profile) }
            }
        case .folder:
            if let widget = tile.widget { Button("Open Folder") { controller.toggle(widget, in: model) } }
            Button("Ungroup Apps") { controller.ungroup(item.id, in: profile) }
            Divider()
            Button("Remove Folder and Apps") { controller.remove(item, from: profile) }
        case .trash:
            Button("Open Trash") { apps.openTrash() }
            Button("Empty Trash…") { apps.emptyTrash() }.disabled(!apps.trashHasItems)
            Divider()
            Button("Remove from Dock") { controller.remove(item, from: profile) }
        case .spacer, .divider, .running:
            if !tile.transient { Button("Remove \(title)") { controller.remove(item, from: profile) } }
        }
        Divider()
        DockCommonMenu(model: model)
    }
}

/// App icons have no highlight plate; they dim a little while pressed, as in the macOS Dock.
private struct DockAppButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.18 : 0)
            .animation(FluenceMotion.press, value: configuration.isPressed)
    }
}

/// Lets files be dropped on an app tile to open them with that app.
private struct DockAppDropModifier: ViewModifier {
    let item: DockItem
    let model: FluenceDockModel
    let enabled: Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .brightness(targeted ? -0.2 : 0)
                .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                    FileDrop.urls(from: providers) { urls in
                        // Apps, and folders (unless Option is held), dropped on an app are added to the dock beside
                        // it; anything else opens in that app.
                        let folders = FluenceDockController.isOnlyFolders(urls) && !NSEvent.modifierFlags.contains(.option)
                        if FluenceDockController.containsApps(urls) || folders {
                            FluenceDockController.shared.addApps(urls, after: item.id, in: model)
                        } else {
                            DockAppsModel.shared.open(urls, with: item)
                        }
                    }
                    return true
                }
        } else {
            content
        }
    }
}

// MARK: - Edit tray

/// What can be added to the dock being edited: layout pieces, widgets not yet on it, and running apps.
struct DockEditTray: View {
    let profileID: UUID
    @State private var store = DockProfileStore.shared
    @State private var apps = DockAppsModel.shared

    var body: some View {
        let profile = store.profile(profileID)
        let items = profile?.allItems ?? []
        let widgets = DockBarController.shared.allWidgets().filter { widget in !items.contains { $0.kind == .widget && $0.ref == widget.id } }
        let running = apps.running.filter { app in
            app.bundleID != Bundle.main.bundleIdentifier && !items.contains { $0.kind == .app && $0.ref == app.bundleID }
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Editing “\(profile?.name ?? "Dock")”" + ((profile?.pages.count ?? 1) > 1 ? " · page \((profile?.page ?? 0) + 1) of \(profile?.pages.count ?? 1)" : "")).font(.headline)
                    Text("Press and hold a tile, then drag to reorder it, or onto an app to make a folder. Use − to remove a tile and the blue handle to resize a widget. Swipe two fingers up or down over the dock to turn pages.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                // Drawn by hand: the panel never becomes the active window, so a system button would look disabled.
                Button { FluenceDockController.shared.setEditing(nil) } label: {
                    Text("Done").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 30)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                    .accessibilityIdentifier("fdock-edit-done")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if (profile?.pages.count ?? 1) < DockProfile.pageLimit {
                        chip("New Page", symbol: "plus.rectangle.on.rectangle", id: "page-new") { store.addPage(profileID) }
                    }
                    if (profile?.pages.count ?? 1) > 1 {
                        chip("Next Page", symbol: "chevron.down", id: "page-next") { FluenceDockController.shared.step(1, profile: profileID) }
                        chip("Previous Page", symbol: "chevron.up", id: "page-prev") { FluenceDockController.shared.step(-1, profile: profileID) }
                        if profile?.items.isEmpty == true {
                            chip("Remove Page", symbol: "minus.rectangle", id: "page-remove") { store.removeEmptyPage(profileID) }
                        }
                    }
                    chip("Spacer", symbol: "arrow.left.and.right", id: "spacer") { add(DockItem(kind: .spacer)) }
                    chip("Divider", symbol: "line.diagonal", id: "divider") { add(DockItem(kind: .divider)) }
                    if !items.contains(where: { $0.kind == .trash }) {
                        chip("Trash", symbol: "trash", id: "trash") { add(DockItem(kind: .trash)) }
                    }
                    if !items.contains(where: { $0.kind == .running }) {
                        chip("Running Apps", symbol: "square.stack", id: "running") { add(DockItem(kind: .running)) }
                    }
                    chip("App…", symbol: "plus.app", id: "app") { DockAppPicker.pick { add($0) } }
                    ForEach(widgets) { widget in
                        chip(widget.title, symbol: widget.symbol, id: "widget-" + widget.id) { add(.widget(widget.id)) }
                    }
                    ForEach(running) { app in
                        let item = DockItem.app(bundleID: app.bundleID, path: app.path)
                        Button { add(item) } label: {
                            chipLabel(app.name) { Image(nsImage: apps.icon(for: item)).resizable().scaledToFit().frame(width: 30, height: 30) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("fdock-add-app-" + app.bundleID)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { FrostedSurface(cornerRadius: 22) }
        .environment(\.colorScheme, .dark)
    }

    private func add(_ item: DockItem) {
        withAnimation(FluenceMotion.resize) { store.update(profileID) { $0.items.append(item) } }
    }

    private func chip(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            chipLabel(title) { Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(width: 30, height: 30) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("fdock-add-" + id)
    }

    private func chipLabel(_ title: String, @ViewBuilder icon: () -> some View) -> some View {
        VStack(spacing: 5) {
            icon()
            Text(title).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
        }
        .frame(width: 78, height: 68)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Add \(title)")
    }
}

/// Asks for an app and hands back a tile for it.
@MainActor
enum DockAppPicker {
    static func pick(_ completion: (DockItem) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Dock"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundleID = Bundle(url: url)?.bundleIdentifier else { continue }
            completion(.app(bundleID: bundleID, path: url.path))
        }
    }
}

/// The Trash tile: the system's empty and full cans, a plate and a lift while files are held over it, a bounce when
/// they land, and a shake when they can't go.
private struct TrashFace: View {
    let apps: DockAppsModel
    let targeted: Bool
    let size: CGFloat

    private struct Motion { var scale = 1.0; var x = 0.0 }

    var body: some View {
        let full = apps.trashHasItems
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(.white.opacity(targeted ? 0.24 : 0))
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .strokeBorder(.white.opacity(targeted ? 0.5 : 0), lineWidth: 1))
            ZStack {
                can(NSImage.trashEmptyName).opacity(full ? 0 : 1).scaleEffect(full ? 0.88 : 1)
                can(NSImage.trashFullName).opacity(full ? 1 : 0).scaleEffect(full ? 1 : 1.1)
            }
            .animation(FluenceMotion.pop, value: full)
            .scaleEffect(targeted ? 1.14 : 1)
            .animation(FluenceMotion.pop, value: targeted)
            .keyframeAnimator(initialValue: Motion(), trigger: apps.trashPulse) { content, motion in
                content.scaleEffect(motion.scale)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    CubicKeyframe(0.84, duration: 0.07)
                    SpringKeyframe(1.14, duration: 0.2, spring: .bouncy)
                    SpringKeyframe(1.0, duration: 0.25, spring: .smooth)
                }
            }
            .keyframeAnimator(initialValue: Motion(), trigger: apps.trashShake) { content, motion in
                content.offset(x: motion.x)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    CubicKeyframe(-7, duration: 0.05)
                    CubicKeyframe(7, duration: 0.08)
                    CubicKeyframe(-5, duration: 0.08)
                    CubicKeyframe(4, duration: 0.07)
                    CubicKeyframe(0, duration: 0.06)
                }
            }
        }
        .animation(FluenceMotion.hover, value: targeted)
    }

    private func can(_ name: NSImage.Name) -> some View {
        Image(nsImage: NSImage(named: name) ?? NSImage()).resizable().interpolation(.high).scaledToFit()
    }
}

/// A widget's menu actions as VoiceOver actions on its tile (Play / Pause, Clear All).
private struct WidgetAccessibilityActions: ViewModifier {
    let widget: DockWidget?

    func body(content: Content) -> some View { apply(AnyView(content)) }

    private func apply(_ content: AnyView) -> AnyView {
        guard let widget else { return content }
        var view = content
        for action in widget.menuActions {
            view = AnyView(view.accessibilityAction(named: Text(action.title)) { widget.performAction?(action.id) })
        }
        return view
    }
}

/// Folders and stacks have no highlight plate under the pointer, like app icons: they only dim a little while pressed.
private struct FolderPlate: ViewModifier {
    let plain: Bool

    func body(content: Content) -> some View {
        if plain {
            content.buttonStyle(DockAppButtonStyle())
        } else {
            content.buttonStyle(DockTileButtonStyle())
        }
    }
}
