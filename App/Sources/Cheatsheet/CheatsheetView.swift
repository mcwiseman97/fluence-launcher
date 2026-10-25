import FluenceTools
import SwiftUI

// MARK: - Layout helpers

/// Lays children out left to right and wraps them onto new lines, so chips never run off a narrow window.
struct CheatFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    var trailing = false

    private struct Line { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func sizes(_ subviews: Subviews, width: CGFloat) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard ideal.width > width, width.isFinite else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    private func lines(_ sizes: [CGSize], width: CGFloat) -> [Line] {
        var result: [Line] = []
        var current = Line()
        for (index, size) in sizes.enumerated() {
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                result.append(current)
                current = Line()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { result.append(current) }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let measured = sizes(subviews, width: width)
        let rows = lines(measured, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width == nil ? used : min(used, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = sizes(subviews, width: bounds.width)
        var y = bounds.minY
        for line in lines(measured, width: bounds.width) {
            var x = trailing ? bounds.maxX - line.width : bounds.minX
            for index in line.indices {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: measured[index].width, height: measured[index].height))
                x += measured[index].width + spacing
            }
            y += line.height + lineSpacing
        }
    }
}

private struct CheatCompactKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True when the window is too narrow to put an entry's controls beside its words.
    fileprivate var cheatCompact: Bool {
        get { self[CheatCompactKey.self] }
        set { self[CheatCompactKey.self] = newValue }
    }
}

// MARK: - Pieces

/// One key, drawn like a keycap.
private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text == "⎋" ? "esc" : text)
            .font(.system(size: text == "⎋" ? 10.5 : 12, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .frame(minWidth: 22, minHeight: 22)
            .padding(.horizontal, text.count > 1 ? 5 : 0)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.12), radius: 0, y: 1)
            }
    }
}

private struct KeyCaps: View {
    let parts: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in KeyCap(text: part) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parts.joined(separator: " "))
    }
}

private extension Shortcut {
    var capParts: [String] {
        let set = modifierSet
        var parts: [String] = []
        if set.contains(.control) { parts.append("⌃") }
        if set.contains(.option) { parts.append("⌥") }
        if set.contains(.shift) { parts.append("⇧") }
        if set.contains(.command) { parts.append("⌘") }
        parts.append(KeyNames.name(for: keyCode))
        return parts
    }
}

/// A gesture in words, with the drawn shape beside it for gestures you taught.
private struct GestureChip: View {
    let gesture: CheatGesture
    var body: some View {
        HStack(spacing: 6) {
            if let shape = gesture.shape {
                ShapeThumbnail(sample: shape).frame(width: 26, height: 26)
            } else {
                Image(systemName: gesture.symbol).font(.system(size: 11, weight: .semibold))
            }
            Text(gesture.text)
                .font(.system(size: 12))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.primary.opacity(0.85))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.75))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Gesture: " + gesture.text)
    }
}

private struct ShapeThumbnail: View {
    let sample: [CGPoint]
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height) - 8
            Path { path in
                for (index, point) in sample.enumerated() {
                    let place = CGPoint(x: proxy.size.width / 2 + point.x * side, y: proxy.size.height / 2 + point.y * side)
                    if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            if let first = sample.first {
                Circle().fill(Color.accentColor).frame(width: 4, height: 4)
                    .position(x: proxy.size.width / 2 + first.x * side, y: proxy.size.height / 2 + first.y * side)
            }
        }
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The editable global shortcut of one entry: click, press the new combination.
private struct ShortcutField: View {
    let entry: CheatEntry
    let id: String
    @State private var store = ShortcutStore.shared
    @State private var model = CheatsheetModel.shared

    private var current: Shortcut? { store.shortcut(for: id) }
    private var isCustom: Bool { store.map.bindings[id] != nil }
    private var isLauncher: Bool { id == ShortcutStore.launcherID }
    private var recording: Bool { model.recordingID == id }

    var body: some View {
        HStack(spacing: 6) {
            Button { model.toggleRecording(id) } label: {
                Group {
                    if recording {
                        Text("Type shortcut…").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10).frame(minHeight: 24)
                    } else if let current {
                        KeyCaps(parts: current.capParts)
                    } else {
                        Label("Add shortcut", systemImage: "plus").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).frame(minHeight: 24)
                    }
                }
                .padding(3)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(current == nil ? 0.22 : 0.0),
                                      style: StrokeStyle(lineWidth: recording ? 1.5 : 1, dash: current == nil && !recording ? [3, 3] : []))
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(recording ? Color.accentColor.opacity(0.12) : Color.clear))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recording ? "Press the new shortcut. Esc cancels, Delete removes it." : "Click, then press the shortcut you want.")
            .accessibilityLabel("Shortcut for \(entry.title)")
            .accessibilityValue(recording ? "recording" : (current?.display ?? "none"))
            .accessibilityIdentifier("cheat-key-" + id)

            if isCustom {
                Button { model.clear(id) } label: {
                    Image(systemName: isLauncher ? "arrow.uturn.backward.circle" : "xmark.circle.fill")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(isLauncher ? "Back to ⌥Space" : "Remove shortcut")
                .accessibilityLabel(isLauncher ? "Reset shortcut" : "Remove shortcut")
                .accessibilityIdentifier("cheat-clear-" + id)
            }
        }
    }
}

