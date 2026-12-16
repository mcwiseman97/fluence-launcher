import Foundation

// Folder Rules: the saved rules. A watched folder owns an ordered list of rules; each new file runs down the list once
// and the first rule that matches acts on it (unless that rule says to keep checking). Everything here is plain data,
// so the editor, the JSON file and the engine always agree on what a rule means.
//
// The one promise this model is built around: Folder Rules never removes or deletes a file. There is no action that
// could express it.

/// Preview shows what would happen and changes nothing; Automatic acts as files arrive.
public enum FRMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case preview, automatic
    public var id: String { rawValue }
    public var title: String { self == .preview ? "Preview" : "Automatic" }
}

/// How far into a watched folder its rules reach.
public enum FRDepth: Codable, Hashable, Sendable {
    /// Only items directly inside the folder.
    case topLevel
    /// Every subfolder, however deep.
    case allSubfolders
    /// Items up to this many folders down (1 = the folder's own subfolders).
    case levels(Int)

    /// `depth` is 0 for an item directly inside the watched folder, 1 for an item one subfolder down, and so on.
    public func allows(depth: Int) -> Bool {
        switch self {
        case .topLevel: depth == 0
        case .allSubfolders: true
        case .levels(let n): depth <= max(0, n)
        }
    }

    public var title: String {
        switch self {
        case .topLevel: "This folder only"
        case .allSubfolders: "This folder and every subfolder"
        case .levels(let n): n == 1 ? "Up to 1 level down" : "Up to \(n) levels down"
        }
    }
}

/// Where the AI may run for a folder.
public enum FRAIPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Vision, Apple's on-device model, or a model served on this Mac (Ollama, LM Studio). Nothing leaves the Mac.
    case localOnly
    /// On this Mac first; a cloud model is asked only when the local answer is below the rule's confidence floor.
    case localThenCloud
    /// The cloud model answers first; the Mac is the fallback when the cloud is unreachable or over its daily cap.
    case cloudFirst
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .localOnly: "On this Mac only"
        case .localThenCloud: "On this Mac first, cloud when unsure"
        case .cloudFirst: "Cloud first"
        }
    }
}

/// What to do with an iCloud file that exists only in the cloud (Optimize Mac Storage).
public enum FRCloudFiles: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Download it to read it, then give the space back if it was not on the Mac before.
    case downloadThenEvict
    /// Rename and move it using only its name and details; reading content would need a download.
    case metadataOnly
    /// Leave it until it is downloaded some other way.
    case skip
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .downloadThenEvict: "Download to read, then free the space again"
        case .metadataOnly: "Use name and details only"
        case .skip: "Skip until downloaded"
        }
    }
}

public enum FRMatchMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case all, any, none
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: "All of these are true"
        case .any: "Any of these is true"
        case .none: "None of these is true"
        }
    }
}

/// What kind of item a file is, as people would say it.
public enum FRKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case image, screenshot, pdf, document, spreadsheet, presentation, text, archive, installer, audio, video, code, folder, other
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .image: "Image"
        case .screenshot: "Screenshot"
        case .pdf: "PDF"
        case .document: "Document"
        case .spreadsheet: "Spreadsheet"
        case .presentation: "Presentation"
        case .text: "Text file"
        case .archive: "Archive"
        case .installer: "Installer"
        case .audio: "Audio"
        case .video: "Video"
        case .code: "Code"
        case .folder: "Folder"
        case .other: "Other"
        }
    }
}

public enum FRTextOp: String, Codable, Sendable, CaseIterable, Identifiable {
    case contains, doesNotContain, beginsWith, endsWith, isExactly, matchesPattern
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .contains: "contains"
        case .doesNotContain: "doesn't contain"
        case .beginsWith: "begins with"
        case .endsWith: "ends with"
        case .isExactly: "is"
        case .matchesPattern: "matches pattern"
        }
    }
}

public enum FRDateField: String, Codable, Sendable, CaseIterable, Identifiable {
    case added, created, modified, lastOpened, taken
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .added: "Date added"
        case .created: "Date created"
        case .modified: "Date modified"
        case .lastOpened: "Last opened"
        case .taken: "Date taken"
        }
    }
}

