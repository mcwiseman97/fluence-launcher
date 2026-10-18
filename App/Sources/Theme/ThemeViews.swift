import SwiftUI

// Theme-aware building blocks. Views call these instead of `glassEffect` / inline colors, so each token set decides
// what a control, a card, the panel, a selection and a key hint look like. With the `current` tokens every one of
// them falls through to exactly what the views used to draw.

typealias Theme = FluenceTheme

enum ControlKind { case circle, capsule }

/// A pill (capsule or circle) in the glass look, a rounded rectangle in Paper.
struct ControlShape: InsettableShape {
    var kind: ControlKind
    var pill: Bool
    var radius: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: inset, dy: inset)
        if pill {
            if kind == .circle {
                let side = min(rect.width, rect.height)
                return Circle().path(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
            }
            return Capsule(style: .continuous).path(in: rect)
        }
        return RoundedRectangle(cornerRadius: max(0, radius - inset), style: .continuous).path(in: rect)
    }

    func inset(by amount: CGFloat) -> ControlShape {
        var copy = self
        copy.inset += amount
        return copy
    }
}

extension FluenceTheme {
    func controlShape(_ kind: ControlKind) -> ControlShape {
        ControlShape(kind: kind, pill: pill, radius: controlRadius)
    }

    /// `radius` is the value the current look used; other themes scale it to their own card radius.
    func cardRadius(matching radius: CGFloat) -> CGFloat {
        id == .current ? radius : cardRadius * radius / 24
    }

    var titleFont: Font { id == .current ? .body.weight(.medium) : .system(size: titleSize, weight: .medium) }
    var subtitleFont: Font { id == .current ? .callout : .system(size: subtitleSize) }
    var searchFont: Font { id == .current ? .title2 : .system(size: searchFontSize, weight: .regular, design: displayDesign) }
    var hintFont: Font { id == .current ? .caption : .system(size: 11, weight: .medium) }
    func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: displayDesign) }
}

// MARK: - Surfaces

extension View {
    /// A round / pill button or field: glass in the current look, a bordered paper fill in Paper.
    func themedControl(_ kind: ControlKind, interactive: Bool = true) -> some View {
        modifier(ThemedControlModifier(kind: kind, interactive: interactive))
    }

    /// A floating card (menus, confirmations, message bubbles).
    func themedCard(radius: CGFloat = 24) -> some View {
        modifier(ThemedCardModifier(radius: radius))
    }

    /// The launcher panel's floor.
    func panelSurface(_ style: PanelGlass, in shape: RoundedRectangle) -> some View {
        modifier(PanelSurfaceModifier(style: style, shape: shape))
    }

    /// Applies the theme's environment (tint). The color scheme itself is set app-wide by `ThemeAppearance`.
    func themeRoot() -> some View {
        modifier(ThemeRootModifier())
    }

    /// The glass button styles in the current look; a bordered or accent-filled button in Paper.
    func themedButton(prominent: Bool = false) -> some View {
        modifier(ThemedButtonModifier(prominent: prominent))
    }
}

private struct ThemedControlModifier: ViewModifier {
    let kind: ControlKind
    let interactive: Bool

    func body(content: Content) -> some View {
        let theme = Theme.active
        if theme.frosted {
            let shape = theme.controlShape(kind)
            content
                .background(shape.fill(Color.white.opacity(0.10)))
                .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75).allowsHitTesting(false) }
        } else if !theme.opaque {
            if kind == .circle {
                content.glassEffect(interactive ? .regular.interactive() : .regular, in: Circle())
            } else {
                content.glassEffect(interactive ? .regular.interactive() : .regular, in: Capsule())
            }
        } else {
            let shape = theme.controlShape(kind)
            content.background(shape.fill(theme.surface))
                .overlay { shape.strokeBorder(theme.border, lineWidth: theme.borderWidth).allowsHitTesting(false) }
        }
    }
}

private struct ThemedCardModifier: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let theme = Theme.active
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius(matching: radius), style: .continuous)
        if theme.frosted {
            content.background { FrostedSurface(cornerRadius: theme.cardRadius(matching: radius)) }
                .shadow(color: .black.opacity(theme.shadowOpacity * 0.7), radius: 16, y: 6)
        } else if !theme.opaque {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(shape.fill(theme.surface))
                .overlay { shape.strokeBorder(theme.border, lineWidth: max(theme.borderWidth, 1)).allowsHitTesting(false) }
                .shadow(color: .black.opacity(theme.shadowOpacity * 0.6), radius: 14, y: 6)
        }
    }
}

