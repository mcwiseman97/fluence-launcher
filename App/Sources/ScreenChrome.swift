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
            .modifier(HintStyle())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 48)
            .padding(.trailing, 14)
            .frame(height: 34)
            .opacity(visible ? 1 : 0)
            .accessibilityHidden(!visible)
    }
}

/// Hint text per theme: the system caption in the current look; key chips, themed type and case elsewhere.
private struct HintStyle: ViewModifier {
    func body(content: Content) -> some View {
        let theme = Theme.active
        if theme.id == .current {
            content.font(.caption).foregroundStyle(.secondary)
        } else {
            content.font(theme.hintFont).foregroundStyle(theme.inkSecondary).labelStyle(ThemedHintLabelStyle())
        }
    }
}

/// A small yes/no card over the launcher, in the style of the uninstall confirmation.
struct ConfirmCard: View {
    let question: PendingConfirmation
    let confirm: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.title).font(.headline)
            Text(question.message).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .themedButton(prominent: question.cancelsOnReturn)
                    .modifier(DefaultActionIf(question.cancelsOnReturn))
                    .accessibilityIdentifier("confirm-cancel")
                Button(question.confirmTitle, action: confirm)
                    .themedButton(prominent: true)
                    .tint(.red)
                    .modifier(DefaultActionIf(!question.cancelsOnReturn))
                    .accessibilityIdentifier("confirm-ok")
            }
        }
        .padding(16)
        .frame(width: 360)
        .themedCard(radius: 24)
        .transaction { $0.animation = nil }
        // The screen underneath is disabled while this shows, so take focus ourselves: Return confirms, Escape cancels.
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.return) { question.cancelsOnReturn ? cancel() : confirm(); return .handled }
        .onKeyPress(.escape) { cancel(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question.title)
    }
}

/// Makes a button the Return-key default only when `isDefault`.
private struct DefaultActionIf: ViewModifier {
    let isDefault: Bool
    init(_ isDefault: Bool) { self.isDefault = isDefault }

    func body(content: Content) -> some View {
        if isDefault { content.keyboardShortcut(.defaultAction) } else { content }
    }
}
