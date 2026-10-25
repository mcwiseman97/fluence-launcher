import AppKit
import SwiftUI

/// The Whiteboard in the launcher: header with boards, undo and zoom; the canvas; a tool row along the bottom.
struct WhiteboardScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var controller: WhiteboardController
    @State private var renaming = false
    @State private var nameDraft = ""

    init(dismiss: @escaping () -> Void, controller: WhiteboardController = .shared) {
        self.dismiss = dismiss
        _controller = State(initialValue: controller)
    }

    var body: some View {
        let theme = Theme.active
        VStack(spacing: 8) {
            header
            ZStack(alignment: .top) {
                WhiteboardCanvas(controller: controller)
                if controller.board.items.isEmpty && controller.editing == nil, case .none = controller.gesture {
                    emptyHint
                }
                if controller.editing == nil, controller.selectedConnector != nil || !controller.selection.isEmpty {
                    WBContextBar(controller: controller)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
            toolRow
        }
        .toolbar(.hidden)
        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
        .onAppear { controller.screenAppeared(navigation: navigation) }
        .onDisappear { controller.screenDisappeared() }
        .animation(.smooth(duration: 0.15), value: controller.selection)
        .animation(.smooth(duration: 0.15), value: controller.selectedConnector)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            BackButton()
            VStack(alignment: .leading, spacing: 1) {
                if renaming {
                    TextField("Board name", text: $nameDraft)
                        .textFieldStyle(.plain)
                        .font(.title3.weight(.semibold))
                        .onSubmit { controller.rename(nameDraft); renaming = false }
                        .accessibilityIdentifier("wb-name-field")
                } else {
                    Text(controller.board.name).font(.title3.weight(.semibold)).lineLimit(1)
                        .onTapGesture(count: 2) { nameDraft = controller.board.name; renaming = true }
                        .accessibilityIdentifier("wb-title")
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("wb-subtitle")
            }
            Spacer(minLength: 6)
            boardsMenu
            iconButton("arrow.uturn.backward", "Undo", id: "wb-undo", enabled: controller.canUndo) { controller.undo() }
            iconButton("arrow.uturn.forward", "Redo", id: "wb-redo", enabled: controller.canRedo) { controller.redo() }
            zoomControls
            exportMenu
        }
    }

    private var subtitle: String {
        let n = controller.board.items.count
        let items = n == 1 ? "1 item" : "\(n) items"
        return controller.saveFailed ? items + " · not saved" : items
    }

    private func iconButton(_ symbol: String, _ label: String, id: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .themedControl(.circle)
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var boardsMenu: some View {
        Menu {
            ForEach(controller.boards) { info in
                Button {
                    controller.open(info.id)
                } label: {
                    if info.id == controller.board.id { Label(info.name, systemImage: "checkmark") } else { Text(info.name) }
                }
            }
            Divider()
            Button("New Board", systemImage: "plus") { controller.newBoard() }
            Button("Rename Board…", systemImage: "pencil") { nameDraft = controller.board.name; renaming = true }
            Button("Duplicate Board", systemImage: "plus.square.on.square") { controller.duplicateBoard() }
            Button("Delete Board…", systemImage: "trash", role: .destructive) { controller.requestDeleteBoard() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.stack").font(.system(size: 12, weight: .semibold))
                Text("Boards").font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 11).frame(height: 30)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.capsule)
        .fixedSize()
        .accessibilityLabel("Boards")
        .accessibilityIdentifier("wb-boards")
    }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            Button { controller.zoom(by: 0.8) } label: { Image(systemName: "minus").frame(width: 26, height: 30) }
                .buttonStyle(.plain).accessibilityLabel("Zoom Out").accessibilityIdentifier("wb-zoom-out")
            Menu {
                Button("Zoom to Fit") { controller.fitContent() }
                Button("Actual Size") { controller.resetZoom() }
            } label: {
                Text("\(Int((controller.zoom * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit()).frame(width: 44, height: 30)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityIdentifier("wb-zoom-level")
            Button { controller.zoom(by: 1.25) } label: { Image(systemName: "plus").frame(width: 26, height: 30) }
                .buttonStyle(.plain).accessibilityLabel("Zoom In").accessibilityIdentifier("wb-zoom-in")
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 4)
        .themedControl(.capsule)
    }

    private var exportMenu: some View {
        Menu {
            Button("Copy as Image", systemImage: "doc.on.doc") { exportImage(copy: true) }
            Button("Save as Image…", systemImage: "square.and.arrow.down") { exportImage(copy: false) }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.circle)
        .fixedSize()
        .disabled(controller.board.items.isEmpty)
        .accessibilityLabel("Export")
        .accessibilityIdentifier("wb-export")
    }

    private func exportImage(copy: Bool) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard let data = WBExport.png(controller.board, dark: dark) else { navigation.show("Nothing to export yet."); return }
        if copy {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(data, forType: .png)
            navigation.show("Board copied as an image")
            return
        }
        let name = controller.board.name
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + ".png"
            panel.message = "Save the board as an image."
            var saved = false
            if panel.runModal() == .OK, let url = panel.url { saved = (try? data.write(to: url, options: .atomic)) != nil }
            AppDelegate.shared?.resumeLauncher()
            navigation.show(saved ? "Image saved" : "Couldn't save the image")
        }
    }

    // MARK: Empty state

    private var emptyHint: some View {
        VStack(spacing: 6) {
            Image(systemName: "rectangle.and.pencil.and.ellipsis").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            Text("An empty board").font(.system(size: 15, weight: .semibold))
            Text("Double-click anywhere to add a sticky note,\nor pick a tool below and click or drag.")
                .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityIdentifier("wb-empty")
    }

    // MARK: Tool row

    private var toolRow: some View {
        HStack(spacing: 10) {
            // Keeps clear of the launcher's gear button in the bottom-left corner.
            Spacer().frame(width: 44)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach(WBTool.allCases) { tool in toolButton(tool) }
            }
            .padding(3)
            .themedControl(.capsule)
            Spacer(minLength: 0)
            Button { controller.snap.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "squareshape.split.2x2.dotted").font(.system(size: 12, weight: .semibold))
                    Text("Snap").font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(controller.snap ? Color.accentColor : .secondary)
                .padding(.horizontal, 10).frame(height: 28)
            }
            .buttonStyle(.plain)
            .themedControl(.capsule)
            .help("Snap to grid (G)")
            .accessibilityLabel("Snap to grid")
            .accessibilityValue(controller.snap ? "on" : "off")
            .accessibilityIdentifier("wb-snap")
        }
        .frame(height: 36)
        .padding(.bottom, 2)
    }

    private func toolButton(_ tool: WBTool) -> some View {
        let active = controller.tool == tool
        return Button { controller.tool = tool } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 28)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(active ? Color.accentColor : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(tool.title) (\(tool.key.uppercased()))")
        .accessibilityLabel(tool.title)
        .accessibilityValue(active ? "selected" : "")
        .accessibilityIdentifier("wb-tool-" + tool.rawValue)
    }
}

