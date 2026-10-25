import AppKit
import SwiftUI

/// Disk Explorer in the launcher: pick somewhere, watch it scan, then read the map and act on what's big.
struct DiskExplorerScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model: DiskExplorerModel
    @State private var dropTargeted = false

    init(dismiss: @escaping () -> Void, model: DiskExplorerModel = .shared) {
        self.dismiss = dismiss
        _model = State(initialValue: model)
    }

    var body: some View {
        let theme = Theme.active
        ZStack {
            VStack(spacing: 10) {
                switch model.phase {
                case .choosing: DiskChooser(model: model)
                case .scanning: DiskScanningView(model: model)
                case .ready: DiskReadyView(model: model)
                }
            }
            .disabled(model.plan != nil || model.working)
            if let plan = model.plan {
                Color.black.opacity(0.28).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)).onTapGesture { model.cancelPlan() }
                DiskPlanCard(plan: plan, confirm: { model.confirmPlan() }, cancel: { model.cancelPlan() })
                    .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
            if model.working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.workingText).font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .themedCard(radius: 18)
            }
        }
        .animation(.smooth(duration: 0.18), value: model.plan == nil)
        .toolbar(.hidden)
        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
        .onAppear { model.screenAppeared(navigation: navigation) }
        .onDisappear { model.screenDisappeared() }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { model.acceptDrop($0) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay { Label("Drop a folder to scan it", systemImage: "chart.pie.fill").font(.title3.weight(.semibold)) }
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Choosing what to scan

private struct DiskChooser: View {
    let model: DiskExplorerModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                BackButton()
                VStack(alignment: .leading, spacing: 1) {
                    Text("Disk Explorer").font(.title3.weight(.semibold))
                    Text("Pick a drive or folder to see what's using its space.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    ForEach(model.targets) { target in
                        Button { model.scan(target) } label: { TargetCard(target: target) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Scan \(target.title)")
                            .accessibilityIdentifier("disk-target-" + target.title)
                    }
                    Button { model.chooseFolder() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 20, weight: .medium)).frame(width: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Choose Folder…").font(.system(size: 13, weight: .semibold))
                                Text("Or drop a folder here").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(12).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .themedControl(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("disk-choose-folder")
                }
                .padding(2)
            }
            .scrollIndicators(.never)
        }
    }
}

