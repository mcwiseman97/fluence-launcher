import SwiftUI

/// The fill behind the highlighted row. Rounded to match the panel's inner
/// corners (the panel is 30 pt with 14 pt of padding, so 16 pt inside), tinted
/// and translucent rather than a solid block, with a faint lit edge like glass.
/// It is a plain shape, not a glass effect, so moving it on each keystroke
/// never re-samples the background.
struct SelectionHighlight: View {
    var cornerRadius: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.30), Color.accentColor.opacity(0.18)],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
    }
}
