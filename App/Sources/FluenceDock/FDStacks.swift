import AppKit
import Observation
import SwiftUI

enum FDStackSize: String, FDChoice { case small, medium, large
    var title: String { rawValue.capitalized }
    var slots: Int { switch self { case .small: 1; case .medium: 2; case .large: 3 } } }
enum FDWidgetStyle: String, FDChoice { case card, dot
    var title: String { rawValue.capitalized } }
/// How a widget's tile is dressed: Liquid Glass, or a full corner-to-corner art background in one shared style.
enum FDWidgetLook: String, FDChoice, Codable { case glass, art
    var title: String { self == .art ? "Art" : "Glass" } }

extension FDSettings {
    /// The look for one widget: its own choice, or the default for all widgets.
    func look(for widgetID: String) -> FDWidgetLook { widgetLooks[widgetID] ?? widgetLook }
}

/// The shared art background: a two-stop gradient in the widget's family colour, filling and clipped to the tile.
struct FDWidgetArtBackground: View {
    let widgetID: String
    let corner: CGFloat
    private var tint: Color {
        switch widgetID {
        case "fd-clock-analog", "fd-clock-flip", "fd-clock-world", "fd-clock-ring", "fd-clock-pixel", "fd-clock-overlap", "fd-clock-digital", "fd-day-progress": Color(red: 0.30, green: 0.32, blue: 0.85)
        case "fd-cpu-memory", "fd-storage", "fd-thermal": Color(red: 0.08, green: 0.55, blue: 0.62)
        case "fd-pomodoro", "fd-timer", "fd-todos", "fd-habits": Color(red: 0.92, green: 0.42, blue: 0.22)
        case "fd-clipboard", "fd-screenshots", "fd-emoji", "fd-color-picker", "fd-calculator", "fd-wallpaper": Color(red: 0.40, green: 0.42, blue: 0.52)
        case "fd-mic-mute", "fd-show-desktop", "fd-quick-actions": Color(red: 0.55, green: 0.30, blue: 0.80)
        default: Color.accentColor
        }
    }
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
    }
}

struct FDStack: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "New Stack"
    var size: FDStackSize = .small
    var widgetIDs: [String] = []
    /// Profiles that show this stack; empty means all of them.
    var profileIDs: [UUID] = []
}

/// The widgets Fluence already has (built in and sideloaded bundles), looked up by id.
@MainActor
final class FDWidgetCatalog {
    static let shared = FDWidgetCatalog()
    private var cache: [DockWidget]?
    var widgets: [DockWidget] {
        if let cache { return cache }
        let all = FDBuiltInWidgets.all + DockBarController.shared.allWidgets()
        cache = all
        return all
    }
    func widget(_ id: String) -> DockWidget? { widgets.first { $0.id == id } }
    func release() { cache?.forEach { $0.close?() }; cache = nil }
}

@MainActor
@Observable
final class FDStackState {
    var page: [UUID: Int] = [:]
    var openStack: UUID?
    @ObservationIgnored private var returnWork: [UUID: DispatchWorkItem] = [:]

    func scroll(_ stack: FDStack, by delta: Int, autoReturn: Double) {
        guard stack.widgetIDs.count > 1 else { return }
        let n = stack.widgetIDs.count
        page[stack.id] = (((page[stack.id] ?? 0) + delta) % n + n) % n
        returnWork[stack.id]?.cancel()
        guard autoReturn > 0 else { return }
        scheduleReturn(stack, after: autoReturn)
    }

    /// Widgets with something live (a running Pomodoro, timer or stopwatch, or music that is playing) keep their stack from returning to the first widget.
    @MainActor static func isLive(_ widgetID: String) -> Bool {
        switch widgetID {
        case "fd-pomodoro": FDTimerModel.pomodoro.running
        case "fd-timer": FDTimerModel.countdown.running
        case "nowplaying": NowPlayingService.shared.track?.isPlaying == true
        case "quicknote": PortedDockWidgets.stopwatchRunning
        default: false
        }
    }

    private func scheduleReturn(_ stack: FDStack, after delay: Double) {
        let id = stack.id
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let current = FDStore.shared.stacks.first { $0.id == id }
                let shown = current.flatMap { $0.widgetIDs.indices.contains(self.page[id] ?? 0) ? $0.widgetIDs[self.page[id] ?? 0] : nil }
                if let shown, Self.isLive(shown), let current {
                    // Still running: stay on it, and look again shortly. Once it stops, the normal return resumes.
                    self.scheduleReturn(current, after: 3)
                } else { self.page[id] = 0 }
            }
        }
        returnWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: - Tile

