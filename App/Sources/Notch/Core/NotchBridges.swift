import AppKit
import FluenceAI
import FluenceApps
import FluenceData
import Foundation
import SwiftData

// The notch owns no data of its own where Fluence already keeps it. Each module talks to one of these protocols, and
// the existing Fluence stores conform to them below, so calendar, reminders, notes, focus tracking, scenes, keep-awake,
// shortcuts, apps, widgets and AI all show the same data the rest of the app does. A test or preview can hand a module
// a different source without touching the views.

enum NotchAccess: Equatable { case unknown, granted, denied }

@MainActor protocol NotchCalendarSource: AnyObject {
    var notchAccess: NotchAccess { get }
    func notchRequestAccess() async -> Bool
    func notchEvents(from start: Date, to end: Date) -> [CalendarEvent]
}

/// A reminder as the notch needs it, plus enough to put it back after it is deleted.
struct NotchTrashedReminder: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var notes: String
    var listID: String
    var listTitle: String
    var due: Date?
    var dueHasTime: Bool
    var priority: Int
    var url: String
    var deletedAt = Date()
}

@MainActor protocol NotchReminderSource: AnyObject {
    var notchAccess: NotchAccess { get }
    var notchItems: [ReminderItem] { get }
    var notchLists: [ReminderList] { get }
    /// Reminders finished in the last week, newest first.
    var notchRecentlyDone: [ReminderItem] { get }
    var notchDefaultListID: String { get }
    func notchRequestAccess() async -> Bool
    func notchRefresh() async
    func notchAdd(title: String, due: Date?, hasTime: Bool, listID: String) async -> String?
    func notchSetCompleted(_ id: String, _ done: Bool) async
    /// Moves a reminder to another list (nil keeps its list) and finishes or reopens it; returns a message when it could not be saved.
    func notchMove(_ id: String, toListID: String?, completed: Bool) async -> String?
    /// Creates empty lists; returns a message when one could not be created.
    func notchCreateLists(_ titles: [String], colors: [String?]) async -> String?
    /// Every editable field of an existing reminder.
    func notchDraft(for id: String) -> ReminderDraft?
    /// Writes the draft over the reminder `id`; returns a message when it could not be saved.
    func notchSave(_ draft: ReminderDraft, editing id: String) async -> String?
    /// Deletes the reminder and returns what is needed to restore it.
    func notchDelete(_ id: String) async -> NotchTrashedReminder?
    func notchRestore(_ item: NotchTrashedReminder) async -> String?
}

@MainActor protocol NotchNotesSource: AnyObject {
    func notchRecentNotes(limit: Int) -> [(id: UUID, title: String, updated: Date)]
    func notchText(of id: UUID) -> String?
    /// Creates a note with `text` and returns its id.
    func notchCreate(_ text: String) -> UUID?
    func notchUpdate(_ id: UUID, text: String)
    func notchDelete(_ id: UUID)
    func notchOpenInLauncher(_ id: UUID)
}

@MainActor protocol NotchUsageSource: AnyObject {
    func notchStart()
    var notchToday: LedgerDay { get }
    func notchDays(_ count: Int) -> [(date: Date, day: LedgerDay)]
    var notchCurrentStreak: Double { get }
}

@MainActor protocol NotchKeepAwakeSource: AnyObject {
    var notchIsAwake: Bool { get }
    var notchAwakeUntil: Date? { get }
    func notchSetAwake(_ on: Bool, for seconds: TimeInterval?)
}

@MainActor protocol NotchScenesSource: AnyObject {
    var notchScenes: [DockScene] { get }
    func notchLaunch(_ id: UUID)
}

@MainActor protocol NotchShortcutsSource: AnyObject {
    var notchShortcutNames: [String] { get }
    func notchRefreshShortcuts()
    func notchRunShortcut(_ name: String) async -> (ok: Bool, message: String)
}

