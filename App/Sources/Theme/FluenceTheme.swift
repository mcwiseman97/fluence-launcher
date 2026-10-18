import AppKit
import SwiftUI

// The theme-token layer. Every surface that has a "look" reads its colors, radii, fonts, spacing and selection style
// from `FluenceTheme.active` instead of writing them inline. Two token sets ship: `current` (system Liquid Glass,
// system colors and fonts, exactly the look the app always had) and `paper` (warm editorial paper). The choice is a
// setting; the launcher and Settings rebuild themselves when it changes.

enum ThemeID: String, CaseIterable, Identifiable {
    case current, paper, dockGlass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .current: "Liquid Glass"
        case .paper: "Paper"
        case .dockGlass: "Dock Glass"
        }
    }

    var summary: String {
        switch self {
        case .current: "The system look: translucent glass that follows your light and dark mode."
        case .paper: "Warm off-white and ink, serif titles and soft shadows. Light by default, with a dark variant."
        case .dockGlass: "Dark smoked glass, like the widgets that open from the Dock. Always dark."
        }
    }
}

struct FluenceTheme {
    // MARK: Identity

    let id: ThemeID
    /// The color scheme the theme was designed in. `nil` follows the system.
    let homeScheme: ColorScheme?

    // MARK: Palette

    /// The panel / window floor.
    let canvas: Color
    /// Cards and fields sitting on the canvas.
    let surface: Color
    /// Hovered or selected surfaces, key chips.
    let raised: Color
    /// The 1px rule between things.
    let hairline: Color
    /// The edge of a surface.
    let border: Color
    let ink: Color
    let inkSecondary: Color
    let inkTertiary: Color
    let accent: Color
    let danger: Color

    // MARK: Type

    /// Titles and display text (page headers, the search field).
    let displayDesign: Font.Design

    // MARK: Shape & space

    let panelRadius: CGFloat
    let rowRadius: CGFloat
    let cardRadius: CGFloat
    let chipRadius: CGFloat
    let controlRadius: CGFloat
    let panelPadding: CGFloat
    let rowGap: CGFloat
    let rowPadV: CGFloat
    let rowPadH: CGFloat
    let iconSize: CGFloat
    let searchHeight: CGFloat
    let searchFontSize: CGFloat
    let titleSize: CGFloat
    let subtitleSize: CGFloat
    let borderWidth: CGFloat
    let shadowRadius: CGFloat
    let shadowY: CGFloat
    let shadowOpacity: Double

    /// Glass (`false`) or an opaque painted surface (`true`).
    let opaque: Bool
    /// Dark frosted material like the Dock's popups (`true`); only meaningful when `opaque` is false.
    var frosted = false
    /// Round buttons and fields are pills (circles, capsules); otherwise they take `controlRadius`.
    let pill: Bool
    /// Selection animation; `nil` leaves the surrounding transaction alone.
    let selectionAnimation: Animation?
    let pressAnimation: Animation

    // MARK: Active theme

    static let storageKey = "appTheme"

    /// The theme currently chosen in Settings → Appearance.
    static var active: FluenceTheme { make(chosen) }

    static var chosen: ThemeID {
        UserDefaults.standard.string(forKey: storageKey).flatMap(ThemeID.init(rawValue:)) ?? .current
    }

    /// The accent for hand-drawn selection marks: the system accent in the glass look, Paper's vermilion in Paper.
    static var accentColor: Color { active.id == .current ? .accentColor : active.accent }

    static func make(_ id: ThemeID) -> FluenceTheme {
        switch id {
        case .current: .current
        case .paper: .paper
        case .dockGlass: .dockGlass
        }
    }
}

// MARK: - Color helpers

extension Color {
    /// A color that resolves differently in light and dark appearance. Components are 0xRRGGBB, alpha separate.
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }

    init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: Double = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Token sets

extension FluenceTheme {
    /// The shipping look. Colors fall back to system semantic colors; the views draw system glass.
    static let current = FluenceTheme(
        id: .current, homeScheme: nil,
        canvas: Color(nsColor: .windowBackgroundColor), surface: Color(nsColor: .controlBackgroundColor),
        raised: Color(nsColor: .quaternarySystemFill), hairline: Color(nsColor: .separatorColor),
        border: Color(nsColor: .separatorColor), ink: .primary, inkSecondary: .secondary,
        inkTertiary: Color(nsColor: .tertiaryLabelColor), accent: .accentColor, danger: .red,
        displayDesign: .default,
        panelRadius: 30, rowRadius: 16, cardRadius: 24, chipRadius: 5, controlRadius: 12, panelPadding: 14, rowGap: 4,
        rowPadV: 9, rowPadH: 14, iconSize: 28, searchHeight: 48, searchFontSize: 22, titleSize: 15, subtitleSize: 14,
        borderWidth: 0, shadowRadius: 0, shadowY: 0, shadowOpacity: 0,
        opaque: false, pill: true, selectionAnimation: nil, pressAnimation: FluenceMotion.press
    )

