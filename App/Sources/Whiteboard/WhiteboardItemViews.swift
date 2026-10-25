import AppKit
import SwiftUI

// How items and connectors look. These views take plain values so the same drawing is used on the canvas and when
// a board is exported as an image.

extension WBColor {
    /// The strong color: outlines, connectors, swatches.
    var base: Color {
        switch self {
        case .yellow: Color(hex: 0xF2B705)
        case .orange: Color(hex: 0xF28C28)
        case .red: Color(hex: 0xE5484D)
        case .pink: Color(hex: 0xEC6BA6)
        case .purple: Color(hex: 0x8E6BE8)
        case .blue: Color(hex: 0x3E8EF7)
        case .green: Color(hex: 0x30A46C)
        case .gray: Color(hex: 0x8B8D98)
        }
    }

    /// The paper color of a sticky note: pale in both appearances, like a real one.
    var paper: Color {
        switch self {
        case .yellow: Color(hex: 0xFFF1A0)
        case .orange: Color(hex: 0xFFD9A8)
        case .red: Color(hex: 0xFFC6C6)
        case .pink: Color(hex: 0xFFCDE4)
        case .purple: Color(hex: 0xDDCFFF)
        case .blue: Color(hex: 0xC4DEFF)
        case .green: Color(hex: 0xC0ECCD)
        case .gray: Color(hex: 0xDCDEE4)
        }
    }
}

struct WBDiamond: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.closeSubpath()
        return p
    }
}

/// An item as it looks on the canvas, in world units (the canvas scales the whole layer).
struct WBItemView: View {
    let item: WBItem
    var controller: WhiteboardController?
    var isEditing = false
    @FocusState private var focused: Bool

    private var ink: Color { item.kind == .sticky ? Color(hex: 0x1F2024) : .primary }
    private var font: Font { .system(size: item.size.points) }

    private var textInset: Double {
        switch item.kind {
        case .ellipse: item.w * 0.14
        case .diamond: item.w * 0.22
        default: 0
        }
    }

    var body: some View {
        ZStack {
            background
            label
        }
        .frame(width: item.w, height: item.h)
        .position(x: item.x + item.w / 2, y: item.y + item.h / 2)
        .allowsHitTesting(isEditing)
    }

    @ViewBuilder private var background: some View {
        switch item.kind {
        case .sticky:
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(item.color.paper)
                .shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 2)
        case .rectangle:
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(item.color.base.opacity(0.18))
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(item.color.base, lineWidth: 2)
        case .ellipse:
            Ellipse().fill(item.color.base.opacity(0.18))
            Ellipse().strokeBorder(item.color.base, lineWidth: 2)
        case .diamond:
            WBDiamond().fill(item.color.base.opacity(0.18))
            WBDiamond().stroke(item.color.base, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        case .text:
            if isEditing {
                RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
    }

    private var alignment: Alignment { item.kind == .sticky || item.kind == .text ? .topLeading : .center }
    private var textAlignment: TextAlignment { item.kind == .sticky || item.kind == .text ? .leading : .center }

    @ViewBuilder private var label: some View {
        if isEditing, let controller {
            TextEditor(text: Binding(get: { controller.text(for: item.id) }, set: { controller.setText($0, for: item.id) }))
                .font(font)
                .foregroundStyle(item.kind == .text ? item.color.textInk : ink)
                .multilineTextAlignment(textAlignment)
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .scrollIndicators(.hidden)
                .focused($focused)
                .padding(5)
                .padding(.horizontal, textInset)
                .frame(width: item.w, height: item.h, alignment: alignment)
                .task { try? await Task.sleep(for: .milliseconds(50)); focused = true }
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) { controller.endEditing(); return .handled }
                    return .ignored
                }
                .accessibilityIdentifier("wb-editor")
        } else if !item.text.isEmpty {
            Text(item.text)
                .font(font)
                .foregroundStyle(item.kind == .text ? item.color.textInk : ink)
                .multilineTextAlignment(textAlignment)
                .padding(WBMeasure.padding)
                .padding(.horizontal, textInset)
                .frame(width: item.w, height: item.h, alignment: alignment)
                .clipped()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.kind.title): \(item.text)")
                .accessibilityIdentifier("wb-item-" + item.id.uuidString)
        } else {
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("\(item.kind.title), empty")
                .accessibilityIdentifier("wb-item-" + item.id.uuidString)
        }
    }
}

extension WBColor {
    /// Free-floating text uses the plain ink unless the user colored it.
    var textInk: Color { self == .gray ? .primary : base }
}

