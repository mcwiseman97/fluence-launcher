import AppKit
import SwiftUI

extension SettingsPane {
    @MainActor static let notch = SettingsPane(
        id: "notch", title: "Fluence Notch", symbol: "rectangle.topthird.inset.filled", tint: .indigo,
        subtitle: "A dashboard that lives in the notch: media, calendar, to-dos, focus, wellness and more.",
        content: { AnyView(NotchSettingsView()) }
    )
}

/// Settings › Fluence Notch.
struct NotchSettingsView: View {
    @State private var prefs = NotchPreferences.shared
    @State private var controller = NotchController.shared
    @State private var profiles = NotchProfileStore.shared
    @AppStorage("notchSettingsTab") private var tab = NotchSettingsTab.lookAndFeel
    @State private var editingProfileID: UUID?
    @State private var alignDisplayKey = ""

    private var editingProfile: UUID {
        let id = editingProfileID ?? profiles.activeID
        return profiles.profiles.contains { $0.id == id } ? id : profiles.activeID
    }

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Section"), selection: $tab) {
                    ForEach(NotchSettingsTab.allCases) { tab in Label(tab.title, systemImage: tab.symbol).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("notch-settings-tab")
                Toggle(String(localized: "Show Fluence Notch"), isOn: binding(\.enabled))
                    .accessibilityIdentifier("notch-settings-enabled")
            }
            switch tab {
            case .lookAndFeel:
                appearance
                alignment
                presentation
                shortcuts
            case .pages:
                Section {
                    NotchProfilePicker(profileID: Binding(get: { editingProfile }, set: { editingProfileID = $0 }))
                } footer: {
                    Text("Each profile has its own pages and dashboard. Changes to the active profile show in the notch right away.")
                }
                NotchPagesSection(profileID: editingProfile)
                NotchDashboardSettingsSection(profileID: editingProfile)
            case .profiles:
                NotchProfilesSection(editingID: $editingProfileID)
            case .modules:
                media
                NotchWeatherSettingsSection()
                pomodoro
                wellness
                day
                focus
                notifications
                messages
                aiUsage
                NotchDeveloperSettingsSection()
                NotchWallhavenSettingsSection()
                NotchJarvisSettingsSection()
            }
            Section {
                Button(String(localized: "Restore Notch Defaults"), role: .destructive) { prefs.reset() }
                    .accessibilityIdentifier("notch-settings-reset")
            } footer: {
                Text("Puts every setting on this page back to how it started. Profiles, to-dos, notes and history are kept.")
            }
        }
        .formStyle(.settingsPage)
    }

    private func binding<T>(_ keyPath: WritableKeyPath<NotchSettingsData, T>) -> Binding<T> {
        Binding(get: { prefs.data[keyPath: keyPath] }, set: { prefs.data[keyPath: keyPath] = $0 })
    }

    // MARK: Sections

    private var presentation: some View {
        Section {
            LabeledContent(String(localized: "Display")) {
                NotchVisualChoice(selection: binding(\.display), options: NotchDisplayChoice.allCases) { choice in
                    switch choice {
                    case .automatic: String(localized: "Built-in with notch")
                    case .main: String(localized: "Main display")
                    case .pointer: String(localized: "Follows pointer")
                    }
                } picture: { NotchDisplaySketch(choice: $0) }
                .accessibilityIdentifier("notch-settings-display")
            }
            Toggle(String(localized: "Pill on displays without a camera housing"), isOn: binding(\.pillOnFlatDisplays))
                .accessibilityIdentifier("notch-settings-pill")
            Text("Displays without a camera housing get a small floating pill with a clock, music, your next meeting and other live things, instead of a drawn notch. A display with a housing keeps its notch, and the display under the pointer is the one that opens.")
                .font(.caption).foregroundStyle(.secondary)
            if !prefs.data.pillOnFlatDisplays {
                Toggle(String(localized: "Show a small notch on displays without one"), isOn: binding(\.idlePillOnFlatDisplays))
            }
            Toggle(String(localized: "Open when the pointer rests on the notch"), isOn: binding(\.openOnHover))
            if prefs.data.openOnHover {
                LabeledContent(String(localized: "Delay")) {
                    Slider(value: binding(\.hoverDelay), in: 0...1, step: 0.05) { Text("Delay") }
                        .labelsHidden().frame(width: 180)
                    Text(String(format: "%.2fs", prefs.data.hoverDelay)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Toggle(String(localized: "Show transport controls when the pointer rests on the strip"), isOn: binding(\.peekTransportOnHover))
            Toggle(String(localized: "Close when the pointer leaves"), isOn: binding(\.collapseWhenPointerLeaves))
            Toggle(String(localized: "Show live activities beside the notch"), isOn: binding(\.showActivitiesInStrip))
            Toggle(String(localized: "Hide from screen sharing and screenshots (unless pinned)"), isOn: binding(\.hideFromScreenCapture))
                .accessibilityIdentifier("notch-settings-hide-capture")
            Toggle(String(localized: "Haptic feedback when it opens"), isOn: binding(\.haptics))
            Stepper(value: binding(\.snoozeMinutes), in: 5...480, step: 5) {
                LabeledContent(String(localized: "Snooze for"), value: String(localized: "\(prefs.data.snoozeMinutes) minutes"))
            }
            if controller.isSnoozed, let until = controller.snoozedUntil {
                LabeledContent(String(localized: "Snoozed until \(until.formatted(date: .omitted, time: .shortened))")) {
                    Button(String(localized: "Wake Now")) { controller.unsnooze() }
                }
            }
        } header: {
            Text("Presentation")
        } footer: {
            Text("The notch sits over the camera housing on Macs that have one, and draws its own at the top of other displays. Click it to open the dashboard; Escape or a click elsewhere closes it. Hiding from capture uses macOS's own window sharing setting, so screen recordings, screenshots and shared screens leave it out.")
        }
    }

    private var appearance: some View {
        Section {
            Picker(String(localized: "Theme"), selection: binding(\.theme)) {
                ForEach(NotchTheme.allCases) { theme in Text(theme.title).tag(theme) }
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("notch-settings-theme")
            if prefs.data.theme.usesGlass {
                Picker(String(localized: "Glass tint"), selection: binding(\.glassTint)) {
                    ForEach(NotchGlassTint.allCases) { tint in
                        HStack {
                            Circle().fill(tint.color ?? Color.secondary.opacity(0.3)).frame(width: 10, height: 10)
                            Text(tint.title)
                        }
                        .tag(tint)
                    }
                }
                .accessibilityIdentifier("notch-settings-tint")
            }
            NotchThemePreview(theme: prefs.data.theme, tint: prefs.data.glassTint)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        } header: {
            Text("Appearance")
        } footer: {
            Text("Every theme keeps a black band across the top, so the notch still disappears into the camera housing and the menu bar. Below it, glass lets your desktop show through.")
        }
    }

    /// The connected displays, for the per-display alignment.
    private var alignmentDisplays: [(key: String, name: String, hasNotch: Bool)] {
        NSScreen.screens.compactMap { screen in
            guard let id = ScreenGrabber.displayID(of: screen) else { return nil }
            return (NotchMetrics.displayKey(for: id), screen.localizedName, screen.safeAreaInsets.top > 0)
        }
    }

    private var selectedDisplayKey: String {
        let displays = alignmentDisplays
        if let chosen = displays.first(where: { $0.key == alignDisplayKey }) { return chosen.key }
        return (displays.first(where: { $0.hasNotch }) ?? displays.first)?.key ?? ""
    }

    private var selectedIsPill: Bool {
        guard let display = alignmentDisplays.first(where: { $0.key == selectedDisplayKey }) else { return false }
        return !display.hasNotch && prefs.data.pillOnFlatDisplays
    }

    private func alignmentBinding(_ keyPath: WritableKeyPath<NotchAlignment, Double>) -> Binding<Double> {
        let key = selectedDisplayKey
        let isPill = selectedIsPill
        return Binding(get: { prefs.alignment(forDisplay: key, isPill: isPill)[keyPath: keyPath] },
                       set: {
                           var value = prefs.alignment(forDisplay: key, isPill: isPill)
                           value[keyPath: keyPath] = $0
                           prefs.setAlignment(value, forDisplay: key)
                       })
    }

    private var alignment: some View {
        let key = selectedDisplayKey
        let isPill = selectedIsPill
        let current = prefs.alignment(forDisplay: key, isPill: isPill)
        return Section {
            if alignmentDisplays.count > 1 {
                Picker(String(localized: "Display"), selection: Binding(get: { key }, set: { alignDisplayKey = $0 })) {
                    ForEach(alignmentDisplays, id: \.key) { display in Text(display.name).tag(display.key) }
                }
                .accessibilityIdentifier("notch-settings-align-display")
            }
            alignmentSlider(String(localized: "Width"), alignmentBinding(\.width), range: -100...100, id: "width")
            alignmentSlider(String(localized: "Height"), alignmentBinding(\.height), range: -12...12, step: 0.5, id: "height")
            alignmentSlider(String(localized: "Center"), alignmentBinding(\.center), range: -200...200, id: "center")
            if isPill {
                alignmentSlider(String(localized: "Distance from top"), verticalBinding, range: 0...80, id: "vertical")
            }
            HStack {
                if let metrics = NotchDisplays.metrics(forDisplay: key) ?? controller.metrics {
                    Text("Resting \(metrics.isPill ? String(localized: "pill") : String(localized: "notch")): \(Int(metrics.notchSize.width)) × \(Int(metrics.notchSize.height)) pt, \(metrics.hasHardwareNotch ? String(localized: "over the camera housing") : String(localized: "drawn by Fluence"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(String(localized: "Reset Alignment")) {
                    prefs.setAlignment(NotchAlignment(), forDisplay: key)
                    if !isPill {
                        prefs.data.notchWidthAdjust = 0
                        prefs.data.notchHeightAdjust = 0
                        prefs.data.notchCenterOffset = 0
                    }
                }
                .disabled(current == NotchAlignment())
                .accessibilityIdentifier("notch-settings-alignment-reset")
            }
        } header: {
            Text("Alignment")
        } footer: {
            Text("Fine-tunes the resting notch or pill so it lines up exactly with the camera housing or the top of the screen. Each display remembers its own, and a pill's distance from the top starts centered in the menu bar (0 is flush with the top edge; raise it to clear window content). While you drag a slider, the notch shows a dashed outline to line it up by. Arrow keys move a selected slider one step at a time.")
        }
    }

    /// The pill's distance from the top: what is set, else where it sits now (centered in the menu bar band).
    private var verticalBinding: Binding<Double> {
        let key = selectedDisplayKey
        return Binding(get: { prefs.data.displayAlignments[key]?.vertical ?? NotchDisplays.metrics(forDisplay: key)?.topOffset ?? 0 },
                       set: {
                           var value = prefs.alignment(forDisplay: key, isPill: true)
                           value.vertical = $0
                           prefs.setAlignment(value, forDisplay: key)
                       })
    }

    private func alignmentSlider(_ title: String, _ value: Binding<Double>, range: ClosedRange<Double>,
                                 step: Double = 1, id: String) -> some View {
        return LabeledContent(title) {
            HStack(spacing: 10) {
                // Continuous (no tick marks), rounded to the step as it moves.
                Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step }),
                       in: range) { Text(title) } onEditingChanged: { editing in
                    controller.alignmentPreview = editing
                    if !editing {
                        // Keep the outline up a moment after letting go, to judge the result.
                        controller.alignmentPreview = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); controller.alignmentPreview = false }
                    }
                }
                .labelsHidden()
                .frame(width: 240)
                .accessibilityIdentifier("notch-settings-align-" + id)
                Stepper(title, value: value, in: range, step: step).labelsHidden()
                Text(value.wrappedValue == 0 ? "0 pt" : String(format: "%+.1f pt", value.wrappedValue))
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
            }
        }
    }

    private var shortcuts: some View {
        Section {
            ForEach([NotchController.toggleShortcutID, NotchController.snoozeShortcutID, NotchController.nextShortcutID, NotchController.previousShortcutID],
                    id: \.self) { id in
                LabeledContent(NotchController.shortcutTitles[id] ?? id) { ShortcutRecorder(id: id) }
            }
        } header: {
            Text("Keyboard Shortcuts")
        } footer: {
            Text("These work from any app. While the dashboard is open, ← and → move between modules, ⌘1 to ⌘9 jump to one, and Escape closes it.")
        }
    }

    private var media: some View {
        Section {
            LabeledContent(String(localized: "Visualizer")) {
                NotchVisualChoice(selection: binding(\.visualizer), options: NotchVisualizerStyle.allCases) { style in
                    switch style {
                    case .bars: String(localized: "Bars")
                    case .spectrum: String(localized: "Spectrum")
                    case .off: String(localized: "Off")
                    }
                } picture: { NotchVisualizerSketch(style: $0) }
                .accessibilityIdentifier("notch-settings-visualizer")
            }
            Toggle(String(localized: "Draw it from the playing app's real audio"), isOn: binding(\.liveAudioVisualizer))
            if let problem = AudioSpectrum.shared.problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            Toggle(String(localized: "Tint the media module with the album art's colors"), isOn: binding(\.artworkGradient))
            if let problem = NowPlayingService.shared.bridgeProblem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Media")
        } footer: {
            Text("Works with anything that reports to macOS's Now Playing: Music, Spotify, Plex, NetEase Cloud Music, VOX, VLC, browsers, and Fluence's own Lofi. The live visualizer listens to the player's audio (the same permission Audio Matrix uses) without changing or recording it; otherwise it animates with the music.")
        }
    }

    private var pomodoro: some View {
        Section {
            NotchPomodoroCycleSketch(work: prefs.data.pomodoroWorkMinutes, shortBreak: prefs.data.pomodoroShortBreakMinutes,
                                     longBreak: prefs.data.pomodoroLongBreakMinutes, cycles: prefs.data.pomodoroCyclesBeforeLongBreak)
                .padding(.vertical, 4)
            Stepper(value: binding(\.pomodoroWorkMinutes), in: 5...180, step: 5) {
                LabeledContent(String(localized: "Focus"), value: String(localized: "\(prefs.data.pomodoroWorkMinutes) min"))
            }
            Stepper(value: binding(\.pomodoroShortBreakMinutes), in: 1...60) {
                LabeledContent(String(localized: "Short break"), value: String(localized: "\(prefs.data.pomodoroShortBreakMinutes) min"))
            }
            Stepper(value: binding(\.pomodoroLongBreakMinutes), in: 5...120, step: 5) {
                LabeledContent(String(localized: "Long break"), value: String(localized: "\(prefs.data.pomodoroLongBreakMinutes) min"))
            }
            Stepper(value: binding(\.pomodoroCyclesBeforeLongBreak), in: 1...12) {
                LabeledContent(String(localized: "Focus sessions before a long break"), value: "\(prefs.data.pomodoroCyclesBeforeLongBreak)")
            }
            Toggle(String(localized: "Start breaks automatically"), isOn: binding(\.pomodoroAutoStartBreaks))
            Toggle(String(localized: "Start the next focus session automatically"), isOn: binding(\.pomodoroAutoStartWork))
            Toggle(String(localized: "Play a sound"), isOn: binding(\.pomodoroSound))
            Toggle(String(localized: "Show a full-screen overlay when a session ends"), isOn: binding(\.pomodoroFullScreenOverlay))
        } header: {
            Text("Pomodoro")
        }
    }

    private var wellness: some View {
        Section {
            Stepper(value: binding(\.breakGoal), in: 1...30) {
                LabeledContent(String(localized: "Breaks a day"), value: "\(prefs.data.breakGoal)")
            }
            Stepper(value: binding(\.breakMinimumMinutes), in: 1...60) {
                LabeledContent(String(localized: "A break is at least"), value: String(localized: "\(prefs.data.breakMinimumMinutes) min away"))
            }
            Stepper(value: binding(\.waterGoal), in: 1...30) {
                LabeledContent(String(localized: "Glasses of water"), value: "\(prefs.data.waterGoal)")
            }
            Stepper(value: binding(\.mindfulGoalMinutes), in: 1...120) {
                LabeledContent(String(localized: "Mindful minutes"), value: "\(prefs.data.mindfulGoalMinutes)")
            }
            Toggle(String(localized: "Eye breaks (20-20-20)"), isOn: binding(\.eyeBreaksEnabled))
                .accessibilityIdentifier("notch-settings-eye-breaks")
            if prefs.data.eyeBreaksEnabled {
                Stepper(value: binding(\.eyeBreakIntervalMinutes), in: 5...120, step: 5) {
                    LabeledContent(String(localized: "Every"), value: String(localized: "\(prefs.data.eyeBreakIntervalMinutes) min at the screen"))
                }
                Stepper(value: binding(\.eyeBreakSeconds), in: 5...120, step: 5) {
                    LabeledContent(String(localized: "For"), value: String(localized: "\(prefs.data.eyeBreakSeconds) seconds"))
                }
                Button(String(localized: "Try an Eye Break")) { EyeBreakOverlay.shared.show(seconds: min(prefs.data.eyeBreakSeconds, 10)) }
            }
        } header: {
            Text("Health")
        } footer: {
            Text("Breaks count themselves from time away from the keyboard and mouse. Eye breaks cover the screen for a few seconds after a stretch of screen time; Escape skips one. Everything stays on this Mac for two weeks.")
        }
    }

    private var day: some View {
        Section {
            NotchDaySketch(wake: prefs.data.wakeMinutes, bedtime: prefs.data.bedtimeMinutes)
                .padding(.vertical, 4)
            DatePicker(String(localized: "Day starts"), selection: minutesBinding(\.wakeMinutes), displayedComponents: .hourAndMinute)
            DatePicker(String(localized: "Bedtime"), selection: minutesBinding(\.bedtimeMinutes), displayedComponents: .hourAndMinute)
            DatePicker(String(localized: "Daily Report turns to the evening recap at"), selection: minutesBinding(\.reportEveningMinutes), displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("notch-settings-report-evening")
            Toggle(String(localized: "Read the Daily Report aloud when it opens"), isOn: binding(\.reportReadAloud))
                .accessibilityIdentifier("notch-settings-report-read-aloud")
            Picker(String(localized: "Keep deleted to-dos"), selection: binding(\.todoTrashDays)) {
                Text("1 day").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
                Text("90 days").tag(90)
            }
        } header: {
            Text("Day & To-Dos")
        } footer: {
            Text("The Daily Report is a briefing until the time chosen above and a recap after it, built on this Mac from Calendar, Reminders and the weather; reading it aloud once a period uses Jarvis's on-device voice or the Mac's own, never an online one. The Day module runs from when your day starts to bedtime. To-dos come from Reminders; ones deleted in the notch can be restored from its trash for the time chosen here.")
        }
    }

    private func minutesBinding(_ keyPath: WritableKeyPath<NotchSettingsData, Int>) -> Binding<Date> {
        Binding(get: {
            let value = prefs.data[keyPath: keyPath]
            return Calendar.current.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            prefs.data[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }

    private var focus: some View {
        Section {
            ShortcutNamePicker(title: String(localized: "Turn Focus on with"), selection: binding(\.focusOnShortcut))
            ShortcutNamePicker(title: String(localized: "Turn Focus off with"), selection: binding(\.focusOffShortcut))
            Toggle(String(localized: "Focus during Pomodoro sessions"), isOn: binding(\.focusDuringPomodoro))
            Toggle(String(localized: "Focus during calendar events"), isOn: binding(\.focusDuringEvents))
            if let message = FocusBridge.shared.lastMessage {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Focus")
        } footer: {
            Text("macOS lets no app switch Focus directly, so the notch runs shortcuts you make in the Shortcuts app with its “Set Focus” action, one to turn a Focus on and one to turn it off. Profiles can use them too.")
        }
    }

    private var aiUsage: some View {
        Section {
            Toggle(String(localized: "Show Claude and ChatGPT usage while building"), isOn: binding(\.showAIUsageWhileBuilding))
                .accessibilityIdentifier("notch-settings-ai-usage")
            LabeledContent(String(localized: "Claude 5-hour budget")) {
                HStack {
                    TextField("", value: binding(\.claudeBlockBudget), format: .number, prompt: Text("0 = no bar"))
                        .multilineTextAlignment(.trailing).frame(width: 130)
                        .accessibilityIdentifier("notch-settings-claude-budget")
                    Text("tokens").foregroundStyle(.secondary)
                }
            }
            let monitor = AIUsageMonitor.shared
            DisclosureGroup(String(localized: "Sync with Claude's usage panel")) {
                ClaudeSyncForm().padding(.vertical, 6)
            }
            LabeledContent(String(localized: "Claude weekly budget")) {
                HStack {
                    TextField("", value: binding(\.claudeWeekBudget), format: .number, prompt: Text("0 = auto"))
                        .multilineTextAlignment(.trailing).frame(width: 130)
                        .accessibilityIdentifier("notch-settings-claude-week-budget")
                    Text("tokens").foregroundStyle(.secondary)
                }
            }
            LabeledContent(String(localized: "Measured from your limits")) {
                let monitor = AIUsageMonitor.shared
                Text(monitor.calibratedBlock > 0 || monitor.calibratedWeek > 0
                     ? String(localized: "5 hours ≈ \(AIUsageFormat.tokens(monitor.calibratedBlock)), week ≈ \(monitor.calibratedWeek > 0 ? AIUsageFormat.tokens(monitor.calibratedWeek) : "–")")
                     : String(localized: "Not yet, set a budget or hit a limit"))
                    .foregroundStyle(.secondary)
            }
            LabeledContent(String(localized: "Claude Code")) {
                Text(monitor.claude.lastActivity.map { String(localized: "Last active \($0.formatted(.relative(presentation: .named)))") } ?? String(localized: "No sessions found"))
                    .foregroundStyle(.secondary)
            }
            LabeledContent(String(localized: "ChatGPT Codex")) {
                Text(monitor.codex.lastActivity.map { String(localized: "Last active \($0.formatted(.relative(presentation: .named)))") } ?? String(localized: "No sessions found"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("AI Usage")
        } footer: {
            Text("While Claude Code or the Codex CLI is working, a ring appears beside the notch: the ring is the share of the week used, the number inside is the share of the current 5-hour window. ChatGPT reports both for your plan. Claude doesn't report plan usage on this Mac, so its percentages use the budgets above, or what your last limit hit measured. Read from session files already on this Mac; nothing leaves it.")
        }
    }

    private var messages: some View {
        let service = MessagesService.shared
        return Section {
            Toggle(String(localized: "Show texts in the notch"), isOn: binding(\.messagesEnabled))
                .accessibilityIdentifier("notch-settings-messages")
            Toggle(String(localized: "Flash new texts beside the notch"), isOn: binding(\.messagesLiveActivity))
                .disabled(!prefs.data.messagesEnabled)
                .accessibilityIdentifier("notch-settings-messages-live")
            if prefs.data.messagesEnabled {
                LabeledContent(String(localized: "Full Disk Access")) {
                    HStack {
                        Text(service.access == .ready ? String(localized: "Allowed") : String(localized: "Needed")).foregroundStyle(.secondary)
                        if service.access != .ready {
                            Button(String(localized: "Open Settings")) { MessagesService.openFullDiskAccess() }
                            Button(String(localized: "Check Again")) { service.recheck() }
                        }
                    }
                }
                LabeledContent(String(localized: "Contact names")) {
                    HStack {
                        Text(service.contactsStatus == .authorized ? String(localized: "Allowed") : String(localized: "Optional")).foregroundStyle(.secondary)
                        if service.contactsStatus != .authorized {
                            Button(String(localized: "Allow Contacts")) { service.requestContacts() }
                        }
                    }
                }
                Button(String(localized: "Automation Settings for Messages")) { MessagesService.openAutomation() }
            }
        } header: {
            Text("Messages")
        } footer: {
            Text("Fluence reads texts from the Messages database on this Mac, read-only, with Full Disk Access. Replies go through the Messages app (macOS asks once to let Fluence control it). Contacts is optional and only turns numbers into names. Nothing is saved or sent anywhere else, and message text is never logged. After granting Full Disk Access, quit and reopen Fluence.")
        }
    }

    private var notifications: some View {
        Section {
            Toggle(String(localized: "Gather notifications in the notch"), isOn: binding(\.captureSystemNotifications))
                .accessibilityIdentifier("notch-settings-notifications")
            Stepper(value: binding(\.notificationHistoryLimit), in: 10...500, step: 10) {
                LabeledContent(String(localized: "Keep the last"), value: "\(prefs.data.notificationHistoryLimit)")
            }
            if NotificationHub.shared.needsAccessibility {
                Button(String(localized: "Open Accessibility Settings")) { WindowManager.requestAccess(); WindowManager.openAccessibilitySettings() }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("The notch reads the banners macOS shows, through the Accessibility permission, and can close them or reply while they're on screen. The list is kept in memory only and is gone when Fluence quits.")
        }
    }
}

/// Picks a shortcut from the Shortcuts app by name.
struct ShortcutNamePicker: View {
    let title: String
    @Binding var selection: String
    @State private var library = ShortcutsLibrary.shared

    var body: some View {
        Picker(title, selection: $selection) {
            Text("None").tag("")
            if !selection.isEmpty, !library.names.contains(selection) { Text(selection).tag(selection) }
            ForEach(library.names, id: \.self) { Text($0).tag($0) }
        }
        .onAppear { library.refresh() }
    }
}

// MARK: - Profiles

private struct NotchProfilesSection: View {
    @State private var store = NotchProfileStore.shared
    @Binding var editingID: UUID?
    @State private var confirmingDelete = false

    private var editing: NotchProfile? { store.profiles.first { $0.id == (editingID ?? store.activeID) } }

    var body: some View {
        Section {
            ForEach(store.profiles) { profile in
                HStack {
                    Image(systemName: profile.symbol).frame(width: 20)
                    Text(profile.name)
                    if profile.id == store.activeID { Text("Active").font(.caption).foregroundStyle(.green) }
                    if !profile.schedule.isEmpty { Image(systemName: "clock").foregroundStyle(.secondary).help(String(localized: "Switches on by schedule")) }
                    Spacer()
                    if profile.id != store.activeID {
                        Button(String(localized: "Use")) { store.activate(profile.id) }
                    }
                    Button(profile.id == (editingID ?? store.activeID) ? String(localized: "Editing") : String(localized: "Edit")) { editingID = profile.id }
                        .disabled(profile.id == (editingID ?? store.activeID))
                }
                .accessibilityIdentifier("notch-profile-row-" + profile.name)
            }
            HStack {
                Button(String(localized: "New Profile")) { editingID = store.add() }
                Button(String(localized: "Duplicate")) { if let editing { editingID = store.add(copying: editing) } }
                Spacer()
                Button(String(localized: "Delete"), role: .destructive) { confirmingDelete = true }
                    .disabled(store.profiles.count < 2)
                    .confirmationDialog(String(localized: "Delete “\(editing?.name ?? "")”?"), isPresented: $confirmingDelete) {
                        Button(String(localized: "Delete Profile"), role: .destructive) {
                            if let editing { store.delete(editing.id); editingID = nil }
                        }
                            .keyboardShortcut(.defaultAction)
                    } message: {
                        Text("Its modules, dashboard and schedule are removed. Your notes, to-dos and other data stay.")
                    }
            }
        } header: {
            Text("Profiles")
        } footer: {
            Text("Each profile has its own pages and dashboard (set them on the Pages tab). A schedule switches to it automatically; one you pick by hand stays until the schedule next changes.")
        }
        if let editing { NotchProfileEditor(profile: editing) }
    }
}

private struct NotchProfileEditor: View {
    let profile: NotchProfile
    @State private var store = NotchProfileStore.shared
    private static let symbols = ["person.crop.circle", "house.fill", "briefcase.fill", "graduationcap.fill", "moon.fill", "gamecontroller.fill",
                                  "paintbrush.fill", "laptopcomputer", "music.note", "figure.run", "book.fill", "airplane"]

    private func update(_ change: (inout NotchProfile) -> Void) { store.update(profile.id, change) }

    var body: some View {
        Section {
            TextField(String(localized: "Name"), text: Binding(get: { profile.name }, set: { value in update { $0.name = value } }))
                .accessibilityIdentifier("notch-profile-name")
            Picker(String(localized: "Symbol"), selection: Binding(get: { profile.symbol }, set: { value in update { $0.symbol = value } })) {
                ForEach(Self.symbols, id: \.self) { Label($0, systemImage: $0).labelStyle(.iconOnly).tag($0) }
            }
            Picker(String(localized: "Open a Scene"), selection: Binding(get: { profile.sceneID }, set: { value in update { $0.sceneID = value } })) {
                Text("None").tag(UUID?.none)
                ForEach(ScenesModel.shared.scenes) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker(String(localized: "Arrange windows"), selection: Binding(get: { profile.layoutID }, set: { value in update { $0.layoutID = value } })) {
                Text("None").tag(UUID?.none)
                ForEach(WindowLayoutStore.shared.layouts) { Text($0.name).tag(Optional($0.id)) }
            }
            .help(String(localized: "Save layouts in the launcher with “Window Layouts”."))
            Toggle(String(localized: "Keep the Mac awake"), isOn: Binding(get: { profile.keepAwake }, set: { value in update { $0.keepAwake = value } }))
            Toggle(String(localized: "Turn on Focus"), isOn: Binding(get: { profile.usesFocus }, set: { value in update { $0.usesFocus = value } }))
        } header: {
            Text("Profile: \(profile.name)")
        }

        Section {
            NotchScheduleSketch(rules: profile.schedule)
                .padding(.vertical, 4)
            ForEach(profile.schedule) { rule in
                NotchScheduleRow(rule: rule) { changed in
                    update { if let index = $0.schedule.firstIndex(where: { $0.id == rule.id }) { $0.schedule[index] = changed } }
                } remove: {
                    update { $0.schedule.removeAll { $0.id == rule.id } }
                }
            }
            Button(String(localized: "Add Time")) { update { $0.schedule.append(NotchScheduleRule()) } }
                .accessibilityIdentifier("notch-profile-add-schedule")
        } header: {
            Text("Schedule")
        } footer: {
            Text("The profile switches on at the start of each time and back to an unscheduled profile at the end.")
        }
    }
}

private struct NotchScheduleRow: View {
    let rule: NotchScheduleRule
    let change: (NotchScheduleRule) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { weekday in
                    let symbol = Calendar.current.veryShortWeekdaySymbols[weekday - 1]
                    Button(symbol) {
                        var copy = rule
                        if copy.weekdays.contains(weekday) { copy.weekdays.remove(weekday) } else { copy.weekdays.insert(weekday) }
                        change(copy)
                    }
                    .buttonStyle(.bordered)
                    .tint(rule.weekdays.contains(weekday) ? .accentColor : nil)
                    .controlSize(.small)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { rule.enabled }, set: { var copy = rule; copy.enabled = $0; change(copy) })).labelsHidden()
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            HStack {
                DatePicker(String(localized: "From"), selection: time(\.startMinutes), displayedComponents: .hourAndMinute)
                DatePicker(String(localized: "To"), selection: time(\.endMinutes), displayedComponents: .hourAndMinute)
            }
        }
    }

    private func time(_ keyPath: WritableKeyPath<NotchScheduleRule, Int>) -> Binding<Date> {
        Binding(get: {
            let value = rule[keyPath: keyPath]
            return Calendar.current.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            var copy = rule
            copy[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            change(copy)
        })
    }
}

// MARK: - Weather

private struct NotchWeatherSettingsSection: View {
    @State private var prefs = NotchPreferences.shared
    @State private var query = ""
    @State private var results: [WeatherPlace] = []

    var body: some View {
        Section {
            Toggle(String(localized: "Use this Mac's location"), isOn: Binding(get: { prefs.data.weatherUsesCurrentLocation }, set: { value in
                prefs.data.weatherUsesCurrentLocation = value
                if value { WeatherService.shared.requestLocation() }
            }))
            if !prefs.data.weatherUsesCurrentLocation {
                LabeledContent(String(localized: "Place"), value: prefs.data.weatherPlaceName.isEmpty ? String(localized: "Not chosen") : prefs.data.weatherPlaceName)
                TextField(String(localized: "Search for a city"), text: $query)
                    .accessibilityIdentifier("notch-settings-weather-search")
                ForEach(results) { place in
                    Button { WeatherService.shared.choose(place); query = ""; results = [] } label: {
                        HStack { Text(place.name); Text(place.detail).foregroundStyle(.secondary) }
                    }
                    .buttonStyle(.borderless)
                }
            }
            Picker(String(localized: "Temperature"), selection: Binding(get: { prefs.data.temperatureUnit }, set: { prefs.data.temperatureUnit = $0 })) {
                Text("Automatic").tag(NotchTemperatureUnit.automatic)
                Text("Celsius").tag(NotchTemperatureUnit.celsius)
                Text("Fahrenheit").tag(NotchTemperatureUnit.fahrenheit)
            }
        } header: {
            Text("Weather")
        } footer: {
            Text("Forecasts come from Open-Meteo, which needs no account or key. Only the place's coordinates are sent.")
        }
        .task(id: query) {
            guard query.count >= 2 else { results = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            results = Array(await WeatherService.search(query).prefix(6))
        }
    }
}

// MARK: - Developer

private struct NotchDeveloperSettingsSection: View {
    @State private var prefs = NotchPreferences.shared
    @State private var bitbucket = BitbucketClient.shared
    @State private var git = GitMonitor.shared
    @State private var token = ""
    @State private var tokenMessage: String?

    var body: some View {
        Section {
            ForEach(prefs.data.gitRepositories, id: \.self) { path in
                HStack {
                    Image(systemName: "arrow.triangle.branch")
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { git.remove(path) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            Button(String(localized: "Add Repository…")) {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.prompt = String(localized: "Add")
                if panel.runModal() == .OK, let url = panel.url { git.add(url) }
            }
            if let message = git.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Git")
        }

        Section {
            TextField(String(localized: "Workspace"), text: Binding(get: { prefs.data.bitbucketWorkspace }, set: { prefs.data.bitbucketWorkspace = $0.trimmingCharacters(in: .whitespaces) }))
            TextField(String(localized: "Atlassian email or username"), text: Binding(get: { prefs.data.bitbucketUsername }, set: { prefs.data.bitbucketUsername = $0.trimmingCharacters(in: .whitespaces) }))
            LabeledContent(String(localized: "API token")) {
                HStack {
                    SecureField(bitbucket.hasToken ? String(localized: "Saved in Keychain") : String(localized: "Paste a token"), text: $token)
                        .frame(width: 220)
                        .accessibilityIdentifier("notch-settings-bitbucket-token")
                    Button(String(localized: "Save")) {
                        do { try bitbucket.setToken(token); token = ""; tokenMessage = String(localized: "Saved to the Keychain."); bitbucket.refresh() }
                        catch { tokenMessage = error.localizedDescription }
                    }
                    .disabled(token.isEmpty)
                    if bitbucket.hasToken {
                        Button(String(localized: "Remove"), role: .destructive) {
                            try? bitbucket.setToken(nil)
                            tokenMessage = String(localized: "Removed.")
                        }
                    }
                }
            }
            if let tokenMessage { Text(tokenMessage).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Bitbucket")
        } footer: {
            Text("Create an API token with read access to pull requests in your Atlassian account settings. It is stored in the macOS Keychain, never in Fluence's settings or backups, and is only sent to api.bitbucket.org.")
        }
    }
}

/// A small picture of the open notch in a theme, for the Appearance section.
private struct NotchThemePreview: View {
    let theme: NotchTheme
    let tint: NotchGlassTint

    var body: some View {
        let scheme = theme.contentScheme(system: NotchSystemAppearance.shared.scheme)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.36, green: 0.52, blue: 0.86), Color(red: 0.93, green: 0.62, blue: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
            NotchSurface(theme: theme, tint: tint, scheme: scheme, topRadius: 8, bottomRadius: 20, bandHeight: 22, feather: 14,
                         size: CGSize(width: 300, height: 120))
                .overlay(alignment: .top) {
                    VStack(spacing: 10) {
                        HStack {
                            Capsule().fill(Color.white.opacity(0.25)).frame(width: 46, height: 9)
                            Spacer()
                            Circle().fill(Color.white.opacity(0.4)).frame(width: 7)
                            Circle().fill(Color.white.opacity(0.4)).frame(width: 7)
                        }
                        .padding(.horizontal, 18).padding(.top, 7)
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.08))
                            }
                        }
                        .frame(height: 62)
                        .padding(.horizontal, 14)
                        .environment(\.colorScheme, scheme)
                    }
                }
        }
        .frame(width: 360, height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
