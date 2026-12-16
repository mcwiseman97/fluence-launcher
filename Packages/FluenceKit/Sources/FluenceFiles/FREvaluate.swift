import Foundation

/// Everything known about one item when rules look at it. Details are filled first; `content` is filled only if a
/// rule needs it (text inside, AI), because reading content costs time.
public struct FRFacts: Sendable, Hashable {
    public var path: String
    /// Full name with extension.
    public var name: String
    public var isFolder: Bool
    public var kind: FRKind
    public var size: Int64
    public var added: Date?
    public var created: Date?
    public var modified: Date?
    public var lastOpened: Date?
    public var taken: Date?
    public var sourceURLs: [String]
    public var tags: [String]
    /// 0 = directly inside the watched folder.
    public var depth: Int
    /// Folder names between the watched folder and the item, outermost first.
    public var subfolders: [String]
    public var isScreenshot: Bool
    public var width: Int?
    public var height: Int?
    public var camera: String?
    public var content: FRContent?

    public init(path: String, name: String, isFolder: Bool = false, kind: FRKind = .other, size: Int64 = 0,
                added: Date? = nil, created: Date? = nil, modified: Date? = nil, lastOpened: Date? = nil, taken: Date? = nil,
                sourceURLs: [String] = [], tags: [String] = [], depth: Int = 0, subfolders: [String] = [],
                isScreenshot: Bool = false, width: Int? = nil, height: Int? = nil, camera: String? = nil, content: FRContent? = nil) {
        self.path = path; self.name = name; self.isFolder = isFolder; self.kind = kind; self.size = size
        self.added = added; self.created = created; self.modified = modified; self.lastOpened = lastOpened; self.taken = taken
        self.sourceURLs = sourceURLs; self.tags = tags; self.depth = depth; self.subfolders = subfolders
        self.isScreenshot = isScreenshot; self.width = width; self.height = height; self.camera = camera; self.content = content
    }

    public var baseName: String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty || isFolder ? name : String(name.dropLast(ext.count + 1))
    }
    public var fileExtension: String { isFolder ? "" : (name as NSString).pathExtension }
    public var parentName: String { ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent }
}

/// What was read from inside a file (in the analysis helper).
public struct FRContent: Codable, Sendable, Hashable {
    /// Text of the file: PDF text, document text, or text read from a picture.
    public var text: String
    /// What Vision sees in a picture, best first, with confidence.
    public var labels: [FRLabel]
    public var title: String?
    public var author: String?
    public var pageCount: Int?
    public var width: Int?
    public var height: Int?
    public var taken: Date?
    public var camera: String?
    /// A small JPEG (no location or camera data) for models that look at pictures.
    public var preview: Data?
    /// SHA-256 of the content, for caching AI answers.
    public var digest: String
    public var note: String?
    /// What the picture looks like, as numbers: close vectors mean similar pictures.
    public var vector: [Float]?
    /// Length of a recording or video, in seconds.
    public var duration: Double?

    public init(text: String = "", labels: [FRLabel] = [], title: String? = nil, author: String? = nil, pageCount: Int? = nil,
                width: Int? = nil, height: Int? = nil, taken: Date? = nil, camera: String? = nil, preview: Data? = nil,
                digest: String = "", note: String? = nil) {
        self.text = text; self.labels = labels; self.title = title; self.author = author; self.pageCount = pageCount
        self.width = width; self.height = height; self.taken = taken; self.camera = camera; self.preview = preview
        self.digest = digest; self.note = note
    }
}

public struct FRLabel: Codable, Sendable, Hashable {
    public var name: String
    public var confidence: Double
    public init(name: String, confidence: Double) { self.name = name; self.confidence = confidence }
}

/// A model's answer about one file: its plain-word title and a one-sentence description.
public struct FRInsight: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable { case apple, localModel, cloud, basic }
    public var title: String
    public var summary: String
    /// A date the content itself refers to, already in words ("Nov 27, 2026"), when there is a meaningful one.
    public var contentDate: String?
    public var confidence: Double
    public var source: Source
    public init(title: String, summary: String, contentDate: String? = nil, confidence: Double, source: Source) {
        self.title = title; self.summary = summary; self.contentDate = contentDate; self.confidence = confidence; self.source = source
    }
}

/// An AI answer to one condition.
public struct FRAnswer: Codable, Sendable, Hashable {
    public var yes: Bool
    /// For an AI category, the category picked (nil when none fits).
    public var category: String?
    public var confidence: Double
    public var cloud: Bool
    public init(yes: Bool, category: String? = nil, confidence: Double, cloud: Bool = false) {
        self.yes = yes; self.category = category; self.confidence = confidence; self.cloud = cloud
    }
}

/// True, false, or not known yet (the condition needs content or an AI answer).
public enum FRTri: Sendable, Equatable { case yes, no, unknown }

