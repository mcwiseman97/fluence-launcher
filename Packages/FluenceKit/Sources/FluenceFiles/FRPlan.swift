import Foundation

/// One change to make. There is no step that removes or deletes a file.
public enum FRStep: Codable, Hashable, Sendable {
    /// The new full name (base + original extension), in the same folder.
    case rename(String)
    /// Into this folder. On another disk the executor copies instead and leaves the original.
    case move(String)
    case copy(String)
    case tag([String])
    case comment(String)
    case notify
}

/// What the rules decided for one item, before anything is done.
public struct FRPlan: Codable, Hashable, Sendable {
    public var path: String
    public var ruleNames: [String]
    public var steps: [FRStep]
    public var insight: FRInsight?
    public var category: String?
    public var usedCloud: Bool

    public init(path: String, ruleNames: [String], steps: [FRStep], insight: FRInsight? = nil, category: String? = nil, usedCloud: Bool = false) {
        self.path = path; self.ruleNames = ruleNames; self.steps = steps; self.insight = insight; self.category = category; self.usedCloud = usedCloud
    }

    public var isEmpty: Bool { steps.isEmpty }
    public var newName: String? { steps.lazy.compactMap { if case .rename(let n) = $0 { n } else { nil } }.last }
    public var destination: String? { steps.lazy.compactMap { if case .move(let d) = $0 { d } else { nil } }.last }
    public var moves: Bool { destination != nil }

    /// Where the file is expected to end up.
    public var finalPath: String {
        let name = newName ?? (path as NSString).lastPathComponent
        let folder = destination ?? (path as NSString).deletingLastPathComponent
        return (folder as NSString).appendingPathComponent(name)
    }

    /// "Rename to “Golden retriever on the beach.HEIC” · move to Pictures/Dogs · tag Dogs"
    public var summary: String {
        var parts: [String] = []
        for step in steps {
            switch step {
            case .rename(let n): parts.append("rename to “\(n)”")
            case .move(let d): parts.append("move to \(FRPlan.shortFolder(d))")
            case .copy(let d): parts.append("copy to \(FRPlan.shortFolder(d))")
            case .tag(let t): parts.append("tag " + t.joined(separator: ", "))
            case .comment: parts.append("add a Finder comment")
            case .notify: break
            }
        }
        guard let first = parts.first else { return "Left where it is" }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: " · ")
    }

    /// The last two folder names, enough to recognise a place: "Pictures/Dogs".
    public static func shortFolder(_ path: String) -> String {
        if FRPaths.isICloudDriveRoot(path) { return "iCloud Drive" }
        let parts = path.split(separator: "/").map(String.init)
        if FRPaths.isUnder(FRPaths.standard(path), FRPaths.standard(FRPaths.iCloudDrive)) {
            let rel = parts.drop { $0 != "com~apple~CloudDocs" }.dropFirst()
            return (["iCloud Drive"] + rel.suffix(2)).joined(separator: "/")
        }
        return parts.suffix(2).joined(separator: "/")
    }
}

public enum FRPlanner {
    /// Turns the actions of the rules that matched into steps. Later rules win for the name and the destination;
    /// copies and tags add up.
    public static func plan(rules: [FRRule], facts: FRFacts, insight: FRInsight?, category: String?, usedCloud: Bool = false, now: Date = Date()) -> FRPlan {
        let ctx = FRTemplateContext(facts: facts, insight: insight, category: category, now: now)
        var newBase: String?
        var destination: String?
        var copies: [String] = []
        var tags: [String] = []
        var comment: String?
        var notify = false
        let currentFolder = (facts.path as NSString).deletingLastPathComponent

        func folder(_ root: String, _ sub: String) -> String? {
            let r = FRPaths.standard(root)
            guard !r.isEmpty, FRPaths.destinationBlockReason(r) == nil else { return nil }
            let rendered = FRTemplate.render(sub, ctx)
            let parts = rendered.split(separator: "/").compactMap { FRNames.safeComponent(String($0)) }
            let full = parts.reduce(r) { ($0 as NSString).appendingPathComponent($1) }
            return FRPaths.isUnder(full, r) ? full : nil
        }

        for rule in rules {
            for action in rule.actions {
                switch action {
                case .rename(let template):
                    if FRTemplate.usesAI(template), insight == nil { continue }
                    let base = FRNames.safeBase(FRTemplate.render(template, ctx))
                    if !base.isEmpty { newBase = base }
                case .move(let root, let sub, let nested):
                    if facts.depth > 0, nested == .keepInPlace { continue }
                    if let f = folder(root, sub) { destination = f }
                case .copy(let root, let sub):
                    if let f = folder(root, sub) { copies.append(f) }
                case .tag(let list):
                    for t in list { if let tag = FRNames.safeTag(FRTemplate.render(t, ctx)) { tags.append(tag) } }
                case .comment(let template):
                    let c = FRTemplate.render(template, ctx).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !c.isEmpty { comment = String(c.prefix(500)) }
                case .notify:
                    notify = true
                case .sort:
                    // The engine turns a sort into a move once the place is picked.
                    continue
                }
            }
        }

        var steps: [FRStep] = []
        if let newBase, newBase != facts.baseName {
            steps.append(.rename(FRNames.fileName(base: newBase, extension: facts.fileExtension)))
        }
        if let destination, FRPaths.standard(destination) != FRPaths.standard(currentFolder) { steps.append(.move(destination)) }
        var seenCopies = Set<String>()
        for c in copies where seenCopies.insert(c).inserted && FRPaths.standard(c) != FRPaths.standard(currentFolder) { steps.append(.copy(c)) }
        var seenTags = Set(facts.tags.map { $0.lowercased() })
        let newTags = tags.filter { seenTags.insert($0.lowercased()).inserted }
        if !newTags.isEmpty { steps.append(.tag(newTags)) }
        if let comment { steps.append(.comment(comment)) }
        if notify { steps.append(.notify) }
        return FRPlan(path: facts.path, ruleNames: rules.map(\.name), steps: steps, insight: insight, category: category, usedCloud: usedCloud)
    }
}
