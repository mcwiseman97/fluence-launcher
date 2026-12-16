import AppKit
import FluenceApps
import FluenceTools
import SwiftUI

extension AppEntry {
    /// The identifier results and usage use for this app.
    var launcherID: String { "app:" + id }
}

/// Things you can do to the selected app from the ⌘K menu.
enum AppAction: String, CaseIterable, Identifiable {
    case open, showInFinder, quit, restart, forceQuit, disable, showInfo, uninstall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: "Open"
        case .showInFinder: "Show in Finder"
        case .quit: "Quit App"
        case .restart: "Restart App"
        case .forceQuit: "Force Quit App"
        case .disable: "Hide App"
        case .showInfo: "Show Info in Finder"
        case .uninstall: "Uninstall"
        }
    }

    var symbol: String {
        switch self {
        case .open: "arrow.up.forward.app"
        case .showInFinder: "folder"
        case .quit: "xmark.circle"
        case .restart: "arrow.clockwise"
        case .forceQuit: "xmark.octagon"
        case .disable: "eye.slash"
        case .showInfo: "info.circle"
        case .uninstall: "trash"
        }
    }

    var isDestructive: Bool {
        switch self {
        case .forceQuit, .disable, .uninstall: true
        default: false
        }
    }

    /// Spelled out for the chip on the row.
    var chip: String {
        switch self {
        case .open: "↩"
        case .showInFinder: "⌘↩"
        case .quit: "⌘Q"
        case .restart: "⌘R"
        case .forceQuit: "⌘⌥Q"
        case .disable: "⌘⇧D"
        case .showInfo: "⌘⇧I"
        case .uninstall: "⌃X"
        }
    }

    /// `nil` for Open: plain Return already runs the highlighted row.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .open: nil
        case .showInFinder: KeyboardShortcut(.return, modifiers: .command)
        case .quit: KeyboardShortcut("q", modifiers: .command)
        case .restart: KeyboardShortcut("r", modifiers: .command)
        case .forceQuit: KeyboardShortcut("q", modifiers: [.command, .option])
        case .disable: KeyboardShortcut("d", modifiers: [.command, .shift])
        case .showInfo: KeyboardShortcut("i", modifiers: [.command, .shift])
        case .uninstall: KeyboardShortcut("x", modifiers: .control)
        }
    }

    /// Quit, restart and force quit only make sense for a running app, and
    /// uninstall is only offered for apps that can actually be deleted.
    static func available(isRunning: Bool, removability: Removability) -> [AppAction] {
        allCases.filter { action in
            switch action {
            case .quit, .restart, .forceQuit: isRunning
            case .uninstall: removability.isRemovable
            default: true
            }
        }
    }
}

/// One row of the ⌘K menu, whatever it acts on.
struct MenuAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    /// Spelled out for the chip on the row.
    let chip: String
    var isDestructive = false
    var shortcut: KeyboardShortcut?
}

extension AppAction {
    var menuAction: MenuAction {
        MenuAction(id: rawValue, title: title, symbol: symbol, chip: chip, isDestructive: isDestructive, shortcut: shortcut)
    }
}

/// Actions for results that aren't apps. ⌘↩ is the secondary action, as it is
/// for apps.
enum FallbackAction: String {
    case showDefinition, copyDefinition, openInDictionary, openURL, copyURL

    var menuAction: MenuAction {
        switch self {
        case .showDefinition:
            MenuAction(id: rawValue, title: "Show Definition", symbol: "character.book.closed", chip: "↩")
        case .copyDefinition:
            MenuAction(id: rawValue, title: "Copy Definition", symbol: "doc.on.doc", chip: "⌘↩",
                       shortcut: KeyboardShortcut(.return, modifiers: .command))
        case .openInDictionary:
            MenuAction(id: rawValue, title: "Open in Dictionary", symbol: "books.vertical", chip: "⌘O",
                       shortcut: KeyboardShortcut("o", modifiers: .command))
        case .openURL:
            MenuAction(id: rawValue, title: "Open in Browser", symbol: "safari", chip: "↩")
        case .copyURL:
            MenuAction(id: rawValue, title: "Copy URL", symbol: "doc.on.doc", chip: "⌘↩",
                       shortcut: KeyboardShortcut(.return, modifiers: .command))
        }
    }
}

/// Actions for a file or folder found by Search Files.
enum FileAction: String {
    case open, showInFinder, copyPath

