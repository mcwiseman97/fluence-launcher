import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let webWatcher = LauncherTool(
        id: "web-watcher", title: "Web Watcher",
        summary: "Watch a page or one part of it for changes: prices, stock, new posts, or a site going down",
        symbol: "eye", tint: .mint,
        keywords: ["watch", "watcher", "web watcher", "page monitor", "price drop", "price tracker", "stock", "back in stock", "site down", "uptime", "changedetection", "visualping", "new post", "css selector", "track page", "alert when"],
        screen: { dismiss in AnyView(WebWatcherView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(WebWatcherOptions()) }
    )
}

@MainActor
enum WebWatcherWindow {
    private static let window = ToolWindow(
        title: "Web Watcher", size: NSSize(width: 1120, height: 740), minSize: NSSize(width: 760, height: 460),
        autosaveName: "FluenceWebWatcherWindow"
    ) { close in AnyView(WebWatcherView(embedded: false, dismiss: close).environment(\.wdWindowed, true)) }

    static func show() { window.show() }
}

struct WebWatcherOptions: View {
    @AppStorage(WatchEngine.backgroundKey) private var background = true

    var body: some View {
        Section {
            Toggle("Check watches in the background", isOn: $background)
                .onChange(of: background) { if background { WatchEngine.shared.start() } else { WatchEngine.shared.stop() } }
                .accessibilityIdentifier("ww-setting-background")
        } header: { Text("Schedule") } footer: {
            Text("Watches run only while Fluence is open. Each one is checked at its own interval (at least 5 minutes, or 1 minute for “site down”), and checks that keep failing back off on their own.")
        }
        Section("How it works") {
            Label("Pick a page, choose the whole page or one element with a CSS selector, and say what counts as news. Test shows exactly what would be read.", systemImage: "scope")
            Label("When your condition is met, Fluence sends a notification to the notch with the before and after. The last 15 versions are kept so you can compare.", systemImage: "bell")
            Label("Pages that build themselves in the browser (many shops) need “Run page scripts”, which loads them in a private, throwaway web view.", systemImage: "safari")
        }
        Section("Safety") {
            Label("Only http and https addresses. A secure page is never followed to an unencrypted one, certificates must be valid, and no cookies are kept between checks.", systemImage: "lock.shield")
            Label("Passwords don't go in the address. A header value (like a token) is stored in the Keychain, never in the watch file, and it is only sent to the address you gave.", systemImage: "key")
            Label("Pages are read, never submitted: Web Watcher doesn't fill in forms or click anything.", systemImage: "hand.raised")
        }
    }
}

// MARK: - Editing state

struct WatchDraft: Identifiable {
    var id: UUID { watch.id }
    var watch: Watch
    var headerValue = ""
    var isNew: Bool
    var hasStoredHeader = false
}

private enum WatchPreset: String, CaseIterable, Identifiable {
    case price, stock, down, posts, page
    var id: String { rawValue }
    var title: String {
        switch self {
        case .price: "Price drop"
        case .stock: "Back in stock"
        case .down: "Is this site up?"
        case .posts: "New posts or listings"
        case .page: "Any change to a page"
        }
    }
    var symbol: String {
        switch self { case .price: "tag"; case .stock: "shippingbox"; case .down: "waveform.path.ecg"; case .posts: "newspaper"; case .page: "doc.text.magnifyingglass" }
    }
    func make() -> Watch {
        var w = Watch()
        switch self {
        case .price: w.target = .element; w.condition = .below; w.intervalMinutes = 60; w.name = "Price"
        case .stock: w.target = .element; w.condition = .appears; w.value = "In stock"; w.intervalMinutes = 30; w.name = "Stock"
        case .down: w.target = .page; w.condition = .down; w.intervalMinutes = 5; w.name = "Site"
        case .posts: w.target = .element; w.condition = .newItems; w.selector = "article h2"; w.intervalMinutes = 60; w.name = "Posts"
        case .page: w.target = .page; w.condition = .anyChange; w.intervalMinutes = 60
        }
        return w
    }
}

