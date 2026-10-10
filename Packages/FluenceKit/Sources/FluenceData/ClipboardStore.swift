import CryptoKit
import Foundation
import ImageIO
import SwiftData

public struct ClipboardLimits: Sendable, Equatable {
    public var maxItems: Int
    public var maxTotalBytes: Int
    public var maxItemBytes: Int
    /// Items older than this many days are dropped (pinned items never are). `nil` keeps everything.
    public var maxAgeDays: Int?
    /// Skip text that looks like a password, API key or card number.
    public var skipSecrets: Bool

    public init(maxItems: Int = 500, maxTotalBytes: Int = 100_000_000, maxItemBytes: Int = 8_000_000, maxAgeDays: Int? = nil, skipSecrets: Bool = true) {
        self.maxItems = maxItems
        self.maxTotalBytes = maxTotalBytes
        self.maxItemBytes = maxItemBytes
        self.maxAgeDays = maxAgeDays
        self.skipSecrets = skipSecrets
    }
}

/// Records and prunes clipboard history. Pinned items are never pruned.
@MainActor
public struct ClipboardStore {
    public let context: ModelContext

    public init(context: ModelContext) { self.context = context }

    /// Reads pixel dimensions for an image. Supplied by the app (the data package has no image framework dependency beyond ImageIO).
    public var imageDimensions: (@Sendable (Data) -> (width: Int, height: Int)?)? = { data in
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Adds an item, or moves an identical one back to the top. Returns nil when
    /// the item is empty or over the per-item limit.
    @discardableResult
    public func record(text: String?, imageData: Data?, sourceApp: String?, limits: ClipboardLimits = .init(), now: Date = .now) throws -> ClipboardEntry? {
        let payload: Data
        let kind: String
        let preview: String
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if limits.skipSecrets, SecretDetector.looksSensitive(text) { return nil }
            payload = Data(text.utf8)
            kind = "text"
            preview = String(text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces).prefix(200) ?? "")
        } else if let imageData, !imageData.isEmpty {
            payload = imageData
            kind = "image"
            preview = "Image · \(ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file))"
        } else {
            return nil
        }
        guard payload.count <= limits.maxItemBytes else { return nil }

        let digest = Self.hash(payload)
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.contentHash == digest })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.createdAt = now
            existing.copyCount += 1
            if existing.sourceApp == nil { existing.sourceApp = sourceApp }
            try context.save()
            return existing
        }

        let entry = ClipboardEntry()
        entry.kind = kind
        entry.text = kind == "text" ? text : nil
        entry.imageData = kind == "image" ? imageData : nil
        entry.preview = preview
        entry.sourceApp = sourceApp
        entry.createdAt = now
        entry.byteCount = payload.count
        entry.contentHash = digest
        entry.firstCopiedAt = now
        if kind == "image", let imageData, let size = imageDimensions?(imageData) { entry.imageWidth = size.width; entry.imageHeight = size.height }
        context.insert(entry)
        try prune(limits: limits)
        try context.save()
        return entry
    }

    public func prune(limits: ClipboardLimits) throws {
        var descriptor = FetchDescriptor<ClipboardEntry>(
            predicate: #Predicate { $0.isPinned == false },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = nil
        let cutoff = limits.maxAgeDays.map { Date().addingTimeInterval(-Double($0) * 86_400) }
        var total = 0
        for (index, entry) in try context.fetch(descriptor).enumerated() {
            total += entry.byteCount
            if index >= limits.maxItems || total > limits.maxTotalBytes || (cutoff.map { entry.createdAt < $0 } ?? false) { context.delete(entry) }
        }
    }

    public func togglePin(_ entry: ClipboardEntry) throws {
        entry.isPinned.toggle()
        try context.save()
    }

    public func delete(_ entry: ClipboardEntry) throws {
        context.delete(entry)
        try context.save()
    }

    public func deleteAll(keepPinned: Bool = true) throws {
        for entry in try context.fetch(FetchDescriptor<ClipboardEntry>()) where !(keepPinned && entry.isPinned) {
            context.delete(entry)
        }
        try context.save()
    }
}
