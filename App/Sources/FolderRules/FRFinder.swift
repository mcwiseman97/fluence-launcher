import FluenceFiles
import Foundation
import FoundationModels
import NaturalLanguage

/// A proposal to move some files together: a group of similar ones, or the extra copies of identical ones. Nothing is
/// moved until the person accepts it, and nothing is ever deleted.
struct FRProposal: Identifiable, Sendable {
    var id = UUID()
    var title: String
    /// Files that would move.
    var files: [String]
    /// For duplicates: the copy that stays where it is.
    var keeping: String?
    var include = true
}

@Generable
struct FRGroupName {
    @Guide(description: "A folder name of 1 to 4 plain words for what these files have in common")
    var name: String
}

enum FRFinder {
    // MARK: Duplicates

    /// True when an older file in the same folder has exactly the same contents.
    static func isDuplicate(_ facts: FRFacts) -> Bool {
        guard !facts.isFolder, facts.size > 0, facts.size < 2_000_000_000 else { return false }
        let folder = (facts.path as NSString).deletingLastPathComponent
        let mine = age(facts.path)
        var digest: String?
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !FRPaths.isIgnoredName(name) {
            let other = (folder as NSString).appendingPathComponent(name)
            guard other != facts.path, !FRFileFacts.isSymlink(other), !FRFileOps.isDirectory(other),
                  FRFileFacts.stat(other).size == facts.size else { continue }
            let theirs = age(other)
            // The oldest (then the shortest name) is the original; only the others count as duplicates.
            guard theirs < mine || (theirs == mine && isShorter(other, facts.path)) else { continue }
            digest = digest ?? FRFileOps.digest(facts.path)
            if digest != nil, FRFileOps.digest(other) == digest { return true }
        }
        return false
    }

    private static func age(_ path: String) -> Date {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantFuture
    }

    private static func isShorter(_ a: String, _ b: String) -> Bool {
        let x = (a as NSString).lastPathComponent, y = (b as NSString).lastPathComponent
        return x.count != y.count ? x.count < y.count : x < y
    }

    /// Sets of identical files (same size, same hash), and pictures that look practically identical.
    static func duplicates(_ files: [String], progress: @Sendable (Int, Int) async -> Void) async -> [FRProposal] {
        var proposals: [FRProposal] = []
        var taken = Set<String>()
        let bySize = Dictionary(grouping: files) { FRFileFacts.stat($0).size }.filter { $0.key > 0 && $0.value.count > 1 }
        for group in bySize.values {
            let byHash = Dictionary(grouping: group) { FRFileOps.digest($0) ?? $0 }.values.filter { $0.count > 1 }
            for same in byHash {
                let sorted = same.sorted { age($0) != age($1) ? age($0) < age($1) : isShorter($0, $1) }
                proposals.append(FRProposal(title: "Exact copies of “\((sorted[0] as NSString).lastPathComponent)”", files: Array(sorted.dropFirst()), keeping: sorted[0]))
                taken.formUnion(sorted)
            }
        }
        // Near-identical pictures: resized or re-saved copies of the same shot.
        let pictures = files.filter { !taken.contains($0) && isPicture($0) }.prefix(300)
        var vectors: [(String, [Float], Int64)] = []
        for (i, path) in pictures.enumerated() {
            await progress(i + 1, pictures.count)
            let size = FRFileFacts.stat(path).size
            if let v = await FRAnalysisClient.shared.analyze(path: path, kind: .image, size: size, wantPreview: false, wantVector: true)?.vector {
                vectors.append((path, v, size))
            }
        }
        for cluster in FRCluster.groups(vectors.map(\.1), threshold: 0.015, minSize: 2) {
            // Keep the biggest file: usually the best-quality copy.
            let sorted = cluster.map { vectors[$0] }.sorted { $0.2 > $1.2 }
            var proposal = FRProposal(title: "Pictures that look the same as “\((sorted[0].0 as NSString).lastPathComponent)”",
                                      files: sorted.dropFirst().map(\.0), keeping: sorted[0].0)
            // Look-alikes need a person's eye, so they start unchecked.
            proposal.include = false
            proposals.append(proposal)
        }
        return proposals
    }

    private static func isPicture(_ path: String) -> Bool {
        ["jpg", "jpeg", "png", "heic", "tiff", "tif", "webp", "gif"].contains((path as NSString).pathExtension.lowercased())
    }

    // MARK: Similar files

    /// Groups of at least three similar files: pictures by how they look, documents by what their text means.
    static func similarGroups(_ files: [String], progress: @Sendable (Int, Int) async -> Void) async -> [FRProposal] {
        var pictures: [(path: String, vector: [Float], hint: String)] = []
        var documents: [(path: String, vector: [Float], hint: String)] = []
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        let list = Array(files.prefix(300))
        for (i, path) in list.enumerated() {
            await progress(i + 1, list.count)
            guard let facts = FRFileFacts.read(path, root: (path as NSString).deletingLastPathComponent) else { continue }
            let readable: Set<FRKind> = [.image, .screenshot, .pdf, .document, .spreadsheet, .presentation, .text]
            guard readable.contains(facts.kind) else { continue }
            let isImage = facts.kind == .image || facts.kind == .screenshot
            guard let content = await FRAnalysisClient.shared.analyze(path: path, kind: facts.kind, size: facts.size, wantPreview: false, wantVector: isImage) else { continue }
            if isImage {
                let labels = content.labels.prefix(3).map(\.name).joined(separator: ", ")
                if let v = content.vector { pictures.append((path, v, labels.isEmpty ? facts.baseName : labels)) }
            } else {
                let text = facts.baseName + ". " + String(content.text.prefix(400))
                if let v = embedding?.vector(for: text) { documents.append((path, v.map(Float.init), facts.baseName + ": " + String(content.text.prefix(80)))) }
            }
        }
        var proposals: [FRProposal] = []
        for (items, threshold) in [(pictures, 0.22), (documents, 0.28)] {
            for cluster in FRCluster.groups(items.map(\.vector), threshold: threshold) {
                let members = cluster.map { items[$0] }
                let name = await groupName(members.prefix(6).map { ($0.path as NSString).lastPathComponent + " (" + $0.hint + ")" })
                proposals.append(FRProposal(title: name, files: members.map(\.path)))
            }
        }
        // Two groups with the same name become one folder name each.
        var seen: [String: Int] = [:]
        for i in proposals.indices {
            let key = proposals[i].title.lowercased()
            seen[key, default: 0] += 1
            if seen[key]! > 1 { proposals[i].title = FRNames.numbered(proposals[i].title, seen[key]!) }
        }
        return proposals
    }

