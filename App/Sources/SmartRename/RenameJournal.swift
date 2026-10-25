import Darwin
import Foundation

// Smart Rename's file operations and its undo journal.
//
// Safety rules, all enforced here rather than in the screen:
//  * A rename never replaces anything. Each move uses renamex_np(RENAME_EXCL), which fails if the target exists.
//  * Names are only ever changed inside the file's own folder: the new name has no separators.
//  * A batch is checked again just before it runs (file still there, same file, target still free).
//  * Swaps and case-only changes go through a temporary name, so a→b, b→a works and Foo→foo works.
//  * If a move fails halfway, the moves already made are reversed.
//  * The journal is written before the first move and kept on disk, so a batch can be undone after quitting.

/// One finished move: where the file was, where it is, and which file it is.
struct RenameRecord: Codable, Equatable, Sendable {
    var from: String
    var to: String
    var identity: FileIdentity?
}

struct RenameBatch: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var date = Date()
    var records: [RenameRecord]
    /// False while moves are being made; a batch left like this after a crash is still undoable.
    var complete = true
    var title: String {
        let n = records.count
        return n == 1 ? (URL(fileURLWithPath: records[0].to).lastPathComponent) : "\(n) files"
    }
}

enum RenameFileOps {
    struct Job: Sendable {
        var from: URL
        var to: URL
        var identity: FileIdentity?
    }

    struct Skipped: Sendable { var name: String; var reason: String; var path = "" }

    struct Outcome: Sendable {
        var done: [RenameRecord] = []
        var skipped: [Skipped] = []
        /// Set when something failed and the batch was rolled back.
        var failure: String?
    }

    // MARK: Looking at files

