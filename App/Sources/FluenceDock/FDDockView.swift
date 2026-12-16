import AppKit
import ApplicationServices
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct FDSlot: Identifiable {
    let tile: FDTile
    let along: CGFloat
    let length: CGFloat
    let scale: CGFloat
    var id: String { tile.id }
}

/// Everything the dock view draws from. The controller feeds it pointer positions; the view only reads.
@MainActor
@Observable
final class FDDockModel {
    var tiles: [FDTile] = [] { didSet { version &+= 1 } }
    var settings = FDSettings() { didSet { version &+= 1 } }
    var profile = FDProfile()
    var activeName = ""
    /// Pointer position along the dock, in panel coordinates, or nil when it is away.
    var pointer: CGFloat?
    var panelLength: CGFloat = 0
    var panelCross: CGFloat = 0
    var expanded = false
    var trashFull = false
    var launching: Set<String> = []
    var frontPID: pid_t = 0
    var dragging: String?
    var stacks: [UUID: FDStack] = [:]
    var counts: [pid_t: Int] = [:]
    var badges: [String: String] = [:]
    var profileIcon: NSImage?
    var backgroundImage: NSImage?

    @ObservationIgnored var onOpen: ((FDTile) -> Void)?
    @ObservationIgnored var onProfileMenu: (() -> Void)?
    @ObservationIgnored var onMenu: ((FDTile) -> NSMenu?)?

    // MARK: Metrics

    var fit: CGFloat = 1 { didSet { version &+= 1 } }
    var size: CGFloat { CGFloat(settings.iconSize) * fit }
    var pad: CGFloat { max(6, (size * 0.14).rounded()) }
    var gap: CGFloat { settings.spacing.gap }
    var vertical: Bool { settings.edge.vertical }
    var shelfOpen = false { didSet { version &+= 1 } }
    /// The window is tall enough for the shelf. It grows before the shelf animates in and shrinks after it animates out.
    var shelfFrame = false
    @ObservationIgnored var version = 0
    @ObservationIgnored private var cacheKey = [Double](repeating: -1, count: 8)
    @ObservationIgnored private var cacheValue: (slots: [FDSlot], barStart: CGFloat, barLength: CGFloat)?
    /// A dock panel (Control Center, widget panel) is open: icons hold still.
    var frozen = false
    /// A hover panel (window previews, a widget) is showing; the dock's own name tooltip would only repeat what it says.
    var hoverPanelOpen = false
    static let shelfHeight = FDMetrics.shelfHeight
    static let shelfWidth: CGFloat = 720
    /// Room the shelf takes between the screen edge and the icon row.
    var shelfOffset: CGFloat { shelfOpen ? Self.shelfHeight : 0 }
    var barCross: CGFloat { size + pad * 2 + shelfOffset }
    var baseCross: CGFloat { size + pad * 2 }
    var maxScale: CGFloat { settings.magnification == .none ? 1 : CGFloat(settings.magnifyScale) }
    var headroom: CGFloat { (maxScale - 1) * size }
    static let tooltipRoom: CGFloat = 40

    func baseLength(_ t: FDTile) -> CGFloat {
        switch t.kind {
        case .separator: return 14
        case .spacer: return size * 0.5
        case .profile: return 28
        case .stack:
            let slots = CGFloat(t.stackID.flatMap { stacks[$0] }?.size.slots ?? 1)
            return size * slots + gap * (slots - 1)
        default: return size
        }
    }
    func magnifies(_ t: FDTile) -> Bool { t.kind != .separator && t.kind != .spacer && t.kind != .stack && t.kind != .profile }

    var baseBarLength: CGFloat {
        guard !tiles.isEmpty else { return pad * 2 }
        return pad * 2 + tiles.reduce(0) { $0 + baseLength($1) } + gap * CGFloat(tiles.count - 1)
    }

    /// Extra length the bar can grow by when magnified, so the window can be sized to hold it.
    var maxGrowth: CGFloat {
        guard settings.magnification != .none else { return 0 }
        let reach = max(1, Int(ceil(2 * settings.magnifyRadius / (size + gap))))
        let affected = CGFloat(min(reach, tiles.filter { magnifies($0) }.count))
        return headroom * affected * 0.62 + 4
    }

