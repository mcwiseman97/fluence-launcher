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
    /// Take tracking parameters (utm_*, fbclid, gclid …) out of copied links.
    public var cleanLinks: Bool
    /// Never record a copy that holds an adult link.
    public var blockAdultLinks: Bool
    /// Sites ("example.com", "*.bank.com", "site.com/account") whose links and page copies are never recorded.
    public var excludedSites: [String]

    public init(maxItems: Int = 500, maxTotalBytes: Int = 100_000_000, maxItemBytes: Int = 8_000_000, maxAgeDays: Int? = nil, skipSecrets: Bool = true,
                cleanLinks: Bool = true, blockAdultLinks: Bool = true, excludedSites: [String] = []) {
        self.cleanLinks = cleanLinks
        self.blockAdultLinks = blockAdultLinks
        self.excludedSites = excludedSites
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

    /// What a copy is, worked out before it is stored.
    struct Classified {
        var kind: String
        var category: ClipCategory
        var text: String?
        var preview: String
        var language: String?
        var colorHex: String?
        var mediaKind: String?
        var cleanedParams = 0
    }

    /// Sorts a piece of copied text into its column: a color, a link (cleaned of tracking), code, or plain text.
    static func classify(text: String, cleanLinks: Bool) -> Classified {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func firstLine(_ s: String) -> String {
            String(s.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces).prefix(200) ?? "")
        }
        if let color = ColorParser.parse(trimmed) {
            return Classified(kind: "text", category: .color, text: text, preview: trimmed, colorHex: color.storageHex)
        }
        if LinkCleaner.isLinkText(trimmed) {
            let cleaned = cleanLinks ? LinkCleaner.cleanText(trimmed) : (trimmed, 0)
            return Classified(kind: "text", category: .link, text: cleaned.0, preview: firstLine(cleaned.0), cleanedParams: cleaned.1)
        }
        if let language = CodeDetector.language(of: trimmed) {
            return Classified(kind: "text", category: .code, text: text, preview: firstLine(text), language: language)
        }
        return Classified(kind: "text", category: .text, text: text, preview: firstLine(text))
    }

    /// Adds an item, or moves an identical one back to the top. Returns nil when the item is empty, over the
    /// per-item limit, or kept out of history (a secret, an adult or excluded link).
    @discardableResult
    public func record(text: String?, imageData: Data?, filePaths: [String] = [], sourceApp: String?, sourceURL: String? = nil,
                       limits: ClipboardLimits = .init(), now: Date = .now) throws -> ClipboardEntry? {
        let payload: Data
        let classified: Classified
        var paths: [String] = []
        if !filePaths.isEmpty {
            paths = Array(filePaths.prefix(500))
            if ClipboardPrivacy.blocks(text: nil, sourceURL: sourceURL, blockAdult: limits.blockAdultLinks, excluded: limits.excludedSites) { return nil }
            payload = Data(paths.joined(separator: "\n").utf8)
            let kinds = paths.map { ClipFiles.mediaKind(path: $0) }
            var isDirectory = ObjCBool(false)
            let singleFolder = paths.count == 1 && FileManager.default.fileExists(atPath: paths[0], isDirectory: &isDirectory) && isDirectory.boolValue
            let allMedia = !kinds.isEmpty && kinds.allSatisfy { $0 != nil }
            classified = Classified(kind: "files", category: allMedia ? .media : .file, text: nil, preview: ClipFiles.summary(paths: paths),
                                    mediaKind: allMedia ? (Set(kinds).count == 1 ? kinds[0] : "image") : (singleFolder ? "folder" : nil))
        } else if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if limits.skipSecrets, SecretDetector.looksSensitive(text) { return nil }
            if ClipboardPrivacy.blocks(text: text, sourceURL: sourceURL, blockAdult: limits.blockAdultLinks, excluded: limits.excludedSites) { return nil }
            classified = Self.classify(text: text, cleanLinks: limits.cleanLinks)
            payload = Data((classified.text ?? text).utf8)
        } else if let imageData, !imageData.isEmpty {
            if ClipboardPrivacy.blocks(text: nil, sourceURL: sourceURL, blockAdult: limits.blockAdultLinks, excluded: limits.excludedSites) { return nil }
            payload = imageData
            classified = Classified(kind: "image", category: .media, text: nil,
                                    preview: "Image · \(ByteCountFormatter.string(fromByteCount: Int64(imageData.count), countStyle: .file))", mediaKind: "image")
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
            if existing.category.isEmpty { Self.apply(classified, paths: paths, to: existing) }
            try context.save()
            return existing
        }

        let entry = ClipboardEntry()
        Self.apply(classified, paths: paths, to: entry)
        entry.imageData = classified.kind == "image" ? imageData : nil
        entry.sourceApp = sourceApp
        entry.createdAt = now
        entry.byteCount = classified.kind == "files" ? 0 : payload.count
        entry.contentHash = digest
        entry.firstCopiedAt = now
        if classified.kind == "image", let imageData, let size = imageDimensions?(imageData) { entry.imageWidth = size.width; entry.imageHeight = size.height }
        context.insert(entry)
        try prune(limits: limits)
        try context.save()
        return entry
    }

    private static func apply(_ c: Classified, paths: [String], to entry: ClipboardEntry) {
        entry.kind = c.kind
        entry.category = c.category.rawValue
        entry.text = c.text
        entry.preview = c.preview
        entry.language = c.language
        entry.colorHex = c.colorHex
        entry.mediaKind = c.mediaKind
        entry.cleanedParams = c.cleanedParams
        entry.filePaths = paths
    }

    /// Gives history from before the columns a category (and its language or color), a batch at a time, so a long
    /// history is never held in memory whole. Returns how many were updated; run again until it returns 0.
    @discardableResult
    public func migrateCategories(batch: Int = 200, cleanLinks: Bool = false) throws -> Int {
        var descriptor = FetchDescriptor<ClipboardEntry>(predicate: #Predicate { $0.category == "" })
        descriptor.fetchLimit = batch
        let entries = try context.fetch(descriptor)
        for entry in entries {
            if entry.kind == "image" {
                entry.category = ClipCategory.media.rawValue
                entry.mediaKind = "image"
            } else {
                // Old text is classified as it is stored; links keep their original text.
                let c = Self.classify(text: entry.text ?? "", cleanLinks: cleanLinks)
                entry.category = c.category.rawValue
                entry.language = c.language
                entry.colorHex = c.colorHex
            }
        }
        if !entries.isEmpty { try context.save() }
        return entries.count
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