private struct PanelSurfaceModifier: ViewModifier {
    let style: PanelGlass
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        let theme = Theme.active
        if theme.frosted {
            // The same frosted material, rim and shadow as the widgets that open from the Dock.
            content
                .background { FrostedSurface(cornerRadius: theme.panelRadius) }
                .shadow(color: .black.opacity(theme.shadowOpacity), radius: theme.shadowRadius, y: theme.shadowY)
        } else if !theme.opaque {
            content.glassSurface(style, in: shape)
        } else {
            content
                .background { shape.fill(theme.canvas) }
                .overlay { shape.strokeBorder(theme.border, lineWidth: theme.borderWidth).allowsHitTesting(false) }
                .shadow(color: .black.opacity(theme.shadowOpacity), radius: theme.shadowRadius, y: theme.shadowY)
        }
    }
}

private struct ThemeRootModifier: ViewModifier {
    func body(content: Content) -> some View {
        let theme = Theme.active
        if theme.id == .current {
            content
        } else {
            // `accentColor` as well as `tint`: the sidebar's selection and `Color.accentColor` ignore `tint` alone.
            content.tint(theme.accent).accentColor(theme.accent)
        }
    }
}

private struct ThemedButtonModifier: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        if Theme.active.id == .current {
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else {
            content.buttonStyle(ThemedButtonStyle(prominent: prominent))
        }
    }
}

struct ThemedButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let theme = Theme.active
        let shape = theme.controlShape(.capsule)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(theme.ink))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background {
                if prominent { shape.fill(.tint) } else { shape.fill(theme.frosted ? Color.white.opacity(0.12) : theme.surface) }
            }
            .overlay { if !prominent { shape.strokeBorder(theme.border, lineWidth: 1) } }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(theme.pressAnimation, value: configuration.isPressed)
    }
}

// MARK: - Selection

/// The fill behind the highlighted row. Current: tinted glass-like fill with a faint lit edge, a plain shape (not a
/// glass effect) so moving it on each keystroke never re-samples the background. Paper: a raised sheet with a hairline.
struct SelectionHighlight: View {
    var cornerRadius: CGFloat = 16
    var theme: Theme = .active

    var body: some View {
        if theme.id == .current {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            shape
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.30), Color.accentColor.opacity(0.18)], startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        } else if theme.frosted {
            // A lifted, lit sheet of the same glass.
            let shape = RoundedRectangle(cornerRadius: min(cornerRadius, theme.rowRadius), style: .continuous)
            shape
                .fill(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.10)], startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
        } else {
            let shape = RoundedRectangle(cornerRadius: min(cornerRadius, theme.rowRadius), style: .continuous)
            shape.fill(theme.raised).overlay(shape.strokeBorder(theme.border, lineWidth: 0.75))
        }
    }
}

// MARK: - Key hints

/// A key or symbol drawn as a keycap in Paper; untouched in the current look.
struct HintChip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let theme = Theme.active
        if theme.id == .current {
            content
        } else {
            content
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(RoundedRectangle(cornerRadius: theme.chipRadius, style: .continuous).fill(theme.raised))
                .overlay(RoundedRectangle(cornerRadius: theme.chipRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 0.75))
                .foregroundStyle(theme.inkSecondary)
        }
    }
}

/// "⌘ D Favorite" style hint: the symbol and key, then the title.
struct ShortcutLabelStyle: LabelStyle {
    let key: String

    func makeBody(configuration: Configuration) -> some View {
        if Theme.active.id == .current {
            HStack(spacing: 4) {
                configuration.icon
                Text(key)
                configuration.title
            }
        } else {
            HStack(spacing: 6) {
                HintChip { HStack(spacing: 2) { configuration.icon; Text(key) } }
                configuration.title
            }
        }
    }
}

/// The plain hint ("↩ Open"): a keycap around the icon in Paper.
struct ThemedHintLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            HintChip { configuration.icon }
            configuration.title
        }
    }
}

/// The small label above a list: "Suggestions · 8".
struct ThemeListLabel: View {
    let text: String
    var count: Int?

    var body: some View {
        let theme = Theme.active
        HStack(spacing: 8) {
            Text(theme.id == .paper ? text : text.uppercased())
            if let count { Text("\(count)").foregroundStyle(theme.inkTertiary) }
            if theme.id == .paper { Rectangle().fill(theme.hairline).frame(height: 1) }
        }
        .font(theme.id == .paper ? .system(size: 12, weight: .regular, design: .serif).italic() : .system(size: 10.5, weight: .semibold))
        .tracking(theme.id == .paper ? 0.2 : 0.9)
        .foregroundStyle(theme.inkSecondary)
        .padding(.horizontal, theme.rowPadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}
