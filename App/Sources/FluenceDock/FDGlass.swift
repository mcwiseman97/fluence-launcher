import AppKit
import SwiftUI

/// One glass material for every Fluence Dock surface: real Liquid Glass with a cool tint, a bright thin rim and
/// a soft shadow drawn in SwiftUI (the windows themselves have no system shadow, which left rough edges).
struct FDGlass: ViewModifier {
    let radius: CGFloat
    var shadow = true
    /// Force clear glass (a sheer pane that shows the wallpaper through), whatever the dock's Background Style is.
    var clear = false

    func body(content: Content) -> some View {
        let s = FDStore.shared.s
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // The dock's Background Style also picks what every panel is made of.
        let base = content.background {
            switch NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .solid : (clear ? .clear : s.background) {
            case .liquid: Color.clear.glassEffect(.regular, in: shape)
            case .clear: Color.clear.glassEffect(.clear, in: shape)
            case .frosted: shape.fill(.ultraThinMaterial)
            case .solid: shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
            }
        }
        // Real Liquid Glass draws its own lensing, rim, highlight and depth; only a soft drop shadow lifts a floating panel.
        base
            .clipShape(shape)
            .shadow(color: .black.opacity(shadow ? 0.18 : 0), radius: 14, y: 6)
    }
}

extension View {
    /// The shared glass surface.
    func fdGlass(_ radius: CGFloat, shadow: Bool = true, clear: Bool = false) -> some View { modifier(FDGlass(radius: radius, shadow: shadow, clear: clear)) }
    /// A glass panel inside its own window: padded so the shadow isn't clipped by the window edge.
    func fdPanel(_ radius: CGFloat) -> some View { fdGlass(radius).padding(20) }
}

// MARK: - Visual option tiles

/// A selectable picture of one option, outlined in blue when chosen.
struct FDOptionTile: View {
    let title: String
    let selected: Bool
    let art: AnyView
    var width: CGFloat = 96
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                art.frame(width: width, height: 62)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.28)))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.10), lineWidth: selected ? 2 : 0.75))
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular)).foregroundStyle(selected ? Color.accentColor : Color.secondary).lineLimit(1).fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(FDMotion.select, value: selected)
    }
}

