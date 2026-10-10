import SwiftUI

extension View {
    /// A one-line footer of shortcut hints, shared by the screens. Hidden (but
    /// still taking up its space) when hints are turned off in Settings, unless
    /// `hideable` is false, as it is for a message such as "Moved to the Trash".
    func hintBar(hideable: Bool = true) -> some View {
        modifier(HintBar(hideable: hideable))
    }
}

private struct HintBar: ViewModifier {
    let hideable: Bool
    @AppStorage("showHints") private var showHints = true

    func body(content: Content) -> some View {
        let visible = showHints || !hideable
        // Leaves the bottom-left corner free for the gear button.
        content
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .padding(.trailing, 14)
            .frame(height: 34)
            .opacity(visible ? 1 : 0)
            .accessibilityHidden(!visible)
    }
}

/// A small yes/no card over the launcher, in the style of the uninstall confirmation.
struct ConfirmCard: View {
    let question: PendingConfirmation
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.title).font(.headline)
            Text(question.message).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("confirm-cancel")
                Button(question.confirmTitle, action: confirm)
                    .buttonStyle(.glassProminent)
                    .tint(.red)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("confirm-ok")
            }
        }
        .padding(16)
        .frame(width: 360)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question.title)
    }
}
