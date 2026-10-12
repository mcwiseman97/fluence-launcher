import FluenceTools
import SwiftUI

/// One row of a tool's list.
struct ToolItem: Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    var icon: RowIcon
    var isFavorite = false
    /// When set, the row shows these colors as clickable swatches (a palette).
    var swatches: [String]?
    var perform: @MainActor () -> Void
}

/// The shared shape of the simpler tool screens: a back button, a search field,
/// and a scrolling list with the same highlight, keys and scrolling as the main list.
struct ItemListScreen: View {
    let prompt: String
    var empty = "Nothing to show"
    /// Hints at the bottom, after the standard "↩ Run".
    var footer: [AnyView] = []
    var leading: String?
    /// Re-evaluates `items` on this interval (for live values such as countdowns).
    var refresh: Duration?
    /// Told which row is highlighted, for actions that act on it from outside the list.
    var onSelect: ((String?) -> Void)?
    let items: @MainActor (_ query: String) -> [ToolItem]

    @Environment(LauncherNavigation.self) private var navigation
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection: String?
    @State private var tick = 0
    /// The swatch just copied, shown with a check mark for a moment.
    @State private var copiedHex: String?
    /// True once the arrow keys moved the highlight for this query; until then it follows the first row.
    @State private var moved = false

    var body: some View {
        let _ = tick
        let list = items(query)

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                BackButton()
                SearchField(prompt: prompt, text: $query)
                    .focused($focused)
                    .onSubmit { runSelected() }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(list) { item in
                            if let swatches = item.swatches {
                                PaletteRow(title: item.title, detail: item.subtitle ?? "", hexes: swatches, isSelected: item.id == selection, copied: copiedHex, copy: copySwatch)
                                    .id(item.id)
                            } else {
                            Button { selection = item.id; item.perform() } label: {
                                LauncherRow(icon: item.icon, title: item.title, subtitle: item.subtitle,
                                            isSelected: item.id == selection, isFavorite: item.isFavorite)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title)
                            .accessibilityValue(item.subtitle ?? "")
                            .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                            .accessibilityIdentifier("item:" + item.id)
                            .id(item.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                .onChange(of: query) { if let first = items(query).first?.id { proxy.scrollTo(first, anchor: .top) } }
                .frame(maxWidth: .infinity)
                .overlay {
                    if list.isEmpty {
                        Text(empty).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                    }
                }
            }
            .transaction { $0.animation = nil }

            HStack(spacing: 16) {
                if let copiedHex { Label("Copied \(copiedHex)", systemImage: "checkmark.circle.fill").accessibilityIdentifier("swatch-copied") }
                else if let leading { Text(leading) }
                Spacer()
                Label("Run", systemImage: "return")
                ForEach(Array(footer.enumerated()), id: \.offset) { $1 }
            }
            .hintBar()
        }
        .toolbar(.hidden)
        .onAppear { focused = true }
        .onChange(of: navigation.focusRequest) { focused = true }
        .onChange(of: navigation.hasOverlay) { _, open in focused = !open ? true : focused }
        .onChange(of: query) { moved = false }
        .onChange(of: list.map(\.id), initial: true) { _, ids in
            if !moved || !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .onChange(of: selection, initial: true) { _, id in onSelect?(id) }
        .task(id: refresh.map { "\($0)" }) {
            guard let refresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: refresh)
                tick += 1
            }
        }
    }

    private func copySwatch(_ hex: String) {
        copyToPasteboard(hex)
        copiedHex = hex
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copiedHex == hex { copiedHex = nil }
        }
    }

    private func runSelected() {
        let list = items(query)
        (list.first { $0.id == selection } ?? list.first)?.perform()
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        let ids = items(query).map(\.id)
        guard let index = ids.firstIndex(where: { $0 == selection }) else { return .ignored }
        moved = true
        selection = ids[min(max(index + offset, 0), ids.count - 1)]
        return .handled
    }
}

/// Copies text and closes the launcher: what most tools do on Return.
@MainActor
func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}


/// A color palette: a name and a row of swatches, each of which copies its hex code when clicked.
struct PaletteRow: View {
    let title: String
    let detail: String
    let hexes: [String]
    let isSelected: Bool
    /// The swatch that was just copied, marked with a check.
    var copied: String?
    let copy: (String) -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).accessibilityIdentifier("palette:" + title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 190, alignment: .leading)
            HStack(spacing: 8) {
                ForEach(hexes, id: \.self) { hex in
                    Button { copy(hex) } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(hex: hex))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                                .frame(width: 46, height: 30)
                                .overlay {
                                    if copied == hex {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.black.opacity(0.35))
                                            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                        }
                                    }
                                }
                            Text(hex).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hex)
                    .accessibilityHint("Copies this color")
                    .accessibilityIdentifier("swatch:" + hex)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if isSelected { SelectionHighlight() } }
    }
}

extension Color {
    /// "#RRGGBB" to a color; anything unreadable becomes gray.
    init(hex: String) {
        let c = ColorFormats.parseHex(hex) ?? (0.5, 0.5, 0.5)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b)
    }
}
