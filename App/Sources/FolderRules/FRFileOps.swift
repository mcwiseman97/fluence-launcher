import CryptoKit
import Darwin
import FluenceFiles
import Foundation

// The only code in Folder Rules that changes the disk. Its rules:
//  * Nothing is ever removed or deleted. There is no function here that could do it.
//  * Nothing is ever replaced: every rename and move uses renamex_np(RENAME_EXCL), which fails if the target exists,
//    and a taken name becomes "Name 2", "Name 3"…
//  * A file is checked to still be the same file (device and inode) right before it is touched.
//  * Moves to another disk copy the file, check the copy, and leave the original where it was.
//  * Files in iCloud are moved through NSFileCoordinator, as Apple requires for synced files.
//  * The first name a file had is kept on it (an extended attribute that syncs through iCloud) so it can always be put back.

enum FRFileOps {
    enum Failure: LocalizedError {
        case gone, changed, blocked(String), copyMismatch, io(String)
        var errorDescription: String? {
            switch self {
            case .gone: "The file isn't there anymore."
            case .changed: "A different file is there now, so it was left alone."
            case .blocked(let why): why
            case .copyMismatch: "The copy didn't match the original, so it was set aside and the original left in place."
            case .io(let why): why
            }
        }
    }

    static let originalAttribute = "com.fluence.rules.original#S"
    static let hopsAttribute = "com.fluence.rules.hops#S"
    static let commentAttribute = "com.apple.metadata:kMDItemFinderComment"

    static func exists(_ path: String) -> Bool { FRFileFacts.stat(path).exists }

    // MARK: Moving without replacing