    /// Warm editorial: off-white and ink, soft diffuse shadows, serif display type over a clean sans UI.
    static let paper = FluenceTheme(
        id: .paper, homeScheme: .light,
        canvas: Color(light: 0xF5F0E6, dark: 0x1B1814),
        surface: Color(light: 0xFCF9F3, dark: 0x24201B),
        raised: Color(light: 0xEDE6D8, dark: 0x2D2822),
        hairline: Color(light: 0x3A2E1C, dark: 0xF3E9D6, lightAlpha: 0.10, darkAlpha: 0.10),
        border: Color(light: 0x3A2E1C, dark: 0xF3E9D6, lightAlpha: 0.16, darkAlpha: 0.14),
        ink: Color(light: 0x241F19, dark: 0xEFE8DA),
        inkSecondary: Color(light: 0x6A6054, dark: 0xB4AA99),
        inkTertiary: Color(light: 0x9A8F80, dark: 0x82796B),
        accent: Color(light: 0xB9482A, dark: 0xE27D58), danger: Color(light: 0xB3261E, dark: 0xF0766D),
        displayDesign: .serif,
        panelRadius: 24, rowRadius: 12, cardRadius: 18, chipRadius: 6, controlRadius: 12, panelPadding: 18, rowGap: 2,
        rowPadV: 9, rowPadH: 14, iconSize: 28, searchHeight: 56, searchFontSize: 24, titleSize: 14.5, subtitleSize: 12.5,
        borderWidth: 1, shadowRadius: 24, shadowY: 10, shadowOpacity: 0.20,
        opaque: true, pill: false, selectionAnimation: .easeInOut(duration: 0.18), pressAnimation: .easeOut(duration: 0.1)
    )
}

extension FluenceTheme {
    /// What the widgets that open from the Dock look like: smoked frosted glass, white type, a bright rim, and a
    /// translucent white wash for anything raised. Always dark.
    static let dockGlass = FluenceTheme(
        id: .dockGlass, homeScheme: .dark,
        canvas: Color(hex: 0x14151A), surface: Color.white.opacity(0.07),
        raised: Color.white.opacity(0.12), hairline: Color.white.opacity(0.10),
        border: Color.white.opacity(0.20), ink: Color.white.opacity(0.95),
        inkSecondary: Color.white.opacity(0.62), inkTertiary: Color.white.opacity(0.38),
        accent: .accentColor, danger: Color(hex: 0xFF6B63),
        displayDesign: .default,
        panelRadius: 26, rowRadius: 12, cardRadius: 22, chipRadius: 6, controlRadius: 14, panelPadding: 14, rowGap: 2,
        rowPadV: 8, rowPadH: 12, iconSize: 28, searchHeight: 46, searchFontSize: 20, titleSize: 14, subtitleSize: 12,
        borderWidth: 1, shadowRadius: 22, shadowY: 8, shadowOpacity: 0.45,
        opaque: false, frosted: true, pill: true, selectionAnimation: .easeOut(duration: 0.12), pressAnimation: .easeOut(duration: 0.08)
    )
}

// MARK: - Appearance

/// Applies the Paper theme's color scheme to the whole app (panel, Settings, AppKit controls). Light by default, with
/// Dark and "Follow the system" available. The Liquid Glass look always follows the system, as it always has.
@MainActor
enum ThemeAppearance {
    static let key = "themeAppearance"

    enum Choice: String, CaseIterable, Identifiable {
        case light, dark, system
        var id: String { rawValue }
        var title: String {
            switch self {
            case .light: "Light"
            case .dark: "Dark"
            case .system: "Follow the system"
            }
        }
    }

    static var choice: Choice {
        UserDefaults.standard.string(forKey: key).flatMap(Choice.init(rawValue:)) ?? .light
    }

    static func apply() {
        guard FluenceTheme.chosen != .current else { NSApp.appearance = nil; return }
        // Dock Glass is smoked glass with white type: it is dark whatever the system or the Paper setting says.
        if FluenceTheme.chosen == .dockGlass { NSApp.appearance = NSAppearance(named: .darkAqua); return }
        switch choice {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }
}