@MainActor protocol NotchAppsSource: AnyObject {
    var notchApps: [AppEntry] { get }
    /// Apps most launched from Fluence, best first.
    func notchFrequentApps(limit: Int) -> [AppEntry]
}

@MainActor protocol NotchWidgetSource: AnyObject {
    var notchWidgets: [DockWidget] { get }
}

@MainActor protocol NotchAISource: AnyObject {
    var notchAIReady: Bool { get }
    var notchAIName: String { get }
    func notchAsk(_ prompt: String, system: String) -> AsyncThrowingStream<String, Error>
}

/// Jarvis as the notch's page sees it: the same agent (tools, confirmations, voice, dictation, conversation) with a
/// screenshot and answer guidance attached to a request.
@MainActor protocol NotchJarvisSource: AnyObject {
    var notchJarvisReady: Bool { get }
    var notchJarvisLines: [JarvisLine] { get }
    var notchJarvisState: JarvisState { get }
    var notchJarvisConfirmation: JarvisConfirmation? { get }
    var notchJarvisSpeaks: Bool { get set }
    func notchJarvisSubmit(_ text: String, image: ChatImage?, guidance: String?, viaVoice: Bool)
    func notchJarvisAnswer(_ allow: Bool)
    func notchJarvisStop()
    var notchJarvisDictating: Bool { get }
    func notchJarvisToggleDictation(_ sink: JarvisDictation.Sink)
}

/// The sources the notch uses. `live` binds every one to the running Fluence stores.
@MainActor
struct NotchServices {
    var calendar: any NotchCalendarSource
    var reminders: any NotchReminderSource
    var notes: any NotchNotesSource
    var usage: any NotchUsageSource
    var keepAwake: any NotchKeepAwakeSource
    var scenes: any NotchScenesSource
    var shortcuts: any NotchShortcutsSource
    var apps: any NotchAppsSource
    var widgets: any NotchWidgetSource
    var ai: any NotchAISource
    var jarvis: any NotchJarvisSource

    static var live: NotchServices {
        NotchServices(calendar: CalendarStore.shared, reminders: RemindersStore.shared, notes: NotchNotesBridge.shared,
                      usage: FocusLedger.shared, keepAwake: CaffeineService.shared, scenes: ScenesModel.shared,
                      shortcuts: ShortcutsLibrary.shared, apps: NotchAppsBridge.shared, widgets: DockBarController.shared,
                      ai: NotchAIBridge.shared, jarvis: NotchJarvisBridge.shared)
    }
}

// MARK: - Calendar

extension CalendarStore: NotchCalendarSource {
    var notchAccess: NotchAccess {
        switch access { case .granted: .granted; case .denied: .denied; case .unknown: .unknown }
    }
    func notchRequestAccess() async -> Bool { await ensureAccess() }
    func notchEvents(from start: Date, to end: Date) -> [CalendarEvent] { events(from: start, to: end) }
}

// MARK: - Reminders

extension RemindersStore: NotchReminderSource {
    var notchAccess: NotchAccess {
        switch access { case .granted: .granted; case .denied: .denied; case .unknown: .unknown }
    }
    var notchItems: [ReminderItem] { incomplete }
    var notchLists: [ReminderList] { lists }
    var notchRecentlyDone: [ReminderItem] { recentlyCompleted }
    var notchDefaultListID: String { defaultListID }
    func notchRequestAccess() async -> Bool { await ensureAccess() }
    func notchRefresh() async { await refresh() }

    func notchAdd(title: String, due: Date?, hasTime: Bool, listID: String) async -> String? {
        var draft = ReminderDraft()
        draft.title = title
        draft.listID = listID.isEmpty ? defaultListID : listID
        if let due { draft.hasDate = true; draft.hasTime = hasTime; draft.date = due }
        return await save(draft)
    }

