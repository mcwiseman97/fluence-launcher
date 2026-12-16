import Foundation

/// The dock's composition root. Each feature (previews, widgets, the shelf, menus, popups) is created and owned here, one
/// instance per dock, instead of being a global singleton. They are created on first use, so no feature's initialiser
/// can find another half-built. Code reaches them through the dock controller; only the settings store, the app list,
/// the window service and the key tap remain process-wide services.
@MainActor
final class FDFeatures {
    lazy var toast = FDToast()
    lazy var folderPopup = FDFolderPopup()
    lazy var statusItem = FDStatusItem()
    lazy var controlCenter = FDControlCenter()
    lazy var cardMenu = FDCardMenu()
    lazy var profileMenuTarget = ProfileMenuTarget()
    lazy var minimize = FDMinimize()
    lazy var stackState = FDStackState()
    lazy var settingsWindow = FDSettingsWindow()
    lazy var widgets = FDWidgets()
    lazy var tray = FDTray()
    lazy var previews = FDPreviews()
}