private struct TargetCard: View {
    let target: DiskTarget
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: target.symbol).font(.system(size: 18, weight: .medium)).frame(width: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(target.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(target.displayPath.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if let used = target.used, let total = target.total, total > 0 {
                CapacityBar(used: used, total: total)
                Text("\(ExplorerFormat.bytes(target.free ?? 0)) free of \(ExplorerFormat.bytes(total))").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct CapacityBar: View {
    let used: Int64
    let total: Int64
    var scanned: Int64?
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(Color.accentColor.opacity(0.55)).frame(width: max(4, w * CGFloat(used) / CGFloat(max(total, 1))))
                if let scanned {
                    Capsule().fill(Color.accentColor).frame(width: max(4, w * CGFloat(min(scanned, used)) / CGFloat(max(total, 1))))
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

// MARK: - Scanning

private struct DiskScanningView: View {
    let model: DiskExplorerModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let elapsed = Date().timeIntervalSince(model.scanStarted)
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    BackButton()
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Scanning \(model.target?.title ?? "")").font(.title3.weight(.semibold)).lineLimit(1)
                        Text(model.scanSnapshot.current.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { model.cancelScan() } label: {
                        Text("Cancel").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 16).frame(height: 34)
                    }
                    .buttonStyle(.plain).themedControl(.capsule)
                    .accessibilityIdentifier("disk-cancel-scan")
                }
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Text(ExplorerFormat.count(model.scanSnapshot.items)).font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("disk-scan-items")
                    Text("items read · \(ExplorerFormat.bytes(model.scanSnapshot.bytes)) found · \(Int(elapsed))s").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    if model.scanSnapshot.unreadable > 0 {
                        Text("\(model.scanSnapshot.unreadable) folders can't be read").font(.caption).foregroundStyle(.orange)
                    }
                }
                let top = Array(model.topLevel.prefix(6))
                if !top.isEmpty, let largest = top.first?.size, largest > 0 {
                    VStack(spacing: 5) {
                        ForEach(top) { item in
                            HStack(spacing: 8) {
                                Text(item.name).font(.system(size: 12)).lineLimit(1).frame(width: 130, alignment: .trailing)
                                GeometryReader { geo in
                                    Capsule().fill(Color.accentColor.opacity(0.7)).frame(width: max(3, geo.size.width * CGFloat(item.size) / CGFloat(largest)))
                                }.frame(height: 6)
                                Text(ExplorerFormat.bytes(item.size)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().frame(width: 70, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: 440)
                    .animation(.smooth, value: top.map(\.name))
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - The map and the list

private struct DiskReadyView: View {
    let model: DiskExplorerModel
    @FocusState private var listFocused: Bool

    var body: some View {
        let _ = model.revision   // the tree changes in place, so redraw when it does
        VStack(spacing: 8) {
            header
            controls
            ZStack {
                if model.viewMode == .map {
                    DiskTreemap(model: model)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay { if (model.current?.children.isEmpty ?? true) { emptyFolder } }
                } else {
                    DiskListView(model: model)
                }
            }
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 0.75).allowsHitTesting(false))
            .frame(maxHeight: .infinity)
            DiskBottomBar(model: model)
        }
    }

    private var emptyFolder: some View {
        VStack(spacing: 6) {
            Image(systemName: model.current?.isUnreadable == true ? "lock" : "tray").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
            Text(model.current?.isUnreadable == true ? "This folder can't be read" : "Nothing in this folder").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            BackButton()
            breadcrumbs
            targetMenu
        }
    }

    private var breadcrumbs: some View {
        let crumbs = model.breadcrumbs
        return HStack(spacing: 6) {
            Button { if let parent = model.current?.parent { model.navigate(to: parent) } } label: {
                Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).disabled(!model.canGoUp).opacity(model.canGoUp ? 1 : 0.35)
            .help("Up one folder").accessibilityLabel("Up one folder").accessibilityIdentifier("disk-up")
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, node in
                            if index > 0 { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary) }
                            let last = index == crumbs.count - 1
                            Button { model.navigate(to: node) } label: {
                                Text(index == 0 ? (model.target?.title ?? node.name) : node.name)
                                    .font(.system(size: 14, weight: last ? .semibold : .regular)).lineLimit(1)
                                    .foregroundStyle(last ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .padding(.horizontal, 6).padding(.vertical, 3).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(node.id)
                            .accessibilityIdentifier("disk-crumb-" + (index == 0 ? "root" : node.name))
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: crumbs.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .trailing) } }
            }
            if let current = model.current {
                Text(ExplorerFormat.bytes(current.size)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.22), in: Capsule())
                    .accessibilityIdentifier("disk-current-size")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Theme.active.searchHeight)
        .themedControl(.capsule)
    }

    private var targetMenu: some View {
        Menu {
            Button { model.rescan() } label: { Label("Scan Again", systemImage: "arrow.clockwise") }
            Divider()
            ForEach(model.targets) { target in
                Button { model.scan(target) } label: { Label(target.title, systemImage: target.symbol) }
            }
            Button { model.chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder.badge.plus") }
            Divider()
            Button { model.chooseAnother() } label: { Label("All Locations", systemImage: "square.grid.2x2") }
        } label: {
            Image(systemName: "externaldrive").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.circle)
        .help("Scan somewhere else, or scan again")
        .accessibilityLabel("Locations").accessibilityIdentifier("disk-locations")
    }

    private func chip(_ title: String, symbol: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background { if selected { SelectionHighlight(cornerRadius: 11) } }
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var controls: some View {
        HStack(spacing: 4) {
            ForEach(DiskExplorerModel.ViewMode.allCases) { mode in
                chip(mode.rawValue, symbol: mode == .map ? "square.grid.3x3.square" : "list.bullet", selected: model.viewMode == mode, id: "disk-view-" + mode.rawValue) { model.viewMode = mode }
            }
            Divider().frame(height: 16).padding(.horizontal, 6)
            Text("Color").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.trailing, 2)
            ForEach(DiskColorMode.allCases) { mode in
                chip(mode.rawValue, symbol: mode.symbol, selected: model.colorMode == mode, id: "disk-color-" + mode.rawValue) { model.colorMode = mode }
            }
            Spacer(minLength: 8)
            if model.viewMode == .list {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    @Bindable var bindable = model
                    TextField("Filter", text: $bindable.query).textFieldStyle(.plain).font(.system(size: 12)).frame(width: 110)
                        .accessibilityIdentifier("disk-filter")
                }
                .padding(.horizontal, 10).frame(height: 28).themedControl(.capsule)
            }
        }
        .frame(height: 30)
    }
}

// MARK: - List view

private struct DiskListView: View {
    let model: DiskExplorerModel
    @FocusState private var focused: Bool

    var body: some View {
        let _ = model.revision
        let items = model.listItems
        let maxSize = max(1, model.current?.children.map(\.size).max() ?? 1)
        let context = DiskPalette.context(for: model.current)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                heading("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
                heading("Kind", .kind).frame(width: 96, alignment: .leading)
                heading("Items", .items).frame(width: 64, alignment: .trailing)
                heading("Changed", .modified).frame(width: 100, alignment: .leading)
                heading("Size", .size).frame(width: 150, alignment: .trailing)
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
            Divider().opacity(0.4)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(items) { node in
                            DiskRow(model: model, node: node, maxSize: maxSize, color: Color(nsColor: DiskPalette.color(for: node, mode: model.colorMode, context: context)),
                                    selected: model.selection.contains(node))
                                .id(node.id)
                        }
                        if items.isEmpty {
                            Text(model.query.isEmpty ? "Nothing in this folder" : "No matches").font(.callout).foregroundStyle(.secondary).padding(30)
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.never)
                .onChange(of: model.focus?.id) { _, id in if let id { withAnimation(.smooth(duration: 0.15)) { proxy.scrollTo(id) } } }
            }
        }
        .accessibilityIdentifier("disk-list")
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in
            let items = model.listItems
            switch press.key {
            case .upArrow where !press.modifiers.contains(.command): step(-1, items); return .handled
            case .downArrow where !press.modifiers.contains(.command): step(1, items); return .handled
            case .upArrow: model.goUp(); return .handled
            case .downArrow: model.openSelection(); return .handled
            case .return: model.openSelection(); return .handled
            case .space: model.quickLookSelection(); return .handled
            case .delete where press.modifiers.contains(.command): model.requestTrash(); return .handled
            case .deleteForward: model.requestTrash(); return .handled
            case .delete: model.goUp(); return .handled
            default:
                if press.characters == "r", press.modifiers.contains(.command) { model.revealSelection(); return .handled }
                return .ignored
            }
        }
    }

    private func step(_ delta: Int, _ items: [DiskNode]) {
        guard !items.isEmpty else { return }
        let rows = items.filter { !$0.isAggregate }
        guard !rows.isEmpty else { return }
        if let focus = model.focus, let i = rows.firstIndex(of: focus) {
            model.select(rows[min(max(i + delta, 0), rows.count - 1)], toggle: false, extend: NSEvent.modifierFlags.contains(.shift))
        } else {
            model.select(delta > 0 ? rows[0] : rows[rows.count - 1], toggle: false, extend: false)
        }
    }

    private func heading(_ title: String, _ key: DiskExplorerModel.SortKey) -> some View {
        Button { model.setSort(key) } label: {
            HStack(spacing: 3) {
                Text(title).font(.system(size: 11, weight: .semibold))
                if model.sortKey == key { Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(model.sortKey == key ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("disk-sort-" + key.rawValue)
    }
}

private struct DiskRow: View {
    let model: DiskExplorerModel
    let node: DiskNode
    let maxSize: Int64
    let color: Color
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 9, height: 9)
                if node.isAggregate {
                    Image(systemName: "square.stack.3d.up").frame(width: 20, height: 20).foregroundStyle(.secondary)
                } else {
                    Image(nsImage: FileIconCache.icon(for: node.url)).resizable().frame(width: 20, height: 20)
                }
                Text(node.name).font(.system(size: 12.5, weight: node.isDirectory ? .medium : .regular)).lineLimit(1).truncationMode(.middle)
                if node.isUnreadable { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(.orange).help("Can't be read without Full Disk Access") }
                if node.isSharedLink { Text("shared").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(DiskExplorerModel.kindName(of: node)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).frame(width: 96, alignment: .leading)
            Text(node.isDirectory || node.isAggregate ? ExplorerFormat.count(node.itemCount) : "").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
            Text(ExplorerFormat.age(node.newest)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).frame(width: 100, alignment: .leading)
            HStack(spacing: 6) {
                GeometryReader { geo in
                    Capsule().fill(color.opacity(0.8)).frame(width: max(2, geo.size.width * CGFloat(node.size) / CGFloat(maxSize)))
                        .frame(maxHeight: .infinity, alignment: .center)
                }.frame(width: 56, height: 5)
                Text(ExplorerFormat.bytes(node.size)).font(.system(size: 12, weight: .medium)).monospacedDigit().frame(width: 80, alignment: .trailing)
            }.frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background {
            if selected { SelectionHighlight(cornerRadius: 10) } else if hovering { Color.white.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { model.open(node) }
        .onTapGesture {
            guard !node.isAggregate else { return }
            let flags = NSEvent.modifierFlags
            model.select(node, toggle: flags.contains(.command), extend: flags.contains(.shift))
        }
        .contextMenu {
            if !node.isAggregate {
                if node.isDirectory && !node.isUnreadable { Button("Open Folder") { model.navigate(to: node) } }
                Button("Quick Look") { model.select(node, toggle: false, extend: false); model.quickLookSelection() }
                Button("Reveal in Finder") { if !selected { model.select(node, toggle: false, extend: false) }; model.revealSelection() }
                Button("Copy Path") { model.copyPath(selected ? model.selection : [node]) }
                Divider()
                Button("Move to…") { if !selected { model.select(node, toggle: false, extend: false) }; model.requestMove() }
                Button("Move to Trash") { if !selected { model.select(node, toggle: false, extend: false) }; model.requestTrash() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(node.name), \(ExplorerFormat.bytes(node.size))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("disk-row-" + node.name)
    }
}

// MARK: - Bottom bar

private struct DiskBottomBar: View {
    let model: DiskExplorerModel

    var body: some View {
        let _ = model.revision
        HStack(spacing: 10) {
            summary.layoutPriority(-1)
            if let banner = model.banner, banner.openTrash {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) } label: {
                    Label("Trash", systemImage: "trash").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Open the Trash in Finder")
                .accessibilityIdentifier("disk-open-trash")
            }
            undoMenu
            let hasSelection = !model.selection.isEmpty
            smallButton("Reveal in Finder", "magnifyingglass", id: "disk-reveal", enabled: hasSelection, iconOnly: true) { model.revealSelection() }
            smallButton("Quick Look", "eye", id: "disk-quicklook", enabled: model.selection.count == 1, iconOnly: true) { model.quickLookSelection() }
            smallButton("Move to…", "folder.badge.plus", id: "disk-move", enabled: hasSelection) { model.requestMove() }
            Button { model.requestTrash() } label: {
                Label(model.selection.count > 1 ? "Trash \(model.selection.count)" : "Trash", systemImage: "trash")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .themedButton(prominent: true)
            .controlSize(.large)
            .disabled(!hasSelection)
            .opacity(hasSelection ? 1 : 0.4)
            .accessibilityIdentifier("disk-trash")
        }
        .frame(minHeight: 44)
    }

    private func smallButton(_ title: String, _ symbol: String, id: String, enabled: Bool, iconOnly: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if iconOnly { Image(systemName: symbol).frame(width: 18) } else { Label(title, systemImage: symbol).lineLimit(1).fixedSize() }
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 11).frame(height: 32)
        }
        .help(title).accessibilityLabel(title)
        .buttonStyle(.plain).themedControl(.capsule)
        .opacity(enabled ? 1 : 0.4).disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let banner = model.banner {
                HStack(spacing: 6) {
                    Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : (banner.kind == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                        .foregroundStyle(banner.kind == .success ? Color.green : (banner.kind == .warning ? Color.orange : Color.red))
                    Text(banner.text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("disk-banner")
                if let detail = banner.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
            } else if let node = model.hovered ?? (model.selection.count == 1 ? model.selection[0] : nil) {
                Text(node.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("disk-info-name")
                Text(detail(node)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("disk-info-detail")
            } else if model.selection.count > 1 {
                Text("\(model.selection.count) selected · \(ExplorerFormat.bytes(model.selectedBytes))").font(.system(size: 13, weight: .semibold))
                    .accessibilityIdentifier("disk-selection-summary")
            } else if let current = model.current {
                Text(overview(current)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("disk-overview")
                if current.isRoot, current.unreadableCount > 0 {
                    Text("\(current.unreadableCount) folders couldn't be read. Add Fluence Launcher to Full Disk Access to include them.")
                        .font(.system(size: 11)).foregroundStyle(.orange).lineLimit(1)
                } else {
                    legend
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 6)
    }

    private func detail(_ node: DiskNode) -> String {
        var parts = [ExplorerFormat.bytes(node.size)]
        if let parent = model.current, parent.size > 0, node.parent === parent { parts.append(String(format: "%.1f%% of this folder", Double(node.size) / Double(parent.size) * 100)) }
        if node.isDirectory || node.isAggregate { parts.append("\(ExplorerFormat.count(node.itemCount)) items") }
        parts.append("changed " + ExplorerFormat.age(node.newest))
        if node.isSharedLink { parts.append("shares space with another link") }
        if node.isUnreadable { parts.append("can't be read") }
        return parts.joined(separator: " · ")
    }

    private func overview(_ current: DiskNode) -> String {
        var text = "\(ExplorerFormat.count(current.itemCount)) items"
        if current.isRoot, let capacity = model.capacity {
            text += " · \(ExplorerFormat.bytes(capacity.free)) free of \(ExplorerFormat.bytes(capacity.total))"
        }
        if let finished = model.scanFinished { text += " · scanned " + finished.formatted(.relative(presentation: .named)) }
        return text
    }

    private var legend: some View {
        HStack(spacing: 8) {
            ForEach(Array(DiskPalette.legend(model.colorMode).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 3) {
                    Circle().fill(Color(nsColor: item.1)).frame(width: 7, height: 7)
                    if !item.0.isEmpty { Text(item.0).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var undoMenu: some View {
        let batches = model.journal.batches
        return Group {
            if let latest = batches.first {
                Menu {
                    ForEach(batches) { batch in
                        Button { model.undo(batch) } label: {
                            Text("Undo \(batch.title) · \(batch.date.formatted(.relative(presentation: .named)))")
                        }
                    }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 11).frame(height: 32)
                } primaryAction: { model.undo(latest) }
                .menuStyle(.button).buttonStyle(.plain)
                .themedControl(.capsule)
                .disabled(model.working)
                .help("Undo \(latest.title)")
                .accessibilityLabel("Undo last move").accessibilityIdentifier("disk-undo")
            }
        }
    }
}

// MARK: - Confirmation

/// Says exactly what is about to happen. Return confirms, Escape cancels.
private struct DiskPlanCard: View {
    let plan: DiskPlan
    let confirm: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    private var isTrash: Bool { if case .trash = plan.kind { true } else { false } }
    private var destination: URL? { if case .move(let url) = plan.kind { url } else { nil } }

    private var title: String {
        let n = plan.lines.count
        let what = n == 1 ? "“\(plan.lines[0].item.name)”" : "\(n) items"
        if let destination { return "Move \(what) to “\(destination.lastPathComponent)”?" }
        return "Move \(what) to the Trash?"
    }

    private var explanation: String {
        if isTrash { return "Nothing is deleted yet. Everything stays in the Trash until you empty it, and Undo puts it back where it was." }
        if plan.crossVolume {
            return "This is another drive, so each item is copied first. Only when the copy is done does the original go to the Trash. Empty the Trash afterwards to free the space."
        }
        return "They move instantly on the same drive. Nothing is replaced: a name that's taken gets a number."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).lineLimit(2)
            Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let problem = plan.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
            }
            VStack(spacing: 0) {
                ForEach(Array(plan.lines.prefix(6))) { line in
                    HStack(spacing: 8) {
                        Image(nsImage: FileIconCache.icon(for: URL(fileURLWithPath: line.item.path))).resizable().frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                Text(line.item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                if line.finalName != line.item.name {
                                    Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                    Text(line.finalName).font(.system(size: 12.5, weight: .medium)).lineLimit(1).foregroundStyle(.orange)
                                }
                            }
                            Text(URL(fileURLWithPath: line.item.path).deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            ForEach(line.warnings, id: \.self) { Text($0).font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(2) }
                        }
                        Spacer(minLength: 8)
                        Text(ExplorerFormat.bytes(line.item.size)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("disk-plan-item-" + line.item.name)
                }
                if plan.lines.count > 6 {
                    Text("and \(plan.lines.count - 6) more").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
            }
            .padding(.horizontal, 10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let destination {
                Label(destination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder").font(.system(size: 12)).lineLimit(1).truncationMode(.head)
                    .accessibilityIdentifier("disk-plan-destination")
            }
            if !plan.blocked.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Left alone").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                    ForEach(plan.blocked.prefix(3)) { item in
                        Text("\(item.name): \(item.reason)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .accessibilityIdentifier("disk-plan-blocked")
            }
            HStack {
                Text("Total \(ExplorerFormat.bytes(plan.totalBytes))").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .accessibilityIdentifier("disk-plan-total")
                Spacer()
                Button("Cancel", action: cancel).themedButton().accessibilityIdentifier("disk-plan-cancel")
                Button(isTrash ? "Move to Trash" : "Move", action: confirm)
                    .themedButton(prominent: true)
                    .tint(isTrash ? .red : .accentColor)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.problem != nil)
                    .accessibilityIdentifier("disk-plan-confirm")
            }
        }
        .padding(16)
        .frame(width: 520)
        .themedCard(radius: 24)
        .transaction { $0.animation = nil }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.return) { if plan.problem == nil { confirm() }; return .handled }
        .onKeyPress(.escape) { cancel(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("disk-plan-card")
    }
}
