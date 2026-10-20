import SwiftUI

/// The settings window: a sidebar of sections and the chosen section's
/// content beside it.
struct SettingsView: View {
    static let windowID = "settings"

    @State private var selection: SettingsPane.ID? = SettingsRegistry.panes.first?.id
    @State private var query = ""
    /// Changing the theme or its color scheme rebuilds the window's content so every view reads the new tokens.
    @AppStorage(FluenceTheme.storageKey) private var themeChoice = ThemeID.current.rawValue
    @AppStorage(ThemeAppearance.key) private var schemeChoice = ThemeAppearance.Choice.light.rawValue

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
                || Self.summary(of: $0.group).localizedCaseInsensitiveContains(needle)
                || $0.keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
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

    /// A page opens with nothing focused. Left alone, the first text field on it (an alias, a name) takes the
    /// cursor and shows a focus ring, as if it were waiting to be typed in.
    private func releaseFocus() {
        for delay in [0.0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains(Self.windowID) == true }) ?? NSApp.keyWindow,
                      window.firstResponder is NSTextView else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    private func applyRequest() {
        guard let id = navigator.request, SettingsRegistry.panes.contains(where: { $0.id == id }) else { return }
        selection = id
        navigator.request = nil
    }

    private func row(for pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        } icon: {
            SettingsGlyph(pane: pane, size: 24)
        }
        .padding(.vertical, 1)
        .tag(pane.id)
        .accessibilityLabel(pane.title)
        .accessibilityIdentifier("settings-nav-" + pane.id)
    }

    private var sidebarHeader: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text("Fluence")
                    .font(.system(size: 14, weight: .bold, design: Theme.active.id == .paper ? Theme.active.displayDesign : .rounded))
                Text("Settings").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
    }

    private let navigator = SettingsNavigator.shared

    /// The system sidebar list in the glass look. The themed looks draw their own, because the system list paints its
    /// selection in the system accent color and nothing in SwiftUI changes that.
    @ViewBuilder private var sidebar: some View {
        if Theme.active.id == .current {
            List(selection: $selection) {
                sidebarHeader
                // Offsets, not titles, identify sections: two of them have no title.
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    Section {
                        ForEach(section.panes) { pane in
                            row(for: pane)
                        }
                    } header: {
                        Text(section.title ?? "").help(Self.summary(of: section.title))
                    }
                }
            }
            .listStyle(.sidebar)
        } else {
            themedSidebar
        }
    }

    private var themedSidebar: some View {
        let theme = Theme.active
        let visible = sections.flatMap(\.panes)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                sidebarHeader.padding(.horizontal, 10).padding(.top, 4)
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    if let title = section.title {
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.inkSecondary)
                            .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 2)
                            .help(Self.summary(of: title))
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.panes) { pane in
                        let selected = pane.id == selection
                        Button { selection = pane.id } label: {
                            Label { Text(pane.title).font(.system(size: 13, weight: .medium)).lineLimit(1) }
                                icon: { SettingsGlyph(pane: pane, size: 24) }
                                .foregroundStyle(selected ? theme.ink : theme.ink.opacity(0.9))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background {
                                    if selected { SelectionHighlight(cornerRadius: 10) }
                                }
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(pane.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("settings-nav-" + pane.id)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1, in: visible) }
        .onKeyPress(.upArrow) { move(-1, in: visible) }
    }

    /// What a sidebar section is for, shown as its tooltip.
    private static func summary(of title: String?) -> String {
        SettingsRegistry.groups.first { $0.title == title }?.summary ?? ""
    }

    private func move(_ offset: Int, in visible: [SettingsPane]) -> KeyPress.Result {
        guard let index = visible.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = visible[min(max(index + offset, 0), visible.count - 1)].id
        return .handled
    }

    var body: some View {
        NavigationSplitView {
            sidebar
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search settings")
            .navigationSplitViewColumnWidth(min: 215, ideal: 240, max: 280)
            .accessibilityLabel("Settings sections")
        } detail: {
            if let pane {
                // Each page is a `.settingsPage` form: it reaches the window's edges, under the toolbar, and keeps
                // its header and sections in one centered column.
                pane.content()
                    .environment(\.settingsPane, pane)
                    .navigationTitle(pane.title)
                    .id(pane.id)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .themeRoot()
        .id(themeChoice + schemeChoice)
        .onAppear { applyRequest(); releaseFocus() }
        .onChange(of: navigator.request) { _, _ in applyRequest() }
        .onChange(of: selection) { _, _ in releaseFocus() }
    }
}

// MARK: - Page layout

extension EnvironmentValues {
    /// The page being shown, so its form can draw the page's header.
    @Entry var settingsPane: SettingsPane?
}

extension FormStyle where Self == SettingsPageFormStyle {
    /// The layout every Settings page uses: the page header, then grouped sections, in a readable centered column.
    static var settingsPage: SettingsPageFormStyle { SettingsPageFormStyle() }
}

struct SettingsPageFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsPageForm(content: configuration.content)
    }
}

