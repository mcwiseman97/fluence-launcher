import AppKit
import Observation
import Sparkle

/// Fluence's own updates, through Sparkle. `Scripts/release.sh` publishes each version to this repo's GitHub releases;
/// the feed and every archive are signed with the EdDSA key named in the Info.plist, and Sparkle refuses anything else.
///
/// Fluence lives in the menu bar, so an update found by the daily check never pops a window over your work: it waits as
/// a dot on the menu bar icon and a banner in the menu panel. "Check for Updates…" shows Sparkle's window straight away.
@MainActor
@Observable
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    /// Why this copy can't update itself, or nil when it can.
    private(set) var unavailableReason: String?
    /// False while Sparkle is busy with a check, a download or an install.
    private(set) var canCheck = false
    private(set) var lastChecked: Date?
    /// A newer version the daily check found, waiting to be looked at (cleared once it has been, or put off).
    private(set) var pending: Pending?
    /// The newest version the last check found, if it is newer than this one.
    private(set) var available: Pending?
    /// What went wrong on the last check, in words, or nil.
    private(set) var lastError: String?
    /// The last check that finished found nothing newer. False until one has, and after an error, so "up to date" is
    /// never claimed while a check failed or its error is still on screen.
    private(set) var confirmedUpToDate = false

    struct Pending: Equatable {
        let version: String
        let build: String
        /// Already downloaded in the background: one click installs it and relaunches Fluence.
        var downloaded = false
    }

    var automaticallyChecks = true {
        didSet { if controller?.updater.automaticallyChecksForUpdates != automaticallyChecks { controller?.updater.automaticallyChecksForUpdates = automaticallyChecks } }
    }
    /// Download new versions in the background and install them when Fluence quits.
    var automaticallyInstalls = false {
        didSet { if controller?.updater.automaticallyDownloadsUpdates != automaticallyInstalls { controller?.updater.automaticallyDownloadsUpdates = automaticallyInstalls } }
    }

    var isAvailable: Bool { unavailableReason == nil && controller != nil }
    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–" }
    var currentBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–" }

    private var controller: SPUStandardUpdaterController?
    private var observations: [NSKeyValueObservation] = []
    /// Test runs: `--updater-feed <url>` checks this feed instead of the real one, from any folder.
    private let testFeed: String? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--updater-feed"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }()

    /// Starts Sparkle, unless this copy shouldn't update itself.
    func start() {
        guard controller == nil else { return }
        if let reason = Self.reasonNotToUpdate(testFeed: testFeed) {
            unavailableReason = reason
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            unavailableReason = "Sparkle couldn't start: " + error.localizedDescription
            self.controller = nil
            return
        }
        automaticallyChecks = updater.automaticallyChecksForUpdates
        automaticallyInstalls = updater.automaticallyDownloadsUpdates
        lastChecked = updater.lastUpdateCheckDate
        canCheck = updater.canCheckForUpdates
        // Sparkle works on the main thread, so these fire there.
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
            },
            updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.lastChecked = updater.lastUpdateCheckDate }
            },
        ]
        if CommandLine.arguments.contains("--updater-check-now") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.checkForUpdates() }
        }
    }

    /// Shows Sparkle's window: the waiting update if there is one, otherwise the result of a fresh check.
    func checkForUpdates() {
        guard let controller else { return }
        lastError = nil
        AppDelegate.bringToFront()
        controller.checkForUpdates(nil)
    }

    /// Copies in a build folder, a disk image or App Translocation would replace the wrong app, or none: only the copy
    /// in an Applications folder updates itself.
    private static func reasonNotToUpdate(testFeed: String?) -> String? {
        if testFeed != nil { return nil }
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let folders = ["/Applications/", NSHomeDirectory() + "/Applications/"]
        guard folders.contains(where: { path.hasPrefix($0) }) else {
            return "Only the copy in Applications updates itself. This one is in \((path as NSString).deletingLastPathComponent)."
        }
        if (Bundle.main.infoDictionary?["SUPublicEDKey"] as? String ?? "").isEmpty {
            return "This build has no update signing key."
        }
        return nil
    }
}

// MARK: Sparkle delegates

extension AppUpdater: @preconcurrency SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { testFeed }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        available = Pending(version: item.displayVersionString, build: item.versionString)
        lastError = nil
        confirmedUpToDate = false
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        pending = nil
        available = nil
        lastError = nil
        confirmedUpToDate = true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        lastChecked = updater.lastUpdateCheckDate ?? Date()
        guard let error = error as NSError? else { return }
        // "You're up to date" and a cancel arrive as errors too; only real failures are kept.
        let quiet: Set<Int> = [Int(SUError.noUpdateError.rawValue), Int(SUError.installationCanceledError.rawValue),
                               Int(SUError.installationAuthorizeLaterError.rawValue)]
        if error.domain == SUSparkleErrorDomain, quiet.contains(error.code) { return }
        lastError = error.localizedDescription
        confirmedUpToDate = false
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let error = error as NSError
        if error.domain == SUSparkleErrorDomain, error.code == Int(SUError.noUpdateError.rawValue) { return }
        lastError = error.localizedDescription
        confirmedUpToDate = false
    }
}

extension AppUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// The daily check never opens a window by itself; the menu bar shows the update instead.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate {
            // Sparkle's window is opening; as an accessory app Fluence has to come forward for it to be seen.
            AppDelegate.bringToFront()
        } else {
            pending = Pending(version: update.displayVersionString, build: update.versionString,
                              downloaded: state.stage != .notDownloaded)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        pending = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        pending = nil
    }
}
