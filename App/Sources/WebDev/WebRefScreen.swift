import SwiftUI

struct WDRefScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var index = WDRefIndex.shared
    @State private var query = ""
    @State private var filter: WDRefIndex.Filter = .all
    @State private var selectedID: String?
    @State private var moved = false
    @FocusState private var focused: Bool

    private var results: [WDRefItem] { index.search(query, filter: filter) }

    var body: some View {
        let list = results
        WDPage(title: "Web Reference", subtitle: statusLine) {
            HStack(spacing: 6) {
                if index.refreshing { ProgressView().controlSize(.small) }
                WDButton(title: index.refreshing ? "Updating…" : "Update data", symbol: "arrow.triangle.2.circlepath", id: "ref-update") { Task { await index.refresh() } }
                    .disabled(index.refreshing)
            }
        } content: {
            VStack(spacing: 8) {
                SearchField(prompt: "Search HTML, CSS and JavaScript: “center a div”, “fetch”, :has, dialog…", text: $query)
                    .focused($focused)
                    .onKeyPress(.downArrow) { move(1, list) }
                    .onKeyPress(.upArrow) { move(-1, list) }
                    .accessibilityIdentifier("ref-search")
                HStack(spacing: 8) {
                    WDSegmented(options: [(WDRefIndex.Filter.all, "All"), (.html, "HTML"), (.css, "CSS"), (.js, "JS & APIs"), (.modern, "Replace old code"), (.deprecated, "Avoid")],
                                selection: $filter, identifier: "ref-filter")
                    Spacer(minLength: 4)
                    if let message = index.refreshMessage {
                        Text(message).font(.system(size: 11)).foregroundStyle(index.refreshFailed ? WDStyle.danger : WDStyle.secondary).lineLimit(1)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    resultsList(list).frame(width: 270)
                    detail
                }
                .frame(maxHeight: .infinity)
            }
        }
        .task {
            await index.load()
            if let pending = index.pendingSelection { selectedID = pending; index.pendingSelection = nil; moved = true } else { focused = true }
        }
        .onChange(of: query) { moved = false; selectFirst() }
        .onChange(of: filter) { moved = false; selectFirst() }
        .onChange(of: index.loaded) { selectFirst() }
    }

    private var statusLine: String {
        guard index.loaded else { return "Loading…" }
        return "\(wdPlural(index.items.filter { $0.source != .feature }.count, "guide")) · \(index.items.filter { $0.source == .feature }.count) platform features · Baseline data \(index.version)"
    }

    private func selectFirst() {
        let list = results
        if !moved, let first = list.first { selectedID = first.id }
        else if list.isEmpty { selectedID = nil }
    }

    private func move(_ delta: Int, _ list: [WDRefItem]) -> KeyPress.Result {
        guard !list.isEmpty else { return .handled }
        moved = true
        let current = list.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : list.count)
        selectedID = list[min(max(current + delta, 0), list.count - 1)].id
        return .handled
    }

    // MARK: List

    private func resultsList(_ list: [WDRefItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if list.isEmpty && index.loaded {
                        VStack(spacing: 6) {
                            Text("No matches").font(.system(size: 13, weight: .semibold))
                            Text("Try a simpler word, like “grid”, “fetch” or “form”.").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.center)
                        }.padding(20)
                    }
                    ForEach(list) { item in
                        Button { selectedID = item.id; moved = true } label: { row(item) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title)
                            .accessibilityAddTraits(item.id == selectedID ? .isSelected : [])
                            .accessibilityIdentifier("ref-item-" + item.id)
                            .id(item.id)
                    }
                }
                .padding(3)
            }
            .scrollIndicators(.never)
            .onChange(of: selectedID) { _, id in if let id { withAnimation(.smooth(duration: 0.12)) { proxy.scrollTo(id) } } }
        }
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    private func row(_ item: WDRefItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            kindChip(item)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(item.source == .pattern ? "Replace old code" : item.summary).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Circle().fill(baselineColor(item)).frame(width: 7, height: 7).padding(.top, 5)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(item.id == selectedID ? WDStyle.accent.opacity(0.2) : Color.clear))
        .contentShape(Rectangle())
    }

    private func kindChip(_ item: WDRefItem) -> some View {
        let letter: String = item.source == .pattern ? "↻" : (item.kind == .html ? "H" : item.kind == .css ? "C" : item.kind == .js ? "J" : item.kind == .api ? "A" : "·")
        return Text(letter).font(.system(size: 10, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            .frame(width: 20, height: 20).background(kindColor(item).gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func kindColor(_ item: WDRefItem) -> Color {
        if item.source == .pattern { return .purple }
        switch item.kind { case .html: return .orange; case .css: return .blue; case .js: return Color(red: 0.8, green: 0.65, blue: 0.05); case .api: return .teal; case .other: return .gray }
    }

    private func baselineColor(_ item: WDRefItem) -> Color {
        if item.deprecated != nil { return WDStyle.danger }
        switch item.baseline { case .widely: return WDStyle.good; case .newly: return WDStyle.accent; case .limited: return WDStyle.warn; case nil: return WDStyle.tertiary }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let id = selectedID, let item = index.byID[id] {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title).font(.system(size: 18, weight: .bold)).textSelection(.enabled)
                        WDBadge(text: item.source == .pattern ? "Replace old code" : item.kind.label, tint: kindColor(item))
                        Spacer(minLength: 0)
                    }
                    if item.source != .pattern { baselineBlock(item) }
                    if let reason = item.deprecated {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Avoid this", systemImage: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(WDStyle.danger)
                            Text(reason).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            if !item.alternatives.isEmpty {
                                HStack(spacing: 6) {
                                    Text("Use instead:").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
                                    ForEach(item.alternatives, id: \.self) { alt in
                                        if let target = index.byID[alt] { Button(target.title) { jump(to: target) }.buttonStyle(WDChipStyle()) }
                                    }
                                }
                            }
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(WDStyle.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityIdentifier("ref-deprecated")
                    }
                    Text(item.summary).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if item.source == .pattern, let old = item.outdated, let new = item.modern {
                        patternBlock(old: old, new: new, lang: item.lang)
                    }
                    if let note = item.note {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "lightbulb.fill").foregroundStyle(WDStyle.warn)
                            Text(note).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                        .background(WDStyle.warn.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    ForEach(Array(item.examples.enumerated()), id: \.offset) { _, ex in exampleBlock(ex) }
                    if item.source == .feature && item.examples.isEmpty {
                        Text("This entry comes from the web-features dataset. Open it on MDN for syntax and examples.").font(.system(size: 11.5)).foregroundStyle(WDStyle.tertiary)
                    }
                    linkRow(item)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
            .accessibilityIdentifier("ref-detail")
        } else {
            WDEmpty(symbol: "text.book.closed", title: index.loaded ? "Pick something to read" : "Loading the reference…",
                    message: "Search by name (flex, dialog, fetch) or by what you want to do (center, responsive images, validate a form). “Replace old code” lists modern alternatives.")
                .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func jump(to item: WDRefItem) {
        selectedID = item.id
        moved = true
    }

    private func baselineBlock(_ item: WDRefItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let b = item.baseline {
                    let tint: Color = b == .widely ? WDStyle.good : b == .newly ? WDStyle.accent : WDStyle.warn
                    Label(b == .limited ? "Limited availability" : "Baseline: " + b.label, systemImage: b == .limited ? "exclamationmark.circle" : "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(tint).accessibilityIdentifier("ref-baseline")
                    if let since = item.since { Text(b == .widely ? "since \(Self.month(since))" : "since \(Self.month(since))").font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary) }
                }
                Spacer(minLength: 0)
            }
            if let b = item.baseline {
                Text(b == .widely ? "Works in the current and older versions of Chrome, Edge, Firefox and Safari. Safe to use."
                     : b == .newly ? "Works in the latest version of all four main browsers, but not yet in older versions. Fine for most projects; check your audience."
                     : "Not supported in every main browser yet. Use a fallback or check before relying on it.")
                    .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !item.support.isEmpty {
                HStack(spacing: 6) {
                    ForEach(item.support, id: \.browser) { s in
                        HStack(spacing: 4) {
                            Text(s.browser).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
                            Text(s.version).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(s.version == "—" ? WDStyle.danger : Color.primary)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Minimum browser versions: " + item.support.map { "\($0.browser) \($0.version)" }.joined(separator: ", "))
            }
        }
    }

    private static func month(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count >= 2, let m = Int(parts[1]), (1...12).contains(m) else { return iso }
        return Calendar.current.shortMonthSymbols[m - 1] + " " + parts[0]
    }

    private func patternBlock(old: String, new: String, lang: String) -> some View {
        let language: WDLanguage = lang == "html" ? .html : lang == "css" ? .css : .js
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Old way", systemImage: "xmark.circle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(WDStyle.danger)
                WDCodeBlock(text: old, language: language).accessibilityIdentifier("ref-old")
            }
            VStack(alignment: .leading, spacing: 4) {
                Label("Modern way", systemImage: "checkmark.circle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(WDStyle.good)
                WDCodeBlock(text: new, language: language).accessibilityIdentifier("ref-modern")
                HStack { tryButtons(WDRefExample(title: "Modern way", lang: lang, code: new)) }
            }
        }
    }

    private func exampleBlock(_ ex: WDRefExample) -> some View {
        let language: WDLanguage = ex.lang == "html" ? .html : ex.lang == "css" ? .css : .js
        return VStack(alignment: .leading, spacing: 4) {
            Text(ex.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WDStyle.secondary)
            WDCodeBlock(text: ex.code, language: language).accessibilityIdentifier("ref-example")
            HStack { tryButtons(ex) }
        }
    }

    @ViewBuilder private func tryButtons(_ ex: WDRefExample) -> some View {
        switch ex.lang {
        case "css": WDButton(title: "Try in CSS Playground", symbol: "paintbrush.pointed", id: "ref-try-css") { send(ex, tool: "wd-css") }
        case "html": WDButton(title: "Try in HTML Scratchpad", symbol: "chevron.left.slash.chevron.right", id: "ref-try-html") { send(ex, tool: "wd-html") }
        default: WDButton(title: "Try in JavaScript Lab", symbol: "terminal", id: "ref-try-js") { send(ex, tool: "wd-js") }
        }
    }

    /// Adds the example to the end of the scratchpad's content (nothing is replaced), then opens that tool.
    private func send(_ ex: WDRefExample, tool: String) {
        switch tool {
        case "wd-css":
            WDCSSModel.shared.state.css += "\n\n/* \(ex.title) */\n" + ex.code
            WDPrefs.shared.set("playground", for: "css.tab")
        case "wd-html":
            WDHTMLPadModel.shared.text += "\n\n<!-- \(ex.title) -->\n" + ex.code
        default:
            WDJSLabModel.shared.s.js += "\n\n// \(ex.title)\n" + ex.code
        }
        navigation.show("Added to the end of your scratchpad.")
        navigation.path.append(.tool(tool))
    }

    private func linkRow(_ item: WDRefItem) -> some View {
        HStack(spacing: 8) {
            if let url = item.mdnURL {
                WDButton(title: item.mdnIsSearch ? "Search MDN" : "Open on MDN", symbol: "safari", prominent: true, id: "ref-mdn") { wdOpen(url) }
            }
            if let spec = item.spec, let url = URL(string: spec), url.scheme == "https" {
                WDButton(title: "Specification", symbol: "doc.text", id: "ref-spec") { wdOpen(url) }
            }
            if let url = URL(string: "https://caniuse.com/?search=" + (item.title.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) {
                WDButton(title: "Can I use…", symbol: "globe", id: "ref-caniuse") { wdOpen(url) }
            }
            Spacer(minLength: 0)
        }
    }
}