private struct SettingsPageForm<Content: View>: View {
    @Environment(\.settingsPane) private var pane
    let content: Content

    /// The widest the sections grow; past it the extra width becomes margin on both sides.
    private static var columnWidth: CGFloat { 720 }

    var body: some View {
        GeometryReader { proxy in
            Form {
                if let pane, pane.showsHeader {
                    // A bare row, not a section header: an empty section restyles the header of the one after it.
                    Section {
                        PaneHeader(pane: pane)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets())
                    }
                }
                content
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background { PaneBackdrop(tint: pane?.tint ?? .accentColor) }
            // The form spans the whole detail column, so it scrolls under the toolbar's glass and its scroll bar sits
            // at the window edge; only its content is held to the column.
            .contentMargins(.horizontal, max(0, (proxy.size.width - Self.columnWidth) / 2), for: .scrollContent)
        }
    }
}

/// The title block every page opens with: its icon tile, name and what it is for. It scrolls with the page.
private struct PaneHeader: View {
    let pane: SettingsPane

    var body: some View {
        let theme = Theme.active
        HStack(spacing: 16) {
            if theme.id != .paper {
                Image(systemName: pane.symbol)
                    .font(.system(size: 26, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: pane.tint.opacity(0.45), radius: 14, y: 6)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: pane.symbol)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(theme.accent)
                    .frame(width: 44, height: 44)
                    .background(RoundedRectangle(cornerRadius: theme.cardRadius * 0.5, style: .continuous).fill(theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: theme.cardRadius * 0.5, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.title)
                    .font(theme.id != .paper ? .system(size: 30, weight: .bold, design: .rounded) : theme.display(34, weight: .regular))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle = pane.subtitle {
                    // Tool summaries are written as fragments; every page header reads as a sentence.
                    Text(subtitle.last.map(\.isPunctuation) == true ? subtitle : subtitle + ".")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-header-" + pane.id)
    }
}

/// A pane's glyph in the sidebar: a colored tile in the current look; a bare glyph, a bracketed one or a soft tile elsewhere.
struct SettingsGlyph: View {
    let pane: SettingsPane
    let size: CGFloat

    var body: some View {
        let theme = Theme.active
        let radius = size * 7 / 24
        if theme.id != .paper {
            Image(systemName: pane.symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
        } else {
            Image(systemName: pane.symbol)
                .font(.system(size: size * 0.55, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(theme.inkSecondary)
                .frame(width: size, height: size)
        }
    }
}

/// The page backdrop: the window color with the page's tint glowing from two corners, as in Flow Dock.
private struct PaneBackdrop: View {
    let tint: Color

    var body: some View {
        let theme = Theme.active
        ZStack(alignment: .topLeading) {
            if theme.id != .paper {
                Color(nsColor: .windowBackgroundColor)
                RadialGradient(colors: [tint.opacity(0.20), .clear], center: .topLeading, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [tint.opacity(0.08), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 600)
            } else {
                theme.canvas
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