    private func curve(_ d: CGFloat) -> CGFloat {
        let r = min(d / CGFloat(settings.magnifyRadius), 1)
        let k = (1 + cos(.pi * r)) / 2
        switch settings.magnification {
        case .none: return 1
        case .normal, .bounce: return 1 + (maxScale - 1) * k
        case .wavy:
            let ripple = 1 + 0.22 * sin(.pi * r * 3) * (1 - r)
            return 1 + (maxScale - 1) * k * ripple
        }
    }

    // MARK: Layout

    func layout(length: CGFloat? = nil) -> (slots: [FDSlot], barStart: CGFloat, barLength: CGFloat) {
        let panelLength = length ?? self.panelLength
        // One pointer event asks for the layout several times (drawing, hover, tracking); compute it once.
        let key: [Double] = [Double(pointer ?? -9999), expanded ? 1 : 0, shelfOpen ? 1 : 0, frozen ? 1 : 0, Double(panelLength), Double(version), Double(fit), Double(tiles.count)]
        if key == cacheKey, let hit = cacheValue { return hit }
        let result = computeLayout(panelLength)
        cacheKey = key; cacheValue = result
        return result
    }

    private func computeLayout(_ panelLength: CGFloat) -> (slots: [FDSlot], barStart: CGFloat, barLength: CGFloat) {
        let n = tiles.count
        guard n > 0 else { return ([], 0, 0) }
        let lens = tiles.map(baseLength)
        var baseOff: [CGFloat] = []
        var x = pad
        for i in 0..<n { baseOff.append(x); x += lens[i] + gap }
        let baseTotal = baseBarLength
        let centers = (0..<n).map { baseOff[$0] + lens[$0] / 2 }

        func place(_ scales: [CGFloat]) -> (off: [CGFloat], len: [CGFloat], total: CGFloat) {
            var off: [CGFloat] = [], len: [CGFloat] = []
            var cursor = pad
            for i in 0..<n {
                let l = lens[i] * scales[i]
                off.append(cursor); len.append(l)
                cursor += l + gap
            }
            return (off, len, cursor - gap + pad)
        }
        func scales(at xu: CGFloat) -> [CGFloat] {
            (0..<n).map { i in magnifies(tiles[i]) ? curve(abs(xu - centers[i])) : 1 }
        }

        var sc = [CGFloat](repeating: 1, count: n)
        var placed = place(sc)
        var barStart = (panelLength - baseTotal) / 2
        if let p = pointer, settings.magnification != .none, expanded, !shelfOpen, !frozen {
            var lo: CGFloat = 0, hi = baseTotal
            for _ in 0..<26 {
                let mid = (lo + hi) / 2
                let s = scales(at: mid)
                let pl = place(s)
                let start = (panelLength - pl.total) / 2
                // Where unmagnified coordinate `mid` ends up once magnified.
                var knotsU: [CGFloat] = [0], knotsM: [CGFloat] = [0]
                for i in 0..<n {
                    knotsU.append(baseOff[i]); knotsM.append(pl.off[i])
                    knotsU.append(baseOff[i] + lens[i]); knotsM.append(pl.off[i] + pl.len[i])
                }
                knotsU.append(baseTotal); knotsM.append(pl.total)
                var mapped = pl.total
                for j in 1..<knotsU.count where mid <= knotsU[j] {
                    let span = knotsU[j] - knotsU[j - 1]
                    let t = span > 0 ? (mid - knotsU[j - 1]) / span : 0
                    mapped = knotsM[j - 1] + t * (knotsM[j] - knotsM[j - 1])
                    break
                }
                if start + mapped < p { lo = mid } else { hi = mid }
            }
            sc = scales(at: (lo + hi) / 2)
            placed = place(sc)
            barStart = (panelLength - placed.total) / 2
        }
        // Edges land on whole device pixels so icons never resample at half-pixel offsets between frames.
        let px = NSScreen.main?.backingScaleFactor ?? 2
        func snap(_ v: CGFloat) -> CGFloat { (v * px).rounded() / px }
        let slots = (0..<n).map { i -> FDSlot in
            let a = barStart + placed.off[i]
            let sa = snap(a), sb = snap(a + placed.len[i])
            return FDSlot(tile: tiles[i], along: sa, length: max(sb - sa, 0), scale: sc[i])
        }
        return (slots, barStart, placed.total)
    }