    /// Renames or moves within one disk. Fails rather than replace anything.
    static func renameExclusive(_ from: String, _ to: String) throws {
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        if code == ENOTSUP || code == EINVAL {
            guard !exists(to) else { throw POSIXError(.EEXIST) }
            if Darwin.rename(from, to) == 0 { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func sameDisk(_ a: String, _ bFolder: String) -> Bool {
        var sa = stat(), sb = stat()
        guard lstat(a, &sa) == 0, lstat(bFolder, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev
    }

    /// Moves `from` into `folder` as `name`, numbering the name if it is taken. Returns the final path.
    static func moveFree(_ from: String, folder: String, name: String) throws -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        let isFolder = FRFileFacts.stat(from).exists && (try? URL(fileURLWithPath: from).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        for n in 1...999 {
            let candidateName = isFolder || ext.isEmpty ? FRNames.numbered(name, n) : FRNames.fileName(base: FRNames.numbered(base, n), extension: ext)
            let to = (folder as NSString).appendingPathComponent(candidateName)
            if to == from { return to }
            do {
                if FRPaths.isInICloud(from) || FRPaths.isInICloud(to) { try coordinatedMove(from, to) } else { try renameExclusive(from, to) }
                return to
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw Failure.io("Every numbered name was taken.")
    }

    /// iCloud needs to hear about moves of synced files, or it may sync a stale copy back.
    static func coordinatedMove(_ from: String, _ to: String) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        var moveError: Error?
        let a = URL(fileURLWithPath: from), b = URL(fileURLWithPath: to)
        coordinator.coordinate(writingItemAt: a, options: .forMoving, writingItemAt: b, options: [], error: &coordError) { src, dst in
            do {
                coordinator.item(at: src, willMoveTo: dst)
                try renameExclusive(src.path, dst.path)
                coordinator.item(at: src, didMoveTo: dst)
            } catch { moveError = error }
        }
        if let moveError { throw moveError }
        if let coordError { throw coordError }
    }

    /// Copies `from` into `folder` under a free name, then checks the copy byte for byte by hash.
    static func copyVerified(_ from: String, folder: String, name: String) throws -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for n in 1...999 {
            let candidate = (folder as NSString).appendingPathComponent(ext.isEmpty ? FRNames.numbered(name, n) : FRNames.fileName(base: FRNames.numbered(base, n), extension: ext))
            if exists(candidate) { continue }
            do {
                try FileManager.default.copyItem(atPath: from, toPath: candidate)
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch {
                throw Failure.io(error.localizedDescription)
            }
            if !isDirectory(from), digest(from) != digest(candidate) {
                // Never delete it; set it aside under a name that says what happened.
                let aside = (folder as NSString).appendingPathComponent(FRNames.fileName(base: FRNames.numbered(base, n) + " (copy failed check)", extension: ext))
                try? renameExclusive(candidate, aside)
                throw Failure.copyMismatch
            }
            return candidate
        }
        throw Failure.io("Every numbered name was taken.")
    }

    static func isDirectory(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static func digest(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func makeFolder(_ path: String) throws -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Failure.io("“\((path as NSString).lastPathComponent)” is a file, not a folder.") }
            return false
        }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return true
    }

    // MARK: Tags and comments

    static func tags(_ path: String) -> [String] {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    static func setTags(_ path: String, _ tags: [String]) throws {
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.tagNames = tags
        try url.setResourceValues(values)
    }

    static func comment(_ path: String) -> String? {
        guard let data = xattr(path, commentAttribute) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? String
    }

    static func setComment(_ path: String, _ comment: String?) {
        guard let comment, !comment.isEmpty else { removexattr(path, commentAttribute, 0); return }
        if let data = try? PropertyListSerialization.data(fromPropertyList: comment, format: .binary, options: 0) {
            setXattr(path, commentAttribute, data)
        }
    }

    // MARK: Extended attributes

    static func xattr(_ path: String, _ name: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 64 * 1024 else { return nil }
        var buffer = Data(count: size)
        let read = buffer.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? buffer : nil
    }

    static func setXattr(_ path: String, _ name: String, _ data: Data) {
        _ = data.withUnsafeBytes { setxattr(path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
    }

    struct Original: Codable { var name: String; var folder: String; var date: Date }

    /// Remembers where and what the file was the first time Folder Rules touched it. Never overwritten.
    static func rememberOriginal(_ path: String) {
        guard xattr(path, originalAttribute) == nil else { return }
        let o = Original(name: (path as NSString).lastPathComponent, folder: (path as NSString).deletingLastPathComponent, date: Date())
        if let data = try? JSONEncoder().encode(o) { setXattr(path, originalAttribute, data) }
    }

    static func original(_ path: String) -> Original? {
        xattr(path, originalAttribute).flatMap { try? JSONDecoder().decode(Original.self, from: $0) }
    }

    /// Times this file was moved or copied by rules, newest last, so a loop between folders stops itself.
    static func hops(_ path: String) -> [Date] {
        xattr(path, hopsAttribute).flatMap { try? JSONDecoder().decode([Date].self, from: $0) } ?? []
    }

    static func addHop(_ path: String) {
        let recent = (hops(path) + [Date()]).filter { $0 > Date().addingTimeInterval(-86_400) }.suffix(10)
        if let data = try? JSONEncoder().encode(Array(recent)) { setXattr(path, hopsAttribute, data) }
    }

    static func recentHops(_ path: String) -> Int { hops(path).filter { $0 > Date().addingTimeInterval(-3600) }.count }

    // MARK: Running a plan

    /// Carries out one plan, writing each op into `item` as it completes. Throws on the first failure; what was done
    /// before it stays recorded so it can be undone.
    static func run(_ plan: FRPlan, identity: FRIdentity?, item: inout FRBatchItem, save: (FRBatchItem) -> Void) throws {
        var current = plan.path
        guard exists(current) else { throw Failure.gone }
        if let identity, FRIdentity.of(current) != identity { throw Failure.changed }
        let id = FRIdentity.of(current)
        let name = plan.newName ?? (current as NSString).lastPathComponent
        let parent = (current as NSString).deletingLastPathComponent

        // Rename and move in one step when they're on the same disk.
        let destination = plan.destination
        if destination != nil || plan.newName != nil {
            rememberOriginal(current)
        }
        if let destination {
            if let why = FRPaths.destinationBlockReason(destination) { throw Failure.blocked(why) }
            if try makeFolder(destination) {
                item.ops.append(FROp(kind: .makeFolder, from: "", to: destination, done: true)); save(item)
            }
            if sameDisk(current, destination) {
                var op = FROp(kind: .move, from: current, to: "", identity: id)
                let to = try moveFree(current, folder: destination, name: name)
                op.to = to; op.done = true
                item.ops.append(op); save(item)
                current = to
                addHop(current)
            } else {
                // Another disk: rename the original in place if asked, and put a checked copy at the destination.
                if let newName = plan.newName {
                    var op = FROp(kind: .rename, from: current, to: "", identity: id)
                    let to = try moveFree(current, folder: parent, name: newName)
                    op.to = to; op.done = true
                    item.ops.append(op); save(item)
                    current = to
                }
                let copy = try copyVerified(current, folder: destination, name: name)
                item.ops.append(FROp(kind: .copy, from: current, to: copy, identity: FRIdentity.of(copy), done: true)); save(item)
                addHop(copy)
            }
        } else if let newName = plan.newName {
            var op = FROp(kind: .rename, from: current, to: "", identity: id)
            let to = try moveFree(current, folder: parent, name: newName)
            op.to = to; op.done = true
            item.ops.append(op); save(item)
            current = to
        }

        for step in plan.steps {
            switch step {
            case .copy(let folder):
                if let why = FRPaths.destinationBlockReason(folder) { throw Failure.blocked(why) }
                if try makeFolder(folder) { item.ops.append(FROp(kind: .makeFolder, from: "", to: folder, done: true)) }
                let copy = try copyVerified(current, folder: folder, name: (current as NSString).lastPathComponent)
                item.ops.append(FROp(kind: .copy, from: current, to: copy, identity: FRIdentity.of(copy), done: true)); save(item)
                addHop(copy)
            case .tag(let wanted):
                let existing = tags(current)
                let added = wanted.filter { w in !existing.contains { $0.caseInsensitiveCompare(w) == .orderedSame } }
                if !added.isEmpty {
                    try setTags(current, existing + added)
                    item.ops.append(FROp(kind: .tag, from: current, to: current, tagsAdded: added, done: true)); save(item)
                }
            case .comment(let text):
                let before = comment(current)
                if before != text {
                    setComment(current, text)
                    item.ops.append(FROp(kind: .comment, from: current, to: current, previousComment: before, done: true)); save(item)
                }
            case .rename, .move, .notify:
                break
            }
        }
        item.finalPath = current
    }

    // MARK: Undo

    /// Puts one item back as it was, newest change first. A copy is never deleted (that would remove a file); it is
    /// left where it is and the note says so.
    static func undo(_ item: inout FRBatchItem) {
        var notes: [String] = []
        // Tags and comments follow the file, which may have moved since; find it by its last known place.
        var location = item.finalPath
        for i in item.ops.indices.reversed() where item.ops[i].done && !item.ops[i].undone {
            let op = item.ops[i]
            switch op.kind {
            case .comment:
                setComment(location, op.previousComment)
                item.ops[i].undone = true
            case .tag:
                let remaining = tags(location).filter { t in !op.tagsAdded.contains { $0.caseInsensitiveCompare(t) == .orderedSame } }
                if (try? setTags(location, remaining)) != nil { item.ops[i].undone = true }
            case .copy:
                notes.append("The copy at \(FRPlan.shortFolder((op.to as NSString).deletingLastPathComponent)) was kept; Folder Rules never deletes files.")
                item.ops[i].undone = true
            case .makeFolder:
                item.ops[i].undone = true
            case .rename, .move:
                guard exists(op.to) else { notes.append("“\((op.to as NSString).lastPathComponent)” isn't where it was put, so it was left alone."); continue }
                if let identity = op.identity, FRIdentity.of(op.to) != identity { notes.append("A different file is at “\((op.to as NSString).lastPathComponent)” now, so it was left alone."); continue }
                let folder = (op.from as NSString).deletingLastPathComponent
                guard exists(folder) else { notes.append("The folder it came from is gone, so it stayed put."); continue }
                do {
                    let back = try moveFree(op.to, folder: folder, name: (op.from as NSString).lastPathComponent)
                    if back != op.from { notes.append("Its old name was taken, so it's back as “\((back as NSString).lastPathComponent)”.") }
                    location = back
                    item.ops[i].undone = true
                } catch {
                    notes.append(error.localizedDescription)
                }
            }
        }
        item.undone = item.ops.allSatisfy { !$0.done || $0.undone }
        item.undoNote = notes.isEmpty ? nil : notes.joined(separator: " ")
        if item.undone { item.finalPath = location }
    }
}
