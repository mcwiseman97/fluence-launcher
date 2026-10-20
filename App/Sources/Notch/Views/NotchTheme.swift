import SwiftUI

/// How the open notch is painted. Every theme keeps a solid black band across the top, so the notch still blends into
/// the camera housing and the menu bar; below it the dashboard is Liquid Glass or black.
enum NotchTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Clear Liquid Glass: the desktop shows through, bent and lit at the edges.
    case liquidGlass
    /// Liquid Glass frosted and darkened, for busy wallpapers.
    case smokedGlass
    /// The classic solid black notch.
    case black

    var id: String { rawValue }

    var title: String {
        switch self {
        case .liquidGlass: String(localized: "Liquid Glass")
        case .smokedGlass: String(localized: "Smoked Glass")
        case .black: String(localized: "Black")
        }
    }

    var usesGlass: Bool { self != .black }

    /// The glass itself.
    func glass(tint: Color?) -> Glass {
        let base: Glass = self == .liquidGlass ? .clear : .regular
        return tint.map { base.tint($0.opacity(self == .liquidGlass ? 0.25 : 0.3)) } ?? base
    }

    /// A shade laid under the glass so white text stays readable over any wallpaper, as Apple does for clear glass.
    var dimming: Double {
        switch self {
        case .liquidGlass: 0.3
        case .smokedGlass: 0.45
        case .black: 0
        }
    }

    /// The color scheme the dashboard's content is drawn in, below the black band. Glass is dimmed, so text is white.
    func contentScheme(system: ColorScheme) -> ColorScheme { .dark }
}

/// An optional color laid into the glass.
enum NotchGlassTint: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, accent, blue, purple, pink, orange, green, graphite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: String(localized: "None")
        case .accent: String(localized: "Accent Color")
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .orange: String(localized: "Orange")
        case .green: String(localized: "Green")
        case .graphite: String(localized: "Graphite")
        }
    }

    var color: Color? {
        switch self {
        case .none: nil
        case .accent: .accentColor
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .green: .green
        case .graphite: .gray
        }
    }
}

/// The macOS appearance, read from the system rather than from the view tree (the notch forces its own schemes).
@MainActor
@Observable
final class NotchSystemAppearance {
    static let shared = NotchSystemAppearance()
    private(set) var scheme: ColorScheme = .dark
    @ObservationIgnored private var observer: NSKeyValueObservation?

    private init() {
        update()
        observer = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in NotchSystemAppearance.shared.update() }
        }
    }

    private func update() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let scheme: ColorScheme = dark ? .dark : .light
        if scheme != self.scheme {
            self.scheme = scheme
            NotchController.shared.updateAppearance()
        }
    }
}

/// The painted body of the notch: glass (or black) with a solid black band over the top that feathers into it.
struct NotchSurface: View {
    let theme: NotchTheme
    let tint: NotchGlassTint
    let scheme: ColorScheme
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    /// Height of the solid black band, from the top edge.
    let bandHeight: CGFloat
    /// How far the band fades into the glass below it.
    var feather: CGFloat = 14
    let size: CGSize
    /// How much of the glass a plain black cover hides, 0...1. Resting, the notch is covered; opening lifts the cover
    /// while the shape grows, so the glass and the black band arrive in one motion.
    var blackCover: Double = 0
    /// Dock Glass is the chosen app theme: the body is the Dock's dark translucent glass, fading up into the black band.
    var dockGlass = false
    var isPill = false

    var body: some View {
        let shape = NotchOutline(topRadius: topRadius, bottomRadius: bottomRadius, isPill: isPill)
        ZStack {
            if dockGlass {
                // The panels' smoked glass: frosted, deeply shaded, with a lifted top and a bright lower rim.
                shape.fill(Color.black.opacity(0.46))
                shape.fill(.clear)
                    .glassEffect(.regular, in: shape)
                    .environment(\.colorScheme, .dark)
                shape.fill(LinearGradient(colors: [.white.opacity(0.0), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                shape.stroke(LinearGradient(colors: [.clear, .white.opacity(0.32), .white.opacity(0.14)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                shape.fill(Color.black).opacity(blackCover)
            } else if theme.usesGlass {
                shape.fill(Color.black.opacity(theme.dimming))
                // A deeper shade toward the bottom, where bright wallpapers bleed through the clearest glass.
                shape.fill(LinearGradient(colors: [.clear, Color.black.opacity(theme == .liquidGlass ? 0.18 : 0.08)],
                                          startPoint: .top, endPoint: .bottom))
                shape.fill(.clear)
                    .glassEffect(theme.glass(tint: tint.color), in: shape)
                    .environment(\.colorScheme, .dark)
                // A hairline that catches the light along the glass edge, brightest at the bottom.
                shape.stroke(LinearGradient(colors: [.clear, Color.white.opacity(theme == .liquidGlass ? 0.35 : 0.18)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                shape.fill(Color.black).opacity(blackCover)
            } else {
                shape.fill(Color.black)
            }
            // Solid black over the notch, then one long fade down to clear glass at the bottom edge.
            if dockGlass || theme.usesGlass {
                NotchBand(bandHeight: bandHeight, longFade: dockGlass).clipShape(shape)
            } else {
                shape.fill(Color.black)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// The black band over the top of the glass. Its height is animatable and it measures the height it is actually
/// drawn at, so it grows with the shape frame by frame instead of snapping to the final proportions at the start.
private struct NotchBand: @preconcurrency Animatable, View {
    var bandHeight: CGFloat
    /// Dock Glass: a single smooth ramp from the black band to the glass at the bottom edge, so there is no step.
    var longFade = false

    var animatableData: CGFloat {
        get { bandHeight }
        set { bandHeight = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let h = max(geo.size.height, 1)
            let solidEnd = min(bandHeight / h, 1)
            if longFade {
                Rectangle().fill(LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: solidEnd),
                    .init(color: .black.opacity(0.78), location: min(solidEnd + (1 - solidEnd) * 0.22, 1)),
                    .init(color: .black.opacity(0.42), location: min(solidEnd + (1 - solidEnd) * 0.55, 1)),
                    .init(color: .black.opacity(0.12), location: min(solidEnd + (1 - solidEnd) * 0.85, 1)),
                    .init(color: .black.opacity(0), location: 1),
                ], startPoint: .top, endPoint: .bottom))
            } else {
            Rectangle().fill(LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: solidEnd),
                .init(color: .black.opacity(0.82), location: min(solidEnd + (1 - solidEnd) * 0.18, 1)),
                .init(color: .black.opacity(0.45), location: min(solidEnd + (1 - solidEnd) * 0.55, 1)),
                .init(color: .black.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom))
            }
        }
    }
}

extension ColorScheme {
    /// The color that reads on a `.primary` fill: black in Dark Mode, white in Light Mode.
    var notchInverse: Color { self == .dark ? .black : .white }
}

extension EnvironmentValues {
    /// The scheme of the dashboard below the black band, for views that sit in the band but style like content.
    @Entry var notchContentScheme: ColorScheme = .dark
}

/// Draws a region in the dashboard's content scheme (light glass gets dark text, dark glass and black get white).
private struct NotchContentModifier: ViewModifier {
    @Environment(\.notchContentScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, scheme)
            // Color.primary, not .primary: the hierarchical style would inherit the black band's white.
            .foregroundStyle(Color.primary)
    }
}

extension View {
    func notchContent() -> some View { modifier(NotchContentModifier()) }
}