@MainActor
enum FDArt {
    private static func bar(_ w: CGFloat = 64, _ h: CGFloat = 14, r: CGFloat = 6, stroke: CGFloat = 0.8, fill: Double = 0.22) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous).fill(Color.white.opacity(fill))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(Color.white.opacity(0.5), lineWidth: stroke))
            .frame(width: w, height: h)
    }
    private static func dots(_ n: Int = 4, size: CGFloat = 7, gap: CGFloat = 4) -> some View {
        HStack(spacing: gap) { ForEach(0..<n, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.85)).frame(width: size, height: size) } }
    }

    static func art(_ kind: String, _ value: String) -> AnyView {
        switch (kind, value) {
        case ("dockStyle", "floating"): return AnyView(ZStack(alignment: .bottom) { Color.clear; bar().overlay(dots(4, size: 6)).padding(.bottom, 9) })
        case ("dockStyle", _): return AnyView(ZStack(alignment: .bottom) { Color.clear; bar(96, 15, r: 0).overlay(dots(5, size: 6)) })
        case ("colorScheme", "light"): return AnyView(RoundedRectangle(cornerRadius: 0).fill(Color(white: 0.92)).overlay(bar().overlay(dots(4, size: 6).colorInvert())))
        case ("colorScheme", "dark"): return AnyView(RoundedRectangle(cornerRadius: 0).fill(Color(white: 0.12)).overlay(bar().overlay(dots(4, size: 6))))
        case ("colorScheme", _): return AnyView(HStack(spacing: 0) { Color(white: 0.92); Color(white: 0.12) }.overlay(bar().overlay(dots(4, size: 6))))
        case ("indicator", "none"): return AnyView(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.8)).frame(width: 26, height: 26))
        case ("indicator", "dot"): return AnyView(VStack(spacing: 5) { RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.8)).frame(width: 26, height: 26); Circle().fill(.white).frame(width: 5, height: 5) })
        case ("indicator", _): return AnyView(VStack(spacing: 5) { RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.8)).frame(width: 26, height: 26); Capsule().fill(.white).frame(width: 18, height: 4) })
        case ("folderStyle", "list"): return AnyView(VStack(alignment: .leading, spacing: 5) { ForEach(0..<4, id: \.self) { _ in HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.85)).frame(width: 7, height: 7); Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 3) } } })
        case ("folderStyle", "grid"): return AnyView(VStack(spacing: 5) { ForEach(0..<2, id: \.self) { _ in HStack(spacing: 5) { ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.85)).frame(width: 15, height: 15) } } } })
        case ("folderStyle", _): return AnyView(VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) { Image(systemName: "chevron.down").font(.system(size: 6)); Capsule().fill(.white.opacity(0.7)).frame(width: 40, height: 3) }
            HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.85)).frame(width: 7, height: 7); Capsule().fill(.white.opacity(0.5)).frame(width: 30, height: 3) }.padding(.leading, 10)
            HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.85)).frame(width: 7, height: 7); Capsule().fill(.white.opacity(0.5)).frame(width: 30, height: 3) }.padding(.leading, 10)
            HStack(spacing: 4) { Image(systemName: "chevron.right").font(.system(size: 6)); Capsule().fill(.white.opacity(0.7)).frame(width: 40, height: 3) } }.foregroundStyle(.white))
        case ("widgetStyle", "card"): return AnyView(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.2)).overlay(Image(systemName: "cloud.sun.fill").font(.system(size: 15)).foregroundStyle(.white)).frame(width: 34, height: 34))
        case ("widgetStyle", _): return AnyView(VStack(spacing: 4) { Image(systemName: "cloud.sun.fill").font(.system(size: 17)).foregroundStyle(.white); HStack(spacing: 2) { Circle().fill(.white).frame(width: 4, height: 4); Circle().fill(.white.opacity(0.4)).frame(width: 4, height: 4) } })
        case ("magnification", let v):
            let sizes: [CGFloat] = v == "none" ? [14, 14, 14, 14, 14] : v == "normal" ? [12, 17, 24, 17, 12] : v == "wavy" ? [20, 12, 24, 12, 20] : [14, 20, 28, 20, 14]
            return AnyView(HStack(alignment: .bottom, spacing: 3) { ForEach(Array(sizes.enumerated()), id: \.offset) { _, s in RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.85)).frame(width: s, height: s) } }.padding(.top, 10))
        case ("spacing", let v):
            let g: CGFloat = v == "compact" ? 1 : v == "cozy" ? 5 : 11
            return AnyView(HStack(spacing: g) { ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.85)).frame(width: 12, height: 12) } })
        case ("corners", let v):
            return AnyView(bar(70, 26, r: v == "sharp" ? 2 : v == "rounded" ? 9 : 13).overlay(dots(3, size: 6)))
        case ("border", let v):
            return AnyView(bar(70, 26, r: 9, stroke: v == "none" ? 0 : v == "thin" ? 1 : 3, fill: 0.1).overlay(dots(3, size: 6)))
        case ("background", "liquid"): return AnyView(LinearGradient(colors: [Color(red: 0.2, green: 0.35, blue: 0.9), Color(red: 0.55, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(bar(70, 24, r: 9, fill: 0.3).overlay(dots(3, size: 6))))
        case ("background", "frosted"): return AnyView(LinearGradient(colors: [Color(red: 0.2, green: 0.35, blue: 0.9), Color(red: 0.55, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(RoundedRectangle(cornerRadius: 9).fill(.ultraThinMaterial).frame(width: 70, height: 24).overlay(dots(3, size: 6))))
        case ("background", "solid"): return AnyView(LinearGradient(colors: [Color(red: 0.2, green: 0.35, blue: 0.9), Color(red: 0.55, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.2)).frame(width: 70, height: 24).overlay(dots(3, size: 6))))
        default: return AnyView(LinearGradient(colors: [Color(red: 0.2, green: 0.35, blue: 0.9), Color(red: 0.55, green: 0.3, blue: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.7), lineWidth: 1).frame(width: 70, height: 24).overlay(dots(3, size: 6))))
        }
    }
}

extension FDRow {
    /// A row whose options are pictures, like DockDoor's Appearance page.
    static func visual<T: FDChoice>(_ title: String, _ desc: String, _ kp: WritableKeyPath<FDSettings, T>, kind: String, indent: Int = 0,
                                    when: @escaping @MainActor (FDSettings) -> Bool = { _ in true }) -> FDRowSpec {
        FDRowSpec(title: title, desc: desc, indent: indent, visible: when) { store in
            AnyView(HStack(spacing: 10) {
                ForEach(Array(T.allCases), id: \.self) { option in
                    FDOptionTile(title: option.title, selected: store.s[keyPath: kp] == option, art: FDArt.art(kind, option.rawValue), width: T.allCases.count > 3 ? 80 : 96) { store.s[keyPath: kp] = option }
                }
            })
        }
    }
}

/// Press and hover feedback for glass buttons: a gentle spring, brighter on hover, dimmer when pressed.
struct FDGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FDGlassButtonBody(configuration: configuration)
    }
    private struct FDGlassButtonBody: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .brightness(hovering ? 0.08 : 0)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .animation(FDMotion.press, value: configuration.isPressed)
                .animation(FDMotion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// The shell every widget panel shares: a small icon tile and title, then the content, on the common glass.
struct FDPanelContent<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor.opacity(0.85)))
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
