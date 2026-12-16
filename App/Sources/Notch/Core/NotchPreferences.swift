import Foundation
import Observation

extension KeyedDecodingContainer {
    /// A stored value, or `fallback` when it is missing or no longer decodes. Settings saved by an older build keep
    /// every field they still share with this one instead of resetting.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

/// Which screen the notch lives on.
enum NotchDisplayChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The built-in display when it has a notch, else the main display.
    case automatic
    case main
    /// Follows the pointer to whichever display it is on.
    case pointer

    var id: String { rawValue }
}

enum NotchVisualizerStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case bars, spectrum, off
    var id: String { rawValue }
}

enum NotchLauncherLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case icons, list, paged
    var id: String { rawValue }
}

enum NotchTemperatureUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, celsius, fahrenheit
    var id: String { rawValue }
}

/// How one display's resting notch or pill is fine-tuned, in points.
struct NotchAlignment: Codable, Equatable, Sendable {
    var width: Double = 0
    var height: Double = 0
    var center: Double = 0
    /// Pills only: how far the pill floats below the top edge of the screen. Unset centers it in the menu bar band.
    var vertical: Double?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotchAlignment()
        width = c.value(.width, d.width)
        height = c.value(.height, d.height)
        center = c.value(.center, d.center)
        vertical = (try? c.decodeIfPresent(Double.self, forKey: .vertical)) ?? nil
    }

    mutating func clamp() {
        width = min(max(width, -100), 100)
        height = min(max(height, -12), 12)
        center = min(max(center, -200), 200)
        vertical = vertical.map { min(max($0, 0), 80) }
    }
}

/// Everything about the notch that is the same whichever profile is active. Saved as one JSON value in the defaults.
struct NotchSettingsData: Codable, Equatable, Sendable {
    // Presentation
    var enabled = true
    var display = NotchDisplayChoice.automatic
    /// On displays without a notch, show a small pill at the top center when there is nothing to report.
    var idlePillOnFlatDisplays = true
    var openOnHover = false
    var hoverDelay = 0.18
    var collapseWhenPointerLeaves = true
    var peekTransportOnHover = true
    var hideFromScreenCapture = true
    var showActivitiesInStrip = true
    var snoozeMinutes = 30
    var haptics = true

    // Alignment: fine-tunes where the resting notch sits, in points.
    var notchWidthAdjust: Double = 0
    var notchHeightAdjust: Double = 0
    var notchCenterOffset: Double = 0
    /// Displays without a camera housing get a floating pill instead of a drawn notch.
    var pillOnFlatDisplays = true
    /// Alignment per display (keyed by the display's UUID). Displays with a camera housing keep using the three
    /// fields above until they are given an entry of their own.
    var displayAlignments: [String: NotchAlignment] = [:]

    // Look
    var theme = NotchTheme.liquidGlass
    var glassTint = NotchGlassTint.none

    // Media
    /// "" follows what's playing; "lofi", or a player's bundle id, pins the media page to it.
    var mediaSource = NotchPlayerSource.musicPop
    var visualizer = NotchVisualizerStyle.bars
    /// Draw the visualizer from the playing app's real audio (needs the audio recording permission Audio Matrix uses).
    var liveAudioVisualizer = true
    var artworkGradient = true

    // Weather
    var weatherPlaceName = ""
    var weatherLatitude: Double?
    var weatherLongitude: Double?
    var weatherUsesCurrentLocation = false
    var temperatureUnit = NotchTemperatureUnit.automatic

    // Pomodoro
    var pomodoroWorkMinutes = 25
    var pomodoroShortBreakMinutes = 5
    var pomodoroLongBreakMinutes = 15
    var pomodoroCyclesBeforeLongBreak = 4
    var pomodoroAutoStartBreaks = true
    var pomodoroAutoStartWork = false
    var pomodoroSound = true
    var pomodoroFullScreenOverlay = true

    // Health
    var waterGoal = 8
    var breakGoal = 6
    var mindfulGoalMinutes = 10
    /// An unbroken stretch away from the keyboard at least this long counts as a break.
    var breakMinimumMinutes = 5
    var eyeBreaksEnabled = true
    var eyeBreakIntervalMinutes = 20
    var eyeBreakSeconds = 20