    func hovered(in slots: [FDSlot]) -> FDSlot? {
        guard let p = pointer, expanded else { return nil }
        return slots.first { $0.tile.kind != .separator && $0.tile.kind != .spacer && p >= $0.along - gap / 2 && p <= $0.along + $0.length + gap / 2 }
    }
}

// MARK: - View

struct FDDockView: View {
    let model: FDDockModel
    @Namespace private var glassSpace

    private var spring: Animation {
        let speed = model.settings.animationSpeed
        return (model.settings.magnification == .bounce ? FDMotion.bounce(speed: speed) : FDMotion.magnify(speed: speed)) ?? .linear(duration: 0)
    }

    var body: some View {
        // Sizes come from the window as it really is, so a stale cached size can never draw the dock off its edge.
        GeometryReader { geo in
            content(length: model.vertical ? geo.size.height : geo.size.width, cross: model.vertical ? geo.size.width : geo.size.height)
        }
    }

    @ViewBuilder
    private func content(length panelLength: CGFloat, cross panelCross: CGFloat) -> some View {
        let (slots, barStart, barLength) = model.layout(length: panelLength)
        let hover = model.hovered(in: slots)
        let s = model.settings
        ZStack(alignment: .topLeading) {
            let taskbar = s.dockStyle == .taskbar
            let bgLength = taskbar ? panelLength : barLength
            let bgCenter = taskbar ? panelLength / 2 : barStart + barLength / 2
            // One glass shape for the whole bar, kept across the shelf opening and closing so it grows and shrinks as the same piece.
            GlassEffectContainer {
                FDBarBackground(settings: s, length: bgLength, cross: model.barCross, vertical: model.vertical, image: model.backgroundImage)
                    .glassEffectID("dockBar", in: glassSpace)
            }
                .frame(width: model.vertical ? model.barCross : bgLength, height: model.vertical ? bgLength : model.barCross)
                .position(point(along: bgCenter, cross: model.barCross / 2, panelCross: panelCross))
            if model.shelfOpen, !model.vertical {
                let contentW = max(160, (taskbar ? panelLength : barLength) - model.pad * 2)
                FDShelfView(model: FDController.shared.features.tray.model, width: contentW)
                    .frame(width: contentW, height: FDDockModel.shelfHeight - FDMetrics.shelfContentInset, alignment: .top)
                    .clipped()
                    .position(point(along: bgCenter, cross: (FDDockModel.shelfHeight - FDMetrics.shelfContentInset) / 2 + FDMetrics.shelfContentBottom, panelCross: panelCross))
                    .transition(.opacity.combined(with: .offset(y: 14)))
            }
            ForEach(slots) { slot in
                // Dividers and spacers are as tall as the icons, so their centre is the icon row's centre.
                let flat = slot.tile.kind == .separator || slot.tile.kind == .spacer || slot.tile.kind == .stack || slot.tile.kind == .profile
                let h = flat ? model.size : slot.length
                FDTileView(model: model, slot: slot, hovered: hover?.id == slot.id)
                    .opacity(model.dragging == slot.tile.id ? 0.35 : 1)
                    .frame(width: slot.length, height: h)
                    .position(point(along: slot.along + slot.length / 2, cross: model.pad + model.shelfOffset + h / 2, panelCross: panelCross))
            }
            if s.tooltips, !model.shelfOpen, !model.frozen, !model.hoverPanelOpen, let hover {
                FDTooltip(text: hover.tile.name, style: s.tooltipStyle, size: CGFloat(s.dockTextSize))
                    .position(tooltipPoint(for: hover, panelCross: panelCross))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: model.vertical ? panelCross : panelLength, height: model.vertical ? panelLength : panelCross, alignment: .topLeading)
        // Magnification follows the pointer directly; only entering and leaving it is sprung. Geometry changes never animate.
        .animation(model.settings.magnification == .bounce ? spring : nil, value: model.pointer)
        .animation(spring, value: model.pointer == nil)
        .animation(FDMotion.reorder, value: model.tiles.map(\.id))
        .preferredColorScheme(s.colorScheme == .system ? nil : (s.colorScheme == .dark ? .dark : .light))
        .onDrop(of: [.text, .fileURL], delegate: FDRootDrop(model: model, vertical: model.vertical))
    }

    /// Dock-axis coordinates to view coordinates. `cross` is measured from the screen edge the dock sits on.
    private func point(along: CGFloat, cross: CGFloat, panelCross: CGFloat) -> CGPoint {
        switch model.settings.edge {
        case .bottom: CGPoint(x: along, y: panelCross - cross)
        case .left: CGPoint(x: cross, y: along)
        case .right: CGPoint(x: panelCross - cross, y: along)
        }
    }

    private func tooltipPoint(for slot: FDSlot, panelCross: CGFloat) -> CGPoint {
        let lift = model.pad + model.shelfOffset + slot.length + 22
        if model.vertical {
            let sign: CGFloat = model.settings.edge == .left ? 1 : -1
            let base = point(along: slot.along + slot.length / 2, cross: model.pad + model.shelfOffset + slot.length, panelCross: panelCross)
            return CGPoint(x: base.x + sign * 44, y: base.y)
        }
        return point(along: slot.along + slot.length / 2, cross: lift, panelCross: panelCross)
    }
}

struct FDBarBackground: View {
    let settings: FDSettings
    let length: CGFloat
    let cross: CGFloat
    let vertical: Bool
    var image: NSImage?

