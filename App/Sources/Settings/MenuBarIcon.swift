import AppKit
import SwiftUI

/// The Fluence mark drawn like an SF Symbol: the app icon's bolt breaking through its ring, as a template image.
enum FluenceGlyph {
    static let id = "fluence"

    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let bolt = NSBezierPath()
            bolt.move(to: NSPoint(x: 11.3, y: 0.7))
            for point in [(10.0, 7.3), (13.8, 7.3), (6.7, 17.3), (8.0, 10.7), (4.2, 10.7)] {
                bolt.line(to: NSPoint(x: point.0, y: point.1))
            }
            bolt.close()
            bolt.lineJoinStyle = .round
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: NSRect(x: 1.4, y: 1.4, width: 15.2, height: 15.2))
            ring.lineWidth = 1.3
            ring.stroke()
            // Clear a margin around the bolt so the ring never touches it.
            context.setBlendMode(.clear)
            bolt.lineWidth = 2.8
            bolt.fill()
            bolt.stroke()
            context.setBlendMode(.normal)
            bolt.lineWidth = 0.7
            bolt.fill()
            bolt.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Fluence Launcher"
        return image
    }
}

/// The symbol shown in the menu bar, chosen under Settings → Appearance.
enum MenuBarIcon {
    static let storageKey = "menuBarSymbol"
    static let defaultSymbol = FluenceGlyph.id

    /// (SF Symbol or `FluenceGlyph.id`, name shown to VoiceOver and in tooltips)
    static let choices: [(symbol: String, name: String)] = [
        (FluenceGlyph.id, "Fluence"), ("command", "Command"), ("drop.fill", "Droplet"), ("bolt.fill", "Lightning bolt"), ("sparkle", "Sparkle"),
        ("magnifyingglass", "Magnifier"), ("bolt.circle.fill", "Bolt in circle"), ("flame.fill", "Flame"), ("leaf.fill", "Leaf"),
        ("moon.fill", "Moon"), ("star.fill", "Star"), ("sun.max.fill", "Sun"), ("wand.and.stars", "Wand"),
        ("scope", "Scope"), ("paperplane.fill", "Paper plane"), ("hexagon.fill", "Hexagon"), ("circle.hexagongrid.fill", "Hex grid"),
        ("cloud.fill", "Cloud"), ("heart.fill", "Heart"), ("tornado", "Tornado"), ("atom", "Atom"),
    ]

    static func image(_ symbol: String) -> NSImage? {
        symbol == FluenceGlyph.id
            ? FluenceGlyph.image()
            : NSImage(systemSymbolName: symbol, accessibilityDescription: "Fluence Launcher")
    }

    static func resolved(_ symbol: String) -> String {
        choices.contains { $0.symbol == symbol } ? symbol : defaultSymbol
    }
}

/// A grid of symbols; picking one changes the menu bar immediately.
struct MenuBarIconPicker: View {
    @AppStorage(MenuBarIcon.storageKey) private var symbol = MenuBarIcon.defaultSymbol

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8), count: 11), spacing: 8) {
            ForEach(MenuBarIcon.choices, id: \.symbol) { choice in
                let selected = MenuBarIcon.resolved(symbol) == choice.symbol
                Button { symbol = choice.symbol } label: {
                    Group {
                        if choice.symbol == FluenceGlyph.id {
                            Image(nsImage: FluenceGlyph.image()).renderingMode(.template)
                        } else {
                            Image(systemName: choice.symbol).font(.system(size: 18))
                        }
                    }
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? FluenceTheme.accentColor.opacity(0.18) : Color.clear)
                                .strokeBorder(selected ? FluenceTheme.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(choice.name)
                .accessibilityLabel(choice.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("menubar-symbol-" + choice.symbol)
            }
        }
        .padding(.vertical, 4)
    }
}
