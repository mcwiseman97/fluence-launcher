import SwiftUI

/// The pages of the expanded notch. Each one is a module that can be switched off, reordered, and chosen as the page
/// the notch opens on, per profile.
enum NotchModuleID: String, Codable, CaseIterable, Identifiable, Sendable {
    case dashboard, dailyReport, media, calendar, todo, notes, pomodoro, dayProgress, screenTime, health, weather, notifications, messages, developer, wallhaven, jarvis, canvas, claude

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .dashboard: "Dashboard"
        case .dailyReport: "Daily Report"
        case .media: "Media"
        case .calendar: "Calendar"
        case .todo: "To Do"
        case .notes: "Notes"
        case .pomodoro: "Pomodoro"
        case .dayProgress: "Day"
        case .screenTime: "Screen Time"
        case .health: "Health"
        case .weather: "Weather"
        case .notifications: "Notifications"
        case .messages: "Messages"
        case .developer: "Developer"
        case .wallhaven: "Wallhaven"
        case .jarvis: "Jarvis"
        case .canvas: "Canvas"
        case .claude: "Agents"
        }
    }

    /// The same title as plain text, for accessibility identifiers and menus built in AppKit.
    var plainTitle: String {
        switch self {
        case .dashboard: String(localized: "Dashboard")
        case .dailyReport: String(localized: "Daily Report")
        case .media: String(localized: "Media")
        case .calendar: String(localized: "Calendar")
        case .todo: String(localized: "To Do")
        case .notes: String(localized: "Notes")
        case .pomodoro: String(localized: "Pomodoro")
        case .dayProgress: String(localized: "Day")
        case .screenTime: String(localized: "Screen Time")
        case .health: String(localized: "Health")
        case .weather: String(localized: "Weather")
        case .notifications: String(localized: "Notifications")
        case .messages: String(localized: "Messages")
        case .developer: String(localized: "Developer")
        case .wallhaven: String(localized: "Wallhaven")
        case .jarvis: String(localized: "Jarvis")
        case .canvas: String(localized: "Canvas")
        case .claude: String(localized: "Agents")
        }
    }

    /// One line on what the page is for, shown when choosing pages in Settings.
    var summary: String {
        switch self {
        case .dashboard: String(localized: "Launcher, quick toggles, widget slots, Shortcuts and Scenes")
        case .dailyReport: String(localized: "A morning briefing, then an evening recap of the weather, events and reminders")
        case .media: String(localized: "What's playing, with album art, controls and a visualizer")
        case .calendar: String(localized: "Upcoming events, search and a countdown to the next one")
        case .todo: String(localized: "Reminders to add, finish and restore from the trash")
        case .notes: String(localized: "A scratchpad that saves to Quick Notes")
        case .pomodoro: String(localized: "Focus and break cycles with a progress ring")
        case .dayProgress: String(localized: "Your day on one timeline, up to bedtime")
        case .screenTime: String(localized: "Time per app and category, and app switches")
        case .health: String(localized: "Breaks, water, mindful minutes and eye breaks")
        case .weather: String(localized: "Live forecast over a painted sky")
        case .notifications: String(localized: "Alerts gathered from macOS, to clear or answer")
        case .messages: String(localized: "Texts as they arrive, with a thread to read and reply in")
        case .developer: String(localized: "Git, Bitbucket, translation and an AI code helper")
        case .wallhaven: String(localized: "Browse Wallhaven and set a wallpaper on every display")
        case .jarvis: String(localized: "Ask Jarvis about the screen or window in front, by typing or speaking")
        case .canvas: String(localized: "Your next deadline, what is due today and anything missing, from your saved Canvas data")
        case .claude: String(localized: "Claude, Codex and Cursor sessions, with Allow and Deny when Claude needs you")
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2.fill"
        case .dailyReport: "newspaper.fill"
        case .media: "play.circle.fill"
        case .calendar: "calendar"
        case .todo: "checklist"
        case .notes: "note.text"
        case .pomodoro: "timer"
        case .dayProgress: "sun.horizon.fill"
        case .screenTime: "hourglass"
        case .health: "heart.fill"
        case .weather: "cloud.sun.fill"
        case .notifications: "bell.badge.fill"
        case .messages: "message.fill"
        case .developer: "hammer.fill"
        case .wallhaven: "photo.on.rectangle.angled"
        case .jarvis: "sparkle.magnifyingglass"
        case .canvas: "graduationcap.fill"
        case .claude: "sparkles"
        }
    }

    /// The accent each module's icon takes in the tab strip.
    var tint: Color {
        switch self {
        case .dashboard: .white
        case .dailyReport: .teal
        case .media: .pink
        case .calendar: .red
        case .todo: .orange
        case .notes: .yellow
        case .pomodoro: .tomato
        case .dayProgress: .indigo
        case .screenTime: .purple
        case .health: .green
        case .weather: .cyan
        case .notifications: .blue
        case .messages: .green
        case .developer: .mint
        case .wallhaven: .pink
        case .jarvis: .purple
        case .canvas: .orange
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        }
    }

    /// Pages that were taken out of the notch. The cases stay so profiles saved with them still decode; they are never
    /// listed, shown or counted.
    static let retired: Set<NotchModuleID> = [.notifications, .messages]

    /// Every page that exists today.
    static var allCases: [NotchModuleID] {
        [.dashboard, .dailyReport, .media, .calendar, .todo, .notes, .pomodoro, .dayProgress, .screenTime, .health, .weather,
         .developer, .wallhaven, .jarvis, .claude, .canvas]
    }

    /// Pages that start switched off in a profile until someone turns them on.
    static let offByDefault: Set<NotchModuleID> = [.canvas]

    /// The order a fresh profile starts with.
    static let defaultOrder: [NotchModuleID] = allCases
}

extension Color {
    /// Pomodoro's own red, warmer than the system red.
    static let tomato = Color(red: 1.0, green: 0.39, blue: 0.28)
}