    private var radius: CGFloat {
        switch settings.corners {
        case .sharp: 5
        case .rounded: min(FDMetrics.dockMaxRadius, cross * FDMetrics.dockRadiusFactor)
        case .round: cross / 2
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: settings.dockStyle == .taskbar ? 0 : radius, style: .continuous)
        ZStack {
            // Reduce Transparency (system setting) wins over any glass style: a solid, fully readable surface.
            switch NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .solid : settings.background {
            // The system draws the lensing, rim and highlight; nothing is stacked on top of it.
            case .liquid:
                Color.clear.glassEffect(.regular, in: shape).opacity(settings.glassOpacity)
            case .clear:
                Color.clear.glassEffect(.clear, in: shape).opacity(settings.glassOpacity)
            case .frosted:
                shape.fill(.ultraThinMaterial).opacity(settings.glassOpacity)
            case .solid:
                shape.fill(Color(nsColor: .windowBackgroundColor)).opacity(max(0.2, settings.glassOpacity))
            }
            if settings.reflectiveShelf {
                LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: cross * 0.45).frame(maxHeight: .infinity, alignment: .top).clipShape(shape).allowsHitTesting(false)
            }
            if let image { Image(nsImage: image).resizable().scaledToFill().opacity(0.35).clipShape(shape).allowsHitTesting(false) }
            if settings.border != .none {
                shape.strokeBorder(Color.white.opacity(settings.border == .thin ? 0.22 : 0.45), lineWidth: settings.border.width)
            }
        }
    }
}

struct FDTooltip: View {
    let text: String
    let style: FDTooltipStyle
    let size: CGFloat
    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(FDMetrics.tooltipPadding)
            .glassEffect(.regular, in: Capsule())
            .fixedSize()
            .transition(.opacity)
    }
}

/// The home button: a bare house glyph, not a bubble. It never magnifies and takes very little room.
struct FDHomeGlyph: View {
    let model: FDDockModel
    let length: CGFloat
    @State private var hovering = false
    @State private var pressed = false
    var body: some View {
        Group {
            if let img = model.profileIcon { Image(nsImage: img).resizable().scaledToFit().frame(width: 18, height: 18) }
            else { Image(systemName: model.profile.symbol).font(.system(size: 17, weight: .regular)) }
        }
        .foregroundStyle(.primary.opacity(pressed ? 0.45 : (hovering ? 1.0 : 0.65)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in pressed = true }.onEnded { _ in pressed = false; model.onProfileMenu?() })
        .animation(FDMotion.hover, value: hovering)
        .help("Control Center")
    }
}

/// What VoiceOver says about a dock tile: its name, whether it is running, and that it can be pressed.
struct FDTileAccessibility: ViewModifier {
    let tile: FDTile
    func body(content: Content) -> some View {
        switch tile.kind {
        case .separator, .spacer:
            content.accessibilityHidden(true)
        case .stack:
            content.accessibilityLabel(Text("Widgets, \(tile.name)"))
        case .profile:
            content.accessibilityElement(children: .ignore).accessibilityLabel(Text("Dock profile, \(tile.name)")).accessibilityAddTraits(.isButton)
        default:
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(tile.name))
                .accessibilityValue(Text(tile.running != nil ? "Running" : ""))
                .accessibilityAddTraits(.isButton)
        }
    }
}

struct FDTileView: View {
    let model: FDDockModel
    let slot: FDSlot
    let hovered: Bool
    @State private var bounce = false

