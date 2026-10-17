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

    private let surface = RoundedRectangle(cornerRadius: 30, style: .continuous)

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
            .padding(14)
            .glassSurface(appearance.style, in: surface)
            // Children use ConcentricRectangle to follow this outer curvature.
            .containerShape(surface)
        }
        .animation(.smooth, value: appearance.mode)
        .frame(width: LauncherPanel.contentSize.width, height: LauncherPanel.contentSize.height)
        .padding(LauncherPanel.margin)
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
        .glassEffect(.regular.interactive(), in: .circle)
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
private enum LauncherResult: Identifiable, Hashable {
    case app(AppEntry)
    case command(ExtensionManifest, ExtensionCommand, alias: String)
    /// Fallbacks, offered only when nothing else matches.
    case define(String)
    case openURL(URL)
    /// Search the web for the typed text with the engine chosen in Settings.
    case webSearch(String)
    /// Start an AI chat with the typed text as the first question.
    case askAI(String)
    /// A built-in tool, matched through one of its aliases.
    case tool(LauncherTool, alias: String)
    /// A system command such as Restart Computer, matched through one of its aliases.
    case system(SystemCommand, alias: String)
    /// An answer to arithmetic or a unit conversion typed in the search field.
    case calculation(InlineResult)
    /// A reminder that is due soon, or one whose title matches the typed text.
    case reminder(ReminderItem)
    /// "remind me to …" typed in the search field: opens the add form with the text filled in.
    case newReminder(String)
    /// A script from the Scripts folder.
    case script(ScriptCommand, alias: String)
    /// One of your Apple Shortcuts, found by typing its name.
    case shortcut(String)
    /// "> command" typed in the search field: runs the command in the default terminal.
    case shell(String)

    /// The name the ranker matches against (an alias for built-in commands).
    var rankName: String {
        if case .tool(_, let alias) = self { return alias }
        if case .system(_, let alias) = self { return alias }
        if case .command(_, _, let alias) = self { return alias }
        if case .script(_, let alias) = self { return alias }
        return title
    }

    var id: String {
        switch self {
        case .tool(let tool, _): "tool:" + tool.id
        case .system(let command, _): "system:" + command.id
        case .calculation(let result): "calc:" + result.display
        case .reminder(let item): "reminder:" + item.id
        case .newReminder: "reminder:new"
        case .script(let command, _): "script:" + command.id
        case .shortcut(let name): "shortcut:" + name
        case .shell: "shell:run"
        case .app(let app): app.launcherID
        case .command(let manifest, let command, _):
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
        case .command, .tool, .system, .calculation, .reminder, .newReminder, .script, .shortcut, .shell: nil
        }
    }