private let intervalChoices: [(Int, String)] = [(1, "1 minute"), (5, "5 minutes"), (15, "15 minutes"), (30, "30 minutes"), (60, "Hour"), (360, "6 hours"), (1440, "Day")]

// MARK: - Main view

struct WebWatcherView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @State private var engine = WatchEngine.shared
    @Environment(LauncherNavigation.self) private var navigation
    @Environment(\.wdWindowed) private var windowed
    @State private var draft: WatchDraft?
    @State private var expanded: Set<UUID> = []
    @State private var selected: UUID?

    var body: some View {
        VStack(spacing: 10) {
            header
            if let binding = Binding($draft) {
                WatchEditor(draft: binding, onSave: save, onCancel: { draft = nil }, onDelete: { delete($0) })
            } else if embedded { glance } else { windowBody }
        }
        .wdRoot()
        .toolbar(.hidden)
        .onAppear { engine.loadIfNeeded() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Web Watcher").font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(WDStyle.secondary).lineLimit(1).accessibilityIdentifier("ww-subtitle")
            }
            Spacer(minLength: 6)
            if draft == nil {
                if embedded { OpenInWindowButton(title: "Open Watcher", identifier: "ww-open-window") { WebWatcherWindow.show() } }
                WDIconButton(symbol: "arrow.clockwise", label: "Check All Now") { Task { await engine.checkAll() } }
                Menu {
                    ForEach(WatchPreset.allCases) { preset in
                        Button { draft = WatchDraft(watch: preset.make(), isNew: true) } label: { Label(preset.title, systemImage: preset.symbol) }
                    }
                } label: {
                    HStack(spacing: 5) { Image(systemName: "plus").font(.system(size: 11, weight: .bold)); Text("Add Watch").font(.system(size: 12, weight: .semibold)) }
                        .padding(.horizontal, 4)
                }
                .menuStyle(.button).buttonStyle(WDChipStyle(prominent: true)).menuIndicator(.hidden).fixedSize()
                .accessibilityIdentifier("ww-add")
            }
        }
    }

    private var subtitle: String {
        let w = engine.watches
        if w.isEmpty { return "Nothing watched yet" }
        let changed = w.filter(\.unread).count, failing = w.filter { $0.health == .failing }.count
        var parts = [wdPlural(w.count, "watch").replacingOccurrences(of: "watchs", with: "watches")]
        if changed > 0 { parts.append("\(changed) changed") }
        if failing > 0 { parts.append("\(failing) with problems") }
        return parts.joined(separator: " · ")
    }

    // MARK: Launcher glance

    private var glance: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(engine.watches) { watch in
                    let open = expanded.contains(watch.id)
                    VStack(spacing: 0) {
                        Button {
                            withAnimation(.smooth(duration: 0.15)) { if open { expanded.remove(watch.id) } else { expanded.insert(watch.id); engine.markRead(watch.id) } }
                        } label: { WatchRow(watch: watch, checking: engine.checking.contains(watch.id), open: open) }
                        .buttonStyle(.plain).accessibilityIdentifier("ww-watch-" + watch.displayName)
                        if open {
                            VStack(alignment: .leading, spacing: 8) {
                                WatchLatestChange(watch: watch, maxLines: 8)
                                actions(watch)
                            }
                            .padding(.horizontal, 12).padding(.bottom, 10)
                        }
                    }
                    .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(borderColor(watch), lineWidth: 0.75))
                }
                if engine.watches.isEmpty { emptyState }
            }
            .padding(.bottom, 40)
        }
        .scrollIndicators(.never)
    }

    private func borderColor(_ w: Watch) -> Color { w.unread ? WDStyle.accent.opacity(0.6) : (w.health == .failing ? WDStyle.danger.opacity(0.4) : WDStyle.cardStroke) }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "eye").font(.system(size: 30, weight: .light)).foregroundStyle(WDStyle.tertiary)
            Text("Watch something").font(.system(size: 15, weight: .semibold))
            Text("Track a price, wait for something to come back in stock, follow a blog, or get told when a site goes down.")
                .font(.system(size: 12)).foregroundStyle(WDStyle.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            HStack {
                ForEach(WatchPreset.allCases.prefix(3)) { preset in
                    WDButton(title: preset.title, symbol: preset.symbol, id: "ww-preset-" + preset.rawValue) { draft = WatchDraft(watch: preset.make(), isNew: true) }
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    @ViewBuilder private func actions(_ watch: Watch) -> some View {
        HStack(spacing: 6) {
            WDButton(title: "Check Now", symbol: "arrow.clockwise", id: "ww-check-" + watch.displayName) { Task { await engine.check(watch.id) } }
            WDButton(title: "Edit", symbol: "slider.horizontal.3", id: "ww-edit-" + watch.displayName) { edit(watch) }
            if let url = URL(string: watch.url) { WDButton(title: "Open Page", symbol: "safari", id: "ww-open-" + watch.displayName) { wdOpen(url) } }
            WDButton(title: watch.enabled ? "Pause" : "Resume", symbol: watch.enabled ? "pause" : "play", id: "ww-pause-" + watch.displayName) { engine.setEnabled(watch.id, !watch.enabled) }
            Spacer(minLength: 0)
        }
    }

    // MARK: Window

    private var windowBody: some View {
        HStack(alignment: .top, spacing: 10) {
            sidebar.frame(width: 300)
            if let watch = engine.watches.first(where: { $0.id == selected }) ?? engine.watches.first {
                WatchDetail(watch: watch, engine: engine, onEdit: { edit(watch) }, onDelete: { delete(watch.id) })
            } else { emptyState }
        }
        .frame(maxHeight: .infinity)
    }

    private var sidebar: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(engine.watches) { watch in
                    let isSelected = (selected ?? engine.watches.first?.id) == watch.id
                    Button { selected = watch.id; engine.markRead(watch.id) } label: {
                        HStack(spacing: 8) {
                            StatusDot(watch: watch)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(watch.displayName).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                Text(watch.host).font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if watch.unread { WDBadge(text: "changed", tint: WDStyle.accent) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isSelected ? WDStyle.accent.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("ww-watch-" + watch.displayName)
                }
            }
            .padding(3)
        }
        .scrollIndicators(.never)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
    }

    // MARK: Actions

    private func edit(_ watch: Watch) {
        draft = WatchDraft(watch: watch, headerValue: "", isNew: false, hasStoredHeader: WatchSecrets.has(watch.id))
    }

    private func save(_ d: WatchDraft) {
        if d.isNew { engine.add(d.watch, headerValue: d.headerValue); selected = d.watch.id }
        else { engine.update(d.watch, headerValue: d.headerValue.isEmpty && d.hasStoredHeader ? nil : d.headerValue) }
        draft = nil
    }

    private func delete(_ id: UUID) {
        wdConfirm(navigation, windowed: windowed, title: "Delete this watch?", message: "Its saved history and any stored header are removed.", confirmTitle: "Delete") {
            engine.remove(id); draft = nil
            if selected == id { selected = nil }
        }
    }
}

// MARK: - Rows

private struct StatusDot: View {
    let watch: Watch
    var body: some View {
        let color: Color = !watch.enabled ? WDStyle.tertiary : (watch.health == .failing ? WDStyle.danger : (watch.health == .ok ? WDStyle.good : WDStyle.tertiary))
        Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

private struct WatchRow: View {
    let watch: Watch
    let checking: Bool
    let open: Bool

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(watch: watch)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(watch.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if watch.unread { WDBadge(text: "changed", tint: WDStyle.accent) }
                    if watch.isDown { WDBadge(text: "down", tint: WDStyle.danger) }
                    if !watch.enabled { WDBadge(text: "paused", tint: .secondary) }
                }
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(watch.health == .failing ? WDStyle.danger : WDStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                if checking { ProgressView().controlSize(.small) }
                else {
                    Text(value).font(.system(size: 12.5, weight: .semibold, design: .rounded)).lineLimit(1).frame(maxWidth: 200, alignment: .trailing)
                    Text(watch.lastCheck.map { "checked " + wdRelative($0) } ?? "not checked yet").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary)
                }
            }
            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(WDStyle.tertiary).frame(width: 12)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        if watch.health == .failing, let error = watch.lastError { return error }
        if watch.unread, !watch.latestSummary.isEmpty { return watch.latestSummary }
        return "\(watch.host) · \(watch.condition.title.lowercased())"
    }

    private var value: String {
        if watch.condition == .down { return watch.isDown ? "Down" : (watch.health == .ok ? "Up" : "–") }
        guard !watch.current.isEmpty else { return "–" }
        if let n = NumberParser.parse(watch.current), watch.target == .element, !watch.current.contains("\n") { return watch.current.count < 18 ? watch.current : NumberParser.format(n) }
        let first = watch.current.split(separator: "\n").first.map(String.init) ?? watch.current
        return first.count > 28 ? String(first.prefix(28)) + "…" : first
    }
}

// MARK: - Latest change and diff

struct WatchDiffView: View {
    let parts: [DiffPart]
    var maxLines: Int?
    var collapseUnchanged = true

    var body: some View {
        let shown = collapsed()
        VStack(alignment: .leading, spacing: 0) {
            ForEach(maxLines.map { Array(shown.prefix($0)) } ?? shown) { part in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(part.kind == .added ? "+" : (part.kind == .removed ? "−" : " ")).font(.system(size: 11, weight: .bold, design: .monospaced)).frame(width: 10)
                    Text(part.text).font(.system(size: 11.5)).lineLimit(maxLines == nil ? nil : 3).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(part.kind == .added ? WDStyle.good : (part.kind == .removed ? WDStyle.danger : WDStyle.secondary))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(part.kind == .added ? WDStyle.good.opacity(0.1) : (part.kind == .removed ? WDStyle.danger.opacity(0.1) : Color.clear))
            }
            if let maxLines, shown.count > maxLines { Text("… \(shown.count - maxLines) more lines in the window").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary).padding(6) }
        }
        .padding(.vertical, 4)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityIdentifier("ww-diff")
    }

    /// Unchanged lines far from a change are folded away so the diff shows what matters.
    private func collapsed() -> [DiffPart] {
        guard collapseUnchanged else { return parts }
        var keep = Set<Int>()
        for (i, p) in parts.enumerated() where p.kind != .same { for j in max(0, i - 1)...min(parts.count - 1, i + 1) { keep.insert(j) } }
        return parts.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }
}

private struct WatchLatestChange: View {
    let watch: Watch
    var maxLines: Int?

    var body: some View {
        if watch.health == .failing, let error = watch.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(WDStyle.danger).accessibilityIdentifier("ww-error")
        } else if watch.versions.count >= 2 {
            let parts = TextDiff.compare(watch.versions[1].text, watch.versions[0].text)
            VStack(alignment: .leading, spacing: 4) {
                Text("Last change · \(watch.versions[0].date.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 11, weight: .semibold)).foregroundStyle(WDStyle.secondary)
                WatchDiffView(parts: parts, maxLines: maxLines)
            }
        } else {
            Text(watch.current.isEmpty ? "Waiting for the first reading." : "No change yet. Current reading:\n" + String(watch.current.prefix(240)))
                .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary)
        }
    }
}

