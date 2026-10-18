import SwiftUI

/// The launcher's search field. Every screen with a search box (root, tools, extensions) uses it.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        let theme = Theme.active
        if theme.id == .current {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
            }
            .font(theme.searchFont)
            .padding(.horizontal, 18)
            .frame(height: theme.searchHeight)
            .themedControl(.capsule)
        } else if theme.id == .dockGlass {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.inkSecondary)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.ink)
            }
            .font(theme.searchFont)
            .padding(.horizontal, 18)
            .frame(height: theme.searchHeight)
            .themedControl(.capsule)
        } else {
            // Paper: no box, serif text on a single ink rule.
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(theme.inkTertiary)
                    TextField(prompt, text: $text)
                        .textFieldStyle(.plain)
                        .foregroundStyle(theme.ink)
                }
                .font(theme.searchFont)
                .padding(.horizontal, 6)
                .frame(height: theme.searchHeight - 2)
                Rectangle().fill(theme.ink.opacity(0.55)).frame(height: 1)
            }
            .padding(.horizontal, 6)
        }
    }
}

/// The message shown where a list has nothing to show.
struct ThemedEmptyState: View {
    let symbol: String
    let message: String

    var body: some View {
        let theme = Theme.active
        if theme.id == .current {
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        } else if theme.id == .dockGlass {
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(theme.inkTertiary)
                Text(message).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.inkSecondary)
            }
            .multilineTextAlignment(.center).padding(.horizontal, 24)
        } else {
            VStack(spacing: 8) {
                Text("Nothing here yet").font(.system(size: 22, weight: .regular, design: .serif)).italic().foregroundStyle(theme.ink)
                Text(message).font(.system(size: 13)).foregroundStyle(theme.inkSecondary)
            }
            .multilineTextAlignment(.center).padding(.horizontal, 24)
        }
    }
}

struct LauncherRow: View {
    let icon: RowIcon
    let title: String
    let subtitle: String?
    let isSelected: Bool
    var isFavorite = false
    /// A short label that makes the row stand out as something to act on ("Overdue", "in 3 h").
    var attention: String?

    var body: some View {
        let theme = Theme.active
        let secondary: Color = theme.inkSecondary
        HStack(spacing: 12) {
            Group {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name)
                        .font(theme.id == .current ? .title3 : .system(size: theme.iconSize * 0.62, weight: .regular))
                        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.foreground) : AnyShapeStyle(theme.ink))
                case .image(let image):
                    Image(nsImage: image).resizable().interpolation(.high)
                }
            }
            .frame(width: theme.iconSize, height: theme.iconSize)
            VStack(alignment: .leading, spacing: theme.id == .current ? 1 : 0) {
                Text(title)
                    .font(theme.titleFont)
                    .lineLimit(theme.id == .current ? nil : 1)
                if let subtitle {
                    Text(subtitle)
                        .font(theme.subtitleFont)
                        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.secondary) : AnyShapeStyle(secondary))
                        .lineLimit(theme.id == .current ? nil : 1)
                }
            }
            Spacer(minLength: 0)
            if let attention {
                Text(attention)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.orange, in: theme.pill ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: 3)))
                    .foregroundStyle(Color.black.opacity(0.82))
                    .accessibilityHidden(true)
            }
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.callout)
                    .foregroundStyle(Color.yellow)
            }
            if isSelected {
                if theme.id == .current {
                    Image(systemName: "return")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    HintChip { Image(systemName: "return").font(.system(size: 10, weight: .semibold)) }
                }
            }
        }
        // Hierarchical styles render vibrantly over glass, keeping text
        // legible on any wallpaper.
        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
        .padding(.horizontal, theme.rowPadH)
        .padding(.vertical, theme.rowPadV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        // A plain shape rather than a per-row glass effect: moving the
        // selection must not re-sample or morph glass on every keystroke.
        .background {
            if isSelected { SelectionHighlight(cornerRadius: theme.rowRadius) }
        }
        // Something due soon: an orange edge and a faint orange wash, so it reads as a card apart from the apps.
        .overlay {
            if attention != nil {
                RoundedRectangle(cornerRadius: theme.rowRadius, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.85), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .background {
            if attention != nil {
                RoundedRectangle(cornerRadius: theme.rowRadius, style: .continuous).fill(Color.orange.opacity(0.14))
            }
        }
        .modifier(SelectionMotion(animation: theme.selectionAnimation, isSelected: isSelected))
    }
}

/// Animates the selection change when the theme has a motion for it; leaves the transaction alone otherwise.
private struct SelectionMotion: ViewModifier {
    let animation: Animation?
    let isSelected: Bool

    func body(content: Content) -> some View {
        if let animation { content.animation(animation, value: isSelected) } else { content }
    }
}