    var menuAction: MenuAction {
        switch self {
        case .open:
            MenuAction(id: rawValue, title: "Open", symbol: "arrow.up.forward.app", chip: "↩")
        case .showInFinder:
            MenuAction(id: rawValue, title: "Show in Finder", symbol: "folder", chip: "⌘↩",
                       shortcut: KeyboardShortcut(.return, modifiers: .command))
        case .copyPath:
            MenuAction(id: rawValue, title: "Copy Path", symbol: "doc.on.doc", chip: "⌘⇧C",
                       shortcut: KeyboardShortcut("c", modifiers: [.command, .shift]))
        }
    }
}

/// Actions for an answer from the calculator.
enum CalculationAction: String {
    case copy, paste, copyWorking, clearHistory

    static let menu: [MenuAction] = [
        MenuAction(id: copy.rawValue, title: "Copy Result", symbol: "doc.on.doc", chip: "↩"),
        MenuAction(id: paste.rawValue, title: "Paste to Front App", symbol: "arrow.down.doc", chip: "⌘↩",
                   shortcut: KeyboardShortcut(.return, modifiers: .command)),
        MenuAction(id: copyWorking.rawValue, title: "Copy with Working", symbol: "text.alignleft", chip: "⌘⇧C",
                   shortcut: KeyboardShortcut("c", modifiers: [.command, .shift])),
        MenuAction(id: clearHistory.rawValue, title: "Clear Calculator History", symbol: "trash", chip: "", isDestructive: true),
    ]
}

/// The gear button's menu.
enum LauncherAction: String {
    case about, checkForUpdates, settings, restart, quit

    var menuAction: MenuAction {
        switch self {
        case .about:
            MenuAction(id: rawValue, title: "About Fluence Launcher", symbol: "info.circle", chip: "")
        case .checkForUpdates:
            MenuAction(id: rawValue, title: "Check for Updates…", symbol: "arrow.down.circle", chip: "")
        case .settings:
            MenuAction(id: rawValue, title: "Settings…", symbol: "gearshape", chip: "⌘,",
                       shortcut: KeyboardShortcut(",", modifiers: .command))
        case .restart:
            MenuAction(id: rawValue, title: "Restart Launcher", symbol: "arrow.clockwise", chip: "")
        case .quit:
            MenuAction(id: rawValue, title: "Quit Fluence Launcher", symbol: "power", chip: "⌘Q", isDestructive: true,
                       shortcut: KeyboardShortcut("q", modifiers: .command))
        }
    }
}

/// What the ⌘K menu is open for.
@MainActor
enum ActionsTarget: Equatable {
    case app(AppEntry)
    /// `fromDictionary` is true when the definition is already on screen.
    case define(String, fromDictionary: Bool)
    case url(URL)
    case file(FileHit)
    /// The gear button's menu.
    case launcher
    case clipboard(UUID)
    /// An answer from the calculator row.
    case calculation(InlineResult)
    /// A starred tool, command or script in the favorites ribbon.
    case favorite(id: String, title: String)

    var title: String {
        switch self {
        case .favorite(_, let title): title
        case .calculation(let result): result.display
        case .clipboard: "Clipboard item"
        case .launcher: "Fluence Launcher"
        case .file(let hit): hit.name
        case .app(let app): app.name
        case .define(let word, _): word
        case .url(let url): url.host() ?? url.absoluteString
        }
    }

    var actions: [MenuAction] {
        switch self {
        case .app(let app):
            AppAction.available(
                isRunning: AppActionRunner.runningApplication(at: app.url) != nil,
                removability: AppActionRunner.removability(of: app)
            ).map(\.menuAction)
        case .define(_, let fromDictionary):
            (fromDictionary ? [] : [FallbackAction.showDefinition.menuAction])
                + [FallbackAction.copyDefinition.menuAction, FallbackAction.openInDictionary.menuAction]
        case .url:
            [FallbackAction.openURL.menuAction, FallbackAction.copyURL.menuAction]
        case .file:
            [FileAction.open.menuAction, FileAction.showInFinder.menuAction, FileAction.copyPath.menuAction]
        case .launcher:
            (AppUpdater.shared.isAvailable ? [LauncherAction.about, .checkForUpdates, .settings, .restart, .quit] : [LauncherAction.about, .settings, .restart, .quit]).map(\.menuAction)
        case .clipboard(let id):
            ClipboardActions.entry(id).map(ClipboardActions.menu(for:)) ?? []
        case .calculation: CalculationAction.menu
        case .favorite:
            [MenuAction(id: "open", title: "Open", symbol: "arrow.up.forward.app", chip: "↩"),
             MenuAction(id: "unstar", title: "Remove from Favorites", symbol: "star.slash", chip: "⌘D",
                        shortcut: KeyboardShortcut("d", modifiers: .command))]
        }
    }
}

