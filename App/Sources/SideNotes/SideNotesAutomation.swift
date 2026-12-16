import AppIntents
import AppKit
import FluenceTools

/// What links, Shortcuts and AppleScript can do with the notes. All of it reads or adds; changing a note replaces its
/// words only when a script or Shortcut of yours asks for that note, and nothing here deletes.
@MainActor
enum SideNotesAutomation {
    static var store: SideNotesStore { .shared }
    private static let longest = 100_000

    static func link(_ id: UUID) -> String { "fluence://sidenote/\(id.uuidString)" }

    /// A note named by its link, its id or its title.
    static func note(_ reference: String) -> SideNote? {
        let text = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = UUID(uuidString: String(text.split(separator: "/").last ?? "")), let note = store.library.note(id) { return note }
        return store.library.notes(in: nil).first { $0.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private static func folderID(_ name: String?) -> UUID? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return store.library.folder(named: name)?.id ?? store.newFolder(name)
    }

    static func create(_ text: String, folder: String?) -> UUID {
        let id = store.newNote(String(text.prefix(longest)), in: folderID(folder))
        store.flush()
        return id
    }

    static func createFolder(_ name: String) -> Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, store.library.folder(named: name) == nil else { return false }
        store.newFolder(name)
        store.flush()
        return true
    }

    static func change(_ reference: String, text: String, appending: Bool) -> Bool {
        guard let note = note(reference) else { return false }
        let new = appending ? (note.text.isEmpty || note.text.hasSuffix("\n") ? note.text + text : note.text + "\n" + text) : text
        store.setText(note.id, String(new.prefix(longest * 4)))
        store.flush()
        return true
    }

    /// `fluence://sidenotes`, `fluence://sidenotes/new?text=…&folder=…`, `fluence://sidenote/<id>`, `fluence://sidefolder/<id>`.
    static func handle(host: String, path: [String], query: [URLQueryItem]) {
        let controller = SideNotesController.shared
        guard controller.enabled else { return }
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        switch host {
        case "sidenote":
            if let id = path.first.flatMap(UUID.init(uuidString:)), store.library.note(id) != nil {
                controller.showThen { SideNotesActions.show(id) }
            }
        case "sidefolder":
            if let id = path.first.flatMap(UUID.init(uuidString:)), store.library.folder(id) != nil {
                controller.showThen { SideNotesActions.folder = id }
            }
        case "sidenotes":
            if path.first == "new" {
                // A link can add a note, never touch one. It doesn't create folders either.
                let folder = value("folder").flatMap { store.library.folder(named: $0)?.id } ?? SideNotesActions.folder
                let id = store.newNote(String((value("text") ?? "").prefix(20_000)), in: folder)
                controller.showThen { SideNotesActions.show(id) }
            } else {
                controller.showThen {}
            }
        default:
            break
        }
    }
}

// MARK: - Shortcuts

struct CreateSideNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Side Note"
    static let description = IntentDescription("Adds a note to Fluence Side Notes and returns its link.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Parameter(title: "Folder") var folder: String?

    @MainActor func perform() async throws -> some ReturnsValue<String> {
        .result(value: SideNotesAutomation.link(SideNotesAutomation.create(text, folder: folder)))
    }
}

struct AppendSideNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Side Note"
    static let description = IntentDescription("Adds lines to the end of a side note.")

    @Parameter(title: "Note", description: "Its title or link") var note: String
    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String

    @MainActor func perform() async throws -> some IntentResult {
        guard SideNotesAutomation.change(note, text: text, appending: true) else { throw $note.needsValueError("No side note has that title or link.") }
        return .result()
    }
}

struct FindSideNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Side Notes"
    static let description = IntentDescription("The links of the side notes that contain every word.")

    @Parameter(title: "Words") var words: String

    @MainActor func perform() async throws -> some ReturnsValue<[String]> {
        .result(value: SideNotesAutomation.store.library.search(words).map { SideNotesAutomation.link($0.id) })
    }
}

struct GetSideNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Side Note"
    static let description = IntentDescription("The text of a side note.")

    @Parameter(title: "Note", description: "Its title or link") var note: String

    @MainActor func perform() async throws -> some ReturnsValue<String> {
        guard let found = SideNotesAutomation.note(note) else { throw $note.needsValueError("No side note has that title or link.") }
        return .result(value: found.text)
    }
}

struct CreateSideFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "New Side Folder"
    static let description = IntentDescription("Adds a folder to Fluence Side Notes.")

    @Parameter(title: "Name") var name: String

    @MainActor func perform() async throws -> some IntentResult {
        _ = SideNotesAutomation.createFolder(name)
        return .result()
    }
}

struct ShowSideNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Side Notes"
    static let description = IntentDescription("Opens the side panel.")

    @MainActor func perform() async throws -> some IntentResult {
        SideNotesController.shared.showThen {}
        return .result()
    }
}

// MARK: - AppleScript

private func sideScript<T: Sendable>(_ work: @MainActor () -> T) -> T { MainActor.assumeIsolated(work) }

@objc(SNScriptCreateNote) final class SNScriptCreateNote: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let text = (directParameter as? String) ?? "", folder = evaluatedArguments?["folder"] as? String
        let result: String = sideScript { SideNotesAutomation.link(SideNotesAutomation.create(text, folder: folder)) }
        return result
    }
}

@objc(SNScriptCreateFolder) final class SNScriptCreateFolder: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let name = (directParameter as? String) ?? ""
        let made: Bool = sideScript { SideNotesAutomation.createFolder(name) }
        return made
    }
}

@objc(SNScriptListFolders) final class SNScriptListFolders: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let names: String = sideScript { SideNotesStore.shared.library.sortedFolders.map(\.name).joined(separator: "\n") }
        return names
    }
}

@objc(SNScriptSearch) final class SNScriptSearch: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let words = (directParameter as? String) ?? ""
        let found: String = sideScript {
            SideNotesStore.shared.library.search(words).map { SideNotesAutomation.link($0.id) + "\t" + $0.title }.joined(separator: "\n")
        }
        return found
    }
}

@objc(SNScriptGetNote) final class SNScriptGetNote: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let reference = (directParameter as? String) ?? ""
        let text: String? = sideScript { SideNotesAutomation.note(reference)?.text }
        guard let text else {
            scriptErrorNumber = errAENoSuchObject
            scriptErrorString = "No side note has that title or link."
            return nil
        }
        return text
    }
}

@objc(SNScriptChangeNote) final class SNScriptChangeNote: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let reference = (directParameter as? String) ?? ""
        let text = (evaluatedArguments?["text"] as? String) ?? ""
        let appending = (evaluatedArguments?["appending"] as? Bool) ?? false
        let changed: Bool = sideScript { SideNotesAutomation.change(reference, text: text, appending: appending) }
        return changed
    }
}

@objc(SNScriptShow) final class SNScriptShow: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        sideScript { SideNotesController.shared.showThen {} }
        return nil
    }
}
