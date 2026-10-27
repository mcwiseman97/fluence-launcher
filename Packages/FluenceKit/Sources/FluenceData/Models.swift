import Foundation
import SwiftData

// Every property has a default and nothing is unique, which is what CloudKit
// sync requires of a SwiftData schema, so turning sync on later needs no migration.

@Model
public final class Note {
    public var id: UUID = UUID()
    public var title: String = ""
    public var body: String = ""
    public var isPinned: Bool = false
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(body: String = "") {
        self.body = body
        self.title = NoteTitle.derive(from: body)
    }

    /// Saves new text and refreshes the title from its first line.
    public func update(body newBody: String) {
        guard newBody != body else { return }
        body = newBody
        title = NoteTitle.derive(from: newBody)
        updatedAt = Date()
    }
}

public enum NoteTitle {
    public static func derive(from body: String) -> String {
        let first = body.split(whereSeparator: \.isNewline)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? "Untitled" : String(trimmed.prefix(80))
    }
}

@Model
public final class ClipboardEntry {
    public var id: UUID = UUID()
    /// "text", "image" or "files".
    public var kind: String = "text"
    public var text: String?
    @Attribute(.externalStorage) public var imageData: Data?
    /// One line for lists: the start of the text, or a description of the image.
    public var preview: String = ""
    public var sourceApp: String?
    public var isPinned: Bool = false
    public var createdAt: Date = Date()
    public var byteCount: Int = 0
    public var contentHash: String = ""
    /// How many times this exact content was copied.
    public var copyCount: Int = 1
    public var firstCopiedAt: Date = Date()
    /// Pixel size of an image, 0 for text.
    public var imageWidth: Int = 0
    public var imageHeight: Int = 0
    /// The column the item sorts into (`ClipCategory.rawValue`); empty only on history from before columns, until it is migrated.
    public var category: String = ""
    /// The language of code ("swift", "python", …).
    public var language: String?
    /// The files or folders a "files" item stands for, in the order they were copied. Only paths are kept, never their contents.
    public var filePaths: [String] = []
    /// A color item's value as "#RRGGBB" or "#RRGGBBAA", for its swatch and sorting.
    public var colorHex: String?
    /// "image", "video" or "audio" for media; "folder" for a single folder.
    public var mediaKind: String?
    /// How many tracking parameters were taken out of a link when it was recorded.
    public var cleanedParams: Int = 0

    public init() {}

    public var clipCategory: ClipCategory { ClipCategory(rawValue: category) ?? .text }
    public var contentKind: ContentKind {
        switch kind {
        case "image": .image
        case "files": .path
        default: ContentKind.detect(text ?? "")
        }
    }
    public var stats: TextStats? { text.map(TextStats.init) }
}

@Model
public final class Snippet {
    public var id: UUID = UUID()
    public var name: String = ""
    /// Short trigger word, matched when searching.
    public var keyword: String = ""
    public var text: String = ""
    public var useCount: Int = 0
    public var createdAt: Date = Date()

    public init(name: String = "", keyword: String = "", text: String = "") {
        self.name = name
        self.keyword = keyword
        self.text = text
    }
}

/// One Ask AI chat. Messages point back by `conversationID` rather than through a
/// relationship, which keeps the schema CloudKit-friendly.
@Model
public final class ChatConversation {
    public var id: UUID = UUID()
    public var title: String = "New Chat"
    /// True once the user renamed it, so the automatic title stops changing.
    public var hasCustomTitle: Bool = false
    public var providerID: String = ""
    public var model: String = ""
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public init(providerID: String = "", model: String = "") {
        self.providerID = providerID
        self.model = model
    }

    /// The first question names the chat until the user renames it.
    public func adoptTitle(from firstMessage: String) {
        guard !hasCustomTitle, title == "New Chat" else { return }
        let line = firstMessage.split(whereSeparator: \.isNewline).first.map(String.init) ?? firstMessage
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { title = String(trimmed.prefix(60)) }
    }
}

@Model
public final class ChatMessage {
    public var id: UUID = UUID()
    public var conversationID: UUID = UUID()
    /// "user" or "assistant".
    public var role: String = "user"
    public var content: String = ""
    public var model: String = ""
    /// Set when generation failed or was stopped, so the chat can show why.
    public var errorText: String?
    public var createdAt: Date = Date()

    public init(conversationID: UUID, role: String, content: String, model: String = "") {
        self.conversationID = conversationID
        self.role = role
        self.content = content
        self.model = model
    }
}

public enum FluenceStore {
    public static let schema = Schema([Note.self, ClipboardEntry.self, Snippet.self, ChatConversation.self, ChatMessage.self])

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/Fluence.store")
    }

    /// `cloudKit` stays false until the app has an iCloud container and
    /// entitlements; the schema above is already compatible with turning it on.
    public static func makeContainer(inMemory: Bool = false, cloudKit: Bool = false, url: URL? = nil) throws -> ModelContainer {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        } else {
            let storeURL = url ?? defaultURL
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            configuration = ModelConfiguration("Fluence", schema: schema, url: storeURL, cloudKitDatabase: cloudKit ? .automatic : .none)
        }
        return try ModelContainer(for: schema, configurations: configuration)
    }
}