    // Day progress
    var wakeMinutes = 7 * 60
    var bedtimeMinutes = 23 * 60

    // Daily Report
    /// When the report turns from the morning briefing into the evening recap, in minutes after midnight (4 PM).
    var reportEveningMinutes = 16 * 60
    /// Reads each morning's and evening's report aloud the first time the page opens.
    var reportReadAloud = false

    // To do
    var todoTrashDays = 30
    var todoListID = ""
    /// Whether To Do shows its Kanban board, and which board.
    var todoBoardMode = false
    var todoBoardName = ""

    // Focus
    /// Shortcuts (from the Shortcuts app) that turn a Focus on and off. macOS lets no app set Focus directly.
    var focusOnShortcut = ""
    var focusOffShortcut = ""
    var focusDuringPomodoro = false
    var focusDuringEvents = false

    // Notifications
    var captureSystemNotifications = true
    var notificationHistoryLimit = 60

    // Messages
    /// Read texts from Messages (needs Full Disk Access) to show and answer them in the notch.
    var messagesEnabled = true
    var messagesLiveActivity = true

    // AI usage
    /// Show Claude and ChatGPT usage beside the notch while a coding session is running.
    var showAIUsageWhileBuilding = true
    /// Tokens in a 5-hour block you want to stay under for Claude; 0 shows the count without a bar.
    var claudeBlockBudget = 0
    /// Tokens in a week you want to stay under for Claude; 0 uses what your last weekly limit hit measured.
    var claudeWeekBudget = 0
    /// When the Claude windows reset, read off its usage panel (0 = unknown). See `AIUsageMonitor.sync`.
    var claudeSessionResetsAt: Double = 0
    var claudeWeekResetsAt: Double = 0