public enum FRDateOp: String, Codable, Sendable, CaseIterable, Identifiable {
    case olderThan, within
    public var id: String { rawValue }
    public var title: String { self == .olderThan ? "is more than" : "is within" }
}

public enum FRCompare: String, Codable, Sendable, CaseIterable, Identifiable {
    case atLeast, atMost, exactly
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .atLeast: "at least"
        case .atMost: "at most"
        case .exactly: "exactly"
        }
    }
}

/// One test a file must pass. Plain conditions read the file's details; `textContains` needs its content; the two AI
/// conditions ask a model.
public enum FRCondition: Codable, Hashable, Sendable {
    case kind([FRKind])
    case name(FRTextOp, String)
    case fileExtension([String])
    /// Size in bytes.
    case size(FRCompare, Int64)
    /// A date compared with a number of days ago.
    case date(FRDateField, FRDateOp, Int)
    /// The website a download came from contains this text (like "canvas.instructure.com").
    case source(String)
    /// `has` false with an empty name means "has no tags".
    case tag(has: Bool, String)
    /// How many folders down from the watched folder the item sits (0 = directly inside).
    case depth(FRCompare, Int)
    /// Somewhere on the way down from the watched folder there is a subfolder with this name.
    case insideSubfolder(String)
    /// The file's own text (PDF text, or text read from a picture) contains this.
    case textContains(String)
    /// A yes-or-no question for the AI, like "is a receipt or invoice".
    case aiSays(String)
    /// The AI picks one of these; the pick is available to actions as {ai.category}.
    case aiCategory([String])
    /// Another, older file in the same folder has exactly the same contents.
    case duplicate

    public enum Cost: Int, Comparable, Sendable {
        case details, content, ai
        public static func < (a: Cost, b: Cost) -> Bool { a.rawValue < b.rawValue }
    }

    public var cost: Cost {
        switch self {
        case .textContains, .duplicate: .content
        case .aiSays, .aiCategory: .ai
        default: .details
        }
    }
}

public struct FRConditionGroup: Codable, Hashable, Sendable {
    public var mode: FRMatchMode
    public var conditions: [FRCondition]
    public init(mode: FRMatchMode = .all, conditions: [FRCondition] = []) {
        self.mode = mode
        self.conditions = conditions
    }
}

/// What a nested file does when its rule moves files.
public enum FRNestedMove: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Stays in its own subfolder (rename and tag still apply).
    case keepInPlace
    /// Moves into the destination like a top-level file.
    case gather
    public var id: String { rawValue }
    public var title: String { self == .keepInPlace ? "Keep it in its own subfolder" : "Gather it into the destination" }
}

/// One place a "sort by content" action may put a file: what it is called, and the folder.
public struct FRChoice: Codable, Hashable, Sendable {
    public var label: String
    public var folder: String
    public init(label: String, folder: String) { self.label = label; self.folder = folder }
}

/// The AI picks where a file goes, only among places named here: an explicit list, and/or whatever subfolders already
/// exist inside `subfoldersOf` (which is how new files join groups made earlier).
public struct FRSortSpec: Codable, Hashable, Sendable {
    public var choices: [FRChoice]
    public var subfoldersOf: String
    public var nested: FRNestedMove
    public init(choices: [FRChoice] = [], subfoldersOf: String = "", nested: FRNestedMove = .keepInPlace) {
        self.choices = choices; self.subfoldersOf = subfoldersOf; self.nested = nested
    }
}

/// Something a rule does. There is deliberately no delete and no Move to Trash.
public enum FRAction: Codable, Hashable, Sendable {
    /// A name template; the extension is always put back by the engine.
    case rename(String)
    /// Moves into `folder`, optionally inside a subfolder made from a template. On another disk this copies instead and
    /// leaves the original where it is.
    case move(folder: String, subfolder: String, nested: FRNestedMove)
    /// Copies into `folder` (any disk); the original stays.
    case copy(folder: String, subfolder: String)
    /// Adds Finder tags; each may be a template such as {ai.category}.
    case tag([String])
    /// Writes the Finder comment that Spotlight searches.
    case comment(String)
    /// Mentions the file in the notch summary even when summaries are switched off.
    case notify
    /// Moves into whichever of the named places fits the file's content best; leaves it when none does.
    case sort(FRSortSpec)

