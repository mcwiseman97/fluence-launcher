import FluenceApps
import FluenceExtensions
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
    /// Set while the uninstall confirmation is showing.
    var uninstallPlan: UninstallPlan?
    /// A yes/no question shown over the launcher. System sheets can't be used here:
    /// a sheet takes key status from the panel, which then closes itself.
    var confirmation: PendingConfirmation?

    /// A file being previewed with Quick Look over the launcher.
    var quickLookURL: URL?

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
        notice = nil
    }

    /// Closes the topmost overlay. Returns `false` if none was open.
    func dismissOverlay() -> Bool {
        if quickLookURL != nil { quickLookURL = nil; return true }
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
}
