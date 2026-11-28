import AppKit
import FluenceTools
import Observation
import SwiftUI

enum SideEdge: String, Codable, CaseIterable, Identifiable {
    case left, right
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// How a note's color shows on its card.
enum SideColorStyle: String, Codable, CaseIterable, Identifiable {
    case stripe, card, dot
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stripe: "Edge stripe"
        case .card: "Tinted card"
        case .dot: "Small dot"
        }
    }
}

enum SideAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { self == .system ? "Match system" : rawValue.capitalized }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum SideThemeID: String, Codable, CaseIterable, Identifiable {
    case glass, paper, sticky, graphite, midnight, forest, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .glass: "Liquid Glass"
        case .paper: "Paper"
        case .sticky: "Sticky Yellow"
        case .graphite: "Graphite"
        case .midnight: "Midnight"
        case .forest: "Forest"
        case .custom: "Custom"
        }
    }
}

struct SideNotesConfig: Codable, Equatable {
    var edge: SideEdge = .right
    var width: Double = 340
    var showOpenBar = true
    /// Where the Open Bar sits, from the top (0) to the bottom (1) of the screen.
    var openBarPosition: Double = 0.38
    var openBarOnAllScreens = true
    /// Resting the pointer against the screen edge opens the panel.
    var hotSide = false
    var hotSideDelay: Double = 0.25
    var hideOnOutsideClick = true
    var keepOpen = false
    /// Pressing and releasing ⌃⌥⌘ with nothing else toggles the panel.
    var modifierTap = true
    var menuBarIcon = false
    var theme: SideThemeID = .glass
    var appearance: SideAppearance = .system
    var customBackground = "#1E1F25"
    var customCard = "#2A2C34"
    var customText = "#ECEDF2"
    var customAccent = "#7AA2FF"
    /// "system", "rounded", "serif", "mono" or an installed font family.
    var font = "system"
    var fontSize: Double = 13.5
    var lineSpacing: Double = 3
    var colorStyle: SideColorStyle = .stripe
    var lastFolder: UUID?

    static let key = "sidenotes.config.v1"

    /// Settings saved by an older version keep their values; anything new takes its default.
    static func load(_ defaults: UserDefaults = .standard) -> SideNotesConfig {
        let fresh = SideNotesConfig()
        guard let stored = defaults.data(forKey: key),
              let base = try? JSONEncoder().encode(fresh),
              var merged = (try? JSONSerialization.jsonObject(with: base)) as? [String: Any],
              let saved = (try? JSONSerialization.jsonObject(with: stored)) as? [String: Any] else { return fresh }
        merged.merge(saved) { _, new in new }
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              var config = try? JSONDecoder().decode(SideNotesConfig.self, from: data) else { return fresh }
        config.width = min(max(config.width, 280), 680)
        config.fontSize = min(max(config.fontSize, 11), 24)
        return config
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

@MainActor
@Observable
final class SideNotesSettingsStore {
    static let shared = SideNotesSettingsStore()
    var config = SideNotesConfig.load() {
        didSet {
            guard config != oldValue else { return }
            config.save()
            var quiet = oldValue
            quiet.lastFolder = config.lastFolder
            quiet.width = config.width
            quiet.keepOpen = config.keepOpen
            // The folder, width and pin change while the panel is in use; nothing needs rebuilding for them.
            if quiet != config { SideNotesController.shared.apply() }
        }
    }
}

/// The colors and type a panel is drawn with.
struct SideTheme: Equatable {
    var glass: Bool
    var background: NSColor
    var card: NSColor
    var text: NSColor
    var secondary: NSColor
    var accent: NSColor
    var scheme: NSAppearance?

    static func resolve(_ config: SideNotesConfig) -> SideTheme {
        func solid(_ background: String, _ card: String, _ text: String, _ accent: String) -> SideTheme {
            let back = NSColor(sideHex: background) ?? .windowBackgroundColor
            let ink = NSColor(sideHex: text) ?? .labelColor
            let dark = back.sideLuminance < 0.45
            return SideTheme(glass: false, background: back, card: NSColor(sideHex: card) ?? back, text: ink,
                             secondary: ink.withAlphaComponent(0.55), accent: NSColor(sideHex: accent) ?? .controlAccentColor,
                             scheme: NSAppearance(named: dark ? .darkAqua : .aqua))
        }
        switch config.theme {
        case .glass:
            // Cards lift off the glass: near white over a light panel, a faint wash over a dark one.
            let card = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 1, alpha: 0.72)
            }
            return SideTheme(glass: true, background: .clear, card: card, text: .labelColor,
                             secondary: .secondaryLabelColor, accent: .controlAccentColor, scheme: config.appearance.nsAppearance)
        case .paper: return solid("#F1ECE0", "#FFFCF5", "#2B2723", "#B4562B")
        case .sticky: return solid("#F7E99B", "#FFF6C4", "#3A3310", "#9A6B00")
        case .graphite: return solid("#202124", "#2D2F33", "#E8E8EA", "#8AB4F8")
        case .midnight: return solid("#0F1426", "#1A2141", "#E3E8FF", "#A594FF")
        case .forest: return solid("#122019", "#1D3228", "#E2F0E7", "#6FD08C")
        case .custom: return solid(config.customBackground, config.customCard, config.customText, config.customAccent)
        }
    }

    static func font(_ config: SideNotesConfig, size: CGFloat? = nil, bold: Bool = false) -> NSFont {
        let size = size ?? CGFloat(config.fontSize)
        let weight: NSFont.Weight = bold ? .semibold : .regular
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        func designed(_ design: NSFontDescriptor.SystemDesign) -> NSFont {
            system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        }
        switch config.font {
        case "system": return system
        case "rounded": return designed(.rounded)
        case "serif": return designed(.serif)
        case "mono": return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        default:
            return NSFontManager.shared.font(withFamily: config.font, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size) ?? system
        }
    }
}

extension NSColor {
    convenience init?(sideHex: String) {
        var text = sideHex.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("#") else { return nil }
        text.removeFirst()
        guard text.count == 6 || text.count == 8, text.allSatisfy(\.isHexDigit), var value = UInt64(text, radix: 16) else { return nil }
        if text.count == 6 { value = value << 8 | 0xFF }
        self.init(srgbRed: CGFloat((value >> 24) & 0xFF) / 255, green: CGFloat((value >> 16) & 0xFF) / 255,
                  blue: CGFloat((value >> 8) & 0xFF) / 255, alpha: CGFloat(value & 0xFF) / 255)
    }

    var sideLuminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 1 }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
    }
}

extension SideColor {
    var color: Color? { hex.flatMap { NSColor(sideHex: $0) }.map(Color.init(nsColor:)) }
    var nsColor: NSColor? { hex.flatMap { NSColor(sideHex: $0) } }

    /// A filled dot for menus.
    var dotImage: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if let color = self.nsColor {
                color.setFill()
                circle.fill()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                circle.stroke()
            }
            return true
        }
        return image
    }
}
