import SwiftUI

/// A compact drop-down for one CSS property.
struct WDMenuPicker: View {
    let title: String
    @Binding var selection: String
    let options: [String]
    var id: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 96, alignment: .leading).lineLimit(1)
            Menu {
                ForEach(options, id: \.self) { o in
                    Button { selection = o } label: { if o == selection { Label(o, systemImage: "checkmark") } else { Text(o) } }
                }
            } label: {
                Text(selection).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.button).buttonStyle(WDChipStyle()).accessibilityIdentifier(id).accessibilityValue(selection)
        }
    }
}

struct WDStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var id: String
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 96, alignment: .leading).lineLimit(1)
            Stepper(value: $value, in: range) { Text("\(value)").font(.system(size: 12, design: .monospaced)) }
                .accessibilityIdentifier(id)
        }
    }
}

// MARK: - Flex

struct WDFlexItem: Equatable {
    var grow = 0
    var shrink = 1
    var basis = "auto"
    var alignSelf = "auto"
    var order = 0
}

struct WDFlexConfig: Equatable {
    var direction = "row"
    var wrap = "nowrap"
    var justify = "flex-start"
    var align = "stretch"
    var alignContent = "normal"
    var gap = 12
    var count = 4
    var items = [WDFlexItem](repeating: WDFlexItem(), count: 12)

    var containerCSS: String {
        var lines = ["display: flex;"]
        if direction != "row" { lines.append("flex-direction: \(direction);") }
        if wrap != "nowrap" { lines.append("flex-wrap: \(wrap);") }
        if justify != "flex-start" { lines.append("justify-content: \(justify);") }
        if align != "stretch" { lines.append("align-items: \(align);") }
        if alignContent != "normal" { lines.append("align-content: \(alignContent);") }
        if gap > 0 { lines.append("gap: \(gap)px;") }
        return ".container {\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n}"
    }

    var itemCSS: String {
        var blocks: [String] = []
        for i in 0..<count {
            let it = items[i]
            var lines: [String] = []
            if it.grow != 0 || it.shrink != 1 || it.basis != "auto" { lines.append("flex: \(it.grow) \(it.shrink) \(it.basis);") }
            if it.alignSelf != "auto" { lines.append("align-self: \(it.alignSelf);") }
            if it.order != 0 { lines.append("order: \(it.order);") }
            if !lines.isEmpty { blocks.append(".item-\(i + 1) {\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n}") }
        }
        return blocks.joined(separator: "\n\n")
    }

    var css: String { [containerCSS, itemCSS].filter { !$0.isEmpty }.joined(separator: "\n\n") }

    var html: String {
        "<div class=\"container\">\n" + (1...count).map { "  <div class=\"item item-\($0)\">\($0)</div>" }.joined(separator: "\n") + "\n</div>"
    }
}

// MARK: - Grid

struct WDGridItem: Equatable {
    var colSpan = 1
    var rowSpan = 1
    var colStart = 0   // 0 = auto
    var rowStart = 0
}

struct WDGridConfig: Equatable {
    var columns = "repeat(3, 1fr)"
    var rows = "auto"
    var gap = 12
    var justifyItems = "stretch"
    var alignItems = "stretch"
    var count = 6
    var items = [WDGridItem](repeating: WDGridItem(), count: 16)

    var containerCSS: String {
        var lines = ["display: grid;", "grid-template-columns: \(columns.wdTrimmed.isEmpty ? "none" : columns.wdTrimmed);"]
        if rows.wdTrimmed != "auto" && !rows.wdTrimmed.isEmpty { lines.append("grid-template-rows: \(rows.wdTrimmed);") }
        if gap > 0 { lines.append("gap: \(gap)px;") }
        if justifyItems != "stretch" { lines.append("justify-items: \(justifyItems);") }
        if alignItems != "stretch" { lines.append("align-items: \(alignItems);") }
        return ".container {\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n}"
    }

    var itemCSS: String {
        var blocks: [String] = []
        for i in 0..<count {
            let it = items[i]
            var lines: [String] = []
            if it.colStart > 0 || it.colSpan > 1 { lines.append("grid-column: \(it.colStart > 0 ? "\(it.colStart) / " : "")span \(it.colSpan);") }
            if it.rowStart > 0 || it.rowSpan > 1 { lines.append("grid-row: \(it.rowStart > 0 ? "\(it.rowStart) / " : "")span \(it.rowSpan);") }
            if !lines.isEmpty { blocks.append(".item-\(i + 1) {\n" + lines.map { "  " + $0 }.joined(separator: "\n") + "\n}") }
        }
        return blocks.joined(separator: "\n\n")
    }

