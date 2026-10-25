import AppKit
import SwiftUI

/// Smart Rename in the launcher: a pattern, a live before/after table, one button, and undo.
struct SmartRenameScreen: View {
    let dismiss: () -> Void
    @State private var model = SmartRenameModel.shared
    @State private var tab: Tab = .pattern
    @FocusState private var patternFocused: Bool
    @State private var dropTargeted = false

    enum Tab: String, CaseIterable, Identifiable {
        case pattern = "Pattern", replace = "Find & Replace", style = "Style", numbering = "Numbering"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .pattern: "curlybraces"
            case .replace: "arrow.left.arrow.right"
            case .style: "textformat"
            case .numbering: "number"
            }
        }
    }

    var body: some View {
        let theme = Theme.active
        VStack(spacing: 10) {
            header
            if model.files.isEmpty {
                emptyState
            } else {
                controls
                table
            }
            bottomBar
        }
        .toolbar(.hidden)
        .foregroundStyle(theme.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(theme.ink))
        .onAppear {
            model.screenAppeared()
            patternFocused = !model.files.isEmpty
        }
        .onDisappear { model.screenDisappeared() }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { model.acceptDrop($0) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay { Label("Drop to add", systemImage: "plus.circle.fill").font(.title3.weight(.semibold)) }
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: model.files.isEmpty) { _, empty in if !empty { patternFocused = true } }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            BackButton()
            HStack(spacing: 10) {
                Image(systemName: "pencil.and.list.clipboard").foregroundStyle(.secondary)
                TextField("Pattern, like {date:yyyy-MM-dd} {n:2}", text: $model.settings.pattern)
                    .textFieldStyle(.plain)
                    .focused($patternFocused)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("rename-pattern")
                if !model.settings.pattern.isEmpty && model.settings.pattern != "{name}" {
                    Button { model.settings.pattern = "{name}" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain).help("Back to the original names")
                    .accessibilityLabel("Reset pattern").accessibilityIdentifier("rename-pattern-reset")
                }
            }
            .font(Theme.active.searchFont)
            .padding(.horizontal, 18)
            .frame(height: Theme.active.searchHeight)
            .themedControl(.capsule)
            presetsMenu
            addMenu
        }
    }

    private struct Preset: Identifiable {
        let id: String, title: String, detail: String, symbol: String
        var pattern: String
        var apply: ((inout RenameSettings) -> Void)?
    }

    private var presets: [Preset] {
        [
            Preset(id: "date-n", title: "Date and counter", detail: "2024-03-09 001", symbol: "calendar", pattern: "{date:yyyy-MM-dd} {n:3}"),
            Preset(id: "exif", title: "Photo date and time", detail: "2024-03-09 14.22.05", symbol: "camera", pattern: "{taken:yyyy-MM-dd HH.mm.ss}"),
            Preset(id: "camera", title: "Camera and date", detail: "Apple iPhone 15 Pro 2024-03-09", symbol: "camera.aperture", pattern: "{camera} {taken:yyyy-MM-dd}"),
            Preset(id: "text", title: "Name from text (scans, screenshots)", detail: "Reads the title with OCR", symbol: "text.viewfinder", pattern: "{text}"),
            Preset(id: "dated-text", title: "Date and text", detail: "2024-03-09 Invoice from Acme", symbol: "doc.text.magnifyingglass", pattern: "{date:yyyy-MM-dd} {text}"),
            Preset(id: "kebab", title: "Tidy: kebab-case", detail: "my-holiday-photo", symbol: "minus", pattern: "{name}", apply: { $0.nameCase = .kebab }),
            Preset(id: "lower", title: "Tidy: lowercase", detail: "my holiday photo", symbol: "textformat.abc", pattern: "{name}", apply: { $0.nameCase = .lower }),
            Preset(id: "prefix", title: "Add a prefix", detail: "Trip - IMG_0412", symbol: "text.insert", pattern: "Trip - {name}"),
            Preset(id: "reset", title: "Original names", detail: "No change", symbol: "arrow.uturn.backward", pattern: "{name}", apply: { $0 = RenameSettings() }),
        ]
    }

    private var presetsMenu: some View {
        Menu {
            ForEach(presets) { preset in
                Button {
                    var next = model.settings
                    if preset.id != "reset" { next.find = ""; next.replace = ""; next.nameCase = .asIs }
                    next.pattern = preset.pattern
                    preset.apply?(&next)
                    model.settings = next
                } label: {
                    Label("\(preset.title)   \(preset.detail)", systemImage: preset.symbol)
                }
            }
        } label: {
            Image(systemName: "wand.and.stars").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.circle)
        .help("Presets")
        .accessibilityLabel("Presets").accessibilityIdentifier("rename-presets")
    }

    private var addMenu: some View {
        Menu {
            Button { model.addFinderSelection() } label: { Label("Finder Selection", systemImage: "folder") }
            Button { model.choose() } label: { Label("Choose Files…", systemImage: "doc.badge.plus") }
            Button { model.choose(folders: true) } label: { Label("Contents of a Folder…", systemImage: "folder.badge.plus") }
            Button { model.addShelf() } label: { Label("From the Shelf", systemImage: "tray.full") }
            if !model.files.isEmpty {
                Divider()
                Button(role: .destructive) { model.clear() } label: { Label("Clear List", systemImage: "xmark.circle") }
            }
        } label: {
            Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .themedControl(.circle)
        .help("Add files")
        .accessibilityLabel("Add files").accessibilityIdentifier("rename-add")
    }

    // MARK: Controls under the header

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Tab.allCases) { item in
                    Button { tab = item } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            .padding(.horizontal, 11).padding(.vertical, 6)
                            .background { if tab == item { SelectionHighlight(cornerRadius: 11) } }
                            .foregroundStyle(tab == item ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("rename-tab-" + item.rawValue)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            Group {
                switch tab {
                case .pattern: patternTab
                case .replace: replaceTab
                case .style: styleTab
                case .numbering: numberingTab
                }
            }
            .frame(height: 30)
        }
    }

    private var patternTab: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(RenameTokens.all, id: \.token) { info in
                    Button {
                        let s = model.settings.pattern
                        model.settings.pattern = (s == "{name}" && info.token != "name") ? info.insert : s + info.insert
                        patternFocused = true
                    } label: {
                        Text(info.insert)
                            .font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .themedControl(.capsule)
                    }
                    .buttonStyle(.plain)
                    .help("\(info.title): \(info.detail)")
                    .accessibilityLabel(info.title).accessibilityHint(info.detail)
                    .accessibilityIdentifier("rename-token-" + info.token)
                }
            }
            .padding(.horizontal, 1).padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }

    private func field(_ prompt: String, text: Binding<String>, id: String) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain).font(.system(size: 13)).autocorrectionDisabled()
            .padding(.horizontal, 12).frame(height: 28)
            .themedControl(.capsule)
            .accessibilityIdentifier(id)
    }

    private func toggleChip(_ title: String, symbol: String, isOn: Binding<Bool>, id: String) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .background { if isOn.wrappedValue { SelectionHighlight(cornerRadius: 14) } }
                .themedControl(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private var replaceTab: some View {
        HStack(spacing: 8) {
            field("Find", text: $model.settings.find, id: "rename-find")
            Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.system(size: 11, weight: .bold))
            field(model.settings.useRegex ? "Replace with ($1 for groups)" : "Replace with", text: $model.settings.replace, id: "rename-replace")
            toggleChip("Regex", symbol: "asterisk", isOn: $model.settings.useRegex, id: "rename-regex")
            toggleChip("Aa", symbol: "textformat.size", isOn: $model.settings.matchCase, id: "rename-matchcase")
        }
    }

    private func chips<T: Identifiable & Equatable>(_ values: [T], selection: Binding<T>, title: @escaping (T) -> String, idPrefix: String) -> some View where T.ID == String {
        HStack(spacing: 5) {
            ForEach(values) { value in
                Button { selection.wrappedValue = value } label: {
                    Text(title(value))
                        .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background { if selection.wrappedValue == value { SelectionHighlight(cornerRadius: 14) } }
                        .themedControl(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(idPrefix + value.id)
                .accessibilityAddTraits(selection.wrappedValue == value ? .isSelected : [])
            }
        }
    }

    private var styleTab: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                chips(RenameCase.allCases, selection: $model.settings.nameCase, title: \.title, idPrefix: "rename-case-")
                Divider().frame(height: 18)
                Text("Extension").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                chips(RenameExtensionCase.allCases, selection: $model.settings.extensionCase, title: \.title, idPrefix: "rename-ext-")
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }

    private func numberField(_ label: String, value: Binding<Int>, range: ClosedRange<Int>, id: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            TextField("", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }), format: .number.grouping(.never))
                .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 13).monospacedDigit())
                .frame(width: 40, height: 28)
                .themedControl(.capsule)
                .accessibilityIdentifier(id)
        }
    }

    private var numberingTab: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                numberField("Start", value: $model.settings.counterStart, range: -99999...999_999, id: "rename-start")
                numberField("Step", value: $model.settings.counterStep, range: -9999...9999, id: "rename-step")
                numberField("Digits", value: $model.settings.counterDigits, range: 1...10, id: "rename-digits")
                Divider().frame(height: 18)
                Text("Order").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                chips(RenameSort.allCases, selection: $model.settings.sort, title: \.title, idPrefix: "rename-sort-")
                Divider().frame(height: 18)
                toggleChip("Number duplicates", symbol: "plus.square.on.square", isOn: $model.settings.numberDuplicates, id: "rename-dups")
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }

    // MARK: Table

    private var table: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(model.rows) { row in
                    RenameRowView(row: row, included: row.status != .excluded,
                                  toggle: { model.toggle(row.id) }, remove: { model.remove(row.id) })
                }
            }
            .padding(6)
        }
        .scrollIndicators(.never)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 0.75).allowsHitTesting(false))
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("rename-table")
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Image(systemName: "pencil.and.list.clipboard").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text("Smart Rename").font(.title3.weight(.semibold))
                Text("Rename many files at once from a pattern, photo dates or the text inside a scan. You see every new name first, and one tap undoes it.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            HStack(spacing: 8) {
                sourceButton("Finder Selection", "folder", id: "rename-src-finder") { model.addFinderSelection() }
                sourceButton("Choose Files…", "doc.badge.plus", id: "rename-src-choose") { model.choose() }
                sourceButton("Folder Contents…", "folder.badge.plus", id: "rename-src-folder") { model.choose(folders: true) }
                sourceButton("Shelf", "tray.full", id: "rename-src-shelf") { model.addShelf() }
            }
            Text(model.readingFinder ? "Asking Finder…" : "Or drop files here")
                .font(.caption).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sourceButton(_ title: String, _ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 36)
                .themedControl(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: Bottom bar

    private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let banner = model.banner {
                HStack(spacing: 6) {
                    Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : (banner.kind == .warning ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                        .foregroundStyle(banner.kind == .success ? Color.green : (banner.kind == .warning ? Color.orange : Color.red))
                    Text(banner.text).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("rename-banner")
                if let detail = banner.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
            } else if let problem = model.problem, !model.files.isEmpty {
                Label(problem.message, systemImage: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(.red).lineLimit(2)
                    .accessibilityIdentifier("rename-problem")
            } else if model.files.isEmpty {
                Text(" ").font(.system(size: 12))
            } else {
                Text(summaryText).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("rename-summary")
                if let progress = model.ocrProgress {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Reading text \(progress.done) of \(progress.total)…").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                } else if !model.unknownTokens.isEmpty {
                    Text("Unknown " + model.unknownTokens.map { "{\($0)}" }.joined(separator: ", ") + " stays as typed").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 6)
    }

    private var summaryText: String {
        var parts = ["\(model.readyCount) to rename"]
        if model.numberedCount > 0 { parts.append("\(model.numberedCount) numbered") }
        if model.unchangedCount > 0 { parts.append("\(model.unchangedCount) unchanged") }
        if model.conflictCount > 0 { parts.append("\(model.conflictCount) in conflict") }
        if model.skippedCount > 0 { parts.append("\(model.skippedCount) skipped") }
        if model.excludedCount > 0 { parts.append("\(model.excludedCount) left out") }
        return parts.joined(separator: " · ")
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            summary
            if let banner = model.banner, !banner.reveal.isEmpty {
                Button { NSWorkspace.shared.activateFileViewerSelecting(banner.reveal) } label: {
                    Label("Show", systemImage: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityIdentifier("rename-reveal")
            }
            undoMenu
            Button { model.apply() } label: {
                Group {
                    if model.working { ProgressView().controlSize(.small) }
                    else { Text(model.readyCount == 0 ? "Rename" : "Rename \(model.readyCount) \(model.readyCount == 1 ? "File" : "Files")") }
                }
                .font(.system(size: 13, weight: .semibold)).frame(minWidth: 96)
            }
            .themedButton(prominent: true)
            .controlSize(.large)
            .disabled(!model.canApply)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("rename-apply")
        }
        .frame(minHeight: 44)
    }

    private var undoMenu: some View {
        let batches = model.journal.batches
        return Group {
            if let latest = batches.first {
                Menu {
                    ForEach(batches) { batch in
                        Button { model.undo(batch) } label: {
                            Text("Undo \(batch.title) · \(batch.date.formatted(.relative(presentation: .named)))")
                        }
                    }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 32)
                } primaryAction: { model.undo(latest) }
                .menuStyle(.button).buttonStyle(.plain)
                .themedControl(.capsule)
                .disabled(model.working)
                .help("Undo \(latest.title), \(latest.date.formatted(.relative(presentation: .named)))")
                .accessibilityLabel("Undo last rename").accessibilityIdentifier("rename-undo")
            }
        }
    }
}

// MARK: - Row

private struct RenameRowView: View {
    let row: RenameRow
    let included: Bool
    let toggle: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        let (oldText, newText) = Self.diff(row.oldName, row.newName, changed: row.status.willRename)
        HStack(spacing: 9) {
            Button(action: toggle) {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(included ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(included ? "Included" : "Left out")
            .accessibilityIdentifier("rename-include-" + row.oldName)
            Image(nsImage: FileIconCache.icon(for: row.file.url)).resizable().frame(width: 22, height: 22)
            Text(oldText).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("rename-old-" + row.oldName)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text(newText).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("rename-new-" + row.oldName)
                if let note = note {
                    Text(note.text).font(.system(size: 10.5)).foregroundStyle(note.color).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            badge.frame(width: 26)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).opacity(hovering ? 1 : 0)
            .help("Remove from the list")
            .accessibilityLabel("Remove from list")
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .opacity(included ? 1 : 0.45)
        .background(hovering ? Color.white.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(included ? "Leave Out" : "Include", action: toggle)
            Button("Remove from List", action: remove)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.file.url]) }
        }
        .accessibilityElement(children: .contain)
    }

    private var note: (text: String, color: Color)? {
        switch row.status {
        case .conflict(let why): (why, .red)
        case .problem(let why): (why, why.hasSuffix("…") ? Color.secondary : Color.orange)
        case .numbered: ("Name was taken, so a number was added", .orange)
        default: nil
        }
    }

    @ViewBuilder private var badge: some View {
        switch row.status {
        case .unchanged:
            Text("Same").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
        case .conflict:
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
        case .problem(let why):
            if why.hasSuffix("…") { ProgressView().controlSize(.mini) }
            else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        case .numbered:
            Image(systemName: "plus.square.on.square").foregroundStyle(.orange)
        default:
            EmptyView()
        }
    }

    /// Old and new names with the part that differs marked: what goes away in red, what arrives in green.
    static func diff(_ old: String, _ new: String, changed: Bool) -> (AttributedString, AttributedString) {
        var a = AttributedString(old), b = AttributedString(new)
        guard changed, old != new else {
            a.foregroundColor = .secondary
            return (a, b)
        }
        let o = Array(old), n = Array(new)
        var prefix = 0
        while prefix < o.count, prefix < n.count, o[prefix] == n[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < o.count - prefix, suffix < n.count - prefix, o[o.count - 1 - suffix] == n[n.count - 1 - suffix] { suffix += 1 }
        func mark(_ text: inout AttributedString, count: Int, from: Int, to: Int, color: Color) {
            guard to > from else { return }
            let start = text.index(text.startIndex, offsetByCharacters: from)
            let end = text.index(text.startIndex, offsetByCharacters: to)
            text[start..<end].backgroundColor = color.opacity(0.28)
        }
        a.foregroundColor = .secondary
        mark(&a, count: o.count, from: prefix, to: o.count - suffix, color: .red)
        mark(&b, count: n.count, from: prefix, to: n.count - suffix, color: .green)
        return (a, b)
    }
}