    static func identity(of path: String) -> FileIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FileIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Reasons a file must not be renamed by this tool, or nil if it can be.
    static func blockReason(for url: URL) -> String? {
        let path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        let guarded = ["/", "/System", "/usr", "/bin", "/sbin", "/etc", "/private", "/var", "/dev", "/cores", "/Volumes",
                       "/Library", "/Applications", "/Users", home]
            + ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications"].map { home + "/" + $0 }
        if guarded.contains(path) { return "A system or home folder can't be renamed" }
        for prefix in ["/System/", "/usr/", "/bin/", "/sbin/", "/etc/", "/private/etc/", "/private/var/db/", "/dev/", "/cores/"] where path.hasPrefix(prefix) {
            return "System files can't be renamed"
        }
        if path.contains(".app/") || path.contains(".framework/") || path.contains(".bundle/") || path.contains(".xpc/") {
            return "Files inside an app or bundle can't be renamed"
        }
        let name = url.lastPathComponent
        if name.isEmpty || name == "." || name == ".." { return "Not a file" }
        guard exists(path) else { return "The file isn't there anymore" }
        let folder = url.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: folder) else { return "The folder is read-only" }
        if let flags = try? FileManager.default.attributesOfItem(atPath: path)[.immutable] as? Bool, flags == true { return "The file is locked" }
        return nil
    }

    // MARK: Renaming

    /// Renames `from` to `to` without ever replacing something. Falls back to a checked rename where the
    /// file system can't do an exclusive one.
    private static func move(_ from: URL, _ to: URL) throws {
        let result = renamex_np(from.path, to.path, 0x00000004 /* RENAME_EXCL */)
        if result == 0 { return }
        let code = errno
        if code == ENOTSUP || code == EINVAL {
            guard !exists(to.path) else { throw POSIXError(.EEXIST) }
            if rename(from.path, to.path) == 0 { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// Runs the jobs as one batch: checks them, moves them (through temporary names where names are swapped or
    /// only change case), and puts everything back if any move fails. `journal` is told before the first move.
    static func run(_ jobs: [Job], journal: (_ pending: [RenameRecord]) -> Void) -> Outcome {
        var outcome = Outcome()
        var active: [Job] = []

        // Check each job. A job whose target is another job's source is fine; anything else that exists is not.
        func valid(_ job: Job) -> String? {
            let name = job.to.lastPathComponent
            if name.isEmpty || name.contains("/") || name == "." || name == ".." { return "Not a valid name" }
            if name.utf8.count > 255 { return "The name is too long" }
            if job.from.deletingLastPathComponent().standardizedFileURL.path != job.to.deletingLastPathComponent().standardizedFileURL.path {
                return "Files stay in their folder"
            }
            if let reason = blockReason(for: job.from) { return reason }
            if let wanted = job.identity, let now = identity(of: job.from.path), wanted != now { return "The file changed since the preview" }
            return nil
        }
        for job in jobs {
            if let reason = valid(job) { outcome.skipped.append(Skipped(name: job.from.lastPathComponent, reason: reason, path: job.from.path)) } else { active.append(job) }
        }
        // Targets that exist and aren't vacated by the batch are refused; repeat since dropping a job
        // can stop a name from being vacated.
        func low(_ url: URL) -> String { url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased() }
        var changed = true
        while changed {
            changed = false
            let vacated = Set(active.map { low($0.from) })
            var seen = Set<String>()
            for job in active {
                let key = low(job.to)
                var reason: String?
                if seen.contains(key) { reason = "Another file already takes this name" }
                else if exists(job.to.path), !vacated.contains(key) { reason = "A file with this name already exists" }
                seen.insert(key)
                if let reason {
                    outcome.skipped.append(Skipped(name: job.from.lastPathComponent, reason: reason, path: job.from.path))
                    active.removeAll { $0.from == job.from }
                    changed = true
                    break
                }
            }
        }
        guard !active.isEmpty else { return outcome }

        let pending = active.map { RenameRecord(from: $0.from.path, to: $0.to.path, identity: $0.identity) }
        journal(pending)

        // Which jobs need a temporary name: those landing on a name some job in the batch is leaving
        // (swaps, chains), and case-only changes.
        let leaving = Set(active.map { low($0.from) })
        let viaTemp = active.filter { leaving.contains(low($0.to)) }
        let direct = active.filter { !leaving.contains(low($0.to)) }

        var undo: [(from: URL, to: URL)] = []   // moves made, newest last, as (original, current)
        func rollback(_ why: String) {
            for step in undo.reversed() { try? move(step.to, step.from) }
            outcome.failure = why
            outcome.done = []
        }

        var temps: [(job: Job, temp: URL)] = []
        for job in viaTemp {
            let temp = job.from.deletingLastPathComponent().appendingPathComponent(".fluence-rename-" + UUID().uuidString)
            do { try move(job.from, temp); undo.append((job.from, temp)); temps.append((job, temp)) }
            catch { rollback("\(job.from.lastPathComponent) couldn't be renamed: \(describe(error))"); return outcome }
        }
        for job in direct {
            do { try move(job.from, job.to); undo.append((job.from, job.to)) }
            catch { rollback("\(job.from.lastPathComponent) couldn't be renamed: \(describe(error))"); return outcome }
        }
        for (job, temp) in temps {
            do {
                try move(temp, job.to)
                // The temp step is now final: replace it in the undo list with the whole move.
                if let index = undo.firstIndex(where: { $0.to == temp }) { undo[index] = (job.from, job.to) }
            } catch { rollback("\(job.from.lastPathComponent) couldn't be renamed: \(describe(error))"); return outcome }
        }
        outcome.done = active.map { RenameRecord(from: $0.from.path, to: $0.to.path, identity: $0.identity) }
        return outcome
    }

    static func describe(_ error: Error) -> String {
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EEXIST: return "a file with that name already exists"
            case .EACCES, .EPERM: return "permission denied"
            case .ENOENT: return "the file is gone"
            case .ENAMETOOLONG: return "the name is too long"
            default: break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Journal

/// The persisted list of batches that can be undone, newest first. Lives in Application Support, readable only by you.
@MainActor
final class RenameJournal {
    static let shared = RenameJournal(url: RenameJournal.defaultURL)
    static let limit = 25

    private let url: URL
    private(set) var batches: [RenameBatch] = []

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fluence Launcher/SmartRename/journal.json")
    }

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            batches = (try? decoder.decode([RenameBatch].self, from: data)) ?? []
        }
    }

    private func save() {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(batches) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Records a batch before its moves start.
    func begin(_ records: [RenameRecord]) -> UUID {
        let batch = RenameBatch(records: records, complete: false)
        batches.insert(batch, at: 0)
        if batches.count > Self.limit { batches.removeLast(batches.count - Self.limit) }
        save()
        return batch.id
    }

    /// Marks the batch finished, with only the moves that were made (none, if it was rolled back).
    func finish(_ id: UUID, records: [RenameRecord]) {
        guard let index = batches.firstIndex(where: { $0.id == id }) else { return }
        if records.isEmpty { batches.remove(at: index) }
        else { batches[index].records = records; batches[index].complete = true }
        save()
    }

    /// Removes the records that were put back, or the whole batch when nothing is left to undo.
    func settle(_ id: UUID, remaining: [RenameRecord]) {
        guard let index = batches.firstIndex(where: { $0.id == id }) else { return }
        if remaining.isEmpty { batches.remove(at: index) } else { batches[index].records = remaining }
        save()
    }

    func forget(_ id: UUID) {
        batches.removeAll { $0.id == id }
        save()
    }
}

// MARK: - Undo

extension RenameFileOps {
    struct UndoOutcome: Sendable {
        var restored: [RenameRecord] = []
        var left: [RenameRecord] = []
        var skipped: [Skipped] = []
        var failure: String?
    }

    /// Puts files back under their old names. A file that has since been moved, replaced or renamed again is left
    /// alone and reported.
    static func undo(_ records: [RenameRecord]) -> UndoOutcome {
        var outcome = UndoOutcome()
        var jobs: [Job] = []
        var byTo: [String: RenameRecord] = [:]
        for record in records {
            let current = URL(fileURLWithPath: record.to)
            if !exists(record.to) {
                outcome.skipped.append(Skipped(name: current.lastPathComponent, reason: "It has been moved or renamed since"))
                outcome.left.append(record)
                continue
            }
            if let wanted = record.identity, let now = identity(of: record.to), wanted != now {
                outcome.skipped.append(Skipped(name: current.lastPathComponent, reason: "It has been replaced by a different file"))
                outcome.left.append(record)
                continue
            }
            jobs.append(Job(from: current, to: URL(fileURLWithPath: record.from), identity: record.identity))
            byTo[current.path] = record
        }
        let result = run(jobs, journal: { _ in })
        for done in result.done { if let record = byTo[done.from] { outcome.restored.append(record) } }
        for skip in result.skipped {
            outcome.skipped.append(skip)
            if let record = byTo[skip.path] { outcome.left.append(record) }
        }
        if let failure = result.failure {
            outcome.failure = failure
            outcome.left = records.filter { r in !outcome.restored.contains(r) }
        }
        return outcome
    }
}