    var body: some View {
        let tile = slot.tile
        Group {
            switch tile.kind {
            case .separator:
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 1.5, height: model.size * 0.66)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .spacer:
                Color.clear
            case .stack:
                if let id = tile.stackID, let st = model.stacks[id] { FDStackTile(model: model, stack: st, length: slot.length).contextMenu { FDMenus.content(for: tile) } }
            case .profile:
                FDHomeGlyph(model: model, length: slot.length)
            default:
                icon(tile)
            }
        }
        .modifier(FDTileAccessibility(tile: tile))
    }

    private func icon(_ tile: FDTile) -> some View {
        let running = tile.running != nil
        let crest = hovered && model.settings.liquidCrest && model.settings.magnification != .none
        let dim = model.settings.dimMinimized && (tile.running?.isHidden ?? false)
        return ZStack(alignment: .center) {
            if crest { Circle().fill(model.settings.accent.opacity(0.35)).blur(radius: slot.length * 0.18).scaleEffect(1.15) }
            Image(nsImage: tile.kind == .trash ? FDApps.shared.trashIcon() : FDApps.shared.icon(for: tile))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .opacity(dim ? model.settings.dimOpacity : 1)
                .offset(y: bounce ? -slot.length * 0.32 : 0)
                .animation(FDMotion.launchBounce, value: bounce)
            if tile.kind == .folder, FDApps.shared.downloading, tile.path == FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path {
                ProgressView().progressViewStyle(.circular).controlSize(.small).padding(4).background(Circle().fill(.ultraThinMaterial)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            if tile.kind == .minWindow {
                Image(systemName: "minus.circle.fill").font(.system(size: 14)).foregroundStyle(.white.opacity(0.9)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
            if running, model.settings.indicator != .none {
                indicator(tile)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edgeAlignment)
                    .offset(edgeOffset)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.profile.notificationBadges, let text = model.badges[tile.name], !text.isEmpty {
                Text(text.count > 3 ? "•" : text).font(.system(size: max(9, slot.length * 0.22), weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 5).frame(minWidth: slot.length * 0.34, minHeight: slot.length * 0.34)
                    .background(Capsule().fill(Color.red)).offset(x: 4, y: -4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.onOpen?(tile) }
        .modifier(FDPinnedDrag(model: model, tile: tile))
        .onDrop(of: [.text, .fileURL], delegate: FDTileDrop(model: model, tile: tile))
        .contextMenu { FDMenus.content(for: tile) }
        .onChange(of: model.launching.contains(tile.item?.bundleID ?? tile.path ?? "")) { _, now in
            guard now, model.settings.bounceOnLaunch, !model.settings.neverBounceApps.contains(tile.item?.bundleID ?? "") else { return }
            Task { @MainActor in
                for _ in 0..<5 {
                    bounce = true
                    try? await Task.sleep(for: .milliseconds(320))
                    bounce = false
                    try? await Task.sleep(for: .milliseconds(380))
                    if !model.launching.contains(tile.item?.bundleID ?? tile.path ?? "") { break }
                }
            }
        }
    }

    private var edgeAlignment: Alignment {
        switch model.settings.edge { case .bottom: .bottom; case .left: .leading; case .right: .trailing }
    }
    private var edgeOffset: CGSize {
        let d = model.pad * 0.62 + 1
        switch model.settings.edge { case .bottom: return CGSize(width: 0, height: d); case .left: return CGSize(width: -d, height: 0); case .right: return CGSize(width: d, height: 0) }
    }

    @ViewBuilder
    private func indicator(_ tile: FDTile) -> some View {
        switch model.settings.indicator {
        case .none: EmptyView()
        case .dot:
            let n = model.profile.enhancedIndicators ? max(1, min(model.counts[tile.running?.processIdentifier ?? 0] ?? 1, 3)) : 1
            let multi = n > 1 || model.profile.singleWindowDot
            HStack(spacing: 3) {
                ForEach(0..<(multi ? n : 1), id: \.self) { _ in Circle().fill(Color.primary.opacity(0.85)).frame(width: 4.5, height: 4.5) }
            }
        case .card:
            Capsule().fill(Color.primary.opacity(0.85)).frame(width: max(10, slot.length * 0.28), height: 3.5)
        }
    }
}

/// Only pinned items can be dragged, so running-only apps don't start an empty drag.
struct FDPinnedDrag: ViewModifier {
    let model: FDDockModel
    let tile: FDTile
    func body(content: Content) -> some View {
        if tile.pinned {
            content.onDrag {
                model.dragging = tile.id
                FDController.shared.internalDragBegan()
                if let path = tile.path, let p = NSItemProvider(contentsOf: URL(fileURLWithPath: path)) { return p }
                return NSItemProvider(object: tile.id as NSString)
            } preview: {
                Image(nsImage: FDApps.shared.icon(for: tile)).resizable().scaledToFit().frame(width: 48, height: 48)
            }
        } else {
            content
        }
    }
}

struct FDTileDrop: DropDelegate {
    let model: FDDockModel
    let tile: FDTile

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.text, .fileURL]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.dragging != nil {
            // Tile-local point to the dock's own coordinate space, through the real laid-out frame.
            if let slot = model.layout().slots.first(where: { $0.id == tile.id }) {
                FDController.shared.dragUpdate(along: slot.along + (model.vertical ? info.location.y : info.location.x))
            }
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        if model.dragging != nil { model.dragging = nil; FDController.shared.internalDragEnded(); return true }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        if tile.kind == .app, let path = tile.path {
            FDDrops.open(providers: providers, withAppAt: path)
        } else if tile.kind == .folder, let path = tile.path {
            FDDrops.move(providers: providers, intoFolder: path)
        } else if tile.kind == .trash {
            FDDrops.trash(providers: providers)
        } else {
            FDDrops.pin(providers: providers)
        }
        return true
    }
}

/// The drop target behind the tiles: it takes reorder drags over the gaps and edges, and files dropped on the empty bar.
struct FDRootDrop: DropDelegate {
    let model: FDDockModel
    let vertical: Bool
    func dropEntered(info: DropInfo) {
        let s = model.settings
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD scroll rootDrop entered dragging=%@", model.dragging ?? "nil") }
        if model.dragging == nil, s.trayEnabled, s.openOnFileDrag, s.dockDrop == .tray, !FDController.shared.internalDragActive, !FDController.shared.pressBeganInDock { FDController.shared.setShelf(true) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        if model.dragging != nil { FDController.shared.dragUpdate(along: vertical ? info.location.y : info.location.x); return DropProposal(operation: .move) }
        return DropProposal(operation: .copy)
    }
    func performDrop(info: DropInfo) -> Bool {
        if model.dragging != nil { model.dragging = nil; FDController.shared.internalDragEnded(); return true }
        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let s = model.settings
        if s.dockDrop == .tray, s.trayEnabled { FDDrops.collect(providers) { FDController.shared.features.tray.stage($0); FDController.shared.features.tray.show() } } else { FDDrops.pin(providers: providers) }
        return true
    }
}

// MARK: - Actions

@MainActor
enum FDActions {
    /// Puts a pinned item right before another pinned tile, or at the end when there is none.
    static func moveItem(_ id: String, beforeTile target: String?) {
        let store = FDStore.shared
        store.update(store.activeProfileID) { p in
            guard let from = p.items.firstIndex(where: { $0.id.uuidString == id }) else { return }
            let item = p.items.remove(at: from)
            if let target, let to = p.items.firstIndex(where: { $0.id.uuidString == target }) { p.items.insert(item, at: to) } else { p.items.append(item) }
        }
    }

    static func move(_ id: String, before target: String) {
        let store = FDStore.shared
        store.update(store.activeProfileID) { p in
            guard let from = p.items.firstIndex(where: { $0.id.uuidString == id }),
                  let to = p.items.firstIndex(where: { $0.id.uuidString == target }), from != to else { return }
            let item = p.items.remove(at: from)
            p.items.insert(item, at: min(to, p.items.count))
        }
    }

    static func pin(_ item: FDItem) {
        let store = FDStore.shared
        store.update(store.activeProfileID) { p in
            if let id = item.bundleID, p.items.contains(where: { $0.bundleID == id }) { return }
            if let path = item.path, p.items.contains(where: { $0.path == path }) { return }
            // Apps go before the separator that starts the folders and files, those go after it.
            if item.kind == .app, let sep = p.items.firstIndex(where: { $0.kind == .separator }) { p.items.insert(item, at: sep) }
            else { p.items.append(item) }
        }
    }

    static func unpin(_ tile: FDTile) {
        guard let item = tile.item else { return }
        let store = FDStore.shared
        store.update(store.activeProfileID) { $0.items.removeAll { $0.id == item.id } }
    }
}

@MainActor
enum FDDrops {
    static func collect(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) { urls(from: providers, done) }

    private static func urls(from providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let box = FDLockedURLs()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { let all = box.all; MainActor.assumeIsolated { done(all) } }
    }

    static func pin(providers: [NSItemProvider]) {
        urls(from: providers) { urls in
            for u in urls where u.isFileURL {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir)
                if u.pathExtension == "app" { FDActions.pin(.app(at: u)) }
                else { FDActions.pin(FDItem(kind: isDir.boolValue ? .folder : .file, path: u.path)) }
            }
        }
    }

    static func open(providers: [NSItemProvider], withAppAt path: String) {
        urls(from: providers) { urls in
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: path), configuration: config)
        }
    }

    static func move(providers: [NSItemProvider], intoFolder folder: String) {
        urls(from: providers) { urls in
            for u in urls where u.isFileURL {
                let dest = URL(fileURLWithPath: folder).appendingPathComponent(u.lastPathComponent)
                try? FileManager.default.moveItem(at: u, to: dest)
            }
        }
    }

    static func trash(providers: [NSItemProvider]) {
        urls(from: providers) { urls in
            for u in urls where u.isFileURL { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        }
    }
}

final class FDLockedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

// MARK: - Context menus

struct FDMenuEntry: Identifiable {
    let id = UUID()
    var title: String
    var destructive = false
    var divider = false
    var disabled = false
    var children: [FDMenuEntry] = []
    var action: (@MainActor () -> Void)?
}

@MainActor
enum FDMenus {
    static func entries(for tile: FDTile) -> [FDMenuEntry] {
        var e: [FDMenuEntry] = []
        func add(_ t: String, destructive: Bool = false, disabled: Bool = false, _ a: @escaping @MainActor () -> Void) { e.append(FDMenuEntry(title: t, destructive: destructive, disabled: disabled, action: a)) }
        func line() { e.append(FDMenuEntry(title: "", divider: true)) }
        switch tile.kind {
        case .app:
            if let app = tile.running {
                add("Show All Windows") { app.activate(options: [.activateAllWindows]) }
                add(app.isHidden ? "Show" : "Hide") { app.toggleHidden() }
                if FDStore.shared.s.previewsEnabled { add("Show Window Previews") { FDController.shared.showPreviews(for: tile) } }
                if FDStore.shared.s.menuCommands, FDWindowService.hasAccessibility {
                    let cmds = FDMenuCommands.entries(for: app)
                    if !cmds.isEmpty { e.append(FDMenuEntry(title: "Menu Commands", children: cmds)) }
                }
                line()
            } else { add("Open") { FDApps.shared.open(tile) }; line() }
            if tile.pinned { add("Remove from Dock") { FDController.shared.requestRemove(tile) } }
            else if let url = tile.running?.bundleURL { add("Keep in Dock") { FDActions.pin(.app(at: url)) } }
            if let path = tile.path { add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
            if let app = tile.running {
                if let id = app.bundleIdentifier {
                    let never = FDStore.shared.s.excludedPreviewApps.contains(id)
                    add(never ? "Allow Window Previews" : "Never Show Previews") {
                        if never { FDStore.shared.s.excludedPreviewApps.removeAll { $0 == id } } else { FDStore.shared.s.excludedPreviewApps.append(id) }
                    }
                }
                line()
                add("Quit") { app.terminate() }
                add("Force Quit", destructive: true) { app.forceTerminate() }
            }
        case .folder, .file:
            add("Open") { FDApps.shared.open(tile) }
            if let path = tile.path { add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
            line()
            add("Remove from Dock") { FDController.shared.requestRemove(tile) }
        case .link:
            add("Open") { FDApps.shared.open(tile) }
            line()
            add("Remove from Dock") { FDController.shared.requestRemove(tile) }
        case .trash:
            add("Open Trash") { FDApps.shared.open(tile) }
            add("Empty Trash", disabled: !FDApps.shared.trashFull) { FDController.shared.requestEmptyTrash() }
        case .stack:
            add("Next Widget") { if let id = tile.stackID, let st = FDStore.shared.stacks.first(where: { $0.id == id }) { FDController.shared.features.stackState.scroll(st, by: 1, autoReturn: FDStore.shared.s.autoReturnDelay) } }
            add("Edit Stacks…") { FDController.shared.features.settingsWindow.show(page: .stacks) }
        case .openApps, .minWindow, .group:
            add("Open") { FDController.shared.activate(tile) }
        case .separator, .spacer, .profile:
            break
        }
        return e
    }

    @ViewBuilder
    static func content(for tile: FDTile) -> some View {
        if FDStore.shared.s.rightClickMenus == .native { entriesView(entries(for: tile)) }
    }

    private static func entriesView(_ list: [FDMenuEntry]) -> AnyView {
        AnyView(ForEach(list) { entry in
            if entry.divider { Divider() }
            else if !entry.children.isEmpty { Menu(entry.title) { entriesView(entry.children) } }
            else { Button(entry.title, role: entry.destructive ? .destructive : nil) { entry.action?() }.disabled(entry.disabled) }
        })
    }
}

/// An app's own menu bar, read through Accessibility, so any command can be run from the dock.
@MainActor
enum FDMenuCommands {
    static func entries(for app: NSRunningApplication) -> [FDMenuEntry] {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.3)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXMenuBarAttribute as CFString, &bar) == .success, let bar else { return [] }
        let tops = children(of: bar as! AXUIElement).dropFirst()   // the first is the Apple menu
        var out: [FDMenuEntry] = []
        for top in tops {
            let title = string(top, kAXTitleAttribute)
            guard !title.isEmpty, let menu = children(of: top).first else { continue }
            let items = children(of: menu).compactMap { item -> FDMenuEntry? in
                let t = string(item, kAXTitleAttribute)
                if t.isEmpty { return FDMenuEntry(title: "", divider: true) }
                var enabled: CFTypeRef?
                AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled)
                if children(of: item).first != nil { return nil }
                return FDMenuEntry(title: t, disabled: (enabled as? Bool) == false) {
                    app.activate(options: [])
                    AXUIElementPerformAction(item, kAXPressAction as CFString)
                }
            }
            if !items.isEmpty { out.append(FDMenuEntry(title: title, children: Array(items.prefix(40)))) }
        }
        return out
    }
    private static func children(of el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v)
        return (v as? [AXUIElement]) ?? []
    }
    private static func string(_ el: AXUIElement, _ attr: String) -> String {
        var v: CFTypeRef?
        AXUIElementCopyAttributeValue(el, attr as CFString, &v)
        return (v as? String) ?? ""
    }
}

/// The "Cards" right-click style: the same entries in a glass panel next to the pointer.
@MainActor
final class FDCardMenu {
    private var panel: FDPopupPanel?
    func show(_ entries: [FDMenuEntry], at p: NSPoint) {
        close()
        let panel = FDPopupPanel()
        panel.onClose = { [weak self] in self?.close() }
        let view = FDCardMenuView(entries: entries, close: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        let size = host.fittingSize
        let screen = NSScreen.screens.first?.frame ?? .zero
        let origin = NSPoint(x: max(8, min(p.x - size.width / 2, screen.maxX - size.width - 8)), y: max(8, min(p.y + 12, screen.maxY - size.height - 30)))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
    func close() { guard let p = panel else { return }; panel = nil; p.onClose = nil; p.orderOut(nil); p.contentView = nil }
}

struct FDCardMenuView: View {
    let entries: [FDMenuEntry]
    let close: () -> Void
    @State private var sub: FDMenuEntry?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let sub {
                Button { self.sub = nil } label: { Label("Back", systemImage: "chevron.left").font(.system(size: 12)) }.buttonStyle(.plain).padding(.bottom, 4)
                ForEach(sub.children) { row($0) }
            } else {
                ForEach(entries) { row($0) }
            }
        }
        .padding(10).frame(minWidth: 190)
        .fdPanel(18)
        .preferredColorScheme(FDStore.shared.s.panelScheme)
    }
    @ViewBuilder private func row(_ e: FDMenuEntry) -> some View {
        if e.divider { Divider().padding(.vertical, 3) }
        else {
            Button {
                if !e.children.isEmpty { sub = e } else { close(); e.action?() }
            } label: {
                HStack { Text(e.title).foregroundStyle(e.destructive ? Color.red : Color.primary); Spacer(); if !e.children.isEmpty { Image(systemName: "chevron.right").font(.system(size: 10)) } }
                    .font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(e.disabled)
        }
    }
}
