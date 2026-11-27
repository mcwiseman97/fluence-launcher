import SwiftUI

/// One starred item as the ribbon draws it.
struct FavoriteGlyph: Identifiable {
    let id: String
    let title: String
    let icon: RowIcon
}

/// What the keyboard can land on in the ribbon: a favorite (by position) or the "+N" overflow chip.
enum RibbonEntry: Hashable {
    case glyph(Int)
    case more
}

/// The favorites ribbon: tiny icon glyphs on the right of the list header. They take no rows; the first seven sit
/// in the header line, the rest hide behind "+N" and open in a small card. Hovering (or keyboard-selecting) a
/// glyph shows its name in an instant, glass label above it.
struct FavoritesRibbon: View {
    static let visibleCount = 7
    private static let cell: CGFloat = 20

    let items: [FavoriteGlyph]
    let focus: RibbonEntry?
    let expanded: Bool
    let open: (Int) -> Void
    let toggleMore: () -> Void

    @State private var hovered: RibbonEntry?

    /// The order the keyboard walks: the visible glyphs, "+N", then (when expanded) the hidden glyphs.
    static func entries(count: Int, expanded: Bool) -> [RibbonEntry] {
        let head = (0..<min(count, visibleCount)).map(RibbonEntry.glyph)
        guard count > visibleCount else { return head }
        return head + [.more] + (expanded ? (visibleCount..<count).map(RibbonEntry.glyph) : [])
    }

    var body: some View {
        let hidden = max(0, items.count - Self.visibleCount)
        HStack(spacing: 3) {
            Image(systemName: "star.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.yellow)
                .padding(.trailing, 2)
                .accessibilityHidden(true)
            ForEach(0..<min(items.count, Self.visibleCount), id: \.self) { glyph($0, labelAnchor: $0 < 3 ? .leading : .trailing) }
            if hidden > 0 { moreChip(hidden) }
        }
        .overlay(alignment: .topTrailing) {
            if expanded, hidden > 0 { overflowCard.offset(y: Self.cell + 8) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favorites")
    }

    private func glyph(_ index: Int, labelAnchor: Alignment) -> some View {
        let item = items[index]
        let entry = RibbonEntry.glyph(index)
        let showName = hovered == entry || focus == entry
        return Button { open(index) } label: {
            glyphIcon(item.icon)
                .frame(width: Self.cell, height: Self.cell)
                .background(cellBackground(for: entry))
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = entry } else if hovered == entry { hovered = nil }
        }
        .overlay(alignment: labelAnchor == .leading ? .topLeading : .topTrailing) {
            if showName { NameLabel(text: item.title, key: index < 9 ? "⌘\(index + 1)" : nil).offset(y: -(Self.cell + 6)) }
        }
        .zIndex(showName ? 1 : 0)
        .accessibilityLabel(item.title)
        .accessibilityHint(index < 9 ? "Favorite \(index + 1), ⌘\(index + 1)" : "Favorite")
        .accessibilityAddTraits(focus == entry ? .isSelected : [])
        .accessibilityIdentifier("ribbon:" + item.id)
    }

    @ViewBuilder private func glyphIcon(_ icon: RowIcon) -> some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
        case .image(let image):
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 16, height: 16)
        }
    }

    private func cellBackground(for entry: RibbonEntry) -> some View {
        let selected = focus == entry
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? Color.orange.opacity(0.18) : (hovered == entry ? Color.primary.opacity(0.09) : .clear))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.orange, lineWidth: 1.5) }
            }
    }

    private func moreChip(_ hidden: Int) -> some View {
        let selected = focus == .more
        return Button(action: toggleMore) {
            Text("+\(hidden)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .frame(minWidth: Self.cell, minHeight: Self.cell)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected || expanded ? Color.orange.opacity(0.18) : (hovered == .more ? Color.primary.opacity(0.09) : .clear))
                )
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.orange, lineWidth: 1.5) }
                }
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = .more } else if hovered == .more { hovered = nil }
        }
        .accessibilityLabel("\(hidden) more favorites")
        .accessibilityValue(expanded ? "Shown" : "Hidden")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("ribbon-more")
    }

    /// The favorites past the first seven, in a small card under the header. Only built while it is open.
    private var overflowCard: some View {
        let rest = Array(Self.visibleCount..<items.count)
        let columns = Array(repeating: GridItem(.fixed(Self.cell), spacing: 4), count: min(rest.count, 8))
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(rest, id: \.self) { glyph($0, labelAnchor: .trailing) }
        }
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .zIndex(2)
    }
}

/// The instant name label: no system tooltip delay, glass like the rest of the launcher.
private struct NameLabel: View {
    let text: String
    let key: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            if let key { Text(key).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
        .fixedSize()
        .glassEffect(.regular, in: Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.identity)
    }
}