// MARK: - Menu

/// While the menu is open it owns the keyboard. A local key monitor sees keys
/// before the responder chain, so the arrows, Return and ⌘K drive the menu even
/// when the search field behind it still has focus (a real mouse click on the
/// gear leaves focus there), and the list underneath never moves.
@MainActor
private final class MenuKeyMonitor {
    private var monitor: Any?
    var onMove: (Int) -> Void = { _ in }
    var onReturn: () -> Void = {}
    var onClose: () -> Void = {}

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
            // Local monitors run on the main thread.
            let handled: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                switch (keyCode, modifiers) {
                case (125, []): self.onMove(1)
                case (126, []): self.onMove(-1)
                case (36, []), (76, []): self.onReturn()
                case (40, .command): self.onClose()   // ⌘K
                default: return false
                }
                return true
            }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { MainActor.assumeIsolated { stop() } }
}

struct ActionsMenu: View {
    let title: String
    let actions: [MenuAction]
    let run: (MenuAction) -> Void
    let close: () -> Void

    @FocusState private var fieldFocused: Bool
    @State private var query = ""
    @State private var selection: MenuAction.ID?
    @State private var keys = MenuKeyMonitor()

    private var visible: [MenuAction] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return actions }
        return actions.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let visible = visible

        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(visible) { action in
                            Button { run(action) } label: {
                                ActionRow(action: action, isSelected: action.id == selection)
                            }
                            .buttonStyle(.plain)
                            // Pointing at a row highlights it, like the arrow keys do.
                            .onHover { if $0 { selection = action.id } }
                            .modifier(OptionalShortcut(shortcut: action.shortcut))
                            .accessibilityLabel(action.title)
                            .accessibilityAddTraits(action.id == selection ? .isSelected : [])
                            .accessibilityIdentifier("action:" + action.id)
                            .id(action.id)
                        }
                        if visible.isEmpty {
                            Text("No matching actions")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                    }
                    .padding(8)
                }
                // Tall enough for every action today; scrolls if more are added.
                .frame(maxHeight: 330)
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.never)
                .onChange(of: selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("Search actions", text: $query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit { runSelected(in: visible) }
                    .onKeyPress(.downArrow) { move(1, in: visible) }
                    .onKeyPress(.upArrow) { move(-1, in: visible) }
                    .onKeyPress(characters: ["k"], phases: .down) { press in
                        guard press.modifiers == .command else { return .ignored }
                        close()
                        return .handled
                    }
                MenuChip(text: "⌘K")
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .frame(width: 340)
        .themedCard(radius: 24)
        .transaction { $0.animation = nil }
        .onAppear {
            fieldFocused = true
            selection = actions.first?.id
            keys.onMove = { offset in
                let visible = self.visible
                if let index = visible.firstIndex(where: { $0.id == self.selection }) {
                    self.selection = visible[min(max(index + offset, 0), visible.count - 1)].id
                } else {
                    self.selection = visible.first?.id
                }
            }
            keys.onReturn = { runSelected(in: self.visible) }
            keys.onClose = close
            keys.start()
            // A mouse click on the gear can finish after this appears and give
            // focus back to the search field, so claim it once more.
            Task {
                try? await Task.sleep(for: .milliseconds(60))
                fieldFocused = true
            }
        }
        .onDisappear { keys.stop() }
        .onChange(of: visible.map(\.id)) { _, ids in
            if !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions for \(title)")
    }

    private func runSelected(in visible: [MenuAction]) {
        guard let action = visible.first(where: { $0.id == selection }) ?? visible.first else { return }
        run(action)
    }

    private func move(_ offset: Int, in visible: [MenuAction]) -> KeyPress.Result {
        guard let index = visible.firstIndex(where: { $0.id == selection }) else { return .ignored }
        selection = visible[min(max(index + offset, 0), visible.count - 1)].id
        return .handled
    }
}

private struct OptionalShortcut: ViewModifier {
    let shortcut: KeyboardShortcut?

    func body(content: Content) -> some View {
        if let shortcut { content.keyboardShortcut(shortcut) } else { content }
    }
}

private struct ActionRow: View {
    let action: MenuAction
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: action.symbol)
                .frame(width: 22)
            Text(action.title)
            Spacer(minLength: 8)
            if !action.chip.isEmpty {
                MenuChip(text: action.chip)
            }
        }
        .foregroundStyle(action.isDestructive ? AnyShapeStyle(Theme.active.id == .current ? Color.red : Theme.active.danger)
                         : (Theme.active.id == .current ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.active.ink)))
        .padding(.horizontal, 10)
        .frame(height: 34)
        .contentShape(.rect)
        .background { if isSelected { SelectionHighlight(cornerRadius: 12) } }
    }
}

