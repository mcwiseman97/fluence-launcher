import FluenceApps
import FluenceExtensions
import FluenceTools
import SwiftUI

struct LauncherView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(ExtensionManager.self) private var extensions
    @Environment(AppIndex.self) private var appIndex
    @Environment(UsageStore.self) private var usage
    @Environment(\.openWindow) private var openWindow
    private var appearance = AppearanceStorage()
    /// Changing the theme or its color scheme rebuilds the panel's content so every view reads the new tokens.
    @AppStorage(FluenceTheme.storageKey) private var themeChoice = ThemeID.current.rawValue
    @AppStorage(ThemeAppearance.key) private var schemeChoice = ThemeAppearance.Choice.light.rawValue

    private let surface = RoundedRectangle(cornerRadius: Theme.active.panelRadius, style: .continuous)

    var body: some View {
        @Bindable var navigation = navigation

        // One container for the whole stack, so the search capsule, rows and
        // pushed destinations share a sampling region and can morph together.
        GlassEffectContainer(spacing: 12) {
            NavigationStack(path: $navigation.path) {
                LauncherRootView(dismiss: dismiss)
                    .navigationDestination(for: LauncherRoute.self) { route in
                        switch route {
                        case .extensionCommand(let manifest, let command):
                            ExtensionCommandView(manifest: manifest, command: command, dismiss: dismiss)
                        case .dictionary(let word):
                            DictionaryView(word: word, dismiss: dismiss)
                        case .tool(let id):
                            if let tool = ToolRegistry.tool(id: id) { tool.screen(dismiss) }
                        case .chat(let launch):
                            ChatView(launch: launch, dismiss: dismiss)
                        case .reminder(let id):
                            ReminderDetailScreen(id: id, dismiss: dismiss)
                        case .reminderForm(let seed):
                            ReminderFormScreen(seed: seed, dismiss: dismiss)
                        case .script(let id):
                            ScriptRunScreen(id: id, dismiss: dismiss)
                        case .shortcut(let name):
                            ShortcutRunScreen(name: name, dismiss: dismiss)
                        }
                    }
            }
            .scrollContentBackground(.hidden)
            // Above the whole stack so ⌘K works on pushed screens too.
            .overlay { quickLookOverlay }
            .overlay(alignment: .bottomTrailing) { actionsOverlay(leading: false) }
            .overlay(alignment: .bottomLeading) { actionsOverlay(leading: true) }
            .overlay(alignment: .bottomLeading) { gearButton }
            .padding(Theme.active.panelPadding)
            .panelSurface(appearance.style, in: surface)
            // Children use ConcentricRectangle to follow this outer curvature.
            .containerShape(surface)
        }
        .id(themeChoice + schemeChoice)
        .animation(.smooth, value: appearance.mode)
        .modifier(LauncherSurfaceSize(sizing: navigation.sizing))
        .padding(LauncherPanel.margin)
        .themeRoot()
        .onChange(of: navigation.path, initial: true) {
            navigation.resizePanel?(navigation.preferredPanelSize.cgSize)
            CrashLogger.shared.noteScreen(navigation.crashLogScreen)
        }
        // The menu bar icon opens Settings through this.
        .onAppear { AppDelegate.shared?.openSettingsHandler = { openWindow(id: SettingsView.windowID) } }
        .task { AppDelegate.shared?.openSettingsHandler = { openWindow(id: SettingsView.windowID) } }
    }

    /// The file preview that ⌘Y opens over the launcher.
    @ViewBuilder private var quickLookOverlay: some View {
        if let url = navigation.quickLookURL {
            QuickLookCard(url: url, close: { navigation.quickLookURL = nil })
                .padding(6)
                .transition(.opacity)
        }
    }

    /// Opens the launcher menu: About, Settings, Restart and Quit.
    private var gearButton: some View {
        Button {
            navigation.actionsTarget = navigation.actionsTarget == .launcher ? nil : .launcher
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 34)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .themedControl(.circle)
        .accessibilityLabel("Launcher menu")
        .accessibilityHint("About, Settings, Restart and Quit")
        .accessibilityIdentifier("gear-button")
        // ⌘, opens Settings from anywhere in the launcher; ⌘⇧, opens the menu.
        // Buttons rather than key handlers so they beat the menu bar's shortcuts.
        .background {
            Group {
                Button("Settings") {
                    AppActionRunner(navigation: navigation, usage: usage, appIndex: appIndex, dismiss: dismiss,
                                    openSettings: { openWindow(id: SettingsView.windowID) })
                        .run(LauncherAction.settings.menuAction, target: .launcher)
                }
                .keyboardShortcut(",", modifiers: .command)
                Button("Launcher Menu") { navigation.actionsTarget = .launcher }
                    .keyboardShortcut(",", modifiers: [.command, .shift])
            }
            .disabled(navigation.hasOverlay)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func actionsOverlay(leading: Bool) -> some View {
        let runner = AppActionRunner(navigation: navigation, usage: usage, appIndex: appIndex, dismiss: dismiss,
                                     openSettings: { openWindow(id: SettingsView.windowID) })
        if leading != (navigation.actionsTarget == .launcher) {
            EmptyView()
        } else if let question = navigation.confirmation {
            ConfirmCard(
                question: question,
                confirm: { navigation.confirmation = nil; question.action() },
                cancel: { navigation.confirmation = nil }
            )
            .padding(.bottom, 26)
        } else if let plan = navigation.uninstallPlan {
            UninstallConfirmView(
                plan: plan,
                isRunning: AppActionRunner.runningApplication(at: plan.app) != nil,
                confirm: { runner.confirmUninstall(plan) },
                cancel: { navigation.uninstallPlan = nil }
            )
            .padding(.bottom, 26)
        } else if let target = navigation.actionsTarget {
            ActionsMenu(
                title: target.title,
                actions: target.actions,
                run: { runner.run($0, target: target) },
                close: { navigation.actionsTarget = nil }
            )
            // Sits just above the gear, or above the footer for other menus.
            .padding(.bottom, leading ? 42 : 26)
        }
    }
}

// MARK: - Root

/// One entry in the root results list. Identity comes from the app's path or
/// the extension's identifier, never from list position, so a keystroke that
/// keeps a result keeps its view.
enum LauncherResult: Identifiable, Hashable {
    case app(AppEntry)
    case command(ExtensionManifest, ExtensionCommand)
    /// Fallbacks, offered only when nothing else matches.
    case define(String)
    case openURL(URL)
    /// Search the web for the typed text with the engine chosen in Settings.
    case webSearch(String)
    /// Start an AI chat with the typed text as the first question.
    case askAI(String)
    case tool(LauncherTool)
    /// A system command such as Restart Computer.
    case system(SystemCommand)
    /// An answer to arithmetic or a unit conversion typed in the search field.
    case calculation(InlineResult)
    /// A reminder that is due soon, or one whose title matches the typed text.
    case reminder(ReminderItem)
    /// "remind me to …" typed in the search field: opens the add form with the text filled in.
    case newReminder(String)
    /// A script from the Scripts folder.
    case script(ScriptCommand)
    /// One of your Apple Shortcuts, found by typing its name.
    case shortcut(String)
    /// "> command" typed in the search field: runs the command in the default terminal.
    case shell(String)

    var id: String {
        switch self {
        case .tool(let tool): "tool:" + tool.id
        case .system(let command): "system:" + command.id
        case .calculation(let result): "calc:" + result.display + "|" + result.caption
        case .reminder(let item): "reminder:" + item.id
        case .newReminder: "reminder:new"
        case .script(let command): "script:" + command.id
        case .shortcut(let name): "shortcut:" + name
        case .shell: "shell:run"
        case .app(let app): app.launcherID
        case .command(let manifest, let command):
            command.id == ExtensionCommand.defaultID ? "command:" + manifest.id : "command:\(manifest.id):\(command.id)"
        case .define(let word): "fallback:define:" + word.lowercased()
        case .openURL(let url): "fallback:url:" + url.absoluteString
        case .webSearch: "fallback:web"
        case .askAI: "fallback:ai"
        }
    }

    /// What ⌘K opens for this result; extension commands have no actions yet.
    var actionsTarget: ActionsTarget? {
        switch self {
        case .app(let app): .app(app)
        case .define(let word): .define(word, fromDictionary: false)
        case .openURL(let url): .url(url)
        case .webSearch, .askAI: nil
        case .calculation(let result): result.copyText.isEmpty ? nil : .calculation(result)
        case .command, .tool, .system, .reminder, .newReminder, .script, .shortcut, .shell: nil
        }
    }

    /// What ⌘K opens for a starred glyph: an app's full menu, or Open / Unstar for anything else.
    var favoriteActionsTarget: ActionsTarget {
        if case .app(let app) = self { return .app(app) }
        return .favorite(id: id, title: title)
    }

    /// Whether a starred result can sit in the favorites ribbon (things you open, not answers or one-off rows).
    var ribbonEligible: Bool {
        switch self {
        case .app, .command, .tool, .system, .script: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .tool(let tool): tool.title
        case .system(let command): command.title
        case .calculation(let result): result.display
        case .reminder(let item): item.title
        case .newReminder(let text): "Add reminder: \(text)"
        case .script(let command): command.title
        case .shortcut(let name): name
        case .shell(let command): "Run in Terminal: \(command)"
        case .app(let app): app.name
        case .command(_, let command): command.name
        case .define(let word): "Define \u{201C}\(word)\u{201D}"
        case .openURL(let url): "Open " + url.absoluteString.replacingOccurrences(of: "https://", with: "")
        case .askAI(let text): "Ask AI: \(text)"
        case .webSearch(let text): "Search \(WebSearchSettings.engine.name) for \u{201C}\(text)\u{201D}"
        }
    }
}

private struct LauncherRootView: View {
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(ExtensionManager.self) private var extensions
    @Environment(AppIndex.self) private var appIndex
    @Environment(UsageStore.self) private var usage
    @FocusState private var searchFocused: Bool
    @State private var selection: LauncherResult.ID?
    /// True once the arrow keys moved the highlight for the current query. Until
    /// then the highlight follows the first result as the list settles (apps
    /// finish indexing after the panel first appears).
    @State private var userMoved = false
    @State private var selectionQuery = ""
    /// The favorites ribbon entry the keyboard is on (nil: the list has the keyboard).
    @State private var ribbonFocus: RibbonEntry?
    @State private var ribbonExpanded = false
    @State private var search = LauncherSearch()

    private static let resultLimit = 8
    /// With nothing typed the list is the user's own ordering, so it shows more.
    private static let emptyQueryLimit = 150

    /// Computed straight from the query on every keystroke: ranking the cached
    /// catalog is far cheaper than a frame, so there is no debounce and no
    /// intermediate empty state. Rows from other sources go after the ranked
    /// ones or come straight from the typed text, so nothing that arrives late
    /// pushes the top result out from under the cursor.
    private var allResults: [LauncherResult] {
        if let command = TerminalCommand.parse(navigation.query) { return [.shell(command)] }
        let isEmpty = navigation.query.trimmingCharacters(in: .whitespaces).isEmpty
        let ranked = search.results(
            for: navigation.query,
            inputs: .current(apps: appIndex, extensions: extensions, disabled: usage.snapshot.disabled),
            usage: usage.snapshot,
            limit: isEmpty ? max(Self.emptyQueryLimit, usage.snapshot.favorites.count) : Self.resultLimit
        )
        // Reminders due in the next 24 hours sit above everything when the launcher opens.
        if isEmpty {
            guard RemindersStore.shared.access == .granted, RemindersSettings.showUpcoming else { return ranked }
            return RemindersStore.shared.upcoming.prefix(5).map(LauncherResult.reminder) + ranked
        }
        // "remind me to …" starts a new reminder.
        if let quick = RemindersSettings.quickAddText(navigation.query) { return [.newReminder(quick)] + ranked }
        // Reminders whose title matches what is typed.
        let needle = navigation.query.trimmingCharacters(in: .whitespaces).lowercased()
        let matching: [LauncherResult] = needle.count >= 3 && RemindersSettings.showUpcoming && RemindersStore.shared.access == .granted
            ? RemindersStore.shared.incomplete.filter { $0.title.lowercased().contains(needle) }.prefix(3).map(LauncherResult.reminder) : []
        // An answer to arithmetic or a conversion comes first, above the matches.
        let answers = CalculatorHistory.isHistoryQuery(navigation.query)
            ? CalculatorHistory.rows : InlineMath.evaluateAll(navigation.query, ans: CalculatorHistory.lastValue)
        if !answers.isEmpty { return answers.map(LauncherResult.calculation) + ranked + matching }
        if !matching.isEmpty { return ranked + matching }
        // Fallbacks appear only when nothing matched, so they never compete
        // with (or reshuffle) real results while typing.
        guard ranked.isEmpty, !isEmpty else { return ranked }
        let text = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var fallbacks: [LauncherResult] = []
        switch FallbackClassifier.classify(navigation.query) {
        case .url(let url): fallbacks.append(.openURL(url))
        case .word(let word): if DictionaryLookup.definition(for: word) != nil { fallbacks.append(.define(word)) }
        case nil: break
        }
        // Searching the web works for any text, so it is always the last resort.
        if WebSearchSettings.engine.url(for: text) != nil { fallbacks.append(.webSearch(text)) }
        if ToolSettings.shared.isEnabled(.askAI), AISettings.shared.fallbackEnabled { fallbacks.append(.askAI(text)) }
        return fallbacks
    }

    /// With nothing typed, starred items leave the list and sit in the ribbon on the header line (sorted by name, so
    /// ⌘1–9 stays put). Typing searches everything, starred items included.
    private var layout: (list: [LauncherResult], ribbon: [LauncherResult]) {
        let all = allResults
        guard navigation.query.trimmingCharacters(in: .whitespaces).isEmpty, !usage.snapshot.favorites.isEmpty else { return (all, []) }
        let starred = usage.snapshot.favorites
        let ribbon = all.filter { starred.contains($0.id) && $0.ribbonEligible }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        guard !ribbon.isEmpty else { return (all, []) }
        let ids = Set(ribbon.map(\.id))
        return (all.filter { !ids.contains($0.id) }, ribbon)
    }

    private var results: [LauncherResult] { layout.list }

    /// Both libraries throttle themselves, so asking often is cheap.
    private func refreshSources() {
        ScriptLibrary.shared.refresh()
        if !navigation.query.isEmpty, ToolSettings.shared.isEnabled(.appleShortcuts) { ShortcutsLibrary.shared.refresh() }
    }

    var body: some View {
        @Bindable var navigation = navigation
        let layout = layout
        let results = layout.list
        let ribbon = layout.ribbon
        let hasRibbon = !ribbon.isEmpty

        VStack(spacing: 12) {
            SearchField(prompt: "Search apps and commands", text: $navigation.query)
                .focused($searchFocused)
                // Read the results when the key is pressed, not the copy captured when this view
                // last rendered: Return right after typing must act on what is on screen now.
                .onSubmit { submit() }
                .onKeyPress(.downArrow) { moveSelection(by: 1, in: self.results) }
                .onKeyPress(.upArrow) { moveSelection(by: -1, in: self.results) }
                .onKeyPress(.leftArrow) { moveRibbon(by: -1) }
                .onKeyPress(.rightArrow) { moveRibbon(by: 1) }
                .onKeyPress(.tab) { toggleRibbonFocus() }
                .onKeyPress(characters: ["d"], phases: .down) { press in commandD(press) }
                .onKeyPress(characters: ["k"], phases: .down) { press in commandK(press) }
                // ⌘1–⌘9 open the Nth favorite straight from the search field.
                .onKeyPress(characters: CharacterSet(charactersIn: "123456789"), phases: .down) { press in commandNumber(press) }

            if hasRibbon { ribbonHeader(ribbon, count: results.count) }

            resultList(results, hasRibbon: hasRibbon)

            footer(results)
        }

        .toolbar(.hidden)
        .onAppear { searchFocused = true; Task { await RemindersStore.shared.refresh() } }
        .onChange(of: navigation.query, initial: true) { refreshSources() }
        .onChange(of: navigation.focusRequest) {
            refreshSources()
            searchFocused = true
            Task { await RemindersStore.shared.refresh() }
        }
        .modifier(RibbonLifecycle(
            focusRequest: navigation.focusRequest,
            query: navigation.query,
            ribbonIDs: ribbon.map(\.id),
            openRequest: navigation.openFavoriteRequest,
            reset: { ribbonFocus = nil; ribbonExpanded = false },
            clamp: { ids in
                let entries = FavoritesRibbon.entries(count: ids.count, expanded: ribbonExpanded)
                if ids.isEmpty { ribbonFocus = nil; ribbonExpanded = false }
                else if let focus = ribbonFocus, !entries.contains(focus) { ribbonFocus = .glyph(ids.count - 1) }
            },
            openFavorite: { id in
                navigation.openFavoriteRequest = nil
                if let result = self.layout.ribbon.first(where: { $0.id == id }) { open(result) }
            }
        ))
        .onChange(of: !navigation.hasOverlay) { _, closed in
            if closed { searchFocused = true }
        }
        // Coming back from a tool screen leaves nothing focused; the search field takes it.
        .onChange(of: navigation.path.count) { _, count in
            guard count == 0 else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(60))
                searchFocused = true
            }
        }
        .onChange(of: results.map(\.id), initial: true) { _, ids in
            if navigation.query != selectionQuery {
                selectionQuery = navigation.query
                userMoved = false
            }
            if !userMoved || !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }

        // The gear or ⌘K menu has the keyboard while open: the search field lets go of focus.
        .onChange(of: navigation.hasOverlay) { _, open in
            if open { searchFocused = false }
        }
    }

    private func resultList(_ results: [LauncherResult], hasRibbon: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: the list is capped at a handful of rows, and lazy
                // realization would rebuild rows as the result set shifts.
                VStack(spacing: Theme.active.rowGap) {
                    // Resting top: the first row sits just below the fade zone.
                    Color.clear.frame(height: hasRibbon ? 8 : 14).id("list-top")
                    if Theme.active.id != .current, !results.isEmpty, !hasRibbon {
                        ThemeListLabel(text: navigation.query.isEmpty ? "Suggestions" : "Results", count: results.count)
                            .padding(.bottom, 4)
                    }
                    ForEach(results) { result in
                        Button { open(result) } label: {
                            LauncherRow(
                                icon: icon(for: result),
                                title: result.title,
                                subtitle: subtitle(for: result),
                                isSelected: result.id == selection && ribbonFocus == nil,
                                isFavorite: usage.isFavorite(result.id),
                                attention: { if case .reminder(let item) = result, item.isDueSoon { return item.dueBadge }; return nil }()
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(result.title)
                        .accessibilityValue(usage.isFavorite(result.id) ? "Favorite" : "")
                        .accessibilityAddTraits(result.id == selection && ribbonFocus == nil ? .isSelected : [])
                        .accessibilityIdentifier(result.id)
                        .id(result.id)
                    }
                }
                .padding(.horizontal, 6)
                // Rest clear of the bottom fade zone, so nothing is faded until it scrolls under it.
                .padding(.bottom, 22)
            }
            // Keep the highlighted row on screen with the least movement: no
            // anchor means it scrolls only when the row is cut off, and no
            // animation, so it snaps rather than flickers.
            .onChange(of: selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            // New query or a fresh open starts again at the top.
            .onChange(of: navigation.query) {
                proxy.scrollTo("list-top", anchor: .top)
            }
            .onChange(of: navigation.focusRequest) {
                proxy.scrollTo("list-top", anchor: .top)
            }
            .scrollIndicators(.never)
        }
        .mask(ListBottomFade(top: hasRibbon ? 8 : 18))
        .frame(maxWidth: .infinity)
        .overlay {
            if results.isEmpty, !hasRibbon {
                ThemedEmptyState(
                    symbol: navigation.query.isEmpty ? "magnifyingglass" : "questionmark.circle",
                    message: navigation.query.isEmpty ? "Type to search apps and commands" : "No results for “\(navigation.query)”"
                )
            }
        }
        // Results change on every keystroke; they must snap, not animate.
        .transaction { $0.animation = nil }
    }

    @ViewBuilder private func footer(_ results: [LauncherResult]) -> some View {
        Group {
            if let notice = navigation.notice {
                Text(notice)
                    .lineLimit(2)
                    .accessibilityIdentifier("notice")
            } else {
                // The hints follow the selected row: Return copies an answer and searches or asks for a typed
                // phrase, and those rows can't be favorites.
                let chosen = results.first { $0.id == selection }
                let transient: Bool = { switch chosen { case .calculation, .webSearch, .askAI, .shell: true; default: false } }()
                let verb: String = { switch chosen { case .calculation: "Copy"; case .webSearch: "Search"; case .askAI: "Ask"; case .shell: "Run"; default: "Open" } }()
                if let focus = ribbonFocus {
                    ribbonHints(focus)
                } else {
                HStack(spacing: 16) {
                    Label(verb, systemImage: "return")
                    if !transient {
                        Label("Favorite", systemImage: "command")
                            .labelStyle(ShortcutLabelStyle(key: "D"))
                    }
                    Label("Actions", systemImage: "command")
                        .labelStyle(ShortcutLabelStyle(key: "K"))
                }
                }
            }
        }
        .hintBar(hideable: navigation.notice == nil)
    }

    private func ribbonHeader(_ ribbon: [LauncherResult], count: Int) -> some View {
        HStack(spacing: 8) {
            ThemeListLabel(text: "Suggestions", count: count)
            FavoritesRibbon(
                items: ribbon.map { FavoriteGlyph(id: $0.id, title: $0.title, icon: icon(for: $0)) },
                focus: ribbonFocus,
                expanded: ribbonExpanded,
                open: { index in
                    let ribbon = self.layout.ribbon
                    if ribbon.indices.contains(index) { open(ribbon[index]) }
                },
                toggleMore: { ribbonExpanded.toggle() }
            )
        }
        .padding(.horizontal, 6)
        .padding(.trailing, Theme.active.rowPadH)
        .padding(.bottom, -6)
        .zIndex(2)
    }

    @ViewBuilder private func ribbonHints(_ focus: RibbonEntry) -> some View {
        HStack(spacing: 16) {
            if focus == .more {
                Label(ribbonExpanded ? "Hide" : "Show more", systemImage: "return")
            } else {
                Label("Open", systemImage: "return")
                Label("Unstar", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "D"))
                Label("Actions", systemImage: "command").labelStyle(ShortcutLabelStyle(key: "K"))
            }
            Label("Back", systemImage: "arrow.down")
        }
    }

    private func submit() {
        guard let focus = ribbonFocus else { open(results); return }
        let ribbon = layout.ribbon
        switch focus {
        case .more: ribbonExpanded.toggle()
        case .glyph(let index): if ribbon.indices.contains(index) { open(ribbon[index]) }
        }
    }

    /// ←/→ walk the ribbon while it has the keyboard; otherwise they move the text cursor as usual.
    private func moveRibbon(by offset: Int) -> KeyPress.Result {
        guard let focus = ribbonFocus else { return .ignored }
        guard navigation.actionsTarget == nil else { return .handled }
        let count = layout.ribbon.count
        // Stepping right off "+N" opens the rest and lands on the first hidden favorite.
        if focus == .more, offset > 0, !ribbonExpanded { ribbonExpanded = true }
        let entries = FavoritesRibbon.entries(count: count, expanded: ribbonExpanded)
        guard let index = entries.firstIndex(of: focus) else { return .handled }
        ribbonFocus = entries[min(max(index + offset, 0), entries.count - 1)]
        return .handled
    }

    /// Tab steps into the ribbon from the field, and back out again.
    private func toggleRibbonFocus() -> KeyPress.Result {
        guard navigation.actionsTarget == nil, !layout.ribbon.isEmpty else { return .ignored }
        if ribbonFocus == nil { ribbonFocus = .glyph(0) } else { leaveRibbon() }
        return .handled
    }

    private func leaveRibbon() {
        ribbonFocus = nil
        ribbonExpanded = false
        userMoved = true
        if let first = results.first, !results.contains(where: { $0.id == selection }) { selection = first.id }
    }

    private func unstar(_ id: String) {
        usage.toggleFavorite(id)
        // The glyph's row returns to the list; if that was the last favorite the ribbon is gone.
        if layout.ribbon.isEmpty { ribbonFocus = nil; ribbonExpanded = false }
    }

    private func commandD(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers == .command else { return .ignored }
        if case .glyph(let index)? = ribbonFocus {
            let ribbon = layout.ribbon
            if ribbon.indices.contains(index) { unstar(ribbon[index].id) }
            return .handled
        }
        guard let selection else { return .ignored }
        usage.toggleFavorite(selection)
        return .handled
    }

    private func commandK(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers == .command else { return .ignored }
        if case .glyph(let index)? = ribbonFocus {
            let ribbon = layout.ribbon
            if ribbon.indices.contains(index) { navigation.actionsTarget = ribbon[index].favoriteActionsTarget }
            return .handled
        }
        guard let target = results.first(where: { $0.id == selection })?.actionsTarget else { return .ignored }
        navigation.actionsTarget = target
        return .handled
    }

    private func commandNumber(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers == .command, navigation.actionsTarget == nil, let number = Int(press.characters) else { return .ignored }
        let ribbon = layout.ribbon
        guard ribbon.indices.contains(number - 1) else { return .ignored }
        open(ribbon[number - 1])
        return .handled
    }

    private func open(_ results: [LauncherResult]) {
        // Until the arrow keys move it, the highlight is the first result, whatever
        // `selection` still says from the previous keystroke.
        let chosen = userMoved ? (results.first(where: { $0.id == selection }) ?? results.first) : results.first
        guard let result = chosen else { return }
        open(result)
    }

    private func open(_ result: LauncherResult) {
        switch result {
        case .app(let app):
            usage.recordLaunch(id: result.id, query: navigation.query)
            NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
            dismiss()
        case .command(let manifest, let command):
            usage.recordLaunch(id: result.id, query: navigation.query)
            navigation.path.append(.extensionCommand(manifest, command))
        case .define(let word):
            navigation.path.append(.dictionary(word))
        case .openURL(let url):
            WebOpener.open(url)
            dismiss()
        case .askAI(let text):
            navigation.path.append(.chat(ChatLaunch(prompt: text)))
        case .webSearch(let text):
            if let url = WebSearchSettings.engine.url(for: text) { WebOpener.open(url) }
            dismiss()
        case .tool(let tool):
            usage.recordLaunch(id: result.id, query: navigation.query)
            if let action = tool.directAction {
                dismiss()
                // Let the launcher finish leaving before the action starts, so it isn't in the way.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { action() } }
            } else {
                navigation.path.append(tool.route)
            }
        case .system(let command):
            usage.recordLaunch(id: result.id, query: navigation.query)
            command.perform(navigation: navigation, dismiss: dismiss)
        case .reminder(let item):
            navigation.path.append(.reminder(item.id))
        case .newReminder(let text):
            navigation.path.append(.reminderForm(ReminderFormSeed(title: text)))
        case .script(let command):
            usage.recordLaunch(id: result.id, query: navigation.query)
            navigation.path.append(.script(command.id))
        case .shortcut(let name):
            usage.recordLaunch(id: result.id, query: navigation.query)
            navigation.path.append(.shortcut(name))
        case .shell(let command):
            if let failure = TerminalCommand.run(command) { navigation.show(failure) } else { dismiss() }
        case .calculation(let answer):
            guard !answer.copyText.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(answer.copyText, forType: .string)
            CalculatorHistory.record(answer)
            dismiss()
        }
    }

    private func moveSelection(by offset: Int, in results: [LauncherResult]) -> KeyPress.Result {
        // Never move the list while a menu is open on top of it.
        guard navigation.actionsTarget == nil, navigation.uninstallPlan == nil else { return .handled }
        if ribbonFocus != nil {
            if offset > 0 { leaveRibbon() }
            return .handled
        }
        // Up from the first row steps into the ribbon.
        if offset < 0, !layout.ribbon.isEmpty, results.first?.id == selection {
            ribbonFocus = .glyph(0)
            return .handled
        }
        userMoved = true
        guard let index = results.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = results[min(max(index + offset, 0), results.count - 1)].id
        return .handled
    }

    private func icon(for result: LauncherResult) -> RowIcon {
        switch result {
        case .app(let app): .image(AppIconCache.icon(for: app.url))
        case .command(let manifest, let command): .symbol(command.icon ?? manifest.icon ?? "puzzlepiece.extension")
        case .define: .symbol("character.book.closed")
        case .openURL: .symbol("safari")
        case .webSearch: .symbol("magnifyingglass")
        case .askAI: .symbol("sparkles")
        case .tool(let tool): .symbol(tool.symbol)
        case .system(let command): .symbol(command.symbol)
        case .calculation(let answer): .symbol(answer.symbol)
        case .reminder(let item): .symbol(item.isOverdue ? "exclamationmark.circle" : "checklist")
        case .newReminder: .symbol("plus.circle")
        case .script(let command): .symbol(command.icon)
        case .shortcut: .symbol("square.stack.3d.up.fill")
        case .shell: .symbol("terminal.fill")
        }
    }

    private func subtitle(for result: LauncherResult) -> String? {
        switch result {
        case .app: "Application"
        case .command(let manifest, let command): command.summary ?? manifest.summary
        case .define: "Look up in the Dictionary"
        case .openURL: "Open in your default browser"
        case .webSearch: "Search the web in your browser"
        case .askAI: "Start an AI chat with this question"
        case .tool(let tool): tool.summary
        case .system(let command): command.summary
        case .calculation(let answer): answer.caption + " · ↩ to copy"
        case .reminder(let item): item.summary
        case .newReminder: "Set the date, list and priority before saving"
        case .script(let command): command.summary.isEmpty ? "Script command" : command.summary
        case .shortcut: "Apple Shortcut"
        case .shell: "Runs in \(TerminalCommand.terminalName) · ↩ to run"
        }
    }
}