/// The warning shown under an entry whose shortcut was refused.
private struct WarningBanner: View {
    let text: String
    let color: Color
    var action: (title: String, run: () -> Void)?
    var dismiss: (() -> Void)?
    let identifier: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color).font(.system(size: 12)).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action.title, action: action.run).buttonStyle(.link).font(.system(size: 12, weight: .medium))
                }
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss warning")
            }
        }
        .padding(10)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - A row

private struct CheatRow: View {
    let entry: CheatEntry
    @State private var model = CheatsheetModel.shared
    @State private var store = ShortcutStore.shared
    @Environment(\.cheatCompact) private var compact

    private var warning: CheatWarning? { entry.shortcutID.flatMap { model.warnings[$0] } }
    private var failure: String? { entry.shortcutID.flatMap { store.failures[$0] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    info
                    controls(alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    info.frame(maxWidth: .infinity, alignment: .leading)
                    controls(alignment: .trailing).frame(maxWidth: 330, alignment: .trailing)
                }
            }
            if let warning, let id = entry.shortcutID {
                WarningBanner(
                    text: warning.message, color: .orange,
                    action: warning.ownerEntryID.map { owner in
                        (title: "Go to “\(warning.ownerTitle ?? "that binding")”", run: { model.jump(to: owner) })
                    },
                    dismiss: { model.warnings[id] = nil },
                    identifier: "cheat-warning-" + id
                )
            } else if let failure, let id = entry.shortcutID {
                WarningBanner(text: failure + " Choose another combination.", color: .orange, identifier: "cheat-failure-" + id)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(model.flashID == entry.id ? Color.accentColor.opacity(0.16) : Color.clear)
        .animation(.easeInOut(duration: 0.3), value: model.flashID)
        .opacity(entry.isOn ? 1 : 0.62)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cheat-row-" + entry.id)
    }

    private var info: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: entry.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(entry.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(entry.title).font(.system(size: 13.5, weight: .semibold))
                    if !entry.isOn {
                        Text("Off")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                    }
                }
                Text(entry.detail)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !entry.isOn, let pane = entry.settingsPane {
                    Button("Turn on in Settings") { model.openSettings(pane: pane) }
                        .buttonStyle(.link).font(.system(size: 12))
                } else if let pane = entry.settingsPane, entry.shortcutID == nil {
                    Button("Change in Settings") { model.openSettings(pane: pane) }
                        .buttonStyle(.link).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func controls(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 8) {
            if let id = entry.shortcutID { ShortcutField(entry: entry, id: id) }
            if !entry.fixedKeys.isEmpty {
                CheatFlowLayout(spacing: 6, lineSpacing: 6, trailing: alignment == .trailing) {
                    ForEach(Array(entry.fixedKeys.enumerated()), id: \.offset) { _, keys in KeyCaps(parts: keys) }
                }
            }
            if !entry.gestures.isEmpty {
                CheatFlowLayout(spacing: 6, lineSpacing: 6, trailing: alignment == .trailing) {
                    ForEach(entry.gestures) { GestureChip(gesture: $0) }
                }
            }
        }
    }
}

// MARK: - The window

struct CheatsheetView: View {
    let close: () -> Void
    @State private var model = CheatsheetModel.shared
    @State private var store = ShortcutStore.shared
    @FocusState private var searchFocused: Bool
    @State private var compact = false
    @State private var short = false