public enum FREvaluate {
    /// Checks one condition with what is known. Content and AI conditions are `.unknown` until their data is there.
    public static func check(_ condition: FRCondition, _ facts: FRFacts, answers: [FRCondition: FRAnswer] = [:], now: Date = Date()) -> FRTri {
        func tri(_ b: Bool) -> FRTri { b ? .yes : .no }
        switch condition {
        case .kind(let kinds):
            if kinds.isEmpty { return .yes }
            // A screenshot is also an image.
            return tri(kinds.contains(facts.kind) || (facts.kind == .screenshot && kinds.contains(.image)))
        case .name(let op, let text):
            return tri(textMatches(facts.name, op, text) || (op != .doesNotContain && op != .isExactly && textMatches(facts.baseName, op, text)))
        case .fileExtension(let list):
            let ext = facts.fileExtension.lowercased()
            return tri(list.contains { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) == ext })
        case .size(let cmp, let bytes):
            return tri(compare(facts.size, cmp, bytes))
        case .date(let field, let op, let days):
            let date: Date?
            switch field {
            case .added: date = facts.added
            case .created: date = facts.created
            case .modified: date = facts.modified
            case .lastOpened: date = facts.lastOpened ?? facts.added ?? facts.created
            case .taken: date = facts.taken ?? facts.content?.taken
            }
            guard let date else { return .no }
            let age = now.timeIntervalSince(date) / 86_400
            return tri(op == .olderThan ? age > Double(days) : age <= Double(days))
        case .source(let text):
            let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
            if needle.isEmpty { return tri(!facts.sourceURLs.isEmpty) }
            return tri(facts.sourceURLs.contains { $0.lowercased().contains(needle) })
        case .tag(let has, let name):
            let n = name.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return tri(has ? !facts.tags.isEmpty : facts.tags.isEmpty) }
            let present = facts.tags.contains { $0.caseInsensitiveCompare(n) == .orderedSame }
            return tri(has ? present : !present)
        case .depth(let cmp, let n):
            return tri(compare(Int64(facts.depth), cmp, Int64(n)))
        case .insideSubfolder(let name):
            let n = name.trimmingCharacters(in: .whitespaces)
            return tri(facts.subfolders.contains { $0.caseInsensitiveCompare(n) == .orderedSame })
        case .textContains(let text):
            guard let content = facts.content else { return .unknown }
            let needle = text.trimmingCharacters(in: .whitespaces)
            if needle.isEmpty { return tri(!content.text.isEmpty) }
            return tri(content.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        case .aiSays, .aiCategory, .duplicate:
            guard let answer = answers[condition] else { return .unknown }
            return tri(answer.yes)
        }
    }

    /// Combines a group. Unknown only when the known parts can't settle it.
    public static func check(_ group: FRConditionGroup, _ facts: FRFacts, answers: [FRCondition: FRAnswer] = [:], now: Date = Date()) -> FRTri {
        let results = group.conditions.map { check($0, facts, answers: answers, now: now) }
        switch group.mode {
        case .all:
            if results.contains(.no) { return .no }
            return results.contains(.unknown) ? .unknown : .yes
        case .any:
            if results.isEmpty { return .yes }
            if results.contains(.yes) { return .yes }
            return results.contains(.unknown) ? .unknown : .no
        case .none:
            if results.contains(.yes) { return .no }
            return results.contains(.unknown) ? .unknown : .yes
        }
    }

    /// The conditions still unknown, cheapest first: the engine reads content for these, then asks the AI.
    public static func pending(_ group: FRConditionGroup, _ facts: FRFacts, answers: [FRCondition: FRAnswer]) -> [FRCondition] {
        group.conditions.filter { check($0, facts, answers: answers) == .unknown }.sorted { $0.cost < $1.cost }
    }

    public static func textMatches(_ value: String, _ op: FRTextOp, _ text: String) -> Bool {
        let t = text
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        switch op {
        case .contains: return t.isEmpty || value.range(of: t, options: options) != nil
        case .doesNotContain: return t.isEmpty || value.range(of: t, options: options) == nil
        case .beginsWith: return value.range(of: t, options: options.union(.anchored)) != nil
        case .endsWith: return value.range(of: t, options: options.union([.anchored, .backwards])) != nil
        case .isExactly: return value.compare(t, options: options) == .orderedSame
        case .matchesPattern: return glob(t, matches: value)
        }
    }

    /// `*` any run of characters, `?` one character; case-insensitive; the whole name must match.
    public static func glob(_ pattern: String, matches value: String) -> Bool {
        let p = Array(pattern.lowercased()), v = Array(value.lowercased())
        var pi = 0, vi = 0, star = -1, mark = 0
        while vi < v.count {
            if pi < p.count, p[pi] == "?" || p[pi] == v[vi] { pi += 1; vi += 1 }
            else if pi < p.count, p[pi] == "*" { star = pi; mark = vi; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; vi = mark }
            else { return false }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    static func compare(_ value: Int64, _ cmp: FRCompare, _ target: Int64) -> Bool {
        switch cmp {
        case .atLeast: value >= target
        case .atMost: value <= target
        case .exactly: value == target
        }
    }
}
