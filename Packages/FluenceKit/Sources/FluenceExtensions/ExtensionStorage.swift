import Foundation

/// A small key-value store private to one extension, kept as a JSON file. Values are JSON text.
final class ExtensionStorage: @unchecked Sendable {
    static let quotaBytes = 256 * 1024
    static let maxKeyLength = 128

    private let lock = NSLock()
    private let fileURL: URL?
    private var values: [String: String]

    /// `directory` nil keeps everything in memory only.
    init(extensionID: String, directory: URL?) {
        fileURL = directory?.appendingPathComponent(extensionID + ".json")
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: String].self, from: data) {
            values = stored
        } else {
            values = [:]
        }
    }

    func get(_ key: String) -> String? { lock.withLock { values[key] } }
    func keys() -> [String] { lock.withLock { values.keys.sorted() } }

    func set(_ key: String, json: String) throws {
        guard !key.isEmpty, key.count <= Self.maxKeyLength else { throw StorageError.badKey }
        try lock.withLock {
            var updated = values
            updated[key] = json
            let size = updated.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
            guard size <= Self.quotaBytes else { throw StorageError.quotaExceeded }
            values = updated
            try persist()
        }
    }

    func remove(_ key: String) {
        lock.withLock {
            values[key] = nil
            try? persist()
        }
    }

    /// Deletes everything (used when the extension is uninstalled).
    func clear() {
        lock.withLock {
            values = [:]
            if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        }
    }

    private func persist() throws {
        guard let fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: fileURL, options: .atomic)
    }

    enum StorageError: LocalizedError {
        case badKey, quotaExceeded
        var errorDescription: String? {
            switch self {
            case .badKey: "Storage keys must be 1 to 128 characters."
            case .quotaExceeded: "The extension's storage is full (256 KB)."
            }
        }
    }
}