// MARK: - Uninstall confirmation

struct UninstallConfirmView: View {
    let plan: UninstallPlan
    let isRunning: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Uninstall \(plan.name)?")
                .font(.headline)
            Text(isRunning
                 ? "\(plan.name) is running and will be quit first. These items will be moved to the Trash:"
                 : "These items will be moved to the Trash:")
                .font(.callout)
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(plan.items, id: \.path) { url in
                        Label((url.path as NSString).abbreviatingWithTildeInPath, systemImage: url == plan.app ? "app" : "doc")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityLabel((url.path as NSString).abbreviatingWithTildeInPath)
                            .accessibilityIdentifier("remove:" + url.path)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 130)

            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .themedButton()
                    .accessibilityIdentifier("uninstall-cancel")
                Button("Move to Trash", action: confirm)
                    .themedButton(prominent: true)
                    .tint(.red)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("uninstall-confirm")
            }
        }
        .padding(16)
        .frame(width: 420)
        .themedCard(radius: 24)
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Confirm uninstall of \(plan.name)")
    }
}

// MARK: - Running the actions

@MainActor
struct AppActionRunner {
    let navigation: LauncherNavigation
    let usage: UsageStore
    let appIndex: AppIndex
    let dismiss: () -> Void
    var openSettings: () -> Void = {}