    // Developer
    var gitRepositories: [String] = []
    var bitbucketWorkspace = ""
    var bitbucketUsername = ""
    var translationTarget = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotchSettingsData()
        enabled = c.value(.enabled, d.enabled)
        display = c.value(.display, d.display)
        idlePillOnFlatDisplays = c.value(.idlePillOnFlatDisplays, d.idlePillOnFlatDisplays)
        openOnHover = c.value(.openOnHover, d.openOnHover)
        hoverDelay = c.value(.hoverDelay, d.hoverDelay)
        collapseWhenPointerLeaves = c.value(.collapseWhenPointerLeaves, d.collapseWhenPointerLeaves)
        peekTransportOnHover = c.value(.peekTransportOnHover, d.peekTransportOnHover)
        hideFromScreenCapture = c.value(.hideFromScreenCapture, d.hideFromScreenCapture)
        showActivitiesInStrip = c.value(.showActivitiesInStrip, d.showActivitiesInStrip)
        snoozeMinutes = c.value(.snoozeMinutes, d.snoozeMinutes)
        haptics = c.value(.haptics, d.haptics)
        notchWidthAdjust = c.value(.notchWidthAdjust, d.notchWidthAdjust)
        notchHeightAdjust = c.value(.notchHeightAdjust, d.notchHeightAdjust)
        notchCenterOffset = c.value(.notchCenterOffset, d.notchCenterOffset)
        pillOnFlatDisplays = c.value(.pillOnFlatDisplays, d.pillOnFlatDisplays)
        displayAlignments = c.value(.displayAlignments, d.displayAlignments)
        theme = c.value(.theme, d.theme)
        glassTint = c.value(.glassTint, d.glassTint)
        mediaSource = c.value(.mediaSource, d.mediaSource)
        visualizer = c.value(.visualizer, d.visualizer)
        liveAudioVisualizer = c.value(.liveAudioVisualizer, d.liveAudioVisualizer)
        artworkGradient = c.value(.artworkGradient, d.artworkGradient)
        weatherPlaceName = c.value(.weatherPlaceName, d.weatherPlaceName)
        weatherLatitude = c.value(.weatherLatitude, d.weatherLatitude)
        weatherLongitude = c.value(.weatherLongitude, d.weatherLongitude)
        weatherUsesCurrentLocation = c.value(.weatherUsesCurrentLocation, d.weatherUsesCurrentLocation)
        temperatureUnit = c.value(.temperatureUnit, d.temperatureUnit)
        pomodoroWorkMinutes = c.value(.pomodoroWorkMinutes, d.pomodoroWorkMinutes)
        pomodoroShortBreakMinutes = c.value(.pomodoroShortBreakMinutes, d.pomodoroShortBreakMinutes)
        pomodoroLongBreakMinutes = c.value(.pomodoroLongBreakMinutes, d.pomodoroLongBreakMinutes)
        pomodoroCyclesBeforeLongBreak = c.value(.pomodoroCyclesBeforeLongBreak, d.pomodoroCyclesBeforeLongBreak)
        pomodoroAutoStartBreaks = c.value(.pomodoroAutoStartBreaks, d.pomodoroAutoStartBreaks)
        pomodoroAutoStartWork = c.value(.pomodoroAutoStartWork, d.pomodoroAutoStartWork)
        pomodoroSound = c.value(.pomodoroSound, d.pomodoroSound)
        pomodoroFullScreenOverlay = c.value(.pomodoroFullScreenOverlay, d.pomodoroFullScreenOverlay)
        waterGoal = c.value(.waterGoal, d.waterGoal)
        breakGoal = c.value(.breakGoal, d.breakGoal)
        mindfulGoalMinutes = c.value(.mindfulGoalMinutes, d.mindfulGoalMinutes)
        breakMinimumMinutes = c.value(.breakMinimumMinutes, d.breakMinimumMinutes)
        eyeBreaksEnabled = c.value(.eyeBreaksEnabled, d.eyeBreaksEnabled)
        eyeBreakIntervalMinutes = c.value(.eyeBreakIntervalMinutes, d.eyeBreakIntervalMinutes)
        eyeBreakSeconds = c.value(.eyeBreakSeconds, d.eyeBreakSeconds)
        wakeMinutes = c.value(.wakeMinutes, d.wakeMinutes)
        bedtimeMinutes = c.value(.bedtimeMinutes, d.bedtimeMinutes)
        reportEveningMinutes = c.value(.reportEveningMinutes, d.reportEveningMinutes)
        reportReadAloud = c.value(.reportReadAloud, d.reportReadAloud)
        todoTrashDays = c.value(.todoTrashDays, d.todoTrashDays)
        todoListID = c.value(.todoListID, d.todoListID)
        todoBoardMode = c.value(.todoBoardMode, d.todoBoardMode)
        todoBoardName = c.value(.todoBoardName, d.todoBoardName)
        focusOnShortcut = c.value(.focusOnShortcut, d.focusOnShortcut)
        focusOffShortcut = c.value(.focusOffShortcut, d.focusOffShortcut)
        focusDuringPomodoro = c.value(.focusDuringPomodoro, d.focusDuringPomodoro)
        focusDuringEvents = c.value(.focusDuringEvents, d.focusDuringEvents)
        captureSystemNotifications = c.value(.captureSystemNotifications, d.captureSystemNotifications)
        notificationHistoryLimit = c.value(.notificationHistoryLimit, d.notificationHistoryLimit)
        messagesEnabled = c.value(.messagesEnabled, d.messagesEnabled)
        messagesLiveActivity = c.value(.messagesLiveActivity, d.messagesLiveActivity)
        showAIUsageWhileBuilding = c.value(.showAIUsageWhileBuilding, d.showAIUsageWhileBuilding)
        claudeBlockBudget = c.value(.claudeBlockBudget, d.claudeBlockBudget)
        claudeWeekBudget = c.value(.claudeWeekBudget, d.claudeWeekBudget)
        claudeSessionResetsAt = c.value(.claudeSessionResetsAt, d.claudeSessionResetsAt)
        claudeWeekResetsAt = c.value(.claudeWeekResetsAt, d.claudeWeekResetsAt)
        gitRepositories = c.value(.gitRepositories, d.gitRepositories)
        bitbucketWorkspace = c.value(.bitbucketWorkspace, d.bitbucketWorkspace)
        bitbucketUsername = c.value(.bitbucketUsername, d.bitbucketUsername)
        translationTarget = c.value(.translationTarget, d.translationTarget)
    }

    /// Keeps every number inside the range its control offers, whatever was stored.
    mutating func clamp() {
        hoverDelay = min(max(hoverDelay, 0), 1.5)
        notchWidthAdjust = min(max(notchWidthAdjust, -100), 100)
        notchHeightAdjust = min(max(notchHeightAdjust, -12), 12)
        notchCenterOffset = min(max(notchCenterOffset, -200), 200)
        for key in displayAlignments.keys { displayAlignments[key]?.clamp() }
        snoozeMinutes = min(max(snoozeMinutes, 1), 24 * 60)
        pomodoroWorkMinutes = min(max(pomodoroWorkMinutes, 1), 180)
        pomodoroShortBreakMinutes = min(max(pomodoroShortBreakMinutes, 1), 60)
        pomodoroLongBreakMinutes = min(max(pomodoroLongBreakMinutes, 1), 120)
        pomodoroCyclesBeforeLongBreak = min(max(pomodoroCyclesBeforeLongBreak, 1), 12)
        waterGoal = min(max(waterGoal, 1), 30)
        breakGoal = min(max(breakGoal, 1), 30)
        mindfulGoalMinutes = min(max(mindfulGoalMinutes, 1), 240)
        breakMinimumMinutes = min(max(breakMinimumMinutes, 1), 60)
        eyeBreakIntervalMinutes = min(max(eyeBreakIntervalMinutes, 5), 120)
        eyeBreakSeconds = min(max(eyeBreakSeconds, 5), 120)
        wakeMinutes = min(max(wakeMinutes, 0), 24 * 60 - 1)
        bedtimeMinutes = min(max(bedtimeMinutes, 0), 24 * 60 - 1)
        reportEveningMinutes = min(max(reportEveningMinutes, 60), 23 * 60)
        todoTrashDays = [1, 7, 30, 90].contains(todoTrashDays) ? todoTrashDays : 30
        notificationHistoryLimit = min(max(notificationHistoryLimit, 10), 500)
        gitRepositories = Array(gitRepositories.prefix(30))
        claudeBlockBudget = min(max(claudeBlockBudget, 0), 500_000_000)
        claudeWeekBudget = min(max(claudeWeekBudget, 0), 5_000_000_000)
    }
}