    static func groupName(_ members: [String]) async -> String {
        guard FRAI.appleAvailable else { return "Similar files" }
        let session = LanguageModelSession(instructions: FRPrompt.instructions)
        let prompt = "These files were found to be similar:\n<<<\n" + members.map { FRPrompt.clean($0, 120) }.joined(separator: "\n")
            + "\n>>>\nName the folder they belong in, in 1 to 4 plain words about their shared subject."
        let reply = try? await FRAI.withTimeout(20) {
            try await session.respond(to: prompt, generating: FRGroupName.self, options: GenerationOptions(samplingMode: .greedy)).content
        }
        let name = reply.map { FRNames.plainTitle($0.name, maxWords: 4) } ?? ""
        return name.isEmpty ? "Similar files" : name
    }

    // MARK: A rule written in words

    @Generable
    struct RuleDraft {
        @Guide(description: "A short name for the rule")
        var name: String
        @Guide(description: "Kinds of file it applies to, from: image, screenshot, pdf, document, spreadsheet, presentation, text, archive, installer, audio, video, code. Empty if any")
        var kinds: [String]
        @Guide(description: "Text the file name must contain, or empty")
        var nameContains: String
        @Guide(description: "The website it was downloaded from, or empty")
        var downloadedFrom: String
        @Guide(description: "Exact words the file's text must contain, only if the request quotes them, else empty")
        var textContains: String
        @Guide(description: "What the file must be about, completing 'the file ...', like 'is a receipt' or 'is about biology class'. Empty if the other conditions say it all")
        var aiCondition: String
        @Guide(description: "Only files older than this many days, or 0")
        var olderThanDays: Int
        @Guide(description: "True if files should be renamed")
        var rename: Bool
        @Guide(description: "Name of the folder to move files into, or empty")
        var moveToFolder: String
        @Guide(description: "True if the files should be copied instead of moved")
        var copyInstead: Bool
        @Guide(description: "Finder tags to add")
        var tags: [String]
    }

    /// Turns a sentence into a draft rule. It is only ever opened in the editor, never saved unseen, and the folder it
    /// names becomes a folder inside the watched one until the person picks another.
    static func draftRule(_ words: String, folder: FRFolder) async -> FRRule? {
        guard FRAI.appleAvailable else { return nil }
        let session = LanguageModelSession(instructions: "You turn one request about sorting files into a rule. Fill in only what the request asks for; leave everything else empty or false.")
        guard let d = try? await FRAI.withTimeout(30, {
            try await session.respond(to: FRPrompt.clean(words, 400), generating: RuleDraft.self, options: GenerationOptions(samplingMode: .greedy)).content
        }) else { return nil }
        return rule(from: d, folder: folder)
    }

    static func rule(from d: RuleDraft, folder: FRFolder) -> FRRule? {
        var conditions: [FRCondition] = []
        let kinds = d.kinds.compactMap { FRKind(rawValue: $0.lowercased()) }
        if !kinds.isEmpty { conditions.append(.kind(FRKind.allCases.filter(kinds.contains))) }
        func has(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || ["none", "empty", "any", "n/a"].contains(t.lowercased()) ? nil : t
        }
        if let n = has(d.nameContains) { conditions.append(.name(.contains, n)) }
        if let s = has(d.downloadedFrom) { conditions.append(.source(s)) }
        if let t = has(d.textContains) { conditions.append(.textContains(t)) }
        if let q = has(d.aiCondition) { conditions.append(.aiSays(q)) }
        if d.olderThanDays > 0 { conditions.append(.date(.added, .olderThan, d.olderThanDays)) }
        var actions: [FRAction] = []
        if d.rename { actions.append(.rename("{ai.title}")) }
        if let name = has(d.moveToFolder) {
            let parts = name.split(separator: "/").compactMap { FRNames.safeComponent(String($0)) }
            if !parts.isEmpty {
                let destination = parts.reduce(folder.path) { ($0 as NSString).appendingPathComponent($1) }
                actions.append(d.copyInstead ? .copy(folder: destination, subfolder: "") : .move(folder: destination, subfolder: "", nested: .keepInPlace))
            }
        }
        let tags = d.tags.compactMap { has($0).flatMap(FRNames.safeTag) }
        if !tags.isEmpty { actions.append(.tag(tags)) }
        guard !actions.isEmpty else { return nil }
        let name = has(d.name).map { FRNames.plainTitle($0, maxWords: 6) } ?? "New rule"
        return FRRule(name: name.isEmpty ? "New rule" : name, match: FRConditionGroup(mode: .all, conditions: conditions), actions: actions)
    }
}