    var title: String {
        switch self {
        case .tool(let tool, _): tool.title
        case .system(let command, _): command.title
        case .calculation(let result): result.display
        case .reminder(let item): item.title
        case .newReminder(let text): "Add reminder: \(text)"
        case .script(let command, _): command.title
        case .shortcut(let name): name
        case .shell(let command): "Run in Terminal: \(command)"
        case .app(let app): app.name
        case .command(_, let command, _): command.name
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

    private static let resultLimit = 8
    /// With nothing typed the list is the user's own ordering, so it shows more.
    private static let emptyQueryLimit = 150

    /// Computed straight from the query on every keystroke: scoring a few
    /// hundred names is far cheaper than a frame, so there is no debounce and
    /// no intermediate empty state. Ordering (favorites, usage, learned picks)
    /// is part of the same pass, so results never reshuffle after appearing.
    private var results: [LauncherResult] {
        if let command = TerminalCommand.parse(navigation.query) { return [.shell(command)] }
        let isEmpty = navigation.query.trimmingCharacters(in: .whitespaces).isEmpty
        var candidates: [LauncherResult] = appIndex.apps.filter { !usage.isDisabled($0.launcherID) }.map(LauncherResult.app)
        for manifest in extensions.extensions where !usage.isDisabled("command:" + manifest.id) {
            for command in manifest.resolvedCommands {
                // With nothing typed each command is listed once, under its own name.
                let aliases = isEmpty ? [command.name] : [command.name] + (command.keywords ?? [])
                for alias in aliases { candidates.append(.command(manifest, command, alias: alias)) }
            }
        }
        for tool in ToolRegistry.tools where ToolSettings.shared.isEnabled(tool) {
            let aliases = isEmpty ? [tool.title] : tool.searchAliases
            candidates += aliases.map { LauncherResult.tool(tool, alias: $0) }
        }
        if ToolSettings.shared.isEnabled(.system) {
            for command in SystemCommand.allCases where command.isShown {
                let id = "system:" + command.id
                // Power commands stay out of the browsing list until you use or favorite one; typing finds them.
                if isEmpty, usage.snapshot.launchCounts[id, default: 0] == 0, !usage.snapshot.favorites.contains(id) { continue }
                let aliases = isEmpty ? [command.title] : command.aliases
                candidates += aliases.map { LauncherResult.system(command, alias: $0) }
            }
        }
        ScriptLibrary.shared.refresh()
        for command in ScriptLibrary.shared.commands {
            let aliases = isEmpty ? [command.title] : [command.title] + command.keywords
            candidates += aliases.map { LauncherResult.script(command, alias: $0) }
        }
        // Apple Shortcuts are found by typing their names; the full list lives in the Shortcuts tool.
        if !isEmpty, ToolSettings.shared.isEnabled(.appleShortcuts) {
            ShortcutsLibrary.shared.refresh()
            candidates += ShortcutsLibrary.shared.names.map { LauncherResult.shortcut($0) }
        }
        var seen = Set<String>()
        let ranked = ResultRanker.rank(
            query: navigation.query,
            items: candidates,
            id: \.id,
            name: \.rankName,
            usage: usage.snapshot
        )
        .filter { seen.insert($0.id).inserted }   // a command can match through several aliases
        .prefix(isEmpty ? max(Self.emptyQueryLimit, usage.snapshot.favorites.count) : Self.resultLimit)
        .map { $0 }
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
        if let answer = InlineMath.evaluate(navigation.query) { return [.calculation(answer)] + ranked + matching }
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

    var body: some View {
        @Bindable var navigation = navigation
        let results = results

        VStack(spacing: 12) {
            SearchField(prompt: "Search apps and commands", text: $navigation.query)
                .focused($searchFocused)
                // Read the results when the key is pressed, not the copy captured when this view
                // last rendered: Return right after typing must act on what is on screen now.
                .onSubmit { open(self.results) }
                .onKeyPress(.downArrow) { moveSelection(by: 1, in: self.results) }
                .onKeyPress(.upArrow) { moveSelection(by: -1, in: self.results) }
                .onKeyPress(characters: ["d"], phases: .down) { press in
                    guard press.modifiers == .command, let selection else { return .ignored }
                    usage.toggleFavorite(selection)
                    return .handled
                }
                .onKeyPress(characters: ["k"], phases: .down) { press in
                    guard press.modifiers == .command,
                          let target = results.first(where: { $0.id == selection })?.actionsTarget
                    else { return .ignored }
                    navigation.actionsTarget = target
                    return .handled
                }

            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy: the list is capped at a handful of rows, and lazy
                    // realization would rebuild rows as the result set shifts.
                    VStack(spacing: 4) {
                        // Resting top: the first row sits just below the fade zone.
                        Color.clear.frame(height: 14).id("list-top")
                        ForEach(results) { result in
                            Button { open(result) } label: {
                                LauncherRow(
                                    icon: icon(for: result),
                                    title: result.title,
                                    subtitle: subtitle(for: result),
                                    isSelected: result.id == selection,
                                    isFavorite: usage.isFavorite(result.id),
                                    attention: { if case .reminder(let item) = result, item.isDueSoon { return item.dueBadge }; return nil }()
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(result.title)
                            .accessibilityValue(usage.isFavorite(result.id) ? "Favorite" : "")
                            .accessibilityAddTraits(result.id == selection ? .isSelected : [])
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
            .mask(ListBottomFade())
            .frame(maxWidth: .infinity)
            .overlay {
                if results.isEmpty {
                    Text(navigation.query.isEmpty ? "Type to search apps and commands" : "No results for “\(navigation.query)”")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            // Results change on every keystroke; they must snap, not animate.
            .transaction { $0.animation = nil }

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
            .hintBar(hideable: navigation.notice == nil)
        }
        .toolbar(.hidden)
        .onAppear { searchFocused = true; Task { await RemindersStore.shared.refresh() } }
        .onChange(of: navigation.focusRequest) {
            searchFocused = true
            Task { await RemindersStore.shared.refresh() }
        }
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
        case .command(let manifest, let command, _):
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
        case .tool(let tool, _):
            usage.recordLaunch(id: result.id, query: navigation.query)
            if let action = tool.directAction {
                dismiss()
                // Let the launcher finish leaving before the action starts, so it isn't in the way.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { action() } }
            } else {
                navigation.path.append(tool.route)
            }
        case .system(let command, _):
            usage.recordLaunch(id: result.id, query: navigation.query)
            command.perform(navigation: navigation, dismiss: dismiss)
        case .reminder(let item):
            navigation.path.append(.reminder(item.id))
        case .newReminder(let text):
            navigation.path.append(.reminderForm(ReminderFormSeed(title: text)))
        case .script(let command, _):
            usage.recordLaunch(id: result.id, query: navigation.query)
            navigation.path.append(.script(command.id))
        case .shortcut(let name):
            usage.recordLaunch(id: result.id, query: navigation.query)
            navigation.path.append(.shortcut(name))
        case .shell(let command):
            if let failure = TerminalCommand.run(command) { navigation.show(failure) } else { dismiss() }
        case .calculation(let answer):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(answer.copyText, forType: .string)
            dismiss()
        }
    }

    private func moveSelection(by offset: Int, in results: [LauncherResult]) -> KeyPress.Result {
        // Never move the list while a menu is open on top of it.
        guard navigation.actionsTarget == nil, navigation.uninstallPlan == nil else { return .handled }
        userMoved = true
        guard let index = results.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = results[min(max(index + offset, 0), results.count - 1)].id
        return .handled
    }

    private func icon(for result: LauncherResult) -> RowIcon {
        switch result {
        case .app(let app): .image(AppIconCache.icon(for: app.url))
        case .command(let manifest, let command, _): .symbol(command.icon ?? manifest.icon ?? "puzzlepiece.extension")
        case .define: .symbol("character.book.closed")
        case .openURL: .symbol("safari")
        case .webSearch: .symbol("magnifyingglass")
        case .askAI: .symbol("sparkles")
        case .tool(let tool, _): .symbol(tool.symbol)
        case .system(let command, _): .symbol(command.symbol)
        case .calculation: .symbol("equal.circle.fill")
        case .reminder(let item): .symbol(item.isOverdue ? "exclamationmark.circle" : "checklist")
        case .newReminder: .symbol("plus.circle")
        case .script(let command, _): .symbol(command.icon)
        case .shortcut: .symbol("square.stack.3d.up.fill")
        case .shell: .symbol("terminal.fill")
        }
    }

    private func subtitle(for result: LauncherResult) -> String? {
        switch result {
        case .app: "Application"
        case .command(let manifest, let command, _): command.summary ?? manifest.summary
        case .define: "Look up in the Dictionary"
        case .openURL: "Open in your default browser"
        case .webSearch: "Search the web in your browser"
        case .askAI: "Start an AI chat with this question"
        case .tool(let tool, _): tool.summary
        case .system(let command, _): command.summary
        case .calculation(let answer): answer.caption + " · ↩ to copy"
        case .reminder(let item): item.summary
        case .newReminder: "Set the date, list and priority before saving"
        case .script(let command, _): command.summary.isEmpty ? "Script command" : command.summary
        case .shortcut: "Apple Shortcut"
        case .shell: "Runs in \(TerminalCommand.terminalName) · ↩ to run"
        }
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
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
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
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if let title = response.title {
                                Text(title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 2)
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

struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
        }
        .font(.title2)
        .padding(.horizontal, 18)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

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

struct LauncherRow: View {
    let icon: RowIcon
    let title: String
    let subtitle: String?
    let isSelected: Bool
    var isFavorite = false
    /// A short label that makes the row stand out as something to act on ("Overdue", "in 3 h").
    var attention: String?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch icon {
                case .symbol(let name): Image(systemName: name).font(.title3)
                case .image(let image): Image(nsImage: image).resizable().interpolation(.high)
                }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let attention {
                Text(attention)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange))
                    .foregroundStyle(Color.black.opacity(0.82))
                    .accessibilityHidden(true)
            }
            if isFavorite {
                Image(systemName: "star.fill")
                    .font(.callout)
                    .foregroundStyle(.yellow)
            }
            if isSelected {
                Image(systemName: "return")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        // Hierarchical styles render vibrantly over glass, keeping text
        // legible on any wallpaper.
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        // A plain shape rather than a per-row glass effect: moving the
        // selection must not re-sample or morph glass on every keystroke.
        .background {
            if isSelected { SelectionHighlight() }
        }
        // Something due soon: an orange edge and a faint orange wash, so it reads as a card apart from the apps.
        .overlay {
            if attention != nil {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.85), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .background {
            if attention != nil {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.orange.opacity(0.14))
            }
        }
    }
}

/// "⌘ D Favorite" style hint: the symbol and key, then the title.
struct ShortcutLabelStyle: LabelStyle {
    let key: String

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            Text(key)
            configuration.title
        }
    }
}


/// Fades the first and last few points of a scrolling list to clear, so rows dissolve under the search
/// field and the footer instead of being cut off. A mask doesn't affect scrolling or hit-testing.
private struct ListBottomFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 18)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 22)
        }
    }
}