/// The live notch settings. Views read and write `data`; every change is saved and announced at once.
@MainActor
@Observable
final class NotchPreferences {
    static let shared = NotchPreferences()
    static let storageKey = "notchSettings"

    var data: NotchSettingsData {
        didSet {
            guard data != oldValue else { return }
            var clamped = data
            clamped.clamp()
            if clamped != data { data = clamped; return }
            save()
            NotchDisplays.preferencesChanged(from: oldValue)
        }
    }

    private init() {
        var loaded = UserDefaults.standard.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(NotchSettingsData.self, from: $0) } ?? NotchSettingsData()
        loaded.clamp()
        // MusicPop became the default player: settings saved before that move to it once, and later choices stick.
        let migrated = "notchMusicPopDefaultApplied"
        let migrate = !UserDefaults.standard.bool(forKey: migrated)
        if migrate { loaded.mediaSource = NotchPlayerSource.musicPop }
        data = loaded
        if migrate {
            save()
            UserDefaults.standard.set(true, forKey: migrated)
        }
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(data) { UserDefaults.standard.set(encoded, forKey: Self.storageKey) }
    }

    func reset() { data = NotchSettingsData() }

    /// The alignment in force for a display. A display with a camera housing and no entry of its own uses the
    /// original three global fields, so nothing moves for anyone who never opens the pill setting.
    func alignment(forDisplay key: String, isPill: Bool) -> NotchAlignment {
        if let own = data.displayAlignments[key] { return own }
        var result = NotchAlignment()
        if !isPill {
            result.width = data.notchWidthAdjust
            result.height = data.notchHeightAdjust
            result.center = data.notchCenterOffset
        }
        return result
    }

    func setAlignment(_ alignment: NotchAlignment, forDisplay key: String) {
        data.displayAlignments[key] = alignment
    }

    /// Whether the notch's windows are left out of screen capture. `--notch-capturable` lets a test run photograph them.
    var excludesFromCapture: Bool {
        // A pinned dashboard is one the user is deliberately showing, so it can always be screenshotted.
        data.hideFromScreenCapture && !NotchDisplays.anyPinned && !CommandLine.arguments.contains("--notch-capturable")
    }
}