    var css: String { [containerCSS, itemCSS].filter { !$0.isEmpty }.joined(separator: "\n\n") }

    var html: String {
        "<div class=\"container\">\n" + (1...count).map { "  <div class=\"item item-\($0)\">\($0)</div>" }.joined(separator: "\n") + "\n</div>"
    }

    static let columnPresets: [(String, String)] = [
        ("3 equal columns", "repeat(3, 1fr)"), ("Sidebar + content", "250px 1fr"), ("Auto-fit cards", "repeat(auto-fit, minmax(120px, 1fr))"),
        ("Holy grail", "200px 1fr 200px"), ("Two thirds / one third", "2fr 1fr"), ("4 equal columns", "repeat(4, 1fr)"),
    ]
}

// MARK: - Builder

struct WDLayoutTab: View {
    @Bindable var model: WDCSSModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var mode: Mode = .flex
    @State private var flex = WDFlexConfig()
    @State private var grid = WDGridConfig()
    @State private var selected = 1
    @State private var codeTab: CodeTab = .css
    enum Mode: String { case flex, grid }
    enum CodeTab: String { case css, html }

    private var previewHelperCSS: String {
        """
        * { box-sizing: border-box; }
        body { margin: 12px; font-family: system-ui, sans-serif; }
        .container { min-height: 150px; padding: 8px; border: 2px dashed #94a3b8; border-radius: 10px; }
        .item { min-width: 48px; min-height: 40px; padding: 10px 14px; border-radius: 8px; font-weight: 700; color: white; background: #6366f1; display: grid; place-items: center; }
        .item:nth-child(4n+2) { background: #0ea5e9; }
        .item:nth-child(4n+3) { background: #10b981; }
        .item:nth-child(4n+4) { background: #f59e0b; }
        .item-\(selected) { outline: 3px solid #111827; outline-offset: 2px; }
        """
    }