/// Keeps the ribbon's keyboard state honest: cleared when the panel reopens or the query changes, clamped when a
/// favorite goes away, and the target of "Open" from a favorite's ⌘K menu.
private struct RibbonLifecycle: ViewModifier {
    let focusRequest: Int
    let query: String
    let ribbonIDs: [String]
    let openRequest: String?
    let reset: () -> Void
    let clamp: ([String]) -> Void
    let openFavorite: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: focusRequest) { reset() }
            .onChange(of: query) { reset() }
            .onChange(of: ribbonIDs) { _, ids in clamp(ids) }
            .onChange(of: openRequest) { _, id in if let id { openFavorite(id) } }
    }
}

// MARK: - Extension destination

/// Renders an extension's declarative JSON response with native views.
private struct ExtensionCommandView: View {
    let manifest: ExtensionManifest
    let command: ExtensionCommand
    let dismiss: () -> Void

    @Environment(LauncherNavigation.self) private var navigation
    @Environment(ExtensionManager.self) private var extensions
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var response = ExtensionResponse()
    @State private var errorMessage: String?
    @State private var selection: ExtensionItem.ID?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    navigation.path.removeLast()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .themedControl(.circle)
                .accessibilityLabel("Back")

                SearchField(prompt: command.name, text: $query)
                    .focused($searchFocused)
                    .onSubmit(performSelection)
                    .onKeyPress(.downArrow) { moveSelection(by: 1) }
                    .onKeyPress(.upArrow) { moveSelection(by: -1) }
            }

            if let errorMessage {
                ContentUnavailableView("Extension Error", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Theme.active.rowGap) {
                            if let title = response.title {
                                if Theme.active.id != .current {
                                    ThemeListLabel(text: title, count: response.items.count).padding(.bottom, 4)
                                } else {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 14)
                                        .padding(.top, 2)
                                }
                            }
                            ForEach(response.items) { item in
                                Button {
                                    perform(item)
                                } label: {
                                    LauncherRow(
                                        icon: .symbol(item.icon ?? manifest.icon ?? "circle"),
                                        title: item.title,
                                        subtitle: item.subtitle,
                                        isSelected: item.id == selection
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(item.title)
                                .accessibilityAddTraits(item.id == selection ? .isSelected : [])
                                .accessibilityIdentifier("item:" + item.id)
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.top, 18)
                        .padding(.bottom, 22)
                    }
                    .onChange(of: selection) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .scrollIndicators(.never)
                }
                .mask(ListBottomFade())
            }

            // Keeps the list clear of the gear button.
            Color.clear.frame(height: 34)
        }
        .toolbar(.hidden)
        .onAppear { searchFocused = true }
        .onChange(of: navigation.focusRequest) { searchFocused = true }
        // Asks again when the query changes, and when the extension is reloaded (hot reload, update).
        .task(id: "\(query)#\(extensions.generation)") {
            do {
                let response = try await extensions.run(manifest.id, query: query, command: command.id)
                guard !Task.isCancelled else { return }
                self.response = response
                errorMessage = nil
                if !response.items.contains(where: { $0.id == selection }) { selection = response.items.first?.id }
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func performSelection() {
        guard let item = response.items.first(where: { $0.id == selection }) else { return }
        perform(item)
    }

    private func perform(_ item: ExtensionItem) {
        switch item.action {
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case .open(let url):
            // Extensions may only hand off web links, never file or app URLs.
            guard ["http", "https"].contains(url.scheme?.lowercased()) else { return }
            WebOpener.open(url)
        case nil:
            return
        }
        dismiss()
    }

    private func moveSelection(by offset: Int) -> KeyPress.Result {
        guard let index = response.items.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = response.items[min(max(index + offset, 0), response.items.count - 1)].id
        return .handled
    }
}

// MARK: - Shared pieces

enum RowIcon {
    case symbol(String)
    case image(NSImage)
}

/// Icons are looked up once per app and reused, so scrolling through results
/// while typing never waits on disk.
@MainActor
private enum AppIconCache {
    private static var icons: [URL: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        if let cached = icons[url] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)
        icons[url] = icon
        return icon
    }
}

/// Fades the first and last few points of a scrolling list to clear, so rows dissolve under the search
/// field and the footer instead of being cut off. A mask doesn't affect scrolling or hit-testing.
private struct ListBottomFade: View {
    var top: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: top)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 22)
        }
    }
}