// MARK: - Detail (window)

private struct WatchDetail: View {
    let watch: Watch
    let engine: WatchEngine
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var versionIndex = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(watch.displayName).font(.system(size: 18, weight: .semibold))
                        Text(watch.url).font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    WDButton(title: "Check Now", symbol: "arrow.clockwise", id: "ww-check") { Task { await engine.check(watch.id) } }
                    WDButton(title: "Edit", symbol: "slider.horizontal.3", id: "ww-edit", action: onEdit)
                    WDButton(title: watch.enabled ? "Pause" : "Resume", symbol: watch.enabled ? "pause" : "play", id: "ww-pause") { engine.setEnabled(watch.id, !watch.enabled) }
                    WDIconButton(symbol: "trash", label: "Delete Watch", tint: WDStyle.danger, action: onDelete)
                }
                HStack(spacing: 8) {
                    infoCard("Status", status, tint: watch.health == .failing ? WDStyle.danger : (watch.health == .ok ? WDStyle.good : nil))
                    infoCard("Watching", watch.target == .page ? "Whole page" : watch.selector)
                    infoCard("Alert when", conditionText)
                    infoCard("Checks", checksText)
                }
                if let error = watch.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(WDStyle.danger)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(WDStyle.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityIdentifier("ww-error")
                }
                VStack(alignment: .leading, spacing: 4) {
                    WDLabel("Current reading")
                    Text(watch.current.isEmpty ? "Nothing read yet." : String(watch.current.prefix(1200)))
                        .font(.system(size: 12.5)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityIdentifier("ww-current")
                }
                versions
            }
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
    }

    private var status: String {
        if !watch.enabled { return "Paused" }
        switch watch.health {
        case .unchecked: return "Not checked yet"
        case .ok: return watch.condition == .down ? "Up · \(watch.lastDurationMs ?? 0) ms" : "Working"
        case .failing: return watch.isDown ? "Down" : "Problem"
        }
    }
    private var conditionText: String {
        watch.condition.needsValue ? "\(watch.condition.title): \(watch.value)" : watch.condition.title
    }
    private var checksText: String {
        let every = intervalChoices.first { $0.0 == watch.effectiveInterval }?.1 ?? "\(watch.effectiveInterval) min"
        let next = engine.nextCheck(for: watch).map { $0 <= Date() ? "due now" : "next " + $0.formatted(date: .omitted, time: .shortened) } ?? "paused"
        return "Every \(every.lowercased()) · \(next)"
    }

    private func infoCard(_ title: String, _ value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(0.5).foregroundStyle(WDStyle.tertiary)
            Text(value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(tint ?? .primary).lineLimit(2)
        }
        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var versions: some View {
        if watch.versions.count >= 2 {
            let idx = min(versionIndex, watch.versions.count - 2)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    WDLabel("Before and after")
                    Spacer()
                    Menu {
                        ForEach(Array(watch.versions.dropLast().enumerated()), id: \.offset) { i, v in
                            Button("\(v.date.formatted(date: .abbreviated, time: .shortened)) · \(v.summary)") { versionIndex = i }
                        }
                    } label: { Text("\(watch.versions[idx].date.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 11.5)) }
                    .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("ww-version-menu")
                }
                Text(watch.versions[idx].summary).font(.system(size: 12, weight: .semibold))
                WatchDiffView(parts: TextDiff.compare(watch.versions[idx + 1].text, watch.versions[idx].text), maxLines: nil)
            }
        } else {
            Text("No changes recorded yet. When the page changes, the before and after appear here.").font(.system(size: 12)).foregroundStyle(WDStyle.secondary)
        }
    }
}

