import AppKit
import SwiftUI

/// The small bar that appears next to selected text.
struct TextActionBarView: View {
    let model: TextActionsModel
    let hover: (Bool) -> Void
    let choose: (TextActionRow, Bool) -> Void
    let more: () -> Void

    private var replaces: Bool { model.canReplace }

    var body: some View {
        HStack(spacing: 6) {
            if let typos = model.rows.first(where: { $0.kind == .typos }) {
                Button { choose(typos, replaces) } label: {
                    Label("Fix \(model.typoFix?.fixes.count ?? 0) \((model.typoFix?.fixes.count ?? 0) == 1 ? "typo" : "typos")", systemImage: "wand.and.stars")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(typos.detail ?? "Fix spelling")
                .accessibilityIdentifier("textbar-typos")
            }

            ForEach(model.rows.filter { $0.kind == .answer }.prefix(2)) { row in
                Button { choose(row, replaces) } label: {
                    Text(row.title)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(row.detail ?? row.title)
                .accessibilityIdentifier("textbar-" + row.id)
            }

            icon("textformat", "Change case") { more() }
            if let search = model.rows.first(where: { $0.id == "util-search" }) {
                icon("magnifyingglass", "Search the web") { choose(search, false) }
            }
            if let ai = model.rows.first(where: { $0.id == "util-ai" }) {
                icon("sparkles", "Ask AI about this") { choose(ai, false) }
            }
            icon("ellipsis", "All actions") { more() }
        }
        .foregroundStyle(.white)
        .padding(6)
        .fixedSize()
        .background { FrostedSurface(cornerRadius: 20) }
        .preferredColorScheme(.dark)
        .onHover(perform: hover)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text actions")
    }

    private func icon(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The searchable list of everything that can be done with the text, each with a live preview of its result.
struct TextActionsPaletteView: View {
    @State var model: TextActionsModel
    /// True when there is no selection: the text is typed or pasted into a field at the top.
    let editable: Bool
    let choose: (TextActionRow, Bool) -> Void
    let dismiss: () -> Void

    @FocusState private var searchFocused: Bool
    @State private var input = ""

    var body: some View {
        let rows = model.visibleRows
        VStack(spacing: 10) {
            sourceHeader

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search actions", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .onSubmit { activate(rows, replace: model.canReplace) }
                    .onKeyPress(.downArrow) { move(1, count: rows.count) }
                    .onKeyPress(.upArrow) { move(-1, count: rows.count) }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        activate(rows, replace: false)
                        return .handled
                    }
                    .accessibilityIdentifier("textactions-search")
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, selected: index == model.selection)
                                .id(row.id)
                                .onTapGesture { model.selection = index; activate(rows, replace: model.canReplace) }
                        }
                    }
                }
                .scrollIndicators(.never)
                .onChange(of: model.selection) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                }
                .overlay {
                    if rows.isEmpty {
                        Text(model.text.isEmpty ? "Select some text, or paste it above." : "Nothing matches.")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 14) {
                Text(model.canReplace ? "↩ Replace selection" : "↩ Copy")
                // Without a selection to replace, Return already copies; the second hint would only repeat it.
                if model.canReplace { Text("⌘↩ Copy") }
                Spacer()
                Text("esc Close")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 460, height: 520)
        .background { FrostedSurface(cornerRadius: 24) }
        .preferredColorScheme(.dark)
        .onAppear { searchFocused = true }
        .onChange(of: model.query) { _, _ in model.selection = 0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text actions")
    }

    @ViewBuilder private var sourceHeader: some View {
        if editable {
            TextField("Type or paste text", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .padding(10)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onChange(of: input) { _, value in model.setText(value) }
                .onAppear { input = model.text }
                .accessibilityIdentifier("textactions-input")
        } else {
            HStack(alignment: .top, spacing: 8) {
                Text(model.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let app = model.source?.appName, !app.isEmpty {
                    Text(app).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func rowView(_ row: TextActionRow, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let detail = row.detail, row.kind != .transform || selected {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if row.kind == .transform, let detail = row.detail, !selected {
                Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1).frame(maxWidth: 160, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background {
            if selected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.14)) }
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("textaction-" + row.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ delta: Int, count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        model.selection = (model.selection + delta + count) % count
        return .handled
    }

    private func activate(_ rows: [TextActionRow], replace: Bool) {
        guard rows.indices.contains(model.selection) else { return }
        choose(rows[model.selection], replace)
    }
}
