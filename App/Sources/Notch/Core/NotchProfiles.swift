import AppKit
import Foundation
import Observation

/// A switch on the dashboard for something the Mac does.
enum NotchQuickToggle: String, Codable, CaseIterable, Identifiable, Sendable {
    case keepAwake, darkMode, focus, mute, lofi, desktopIcons, bluetooth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepAwake: String(localized: "Keep Awake")
        case .darkMode: String(localized: "Dark Mode")
        case .focus: String(localized: "Focus")
        case .mute: String(localized: "Mute")
        case .lofi: String(localized: "Lofi")
        case .desktopIcons: String(localized: "Hide Desktop")
        case .bluetooth: String(localized: "Bluetooth")
        }
    }

    var symbol: String {
        switch self {
        case .keepAwake: "cup.and.saucer.fill"
        case .darkMode: "circle.lefthalf.filled"
        case .focus: "moon.fill"
        case .mute: "speaker.slash.fill"
        case .lofi: "headphones"
        case .desktopIcons: "menubar.dock.rectangle"
        case .bluetooth: "dot.radiowaves.left.and.right"
        }
    }
}

/// When a profile switches itself on: some days of the week, between two times. An end before the start runs past
/// midnight.
struct NotchScheduleRule: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startMinutes = 9 * 60
    var endMinutes = 17 * 60
    var enabled = true

    func matches(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, !weekdays.isEmpty, startMinutes != endMinutes else { return false }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let weekday = parts.weekday ?? 1
        if startMinutes < endMinutes {
            return weekdays.contains(weekday) && minute >= startMinutes && minute < endMinutes
        }
        // Overnight: the evening part belongs to today, the early-morning part to the day before.
        if minute >= startMinutes { return weekdays.contains(weekday) }
        if minute < endMinutes { return weekdays.contains(weekday == 1 ? 7 : weekday - 1) }
        return false
    }
}

/// One way of setting up the notch: which modules show, in what order, what the dashboard holds, and what happens
/// when it becomes active.
struct NotchProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var symbol = "person.crop.circle"
    var modules: [NotchModuleID] = NotchModuleID.defaultOrder
    var hiddenModules: Set<NotchModuleID> = NotchModuleID.offByDefault
    var defaultModule = NotchModuleID.dashboard
    var rememberLastModule = true
    /// Dock widget ids for the four dashboard slots; empty strings are empty slots.
    var widgetSlots: [String] = ["calendar", "focus-ledger", "battery", "network-doctor"]
    /// Apps and folders on the dashboard launcher, as file paths.
    var launcherItems: [String] = []
    var launcherLayout = NotchLauncherLayout.icons
    var quickToggles: [NotchQuickToggle] = [.keepAwake, .darkMode, .focus, .mute, .lofi]
    /// Shortcuts from the Shortcuts app shown on the dashboard.
    var shortcuts: [String] = []
    /// A Fluence Scene opened when the profile becomes active.
    var sceneID: UUID?
    /// A saved window layout put back when the profile becomes active.
    var layoutID: UUID?
    var keepAwake = false
    /// Runs the Focus-on shortcut while this profile is active, and the Focus-off one when it ends.
    var usesFocus = false
    var schedule: [NotchScheduleRule] = []

    init(name: String) { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotchProfile(name: "")
        id = c.value(.id, d.id)
        name = c.value(.name, String(localized: "Profile"))
        symbol = c.value(.symbol, d.symbol)
        modules = c.value(.modules, d.modules)
        hiddenModules = c.value(.hiddenModules, d.hiddenModules)
        defaultModule = c.value(.defaultModule, d.defaultModule)
        rememberLastModule = c.value(.rememberLastModule, d.rememberLastModule)
        widgetSlots = c.value(.widgetSlots, d.widgetSlots)
        launcherItems = c.value(.launcherItems, d.launcherItems)
        launcherLayout = c.value(.launcherLayout, d.launcherLayout)
        quickToggles = c.value(.quickToggles, d.quickToggles)
        shortcuts = c.value(.shortcuts, d.shortcuts)
        sceneID = c.value(.sceneID, d.sceneID)
        layoutID = c.value(.layoutID, d.layoutID)
        keepAwake = c.value(.keepAwake, d.keepAwake)
        usesFocus = c.value(.usesFocus, d.usesFocus)
        schedule = c.value(.schedule, d.schedule)
        normalize()
    }

    /// Every module appears exactly once in the order, new modules join at the end, and there are four slots.
    mutating func normalize() {
        var seen = Set<NotchModuleID>()
        modules = modules.filter { !NotchModuleID.retired.contains($0) && seen.insert($0).inserted }
        hiddenModules.subtract(NotchModuleID.retired)
        // A page added in an update joins at the end, and stays off if it is one that starts off.
        let added = NotchModuleID.allCases.filter { !seen.contains($0) }
        modules += added
        hiddenModules.formUnion(added.filter { NotchModuleID.offByDefault.contains($0) })
        if visibleModules.isEmpty { hiddenModules.remove(.dashboard) }
        if !visibleModules.contains(defaultModule) { defaultModule = visibleModules.first ?? .dashboard }
        widgetSlots = Array((widgetSlots + Array(repeating: "", count: 4)).prefix(4))
        var seenToggles = Set<NotchQuickToggle>()
        quickToggles = quickToggles.filter { seenToggles.insert($0).inserted }
        launcherItems = Array(launcherItems.prefix(64))
        shortcuts = Array(shortcuts.prefix(24))
    }

    var visibleModules: [NotchModuleID] { modules.filter { !hiddenModules.contains($0) } }

    static func starters() -> [NotchProfile] {
        var personal = NotchProfile(name: String(localized: "Personal"))
        personal.symbol = "house.fill"
        var work = NotchProfile(name: String(localized: "Work"))
        work.symbol = "briefcase.fill"
        work.defaultModule = .calendar
        work.schedule = [NotchScheduleRule()]
        work.quickToggles = [.keepAwake, .focus, .mute, .darkMode]
        return [personal, work]
    }
}