    private struct SectionGroup: Identifiable {
        let section: CheatSection
        let entries: [CheatEntry]
        var id: String { section.id }
    }

    var body: some View {
        // Reading these makes the list follow shortcut changes and the window coming forward.
        let _ = model.revision
        let _ = store.map
        let all = CheatsheetCatalog.entries()
        let groups = filtered(all)
        VStack(spacing: 0) {
            header(total: all.count, shown: groups.reduce(0) { $0 + $1.entries.count })
            controlsBar(groups: groups, all: all)
            Divider()
            list(groups: groups)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onGeometryChange(for: Bool.self) { $0.size.width < 640 } action: { compact = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.height < 560 } action: { short = $0 }
        .environment(\.cheatCompact, compact)
        .onAppear { searchFocused = false }
    }

    // MARK: Pieces

    private func header(total: Int, shown: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "keyboard.fill")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cheatsheet").font(.system(size: 19, weight: .bold))
                Text(shown == total ? "\(total) things you can do" : "\(shown) of \(total)")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cheatsheet-count")
            }
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Close the Cheatsheet")
            .accessibilityLabel("Close")
            .accessibilityIdentifier("cheatsheet-close")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func controlsBar(groups: [SectionGroup], all: [CheatEntry]) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search actions, keys and gestures", text: $model.query)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityIdentifier("cheatsheet-search")
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .frame(maxWidth: .infinity)

                if !compact {
                    filterPicker.frame(width: 320)
                }
            }
            if compact { filterPicker }
            if !short { CheatFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(groups) { group in
                        Button { model.scrollTarget = "section-" + group.id } label: {
                            Label {
                                Text(group.section.title)
                                Text("\(group.entries.count)").foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: group.section.symbol)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(group.section.tint.opacity(0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(group.section.tint.opacity(0.28), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("cheat-jump-" + group.id)
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var filterPicker: some View {
        Picker("Show", selection: $model.filter) {
            ForEach(CheatFilter.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier("cheatsheet-filter")
    }

    private func list(groups: [SectionGroup]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                if groups.isEmpty {
                    ContentUnavailableView.search(text: model.query)
                        .padding(.top, 60)
                } else {
                    LazyVStack(spacing: 14, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups) { group in
                            Section {
                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                        if index > 0 { Divider().padding(.leading, 14) }
                                        CheatRow(entry: entry).id(entry.id)
                                    }
                                }
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .padding(.horizontal, 16)
                            } header: {
                                sectionHeader(group.section, count: group.entries.count).id("section-" + group.id)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.bottom, 8)
                }
            }
            .onChange(of: model.scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .top) }
                model.scrollTarget = nil
            }
        }
    }

    private func sectionHeader(_ section: CheatSection, count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: section.symbol).foregroundStyle(section.tint)
            Text(section.title).font(.system(size: 13, weight: .bold))
            Text("\(count)").font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(compact
                 ? "Click a shortcut to change it."
                 : "Click a shortcut to change it, then press the new keys. Esc cancels and Delete removes it. A shortcut another action already uses is refused.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: Filtering

    private func filtered(_ entries: [CheatEntry]) -> [SectionGroup] {
        let tokens = model.query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let visible = entries.filter { entry in
            switch model.filter {
            case .all: break
            case .shortcuts: guard entry.hasKeys else { return false }
            case .gestures: guard !entry.gestures.isEmpty else { return false }
            case .unassigned: guard let id = entry.shortcutID, store.shortcut(for: id) == nil else { return false }
            }
            guard !tokens.isEmpty else { return true }
            var haystack = [entry.title, entry.detail, entry.section.title] + entry.searchTerms + entry.gestures.map(\.text)
            haystack += entry.fixedKeys.map { $0.joined() } + entry.fixedKeys.map { $0.joined(separator: " ") }
            if let id = entry.shortcutID, let shortcut = store.shortcut(for: id) { haystack += [shortcut.display, shortcut.capParts.joined(separator: " ")] }
            let text = haystack.joined(separator: " ").lowercased()
            return tokens.allSatisfy { text.contains($0) }
        }
        return CheatSection.allCases.compactMap { section in
            let inSection = visible.filter { $0.section == section }
            return inSection.isEmpty ? nil : SectionGroup(section: section, entries: inSection)
        }
    }
}