    func notchSetCompleted(_ id: String, _ done: Bool) async { await setCompleted(id, done) }
    func notchMove(_ id: String, toListID: String?, completed: Bool) async -> String? { await move(id, toListID: toListID, completed: completed) }
    func notchCreateLists(_ titles: [String], colors: [String?]) async -> String? { await createLists(titles, colors: colors) }
    func notchDraft(for id: String) -> ReminderDraft? { draft(for: id) }
    func notchSave(_ draft: ReminderDraft, editing id: String) async -> String? { await save(draft, editing: id) }

    func notchDelete(_ id: String) async -> NotchTrashedReminder? {
        guard let item = item(id: id) else { return nil }
        let snapshot = NotchTrashedReminder(title: item.title, notes: item.notes, listID: item.listID, listTitle: item.listTitle,
                                            due: item.due, dueHasTime: item.dueHasTime, priority: item.priority,
                                            url: item.url?.absoluteString ?? "")
        await delete(id)
        return snapshot
    }

    func notchRestore(_ item: NotchTrashedReminder) async -> String? {
        var draft = ReminderDraft()
        draft.title = item.title
        draft.notes = item.notes
        draft.urlText = item.url
        draft.listID = lists.contains { $0.id == item.listID } ? item.listID : defaultListID
        draft.priority = item.priority
        if let due = item.due { draft.hasDate = true; draft.hasTime = item.dueHasTime; draft.date = due }
        return await save(draft)
    }
}

// MARK: - Notes (the launcher's Quick Notes, in Fluence's SwiftData store)

@MainActor
final class NotchNotesBridge: NotchNotesSource {
    static let shared = NotchNotesBridge()

    private var context: ModelContext? { AppDelegate.shared?.dataContainer.mainContext }

    private func fetch(_ id: UUID) -> Note? {
        (try? context?.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })))?.first
    }

    func notchRecentNotes(limit: Int) -> [(id: UUID, title: String, updated: Date)] {
        var descriptor = FetchDescriptor<Note>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        descriptor.fetchLimit = limit
        return ((try? context?.fetch(descriptor)) ?? []).map { ($0.id, $0.title, $0.updatedAt) }
    }

    func notchText(of id: UUID) -> String? { fetch(id)?.body }

    func notchCreate(_ text: String) -> UUID? {
        guard let context else { return nil }
        let note = Note(body: text)
        context.insert(note)
        try? context.save()
        return note.id
    }

    func notchUpdate(_ id: UUID, text: String) {
        guard let note = fetch(id) else { return }
        note.update(body: text)
        try? context?.save()
    }

    func notchDelete(_ id: UUID) {
        guard let note = fetch(id) else { return }
        context?.delete(note)
        try? context?.save()
    }

    func notchOpenInLauncher(_ id: UUID) {
        NotchController.shared.collapse()
        AppDelegate.shared?.openTool(LauncherTool.notes.id)
    }
}

// MARK: - Screen time (Focus Ledger)

extension FocusLedger: NotchUsageSource {
    func notchStart() { start() }
    var notchToday: LedgerDay { today }
    var notchCurrentStreak: Double { streak }
    func notchDays(_ count: Int) -> [(date: Date, day: LedgerDay)] {
        let calendar = Calendar.current
        return (0..<max(count, 1)).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            return (date, days[Self.key(for: date)] ?? LedgerDay())
        }
    }
}

// MARK: - Keep awake (Caffeine)

extension CaffeineService: NotchKeepAwakeSource {
    var notchIsAwake: Bool { isActive }
    var notchAwakeUntil: Date? { until }
    func notchSetAwake(_ on: Bool, for seconds: TimeInterval?) {
        if on { start(for: seconds) } else { stop() }
    }
}

// MARK: - Scenes

extension ScenesModel: NotchScenesSource {
    var notchScenes: [DockScene] { scenes }
    func notchLaunch(_ id: UUID) { if let scene = scene(id) { launch(scene) } }
}

// MARK: - Shortcuts

extension ShortcutsLibrary: NotchShortcutsSource {
    var notchShortcutNames: [String] { names }
    func notchRefreshShortcuts() { refresh() }
    func notchRunShortcut(_ name: String) async -> (ok: Bool, message: String) {
        let outcome = await Self.run(name, input: nil)
        return (outcome.ok, outcome.ok ? outcome.output : outcome.error)
    }
}