struct FDStackTile: View {
    static let fullBleed: Set<String> = ["fd-weather", "fd-sun-cycle", "fd-clock-led", "fd-month"]
    static func hasOwnBackground(_ id: String) -> Bool { fullBleed.contains(id) }
    let model: FDDockModel
    let stack: FDStack
    let length: CGFloat

    var body: some View {
        let state = FDController.shared.features.stackState
        let catalog = FDWidgetCatalog.shared
        let n = max(stack.widgetIDs.count, 1)
        let page = min(state.page[stack.id] ?? 0, n - 1)
        let side = model.size
        let style = model.settings.widgetStyle
        ZStack {
            if stack.widgetIDs.isEmpty {
                Image(systemName: "square.grid.2x2").foregroundStyle(.secondary).frame(width: length, height: side)
            } else if let w = catalog.widget(stack.widgetIDs[page]) {
                Group {
                    if stack.size.slots > 1, let inline = w.inline {
                        // The older widgets' wide faces were drawn for a fixed width: scale one down to fit when that
                        // keeps it readable, otherwise show the standard tile centred so nothing is cut off.
                        let designed = max(w.inlineWidth, 1)
                        if length >= designed * (stack.size.slots >= 3 ? 0.6 : 0.68) {
                            let k = min(1, length / designed)
                            inline().frame(width: designed, height: side / k).scaleEffect(k).frame(width: length, height: side)
                        } else {
                            w.tile().dockTileFrame(side).frame(width: length, height: side)
                        }
                    } else if w.id.hasPrefix("fd-") {
                        // Fluence's own widgets design for each size and fill the whole tile.
                        w.tile().environment(\.fdSlots, stack.size.slots).font(.system(size: 12)).frame(width: length, height: side)
                    } else {
                        w.tile().dockTileFrame(side).frame(width: length, height: side)
                    }
                }
                .frame(width: length, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous))
                .allowsHitTesting(false)
            } else {
                Image(systemName: "questionmark.square.dashed").foregroundStyle(.secondary).frame(width: length, height: side)
            }
            if n > 1, style == .dot {
                HStack(spacing: 3) {
                    ForEach(0..<n, id: \.self) { i in Circle().fill(Color.white.opacity(i == page ? 0.95 : 0.35)).frame(width: 4, height: 4) }
                }.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 2)
            }
        }
        .frame(width: length, height: length)
        .background {
            let shownID = stack.widgetIDs.indices.contains(min(page, n - 1)) ? stack.widgetIDs[min(page, n - 1)] : ""
            if style == .card, !FDStackTile.fullBleed.contains(shownID), model.settings.look(for: shownID) == .art {
                FDWidgetArtBackground(widgetID: shownID, corner: side * 0.24).frame(width: length, height: side)
            } else if style == .card, !FDStackTile.fullBleed.contains(shownID) {
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous).fill(Color.white.opacity(0.1))
                    .overlay(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                    .frame(width: length, height: side)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { FDController.shared.features.widgets.toggle(stack, model: model) }
    }
}

// MARK: - Popup

final class FDPopupPanel: NSPanel {
    var onClose: (() -> Void)?
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

@MainActor
final class FDWidgets {
    private var popup: FDPopupPanel?
    private var openID: UUID?
    /// Mouse-down watchers that exist only while a popup is open: a press anywhere outside the popup and the dock closes it.
    private var outsideMonitors: [Any] = []

