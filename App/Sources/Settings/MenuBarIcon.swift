import SwiftUI

/// The symbol shown in the menu bar, chosen under Settings → Appearance.
enum MenuBarIcon {
    static let storageKey = "menuBarSymbol"
    static let defaultSymbol = "command"

    /// (SF Symbol, name shown to VoiceOver and in tooltips)
    static let choices: [(symbol: String, name: String)] = [
        ("command", "Command"), ("drop.fill", "Droplet"), ("bolt.fill", "Lightning bolt"), ("sparkle", "Sparkle"),
        ("magnifyingglass", "Magnifier"), ("bolt.circle.fill", "Bolt in circle"), ("flame.fill", "Flame"), ("leaf.fill", "Leaf"),
        ("moon.fill", "Moon"), ("star.fill", "Star"), ("sun.max.fill", "Sun"), ("wand.and.stars", "Wand"),
        ("scope", "Scope"), ("paperplane.fill", "Paper plane"), ("hexagon.fill", "Hexagon"), ("circle.hexagongrid.fill", "Hex grid"),
        ("cloud.fill", "Cloud"), ("heart.fill", "Heart"), ("tornado", "Tornado"), ("atom", "Atom"),
    ]

    static func resolved(_ symbol: String) -> String {
        choices.contains { $0.symbol == symbol } ? symbol : defaultSymbol
    }
}

/// A grid of symbols; picking one changes the menu bar immediately.
struct MenuBarIconPicker: View {
    @AppStorage(MenuBarIcon.storageKey) private var symbol = MenuBarIcon.defaultSymbol

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8), count: 10), spacing: 8) {
            ForEach(MenuBarIcon.choices, id: \.symbol) { choice in
                let selected = MenuBarIcon.resolved(symbol) == choice.symbol
                Button { symbol = choice.symbol } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 18))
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