    static func runningApplication(at url: URL) -> NSRunningApplication? {
        let target = url.resolvingSymlinksInPath().path
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.resolvingSymlinksInPath().path == target
        }
    }

    static func removability(of app: AppEntry) -> Removability {
        AppRemoval.removability(of: app.url, protectedBundleIdentifiers: Set([Bundle.main.bundleIdentifier].compactMap { $0 }))
    }

    func run(_ action: MenuAction, target: ActionsTarget) {
        switch target {
        case .app(let app):
            if let action = AppAction(rawValue: action.id) { run(action, on: app) }
        case .define(let word, _):
            guard let action = FallbackAction(rawValue: action.id) else { return }
            navigation.actionsTarget = nil
            switch action {
            case .showDefinition:
                navigation.path.append(.dictionary(word))
            case .copyDefinition:
                copyDefinition(of: word)
                dismiss()
            case .openInDictionary:
                if let url = URL(string: "dict://" + (word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word)) {
                    NSWorkspace.shared.open(url)
                }
                dismiss()
            default: break
            }
        case .clipboard(let id):
            navigation.actionsTarget = nil
            ClipboardActions.run(action.id, on: id, dismiss: dismiss)
        case .calculation(let result):
            guard let action = CalculationAction(rawValue: action.id) else { return }
            navigation.actionsTarget = nil
            if action == .clearHistory { CalculatorHistory.clear(); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(action == .copyWorking ? result.equation : result.copyText, forType: .string)
            CalculatorHistory.record(result)
            if action == .paste { _ = ClipboardActions.sendPasteKeystroke() }
            dismiss()
        case .favorite(let id, _):
            navigation.actionsTarget = nil
            if action.id == "unstar" { usage.toggleFavorite(id) } else if action.id == "open" { navigation.openFavoriteRequest = id }
        case .launcher:
            guard let action = LauncherAction(rawValue: action.id) else { return }
            navigation.actionsTarget = nil
            switch action {
            case .about:
                dismiss()
                AppDelegate.shared?.showAbout()
            case .checkForUpdates:
                dismiss()
                AppUpdater.shared.checkForUpdates()
            case .settings:
                dismiss()
                openSettings()
                AppDelegate.bringToFront()
            case .restart:
                AppDelegate.shared?.restart()
            case .quit:
                NSApp.terminate(nil)
            }
        case .file(let hit):
            guard let action = FileAction(rawValue: action.id) else { return }
            navigation.actionsTarget = nil
            switch action {
            case .open:
                NSWorkspace.shared.open(hit.url)
            case .showInFinder:
                NSWorkspace.shared.activateFileViewerSelecting([hit.url])
            case .copyPath:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hit.url.path, forType: .string)
            }
            dismiss()
        case .url(let url):
            guard let action = FallbackAction(rawValue: action.id) else { return }
            navigation.actionsTarget = nil
            switch action {
            case .openURL:
                WebOpener.open(url)
                dismiss()
            case .copyURL:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                dismiss()
            default: break
            }
        }
    }

    /// Copies the definition as readable text.
    func copyDefinition(of word: String) {
        guard let entry = DictionaryLookup.entry(for: word) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.plainText, forType: .string)
    }

    func run(_ action: AppAction, on app: AppEntry) {
        let running = Self.runningApplication(at: app.url)
        switch action {
        case .open:
            usage.recordLaunch(id: app.launcherID, query: navigation.query)
            NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
            dismiss()
        case .showInFinder:
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
            dismiss()
        case .quit:
            running?.terminate()
            dismiss()
        case .restart:
            let url = app.url
            running?.terminate()
            Task {
                if let running { await Self.waitForExit(running) }
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            dismiss()
        case .forceQuit:
            running?.forceTerminate()
            dismiss()
        case .disable:
            navigation.actionsTarget = nil
            let id = app.launcherID, name = app.name
            navigation.confirmation = PendingConfirmation(
                title: "Hide \u{201C}\(name)\u{201D} from the launcher?",
                message: "It stops appearing in search. The app itself isn't touched. Bring it back any time in Settings → Apps & Search → Hidden apps.",
                confirmTitle: "Hide App",
                action: { [usage, navigation] in
                    usage.setDisabled(id, true)
                    navigation.show("\(name) is hidden from the launcher. Restore it in Settings → Apps & Search → Hidden apps.")
                })
        case .showInfo:
            Self.showInfo(for: app.url)
            dismiss()
        case .uninstall:
            navigation.actionsTarget = nil
            navigation.uninstallPlan = Uninstaller.plan(for: app.url)
        }
    }

    func confirmUninstall(_ plan: UninstallPlan) {
        navigation.uninstallPlan = nil
        let id = AppEntry(name: plan.name, url: plan.app).launcherID
        Task {
            if let running = Self.runningApplication(at: plan.app) {
                running.terminate()
                await Self.waitForExit(running)
                if !running.isTerminated {
                    navigation.show("\(plan.name) is still running, so nothing was removed.")
                    return
                }
            }
            let result = await Task.detached { Uninstaller.perform(plan) }.value
            await appIndex.reload()
            if result.appRemoved { usage.forget(id) }
            if result.isComplete {
                let extra = result.trashed.count - 1
                navigation.show("Moved \(plan.name)\(extra > 0 ? " and \(extra) related file\(extra == 1 ? "" : "s")" : "") to the Trash.")
            } else {
                let first = result.failures.first.map { "\(($0.url.path as NSString).abbreviatingWithTildeInPath): \($0.message)" } ?? ""
                navigation.show("Couldn't finish removing \(plan.name). \(first)")
            }
        }
    }

    private static func waitForExit(_ app: NSRunningApplication, seconds: Double = 5) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !app.isTerminated, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Opens Finder's Get Info window. Needs the user's permission to control
    /// Finder the first time.
    private static func showInfo(for url: URL) {
        let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = NSAppleScript(source: """
        tell application "Finder"
            open information window of (POSIX file "\(path)" as alias)
            activate
        end tell
        """)
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error { NSLog("Show Info failed: %@", error) }
    }
}

/// The small key chip in the actions menu ("⌘K", "⌫").
private struct MenuChip: View {
    let text: String

    var body: some View {
        let theme = Theme.active
        if theme.id == .current {
            Text(text)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .rect(cornerRadius: 5))
                .foregroundStyle(.secondary)
        } else {
            HintChip { Text(text).font(theme.hintFont) }
        }
    }
}