    private func watchOutsideClicks() {
        unwatchOutsideClicks()
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Presses delivered to other apps are never on our windows.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: presses, handler: { [weak self] _ in MainActor.assumeIsolated { self?.close() } }) { outsideMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: presses, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = event.window else { return }
                // The popup itself, the dock (its tiles toggle or switch the popup) and menus opened from the popup are not "outside".
                if window === self.popup || window === FDController.shared.panel || window.level.rawValue >= NSWindow.Level.popUpMenu.rawValue { return }
                self.close()
            }
            return event
        }) { outsideMonitors.append(m) }
    }

    private func unwatchOutsideClicks() {
        outsideMonitors.forEach(NSEvent.removeMonitor)
        outsideMonitors = []
    }

    func toggle(_ stack: FDStack, model: FDDockModel) {
        if openID == stack.id { close(); return }
        show(stack, model: model)
    }

    func contains(_ p: NSPoint) -> Bool { guard let f = popup?.frame else { return false }; return f.insetBy(dx: -6, dy: -6).contains(p) }
    var openStackID: UUID? { openID }
    var isOpen: Bool { popup?.isVisible ?? false }

    /// Widgets open only by clicking them in the dock (never by hovering).
    func show(_ stack: FDStack, model: FDDockModel) {
        close(animated: false)
        let page = FDController.shared.features.stackState.page[stack.id] ?? 0
        guard stack.widgetIDs.indices.contains(min(page, max(stack.widgetIDs.count - 1, 0))),
              let w = FDWidgetCatalog.shared.widget(stack.widgetIDs[min(page, stack.widgetIDs.count - 1)]),
              let tile = FDController.shared.model.tiles.first(where: { $0.stackID == stack.id }),
              let rect = FDController.shared.tileRect(tile) else { return }
        let p = FDPopupPanel()
        p.onClose = { [weak self] in self?.close() }
        let content = w.detail()
            .frame(width: w.detailSize.width, height: w.detailSize.height)
            .background { if !w.bare { Color.clear.fdGlass(22) } }
            .padding(20)
            .environment(\.dockTileSide, model.size)
            .preferredColorScheme(.dark)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        p.contentView = host
        let size = host.fittingSize
        let screen = FDScreens.dockFrame
        var origin: NSPoint
        // The window carries 20pt of padding for the shadow, so the glass itself sits 9pt from the dock's edge.
        let dock = FDController.shared.dockFrame()
        switch FDStore.shared.s.edge {
        case .bottom: origin = NSPoint(x: rect.midX - size.width / 2, y: dock.maxY + 9 - 20)
        case .left: origin = NSPoint(x: dock.maxX + 9 - 20, y: rect.midY - size.height / 2)
        case .right: origin = NSPoint(x: dock.minX - size.width - 9 + 20, y: rect.midY - size.height / 2)
        }
        origin.x = max(screen.minX - 12, min(origin.x, screen.maxX - size.width + 12))
        origin.y = max(screen.minY - 12, min(origin.y, screen.maxY - size.height - 10))
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        popup = p
        openID = stack.id
        p.fdFadeIn()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKey()
        watchOutsideClicks()
    }

    /// Closes the popup with the shared fade, or at once when another popup is about to take its place.
    func close(animated: Bool = true) {
        guard let p = popup else { return }
        popup = nil; openID = nil
        unwatchOutsideClicks()
        p.onClose = nil
        if animated {
            p.fdFadeOut { p.contentView = nil }
        } else {
            p.orderOut(nil)
            p.contentView = nil
        }
    }
}

// MARK: - Settings

struct FDStacksPage: View {
    private let store = FDStore.shared
    @State private var selected: UUID?

