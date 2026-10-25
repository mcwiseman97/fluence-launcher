import AppKit
import LocalAuthentication
import Observation

/// The entry being written. The launcher and the window share it, so a half-typed line is never lost between them.
@MainActor
@Observable
final class JournalController {
    static let shared = JournalController()
    static let defaultTemplateKey = "journalDefaultTemplate"
    static let showPromptKey = "journalShowPrompt"
    static let lockKey = "journalLock"
    private(set) static var isLoaded = false

    private(set) var day = JournalCalendar.today
    var text = "" { didSet { if !loading && text != oldValue { changed() } } }
    var mood: Int? { didSet { if !loading && mood != oldValue { changed(immediately: true) } } }
    var tagsText = "" { didSet { if !loading && tagsText != oldValue { changed() } } }
    var preview = false
    private(set) var resetToken = 0
    private(set) var saveState = SaveState.saved
    let editor = MDEditorHandle()
    let store = JournalStore.shared

    enum SaveState { case saved, pending, failed }

    @ObservationIgnored private var loading = false
    @ObservationIgnored private var base = JournalEntry(day: JournalCalendar.today, body: "")
    @ObservationIgnored private var seed = ""
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    var wordCount: Int { JournalText.words(in: text) }
    var tags: [String] { JournalFile.parseTags(tagsText) }

    func start() {
        Self.isLoaded = true
        if !store.loaded { store.reload() }
        if saveState == .saved && text.isEmpty { open(day) }
    }

    /// Switches to another day, saving the current one first.
    func open(_ key: String) {
        guard JournalCalendar.isValid(key) else { return }
        flush()
        let entry = store.entry(for: key)
        loading = true
        day = key
        base = entry
        text = entry.body
        mood = entry.mood
        tagsText = entry.tags.joined(separator: ", ")
        seed = ""
        // A new, empty day starts from the default template (it is only saved once something is added to it).
        if !entry.hasContent, entry.mood == nil, key <= JournalCalendar.today,
           let id = UserDefaults.standard.string(forKey: Self.defaultTemplateKey), id != "blank",
           let template = store.templates.first(where: { $0.id == id }) {
            seed = JournalTemplates.render(template, day: key).trimmingCharacters(in: .whitespacesAndNewlines)
            text = seed
        }
        loading = false
        saveState = .saved
        resetToken += 1
    }

    func reloadFromDisk() {
        guard saveState == .saved else { return }
        store.reload()
        open(day)
    }

    // MARK: Editing

    func apply(_ template: JournalTemplate) {
        let rendered = JournalTemplates.render(template, day: day)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines) == seed {
            seed = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            text = rendered
            resetToken += 1
        } else if !editor.append("\n\n" + rendered) {
            text += "\n\n" + rendered
            resetToken += 1
        }
        changed()
    }

    func insertPrompt(_ prompt: String) {
        let block = "> \(prompt)\n\n"
        if text.isEmpty { text = block; resetToken += 1 }
        else if !editor.insertAtStart(block, select: NSRange(location: block.count, length: 0)) { text = block + text; resetToken += 1 }
        changed()
    }

    private func changed(immediately: Bool = false) {
        saveState = .pending
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .seconds(1.2)) }
            if !Task.isCancelled { self?.flush() }
        }
    }

    /// Writes the current entry now.
    func flush() {
        saveTask?.cancel(); saveTask = nil
        guard saveState == .pending else { return }
        var entry = base
        entry.day = day
        // Only the template's own words (nothing added) isn't an entry.
        entry.body = text.trimmingCharacters(in: .whitespacesAndNewlines) == seed ? "" : text
        entry.mood = mood
        entry.tags = tags
        let ok = store.save(entry)
        saveState = ok ? .saved : .failed
        if ok, let fresh = Optional(store.entry(for: day)) { base.created = fresh.created; base.extra = fresh.extra }
    }

    func deleteDay() {
        saveTask?.cancel()
        store.delete(day)
        loading = true
        text = ""; mood = nil; tagsText = ""; seed = ""
        base = JournalEntry(day: day, body: "")
        loading = false
        saveState = .saved
        resetToken += 1
    }
}

/// Optional lock: opening the journal asks for Touch ID or the Mac's password.
@MainActor
@Observable
final class JournalLock {
    static let shared = JournalLock()
    private(set) var unlocked = false
    private(set) var failure: String?
    private(set) var checking = false

    var enabled: Bool { UserDefaults.standard.bool(forKey: JournalController.lockKey) }
    var isLocked: Bool { enabled && !unlocked }

    func lock() { unlocked = false }

    func unlock() async {
        guard enabled, !unlocked, !checking else { return }
        checking = true; failure = nil
        defer { checking = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            failure = "This Mac can't verify you right now (\(error?.localizedDescription ?? "no passcode set")). Turn the lock off in Settings if that's expected."
            return
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your journal")
            unlocked = ok
        } catch {
            failure = (error as? LAError)?.code == .userCancel ? nil : error.localizedDescription
        }
    }
}