/// The saved profiles, which one is active, and the clock that switches them on schedule.
@MainActor
@Observable
final class NotchProfileStore {
    static let shared = NotchProfileStore()
    private static let profilesKey = "notchProfiles"
    private static let activeKey = "notchActiveProfile"

    private(set) var profiles: [NotchProfile]
    private(set) var activeID: UUID
    /// The profile the schedule last chose, so a manual switch holds until the schedule's next change.
    @ObservationIgnored private var lastScheduledID: UUID?
    @ObservationIgnored private var scheduleChecked = false
    @ObservationIgnored private let hadSavedChoice: Bool
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var focusOwnedByProfile = false

    var active: NotchProfile { profiles.first { $0.id == activeID } ?? profiles[0] }

    private init() {
        var loaded = UserDefaults.standard.data(forKey: Self.profilesKey)
            .flatMap { try? JSONDecoder().decode([NotchProfile].self, from: $0) } ?? []
        if loaded.isEmpty { loaded = NotchProfile.starters() }
        profiles = loaded
        let saved = UserDefaults.standard.string(forKey: Self.activeKey).flatMap(UUID.init(uuidString:))
        hadSavedChoice = saved.map { id in loaded.contains { $0.id == id } } ?? false
        activeID = saved.flatMap { id in loaded.contains { $0.id == id } ? id : nil } ?? loaded[0].id
    }

    func start() {
        guard timer == nil else { return }
        evaluateSchedule()
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            FeatureMeter.shared.time(.notchCore) { MainActor.assumeIsolated { NotchProfileStore.shared.evaluateSchedule() } }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: Self.profilesKey) }
        UserDefaults.standard.set(activeID.uuidString, forKey: Self.activeKey)
    }

    // MARK: Editing

    func update(_ id: UUID, _ change: (inout NotchProfile) -> Void) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var profile = profiles[index]
        change(&profile)
        profile.normalize()
        profile.name = String(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if profile.name.isEmpty { profile.name = String(localized: "Profile") }
        guard profile != profiles[index] else { return }
        profiles[index] = profile
        save()
    }

    func updateActive(_ change: (inout NotchProfile) -> Void) { update(activeID, change) }

    @discardableResult
    func add(copying source: NotchProfile? = nil) -> UUID {
        var profile = source ?? NotchProfile(name: String(localized: "New Profile"))
        profile.id = UUID()
        profile.schedule = []
        if source != nil { profile.name = String(localized: "\(profile.name) Copy") }
        profiles.append(profile)
        save()
        return profile.id
    }

    func delete(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeID == id { activate(profiles[0].id) }
        save()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles.indices.contains(index + offset) else { return }
        profiles.swapAt(index, index + offset)
        save()
    }

    // MARK: Switching

    /// Makes a profile active, opening its scene and applying its keep-awake and Focus choices.
    func activate(_ id: UUID, bySchedule: Bool = false) {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        let previous = active
        let changed = id != activeID
        activeID = id
        save()
        guard changed || bySchedule else { return }
        if previous.keepAwake, !profile.keepAwake, CaffeineService.shared.isActive { CaffeineService.shared.stop() }
        if profile.keepAwake, !CaffeineService.shared.isActive { CaffeineService.shared.start(for: nil) }
        if focusOwnedByProfile, !profile.usesFocus {
            FocusBridge.shared.setFocus(false, reason: .profile)
            focusOwnedByProfile = false
        }
        if profile.usesFocus {
            FocusBridge.shared.setFocus(true, reason: .profile)
            focusOwnedByProfile = true
        }
        if changed, let sceneID = profile.sceneID, let scene = ScenesModel.shared.scene(sceneID) {
            ScenesModel.shared.launch(scene)
        }
        if changed, let layoutID = profile.layoutID, WindowLayoutStore.shared.layout(layoutID) != nil {
            // After the scene's apps have had a moment to open.
            DispatchQueue.main.asyncAfter(deadline: .now() + (profile.sceneID == nil ? 0.2 : 2.5)) { WindowLayoutStore.shared.apply(layoutID) }
        }
        NotchDisplays.profileDidChange()
        NotchActivityCenter.shared.flash(symbol: profile.symbol, text: profile.name, tint: .white)
    }

    /// The profile whose schedule covers `date`, if any. The first in the list wins when schedules overlap.
    func scheduledProfile(at date: Date = Date()) -> NotchProfile? {
        profiles.first { $0.schedule.contains { $0.matches(date) } }
    }

    private func evaluateSchedule() {
        let scheduled = scheduledProfile()?.id
        defer { lastScheduledID = scheduled; scheduleChecked = true }
        // Only act when the schedule's answer changes, so a profile chosen by hand stays until then.
        // At launch the saved choice always stays.
        if !scheduleChecked {
            // A profile saved from the last run is kept; the schedule only decides on a first launch.
            if !hadSavedChoice, let scheduled, scheduled != activeID { activate(scheduled, bySchedule: true) }
            return
        }
        guard scheduled != lastScheduledID else { return }
        if let scheduled { activate(scheduled, bySchedule: true) }
        else if let fallback = profiles.first(where: { $0.schedule.isEmpty }) { activate(fallback.id, bySchedule: true) }
    }
}