    var body: some View {
        let stacks = store.stacks
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                FDCardRow(title: "Show Widgets", desc: "Show widget stacks in the dock, after your apps", trailing: AnyView(
                    Toggle("", isOn: Binding(get: { store.s.showWidgets }, set: { store.s.showWidgets = $0 })).labelsHidden().toggleStyle(.switch)))
            }
            if store.s.showWidgets {
                Text("Stacks").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 4) {
                        ForEach(stacks) { st in
                            Button { selected = st.id } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.grid.3x3.fill").frame(width: 18)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(st.name).font(.system(size: 13, weight: .semibold))
                                        Text("\(st.widgetIDs.count) widgets · \(st.size.title)").font(.system(size: 11)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10).fill(current?.id == st.id ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.03)))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        Button { let s = FDStack(); store.stacks.append(s); selected = s.id } label: {
                            Label("Add Stack", systemImage: "plus").font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 8)
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.secondary.opacity(0.6)))
                        }.buttonStyle(.plain)
                    }
                    .padding(8).frame(width: 220).background(FDCardBackground(opacity: 0.04))
                    if let st = current { editor(st) } else {
                        Text("Add a stack to put widgets beside your apps.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                Text("Behavior").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4)
                FDSectionView(section: FDSection(title: nil, caption: nil, rows: [
                    FDRow.popup("Default Widget Look", "Glass keeps the Liquid Glass tile. Art gives a widget a full corner-to-corner background in one shared style. Each widget can override this in its stack.", \.widgetLook),
                    FDRow.popup("Widget Style", "Cards sit on a tile; dots show only the face with page dots", \.widgetStyle),
                    FDRow.slider("Auto-Return Delay", "After scrolling a stack to another widget, return to the first one after this long (0 never returns). A running Pomodoro or timer keeps its stack in place until it stops.", \.autoReturnDelay, range: 0...300, step: 5, unit: " s"),
                ]), store: store)
            }
        }
    }

    private var current: FDStack? { store.stacks.first { $0.id == selected } ?? store.stacks.first }

    private func editor(_ st: FDStack) -> some View {
        let catalog = FDWidgetCatalog.shared.widgets
        return VStack(spacing: 6) {
            FDCardRow(title: "Name", desc: "", trailing: AnyView(TextField("Name", text: Binding(get: { st.name }, set: { v in update(st.id) { $0.name = v } })).textFieldStyle(.roundedBorder).frame(width: 200)))
            FDCardRow(title: "Size", desc: "Medium holds a wider face for widgets that have one", trailing: AnyView(
                Picker("", selection: Binding(get: { st.size }, set: { v in update(st.id) { $0.size = v } })) { ForEach(FDStackSize.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 220)))
            FDCardRow(title: "Widgets", desc: "Scroll the stack in the dock to page through them", trailing: AnyView(
                Menu("Add Widget") {
                    ForEach(catalog.filter { !st.widgetIDs.contains($0.id) }, id: \.id) { w in
                        Button { update(st.id) { $0.widgetIDs.append(w.id) } } label: { Label(w.title, systemImage: w.symbol) }
                    }
                }.fixedSize()))
            ForEach(Array(st.widgetIDs.enumerated()), id: \.offset) { i, id in
                HStack(spacing: 10) {
                    Image(systemName: catalog.first { $0.id == id }?.symbol ?? "questionmark").frame(width: 20)
                    Text(catalog.first { $0.id == id }?.title ?? id).font(.system(size: 13))
                    Spacer()
                    Picker("", selection: Binding(get: { store.s.look(for: id) }, set: { store.s.widgetLooks[id] = $0 })) {
                        ForEach(FDWidgetLook.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 110).help("Glass or Art for this widget")
                    Button { update(st.id) { if i > 0 { $0.widgetIDs.swapAt(i, i - 1) } } } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(i == 0)
                    Button { update(st.id) { if i < $0.widgetIDs.count - 1 { $0.widgetIDs.swapAt(i, i + 1) } } } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(i == st.widgetIDs.count - 1)
                    Button { update(st.id) { $0.widgetIDs.remove(at: i) } } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(FDCardBackground(opacity: 0.05)).padding(.leading, 16)
            }
            FDCardRow(title: "Show in Dock Profiles", desc: st.profileIDs.isEmpty ? "All profiles" : "Only the profiles ticked here", trailing: AnyView(
                Menu("Profiles") {
                    ForEach(store.profiles) { p in
                        Toggle(p.name, isOn: Binding(get: { st.profileIDs.contains(p.id) }, set: { on in
                            update(st.id) { if on { $0.profileIDs.append(p.id) } else { $0.profileIDs.removeAll { $0 == p.id } } }
                        }))
                    }
                }.fixedSize()))
            FDCardRow(title: "Delete Stack", desc: "", trailing: AnyView(Button("Delete", role: .destructive) { store.stacks.removeAll { $0.id == st.id }; selected = nil }.buttonStyle(.bordered)))
        }
    }

    private func update(_ id: UUID, _ f: (inout FDStack) -> Void) {
        guard let i = store.stacks.firstIndex(where: { $0.id == id }) else { return }
        var s = store.stacks[i]; f(&s); store.stacks[i] = s
    }
}

/// Marketplace and Installed: the widgets that exist here (built in and sideloaded), with an Add to Stack button.
struct FDWidgetListPage: View {
    let sideloadedOnly: Bool
    private let store = FDStore.shared

    var body: some View {
        let all = FDWidgetCatalog.shared.widgets
        let ext = Set(ExternalDockWidgetHost.shared.widgets.map(\.id))
        let list = all.filter { sideloadedOnly ? ext.contains($0.id) : true }
        VStack(alignment: .leading, spacing: 8) {
            if !sideloadedOnly {
                FDNote(symbol: "info.circle", text: "Widgets here are the ones built into Fluence plus any local widget bundles. Add one to a stack to put it in the dock.")
            }
            if list.isEmpty {
                Text(sideloadedOnly ? "No local widget bundles installed." : "No widgets found.").foregroundStyle(.secondary).padding(.top, 20)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 8)], spacing: 8) {
                ForEach(list, id: \.id) { w in
                    HStack(spacing: 10) {
                        Image(systemName: w.symbol).font(.system(size: 18)).frame(width: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(w.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(ext.contains(w.id) ? "Local bundle" : "Built in").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu("Add") {
                            if store.stacks.isEmpty { Text("Create a stack first") }
                            ForEach(store.stacks) { st in
                                Button(st.name) { addTo(st.id, w.id) }
                            }
                        }.fixedSize()
                    }
                    .padding(10).background(FDCardBackground())
                }
            }
        }
    }

    private func addTo(_ stack: UUID, _ widget: String) {
        guard let i = store.stacks.firstIndex(where: { $0.id == stack }), !store.stacks[i].widgetIDs.contains(widget) else { return }
        store.stacks[i].widgetIDs.append(widget)
    }
}