/// The little label on a connector.
struct WBConnectorLabel: View {
    let connector: WBConnector
    let at: CGPoint
    var controller: WhiteboardController?
    var isEditing = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if isEditing, let controller {
                TextField("Label", text: Binding(get: { controller.label(for: connector.id) }, set: { controller.setLabel($0, for: connector.id) }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .frame(width: 130)
                    .task { try? await Task.sleep(for: .milliseconds(50)); focused = true }
                    .onSubmit { controller.endEditing() }
                    .accessibilityIdentifier("wb-label-editor")
            } else if !connector.label.isEmpty {
                Text(connector.label)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
                    .frame(maxWidth: 180)
                    .accessibilityIdentifier("wb-connector-label-" + connector.id.uuidString)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)).opacity(isEditing || !connector.label.isEmpty ? 0.95 : 0))
        .overlay(Capsule().strokeBorder(isEditing ? Color.accentColor : Color.primary.opacity(connector.label.isEmpty ? 0 : 0.12), lineWidth: 1))
        .position(at)
        .allowsHitTesting(isEditing)
    }
}

// MARK: - Drawing connectors

enum WBDraw {
    static func connector(_ c: WBConnector, route r: WBRoute, selected: Bool, zoom z: Double, in ctx: GraphicsContext) {
        var ctx = ctx
        let width = max(2.0, 1.4 / z)
        let color: Color = c.color?.base ?? Color.primary.opacity(0.72)
        var path = Path()
        path.addLines(r.points)
        if selected {
            ctx.stroke(path, with: .color(Color.accentColor.opacity(0.35)), style: StrokeStyle(lineWidth: width + 7 / z, lineCap: .round, lineJoin: .round))
        }
        let size = max(11.0, 7.5 / z)
        // Stop the line at the base of an arrowhead so a dashed or thin line never pokes through its tip.
        var points = r.points
        if c.arrow != .none, points.count >= 2 {
            let n = points.count
            points[n - 1] = CGPoint(x: r.end.x - cos(r.endAngle) * size * 0.6, y: r.end.y - sin(r.endAngle) * size * 0.6)
            if c.arrow == .both {
                points[0] = CGPoint(x: r.start.x + cos(r.startAngle) * size * 0.6, y: r.start.y + sin(r.startAngle) * size * 0.6)
            }
        }
        var line = Path()
        line.addLines(points)
        ctx.stroke(line, with: .color(color),
                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: c.dashed ? [width * 4, width * 3] : []))
        if c.arrow != .none { head(at: r.end, angle: r.endAngle, size: size, color: color, in: ctx) }
        if c.arrow == .both { head(at: r.start, angle: r.startAngle + .pi, size: size, color: color, in: ctx) }
    }

    private static func head(at tip: CGPoint, angle: Double, size: Double, color: Color, in ctx: GraphicsContext) {
        let spread = 0.45
        var p = Path()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: tip.x - cos(angle - spread) * size, y: tip.y - sin(angle - spread) * size))
        p.addLine(to: CGPoint(x: tip.x - cos(angle + spread) * size, y: tip.y - sin(angle + spread) * size))
        p.closeSubpath()
        ctx.fill(p, with: .color(color))
    }
}

// MARK: - Export

/// A whole board drawn for an image: every item and connector, no selection, with margin.
struct WBExportView: View {
    let board: WBBoard
    let bounds: CGRect
    let dark: Bool

    var body: some View {
        let origin = CGPoint(x: bounds.minX, y: bounds.minY)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(dark ? Color(hex: 0x1B1C20) : Color(hex: 0xFAFAF8))
            Canvas { ctx, _ in
                var ctx = ctx
                ctx.translateBy(x: -origin.x, y: -origin.y)
                for c in board.connectors {
                    guard let a = board.item(c.from), let b = board.item(c.to), let r = WBGeometry.route(c, from: a, to: b) else { continue }
                    WBDraw.connector(c, route: r, selected: false, zoom: 1, in: ctx)
                }
            }
            ZStack(alignment: .topLeading) {
                ForEach(board.items) { WBItemView(item: $0) }
                ForEach(board.connectors) { c in
                    if !c.label.isEmpty, let a = board.item(c.from), let b = board.item(c.to), let r = WBGeometry.route(c, from: a, to: b) {
                        WBConnectorLabel(connector: c, at: r.mid)
                    }
                }
            }
            .offset(x: -origin.x, y: -origin.y)
        }
        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

enum WBExport {
    /// The board as PNG data, or nil when it has nothing on it. Big boards are scaled down to stay under 8000 px.
    @MainActor
    static func png(_ board: WBBoard, dark: Bool) -> Data? {
        guard var bounds = WBGeometry.bounds(of: board.items) else { return nil }
        for c in board.connectors where !c.label.isEmpty {
            if let a = board.item(c.from), let b = board.item(c.to), let r = WBGeometry.route(c, from: a, to: b) {
                bounds = bounds.union(CGRect(x: r.mid.x - 100, y: r.mid.y - 14, width: 200, height: 28))
            }
        }
        bounds = bounds.insetBy(dx: -48, dy: -48)
        let longest = max(bounds.width, bounds.height)
        let scale = min(2.0, 8000 / longest)
        let renderer = ImageRenderer(content: WBExportView(board: board, bounds: bounds, dark: dark))
        renderer.scale = scale
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
