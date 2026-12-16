import FluenceFiles
import Foundation

/// One change Folder Rules made, written down before and after it happens so it can be undone, even after a crash.
struct FROp: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case rename, move, copy, tag, comment, makeFolder }
    var kind: Kind
    var from: String
    var to: String
    var identity: FRIdentity?
    var tagsAdded: [String] = []
    var previousComment: String?
    var done = false
    var undone = false
}

/// One file's part of a batch.
struct FRBatchItem: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var originalPath: String
    var finalPath: String
    var ruleNames: [String]
    var summary: String
    var ops: [FROp]
    var cloud: Bool
    var error: String?
    var undone = false
    var undoNote: String?

    var originalName: String { (originalPath as NSString).lastPathComponent }
    var finalName: String { (finalPath as NSString).lastPathComponent }
}

/// Everything one wave of new files caused in one folder.
struct FRBatch: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var date = Date()
    var folderID: UUID
    var folderName: String
    var items: [FRBatchItem] = []
    /// False while it runs. A batch left like this by a crash is offered for undo at the next launch.
    var complete = false
    var undone = false

    var activeItems: [FRBatchItem] { items.filter { !$0.undone && $0.error == nil && $0.ops.contains(where: \.done) } }
    var usedCloud: Bool { items.contains(where: \.cloud) }
}

/// The history folder: one small JSON file per batch, kept 90 days (adjustable).
enum FRJournal {
    static let tool = "FolderRules"
    static let retentionKey = "folderRulesHistoryDays"

    static var directory: URL {
        let dir = ToolStorage.directory(tool).appending(path: "History", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func url(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".json") }

    static func save(_ batch: FRBatch) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(batch) else { return }
        let url = url(batch.id)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func load(_ url: URL) -> FRBatch? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(FRBatch.self, from: $0) }
    }

    /// Newest first.
    static func all(limit: Int = 300) -> [FRBatch] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.filter { $0.pathExtension == "json" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        return sorted.prefix(limit).compactMap(load).sorted { $0.date > $1.date }
    }

    /// Drops history older than the retention setting. These are Folder Rules' own notes, never the person's files.
    static func prune() {
        let days = UserDefaults.standard.object(forKey: retentionKey) as? Int ?? 90
        let cutoff = Date().addingTimeInterval(-Double(max(7, days)) * 86_400)
        for batch in all(limit: 5000) where batch.date < cutoff && batch.complete {
            try? FileManager.default.removeItem(at: url(batch.id))
        }
    }
}