// MARK: - Contextual bar

/// Appears over the canvas while something is selected: color, text size, line style, order, delete.
struct WBContextBar: View {
    let controller: WhiteboardController

    var body: some View {
        HStack(spacing: 8) {
            if let c = controller.selectedConnectorValue {
                connectorControls(c)
            } else {
                itemControls
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .themedCard(radius: 14)
        .accessibilityIdentifier("wb-context-bar")
    }

    private var currentColors: Set<WBColor> {
        if let c = controller.selectedConnectorValue { return c.color.map { [$0] } ?? [] }
        return Set(controller.selectedItems.map(\.color))
    }

    private var swatches: some View {
        HStack(spacing: 4) {
            ForEach(WBColor.allCases, id: \.self) { color in
                Button { controller.setColor(color) } label: {
                    Circle().fill(color.base).frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(currentColors == [color] ? 0.9 : 0.15), lineWidth: currentColors == [color] ? 2 : 0.75))
                        .padding(2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(color.title)
                .accessibilityLabel(color.title)
                .accessibilityIdentifier("wb-color-" + color.rawValue)
            }
        }
    }

    private func barButton(_ symbol: String, _ label: String, id: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .medium)).foregroundStyle(tint).frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private var divider: some View { Divider().frame(height: 16) }

    @ViewBuilder private var itemControls: some View {
        swatches
        divider
        Menu {
            ForEach(WBFontSize.allCases, id: \.self) { size in Button(size.title) { controller.setFontSize(size) } }
        } label: {
            Image(systemName: "textformat.size").font(.system(size: 12.5, weight: .medium)).frame(width: 26, height: 26)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Text size").accessibilityLabel("Text size").accessibilityIdentifier("wb-font-size")
        barButton("square.3.layers.3d.top.filled", "Bring to Front", id: "wb-front") { controller.bringToFront() }
        barButton("square.3.layers.3d.bottom.filled", "Send to Back", id: "wb-back") { controller.sendToBack() }
        barButton("plus.square.on.square", "Duplicate", id: "wb-duplicate") { controller.duplicateSelection() }
        barButton("trash", "Delete", id: "wb-delete", tint: .red) { controller.deleteSelection() }
    }

    @ViewBuilder private func connectorControls(_ c: WBConnector) -> some View {
        swatches
        divider
        Menu {
            ForEach(WBLineStyle.allCases, id: \.self) { s in
                Button { controller.updateConnector(c.id) { $0.style = s } } label: {
                    if c.style == s { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
            }
        } label: { Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 12.5, weight: .medium)).frame(width: 26, height: 26) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Line style").accessibilityLabel("Line style").accessibilityIdentifier("wb-line-style")
        Menu {
            ForEach(WBArrow.allCases, id: \.self) { a in
                Button { controller.updateConnector(c.id) { $0.arrow = a } } label: {
                    if c.arrow == a { Label(a.title, systemImage: "checkmark") } else { Text(a.title) }
                }
            }
        } label: { Image(systemName: "arrow.right").font(.system(size: 12.5, weight: .medium)).frame(width: 26, height: 26) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Arrowheads").accessibilityLabel("Arrowheads").accessibilityIdentifier("wb-arrowheads")
        barButton(c.dashed ? "line.3.horizontal" : "ellipsis", c.dashed ? "Solid line" : "Dashed line", id: "wb-dashed") {
            controller.updateConnector(c.id) { $0.dashed.toggle() }
        }
        barButton("character.cursor.ibeam", "Edit Label", id: "wb-edit-label") { controller.startEditing(.label(c.id)) }
        barButton("arrow.left.arrow.right", "Reverse Direction", id: "wb-reverse") { controller.reverse(c.id) }
        barButton("trash", "Delete", id: "wb-delete", tint: .red) { controller.deleteSelection() }
    }
}
