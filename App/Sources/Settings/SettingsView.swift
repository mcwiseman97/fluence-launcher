import SwiftUI

/// The settings window: a sidebar of sections and the chosen section's
/// content beside it.
struct SettingsView: View {
    static let windowID = "settings"

    @State private var selection: SettingsPane.ID? = SettingsRegistry.panes.first?.id

    private var pane: SettingsPane? {
        SettingsRegistry.panes.first { $0.id == selection }
    }

    /// Panes in sidebar order, split into sections by their `group`.
    private var sections: [(title: String?, panes: [SettingsPane])] {
        var result: [(title: String?, panes: [SettingsPane])] = []
        for pane in SettingsRegistry.panes {
            if let index = result.firstIndex(where: { $0.title == pane.group }), result.last?.title == pane.group {
                result[index].panes.append(pane)
            } else {
                result.append((pane.group, [pane]))
            }
        }
        return result
    }

    private func row(for pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            Image(systemName: pane.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(.vertical, 2)
        .tag(pane.id)
        .accessibilityLabel(pane.title)
        .accessibilityIdentifier("settings-nav-" + pane.id)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                // Offsets, not titles, identify sections: two of them have no title.
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    Section(section.title ?? "") {
                        ForEach(section.panes) { pane in
                            row(for: pane)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 250)
            .accessibilityLabel("Settings sections")
        } detail: {
            if let pane {
                pane.content()
                    .navigationTitle(pane.title)
                    .id(pane.id)
            }
        }
        .frame(minWidth: 740, minHeight: 500)
    }
}
