import SwiftUI

/// The settings window: a sidebar of sections and the chosen section's
/// content beside it.
struct SettingsView: View {
    static let windowID = "settings"

    @State private var selection: SettingsPane.ID? = SettingsRegistry.panes.first?.id
    @State private var query = ""

    private var pane: SettingsPane? {
        SettingsRegistry.panes.first { $0.id == selection }
    }

    /// Panes in sidebar order, split into sections by their `group`.
    private var sections: [(title: String?, panes: [SettingsPane])] {
        var result: [(title: String?, panes: [SettingsPane])] = []
        let needle = query.trimmingCharacters(in: .whitespaces)
        let panes = needle.isEmpty ? SettingsRegistry.panes : SettingsRegistry.panes.filter {
            $0.title.localizedCaseInsensitiveContains(needle)
                || ($0.subtitle ?? "").localizedCaseInsensitiveContains(needle)
                || ($0.group ?? "").localizedCaseInsensitiveContains(needle)
        }
        for pane in panes {
            if let index = result.firstIndex(where: { $0.title == pane.group }), result.last?.title == pane.group {
                result[index].panes.append(pane)
            } else {
                result.append((pane.group, [pane]))
            }
        }
        return result
    }

    private func applyRequest() {
        guard let id = navigator.request, SettingsRegistry.panes.contains(where: { $0.id == id }) else { return }
        selection = id
        navigator.request = nil
    }

    private func row(for pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            Image(systemName: pane.symbol)
                .font(.system(size: 14, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
        }
        .padding(.vertical, 2)
        .tag(pane.id)
        .accessibilityLabel(pane.title)
        .accessibilityIdentifier("settings-nav-" + pane.id)
    }

    private let navigator = SettingsNavigator.shared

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
            .searchable(text: $query, placement: .sidebar, prompt: "Search settings")
            .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
            .accessibilityLabel("Settings sections")
        } detail: {
            if let pane {
                VStack(spacing: 0) {
                    if pane.showsHeader { PaneHeader(pane: pane) }
                    pane.content()
                }
                // A readable column, centered, so the header lines up with the form below it.
                .frame(maxWidth: pane.showsHeader ? 760 : .infinity)
                .frame(maxWidth: .infinity)
                .navigationTitle(pane.title)
                .id(pane.id)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .onAppear { applyRequest() }
        .onChange(of: navigator.request) { _, _ in applyRequest() }
    }
}

/// The title block every page opens with: its icon tile, name and what it is for.
private struct PaneHeader: View {
    let pane: SettingsPane

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: pane.symbol)
                .font(.system(size: 19, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = pane.subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-header-" + pane.id)
    }
}
