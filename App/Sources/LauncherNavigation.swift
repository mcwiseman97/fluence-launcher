import FluenceApps
import FluenceExtensions
import AppKit
import Foundation
import Observation

/// A destination pushed onto the launcher's single navigation stack. New
/// features add a case here instead of opening a window.
enum LauncherRoute: Hashable {
    case extensionCommand(ExtensionManifest, ExtensionCommand)
    case dictionary(String)
    case tool(String)
    case chat(ChatLaunch)
    /// A reminder's full details, by its identifier.
    case reminder(String)
    /// The add / edit form for a reminder.
    case reminderForm(ReminderFormSeed)
    /// A script command's run screen, by file path.
    case script(String)
    /// An Apple Shortcut's run screen, by name.
    case shortcut(String)
}

@MainActor
@Observable
final class LauncherNavigation {
    var path: [LauncherRoute] = []
    /// The size of the launcher surface, which grows for tools that need room.
    let sizing = LauncherPanelSizing()
    /// Set by the panel's owner; asks the panel to change size.
    @ObservationIgnored var resizePanel: ((NSSize) -> Void)?

    /// A short name for the screen showing, kept in the crash log's marker.
    var crashLogScreen: String {
        switch path.last {
        case .tool(let id): "tool \(id)"
        case .chat: "AI chat"
        case .extensionCommand(let manifest, _): "extension \(manifest.id)"
        case .dictionary: "dictionary"
        case .reminder, .reminderForm: "reminders"
        case .script: "script"
        case .shortcut: "shortcut"
        case nil: "launcher list"
        }
    }

    /// The room the current screen asks for.
    var preferredPanelSize: LauncherPanelSize {
        switch path.last {
        case .tool(let id): ToolRegistry.tool(id: id)?.panelSize ?? .standard
        case .chat: ToolRegistry.tool(id: "ask-ai")?.panelSize ?? .standard
        default: .standard
        }
    }
    var query = ""
    /// Bumped each time the panel is shown so the visible search field can
    /// take focus again; the hosting view outlives every show/hide.
    private(set) var focusRequest = 0

    /// Bumped each time the panel is hidden, so screens holding heavy content (decoded GIFs) can let it go.
    private(set) var hideCount = 0

    func panelDidHide() { hideCount += 1 }

    func requestFocus() {
        focusRequest += 1
    }

    /// The app whose ⌘K actions menu is open.
    var actionsTarget: ActionsTarget?
    /// Set by a favorite's ⌘K menu; the list opens that favorite and clears it.
    var openFavoriteRequest: String?
    /// Set while the uninstall confirmation is showing.
    var uninstallPlan: UninstallPlan?
    /// A yes/no question shown over the launcher. System sheets can't be used here:
    /// a sheet takes key status from the panel, which then closes itself.
    var confirmation: PendingConfirmation?

    /// A file being previewed with Quick Look over the launcher.
    var quickLookURL: URL?

    /// A tool screen's own overlay (a confirmation card) closes first on Escape. Returns true if it closed something.
    @ObservationIgnored var escapeHandler: (@MainActor () -> Bool)?

    var hasOverlay: Bool { actionsTarget != nil || uninstallPlan != nil || confirmation != nil || quickLookURL != nil }

    /// A short result message shown in the footer for a few seconds.
    private(set) var notice: String?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    func reset() {
        path.removeAll()
        query = ""
        actionsTarget = nil
        uninstallPlan = nil
        confirmation = nil
        quickLookURL = nil
        escapeHandler = nil
        notice = nil
    }

    /// Closes the topmost overlay. Returns `false` if none was open.
    func dismissOverlay() -> Bool {
        if quickLookURL != nil { quickLookURL = nil; return true }
        if let escapeHandler, escapeHandler() { return true }
        if confirmation != nil { confirmation = nil; return true }
        if uninstallPlan != nil { uninstallPlan = nil; return true }
        if actionsTarget != nil { actionsTarget = nil; return true }
        return false
    }

    func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

struct PendingConfirmation {
    var title: String
    var message: String
    var confirmTitle: String
    var action: @MainActor () -> Void
    /// When true Return cancels instead of confirming, so a held or stray key can't approve it.
    var cancelsOnReturn = false
}