    private var currentCSS: String { mode == .flex ? flex.css : grid.css }
    private var currentHTML: String { mode == .flex ? flex.html : grid.html }
    private var itemCount: Int { mode == .flex ? flex.count : grid.count }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    WDSegmented(options: [(Mode.flex, "Flexbox"), (.grid, "Grid")], selection: $mode, identifier: "layout-mode")
                    if mode == .flex { flexControls } else { gridControls }
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.never)
            .frame(width: 290)
            VStack(spacing: 8) {
                WDWebView(html: model.previewDocument(html: currentHTML, css: previewHelperCSS + "\n" + currentCSS), identifier: "layout-preview")
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
                    .frame(maxHeight: .infinity)
                HStack(spacing: 6) {
                    WDSegmented(options: [(CodeTab.css, "CSS"), (.html, "HTML")], selection: $codeTab, identifier: "layout-code")
                    Spacer()
                    WDButton(title: "Copy", symbol: "doc.on.doc", id: "layout-copy") { wdCopy(codeTab == .css ? currentCSS : currentHTML, navigation, message: "\(codeTab == .css ? "CSS" : "HTML") copied") }
                    WDButton(title: "Open in Playground", symbol: "arrow.right.circle", prominent: true, id: "layout-to-playground") {
                        model.state.html = currentHTML
                        model.state.css = previewHelperCSS.replacingOccurrences(of: ".item-\(selected) { outline: 3px solid #111827; outline-offset: 2px; }", with: "") + "\n" + currentCSS
                        navigation.show("Sent to the playground.")
                    }
                }
                WDCodeBlock(text: codeTab == .css ? currentCSS : currentHTML, language: codeTab == .css ? .css : .html, maxHeight: 118)
                    .accessibilityIdentifier("layout-output")
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var itemPicker: some View {
        HStack(spacing: 6) {
            Text("Item").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 96, alignment: .leading)
            Stepper(value: $selected, in: 1...max(1, itemCount)) { Text("\(selected) of \(itemCount)").font(.system(size: 12, design: .monospaced)) }
                .accessibilityIdentifier("layout-item")
        }
    }

    @ViewBuilder private var flexControls: some View {
        WDLabel("Container")
        WDMenuPicker(title: "direction", selection: $flex.direction, options: ["row", "row-reverse", "column", "column-reverse"], id: "flex-direction")
        WDMenuPicker(title: "flex-wrap", selection: $flex.wrap, options: ["nowrap", "wrap", "wrap-reverse"], id: "flex-wrap")
        WDMenuPicker(title: "justify-content", selection: $flex.justify, options: ["flex-start", "center", "flex-end", "space-between", "space-around", "space-evenly"], id: "flex-justify")
        WDMenuPicker(title: "align-items", selection: $flex.align, options: ["stretch", "flex-start", "center", "flex-end", "baseline"], id: "flex-align")
        WDMenuPicker(title: "align-content", selection: $flex.alignContent, options: ["normal", "flex-start", "center", "flex-end", "space-between", "space-around", "stretch"], id: "flex-align-content")
        WDStepper(title: "gap (px)", value: $flex.gap, range: 0...64, id: "flex-gap")
        WDStepper(title: "items", value: Binding(get: { flex.count }, set: { flex.count = $0; selected = min(selected, $0) }), range: 1...12, id: "flex-count")
        WDLabel("Selected item").padding(.top, 4)
        itemPicker
        let idx = min(selected, flex.count) - 1
        WDStepper(title: "flex-grow", value: Binding(get: { flex.items[idx].grow }, set: { flex.items[idx].grow = $0 }), range: 0...9, id: "flex-grow")
        WDStepper(title: "flex-shrink", value: Binding(get: { flex.items[idx].shrink }, set: { flex.items[idx].shrink = $0 }), range: 0...9, id: "flex-shrink")
        WDMenuPicker(title: "flex-basis", selection: Binding(get: { flex.items[idx].basis }, set: { flex.items[idx].basis = $0 }), options: ["auto", "0", "100px", "200px", "25%", "50%", "100%"], id: "flex-basis")
        WDMenuPicker(title: "align-self", selection: Binding(get: { flex.items[idx].alignSelf }, set: { flex.items[idx].alignSelf = $0 }), options: ["auto", "flex-start", "center", "flex-end", "stretch", "baseline"], id: "flex-align-self")
        WDStepper(title: "order", value: Binding(get: { flex.items[idx].order }, set: { flex.items[idx].order = $0 }), range: -5...9, id: "flex-order")
    }

    @ViewBuilder private var gridControls: some View {
        WDLabel("Container")
        HStack(spacing: 6) {
            Text("columns").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 96, alignment: .leading)
            WDField(prompt: "repeat(3, 1fr)", text: $grid.columns, mono: true, identifier: "grid-columns")
            Menu {
                ForEach(WDGridConfig.columnPresets, id: \.0) { p in Button(p.0) { grid.columns = p.1 } }
            } label: { Image(systemName: "chevron.down") }
            .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityLabel("Column presets").accessibilityIdentifier("grid-presets")
        }
        HStack(spacing: 6) {
            Text("rows").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).frame(width: 96, alignment: .leading)
            WDField(prompt: "auto", text: $grid.rows, mono: true, identifier: "grid-rows")
        }
        WDStepper(title: "gap (px)", value: $grid.gap, range: 0...64, id: "grid-gap")
        WDMenuPicker(title: "justify-items", selection: $grid.justifyItems, options: ["stretch", "start", "center", "end"], id: "grid-justify")
        WDMenuPicker(title: "align-items", selection: $grid.alignItems, options: ["stretch", "start", "center", "end"], id: "grid-align")
        WDStepper(title: "items", value: Binding(get: { grid.count }, set: { grid.count = $0; selected = min(selected, $0) }), range: 1...16, id: "grid-count")
        WDLabel("Selected item").padding(.top, 4)
        itemPicker
        let idx = min(selected, grid.count) - 1
        WDStepper(title: "column span", value: Binding(get: { grid.items[idx].colSpan }, set: { grid.items[idx].colSpan = $0 }), range: 1...6, id: "grid-col-span")
        WDStepper(title: "row span", value: Binding(get: { grid.items[idx].rowSpan }, set: { grid.items[idx].rowSpan = $0 }), range: 1...6, id: "grid-row-span")
        WDStepper(title: "column start", value: Binding(get: { grid.items[idx].colStart }, set: { grid.items[idx].colStart = $0 }), range: 0...8, id: "grid-col-start")
        WDStepper(title: "row start", value: Binding(get: { grid.items[idx].rowStart }, set: { grid.items[idx].rowStart = $0 }), range: 0...8, id: "grid-row-start")
        Text("A start of 0 means auto-placed.").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
    }
}