    public var title: String {
        switch self {
        case .rename: "Rename"
        case .move: "Move to folder"
        case .copy: "Copy to folder"
        case .tag: "Add tags"
        case .comment: "Set Finder comment"
        case .notify: "Notify"
        case .sort: "Sort by content"
        }
    }

    public var movesFile: Bool {
        switch self {
        case .move, .sort: true
        default: false
        }
    }
}

public struct FRRule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var match: FRConditionGroup
    public var actions: [FRAction]
    /// When off (the default), the first matching rule is the last one checked for that file.
    public var keepChecking: Bool
    /// AI answers below this go to Needs Review instead of acting.
    public var confidenceFloor: Double

    public init(id: UUID = UUID(), name: String, enabled: Bool = true, match: FRConditionGroup = FRConditionGroup(),
                actions: [FRAction] = [], keepChecking: Bool = false, confidenceFloor: Double = 0.7) {
        self.id = id; self.name = name; self.enabled = enabled; self.match = match
        self.actions = actions; self.keepChecking = keepChecking; self.confidenceFloor = confidenceFloor
    }

    /// True when a file can start matching just because time passed ("older than 30 days"), so the rule has to be
    /// checked on a schedule and not only when a file arrives.
    public var isTimeBased: Bool {
        match.conditions.contains { condition in
            guard case .date(_, let op, _) = condition else { return false }
            return match.mode == .none ? op == .within : op == .olderThan
        }
    }

    public var usesAI: Bool {
        match.conditions.contains { $0.cost == .ai } || actions.contains { action in
            switch action {
            case .rename(let t), .comment(let t): return FRTemplate.usesAI(t)
            case .move(_, let s, _), .copy(_, let s): return FRTemplate.usesAI(s)
            case .tag(let tags): return tags.contains(where: FRTemplate.usesAI)
            case .notify: return false
            case .sort: return true
            }
        }
    }
}

public struct FRFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var path: String
    public var enabled: Bool
    public var mode: FRMode
    public var depth: FRDepth
    public var aiPolicy: FRAIPolicy
    public var cloudFiles: FRCloudFiles
    /// Seconds a file's size and date must stay the same before it is touched.
    public var settleSeconds: Double
    /// Subfolder names (or paths relative to the folder) that rules never look inside.
    public var ignoredSubfolders: [String]
    /// Never reach into a folder that looks like a code project (.git, package.json, …).
    public var skipCodeProjects: Bool
    /// Files added before this moment are "already here" and only handled by an explicit run.
    public var watchSince: Date
    /// How many Preview items have been approved; after 20 the folder offers to switch to Automatic.
    public var approvedInPreview: Int
    public var rules: [FRRule]

    public init(id: UUID = UUID(), path: String, enabled: Bool = true, mode: FRMode = .preview, depth: FRDepth = .topLevel,
                aiPolicy: FRAIPolicy = .localThenCloud, cloudFiles: FRCloudFiles = .downloadThenEvict, settleSeconds: Double = 5,
                ignoredSubfolders: [String] = [], skipCodeProjects: Bool = true, watchSince: Date = Date(),
                approvedInPreview: Int = 0, rules: [FRRule] = []) {
        self.id = id; self.path = path; self.enabled = enabled; self.mode = mode; self.depth = depth
        self.aiPolicy = aiPolicy; self.cloudFiles = cloudFiles; self.settleSeconds = settleSeconds
        self.ignoredSubfolders = ignoredSubfolders; self.skipCodeProjects = skipCodeProjects
        self.watchSince = watchSince; self.approvedInPreview = approvedInPreview; self.rules = rules
    }

    public var name: String {
        if FRPaths.isICloudDriveRoot(path) { return "iCloud Drive" }
        return (path as NSString).lastPathComponent
    }
    public var isICloud: Bool { FRPaths.isInICloud(path) }
}

/// The whole rules file.
public struct FRConfig: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    public var version: Int
    public var folders: [FRFolder]
    public init(folders: [FRFolder] = []) { version = Self.currentVersion; self.folders = folders }
}