// MARK: - Editor

struct WatchEditor: View {
    @Binding var draft: WatchDraft
    let onSave: (WatchDraft) -> Void
    let onCancel: () -> Void
    let onDelete: (UUID) -> Void
    @State private var testing = false
    @State private var probe: WatchProbe?
    @State private var testError: String?
    @State private var advanced = false
    @State private var testTask: Task<Void, Never>?

    private var urlProblem: String? {
        if draft.watch.url.isEmpty { return nil }
        if case .failure(let f) = WebFetcher.validate(draft.watch.url) { return f.message }
        return nil
    }
    private var selectorProblem: String? {
        guard draft.watch.target == .element, !draft.watch.selector.isEmpty else { return nil }
        do { _ = try HTMLQuery.xpath(for: draft.watch.selector); return nil } catch { return error.localizedDescription }
    }
    private var canSave: Bool {
        guard !draft.watch.url.isEmpty, urlProblem == nil else { return false }
        if draft.watch.target == .element, draft.watch.selector.isEmpty || selectorProblem != nil { return false }
        if draft.watch.condition.needsValue, draft.watch.value.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        if draft.watch.condition.valueIsNumber, NumberParser.parse(draft.watch.value) == nil { return false }
        return true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                field("Name", hint: "Optional. Shown in alerts.") { WDField(prompt: "Running shoes", text: $draft.watch.name, identifier: "ww-name") }
                field("Web address", problem: urlProblem) { WDField(prompt: "https://example.com/product", text: $draft.watch.url, mono: true, identifier: "ww-url") }
                field("Watch") {
                    WDSegmented(options: [(WatchTarget.page, "Whole page"), (.element, "One element")], selection: $draft.watch.target, identifier: "ww-target")
                }
                if draft.watch.target == .element {
                    field("CSS selector", hint: "Right-click the thing in your browser, Inspect, and copy its selector. Examples: .price   #stock span   h1   [data-testid=\"cart-total\"]", problem: selectorProblem) {
                        WDField(prompt: ".price", text: $draft.watch.selector, mono: true, identifier: "ww-selector")
                    }
                }
                field("Alert me when") {
                    Picker("", selection: $draft.watch.condition) {
                        ForEach(WatchCondition.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityIdentifier("ww-condition")
                }
                if draft.watch.condition.needsValue {
                    field(draft.watch.condition.valueIsNumber ? "Number" : "Text", hint: draft.watch.condition.valueIsNumber ? "The first number in the watched text is compared, so $1,299.99 reads as 1299.99." : "Not case sensitive.") {
                        WDField(prompt: draft.watch.condition.valueIsNumber ? "100" : "In stock", text: $draft.watch.value, identifier: "ww-value")
                    }
                }
                field("Check every") {
                    Picker("", selection: $draft.watch.intervalMinutes) {
                        ForEach(intervalChoices.filter { draft.watch.condition == .down || $0.0 >= 5 }, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().accessibilityIdentifier("ww-interval")
                }
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Run page scripts (for pages that build themselves in the browser; slower)", isOn: $draft.watch.renderScripts).font(.system(size: 12.5))
                            .accessibilityIdentifier("ww-render")
                        field("Ignore lines matching", hint: "A regular expression. Use it to skip a clock or visitor counter that changes every time.") {
                            WDField(prompt: "Updated \\d+ minutes ago", text: $draft.watch.ignorePattern, mono: true, identifier: "ww-ignore")
                        }
                        field("Request header", hint: "For a page that needs a token. The value goes to the Keychain, and is only sent to this address.") {
                            HStack {
                                WDField(prompt: "Authorization", text: $draft.watch.headerName, identifier: "ww-header-name").frame(width: 150)
                                SecureField(draft.hasStoredHeader ? "Stored in Keychain (type to replace)" : "Value", text: $draft.headerValue).textFieldStyle(.roundedBorder)
                                    .accessibilityIdentifier("ww-header-value")
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 12.5, weight: .medium))
                testPanel
                HStack(spacing: 8) {
                    WDButton(title: draft.isNew ? "Add Watch" : "Save", prominent: true, id: "ww-save") { onSave(draft) }.disabled(!canSave)
                    WDButton(title: "Cancel", id: "ww-cancel", action: onCancel)
                    Spacer()
                    if !draft.isNew { WDButton(title: "Delete", symbol: "trash", tint: WDStyle.danger, id: "ww-delete") { onDelete(draft.watch.id) } }
                }
            }
            .padding(.bottom, 50).frame(maxWidth: 760, alignment: .leading)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field<Content: View>(_ title: String, hint: String? = nil, problem: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            WDLabel(title)
            content()
            if let problem { Label(problem, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(WDStyle.danger) }
            else if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(WDStyle.tertiary) }
        }
    }

    private var testPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                WDButton(title: testing ? "Reading…" : "Test Now", symbol: "play.circle", id: "ww-test") { runTest() }.disabled(testing || urlProblem != nil || draft.watch.url.isEmpty || selectorProblem != nil)
                Text("Reads the page once with these settings and shows what would be watched. Nothing is saved.").font(.system(size: 11)).foregroundStyle(WDStyle.tertiary)
            }
            if testing { ProgressView().controlSize(.small) }
            if let testError {
                Label(testError, systemImage: "xmark.octagon.fill").font(.system(size: 12)).foregroundStyle(WDStyle.danger)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(WDStyle.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous)).accessibilityIdentifier("ww-test-error")
            }
            if let probe {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HTTP \(probe.statusCode) · \(probe.durationMs) ms · \(probe.matches) \(draft.watch.target == .element ? (probe.matches == 1 ? "match" : "matches") : "page")")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(probe.matches == 0 ? WDStyle.danger : WDStyle.good).accessibilityIdentifier("ww-test-status")
                    if draft.watch.condition.valueIsNumber {
                        Text(NumberParser.parse(probe.text).map { "Reads as the number \(NumberParser.format($0))." } ?? "No number found in the text.")
                            .font(.system(size: 11.5)).foregroundStyle(WDStyle.secondary).accessibilityIdentifier("ww-test-number")
                    }
                    ScrollView { Text(probe.text.isEmpty ? "(nothing)" : String(probe.text.prefix(1500))).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                        .frame(maxHeight: 150)
                        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityIdentifier("ww-test-text")
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func runTest() {
        testing = true; probe = nil; testError = nil
        var w = draft.watch
        w.url = (try? WebFetcher.validate(w.url).get().absoluteString) ?? w.url
        let typed = draft.headerValue
        testTask = Task {
            do {
                // The typed header value is used for the test without being saved.
                let result = try await WatchEngine.probeWithHeader(w, typed: typed)
                await MainActor.run { probe = result; testing = false }
            } catch {
                await MainActor.run { testError = error.localizedDescription; testing = false }
            }
        }
    }
}

extension WatchEngine {
    /// Like `probe`, but a header value still being typed in the editor takes the place of the stored one.
    static func probeWithHeader(_ watch: Watch, typed: String) async throws -> WatchProbe {
        if typed.isEmpty { return try await probe(watch) }
        let url: URL
        switch WebFetcher.validate(watch.url) { case .success(let u): url = u; case .failure(let f): throw f }
        let header = watch.headerName.isEmpty ? nil : (watch.headerName, typed)
        let selector = watch.target == .element ? watch.selector : nil
        let started = Date()
        if watch.renderScripts {
            let html = try await PageRenderer.render(url, header: header)
            let e = try HTMLQuery.extract(text: html, selector: selector)
            return WatchProbe(text: e.text, matches: e.matches, title: e.title, statusCode: 200, durationMs: Int(Date().timeIntervalSince(started) * 1000), finalURL: url.absoluteString)
        }
        let result = try await WebFetcher.fetch(url, header: header)
        let e = try HTMLQuery.extract(text: WebFetcher.decode(result.data, contentType: result.contentType), selector: selector, contentType: result.contentType)
        return WatchProbe(text: e.text, matches: e.matches, title: e.title, statusCode: result.statusCode, durationMs: result.durationMs, finalURL: result.finalURL.absoluteString)
    }
}