// MARK: - Apps (the launcher's app index and launch history)

@MainActor
final class NotchAppsBridge: NotchAppsSource {
    static let shared = NotchAppsBridge()

    var notchApps: [AppEntry] { AppDelegate.shared?.appIndex.apps ?? [] }

    func notchFrequentApps(limit: Int) -> [AppEntry] {
        guard let usage = AppDelegate.shared?.usage else { return [] }
        let history = usage.snapshot.frecency
        let now = Date.now
        return notchApps
            .filter { history[$0.launcherID] != nil || usage.isFavorite($0.launcherID) }
            .map { (app: $0, favorite: usage.isFavorite($0.launcherID), used: history[$0.launcherID]?.value(at: now) ?? 0) }
            .sorted {
                if $0.favorite != $1.favorite { return $0.favorite }
                return $0.used != $1.used ? $0.used > $1.used : $0.app.name < $1.app.name
            }
            .prefix(limit).map(\.app)
    }
}

// MARK: - Dock widgets

extension DockBarController: NotchWidgetSource {
    /// Widgets that make sense in a slot: everything except folder tiles, which belong to the Dock.
    var notchWidgets: [DockWidget] {
        allWidgets().filter { !$0.id.hasPrefix("folder:") && !BuiltInDockWidgets.dockOnlyIDs.contains($0.id) }
    }
}

// MARK: - AI (the providers set up in Settings → Ask AI, keys from the Keychain)

@MainActor
final class NotchAIBridge: NotchAISource {
    static let shared = NotchAIBridge()

    var notchAIReady: Bool { AISettings.shared.isUsable(AISettings.shared.resolvedDefault) }
    var notchAIName: String { AISettings.shared.resolvedDefault.name }

    func notchAsk(_ prompt: String, system: String) -> AsyncThrowingStream<String, Error> {
        let provider = AISettings.shared.resolvedDefault
        let client = AISettings.shared.client(for: provider)
        let turns = [ChatTurn(role: .user, content: prompt)]
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var model = provider.model
                    if model.isEmpty { model = try await client.listModels().first ?? "" }
                    if model.isEmpty { throw AIError.noModel }
                    for try await piece in client.stream(turns: turns, system: system, model: model) {
                        continuation.yield(piece)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Jarvis (the agent itself: tools, confirmations, voice and dictation)

@MainActor
final class NotchJarvisBridge: NotchJarvisSource {
    static let shared = NotchJarvisBridge()
    private var agent: JarvisAgent { JarvisAgent.shared }

    var notchJarvisReady: Bool { JarvisAgent.route() != nil }
    var notchJarvisLines: [JarvisLine] { agent.lines }
    var notchJarvisState: JarvisState { agent.state }
    var notchJarvisConfirmation: JarvisConfirmation? { agent.confirmation }
    var notchJarvisSpeaks: Bool {
        get { agent.speaks }
        set { UserDefaults.standard.set(newValue, forKey: JarvisAgent.speakKey); if !newValue { agent.stop() } }
    }

    func notchJarvisSubmit(_ text: String, image: ChatImage?, guidance: String?, viaVoice: Bool) {
        agent.attachedImage = image
        agent.attachedGuidance = guidance
        agent.submit(text, viaVoice: viaVoice)
    }

    func notchJarvisAnswer(_ allow: Bool) { agent.answerConfirmation(allow) }
    func notchJarvisStop() { agent.stop() }
    var notchJarvisDictating: Bool { JarvisDictation.shared.isListening }

    func notchJarvisToggleDictation(_ sink: JarvisDictation.Sink) {
        let dictation = JarvisDictation.shared
        if dictation.isListening {
            dictation.stop(submit: true)
        } else {
            dictation.sink = sink
            dictation.toggle(send: false)
        }
    }
}
