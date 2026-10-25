import Darwin
import Foundation

/// Walks a folder or volume and builds a `DiskNode` tree of what takes up room.
///
/// * Sizes are space on disk (allocated blocks), not file lengths.
/// * Symbolic links are never followed; the link itself counts.
/// * A file with several hard links is counted once.
/// * Other volumes mounted inside the scan are not entered.
/// * Each folder keeps its biggest files as separate entries; the rest are folded into one "smaller items" entry
///   so a Mac with millions of files stays light. Folding never changes any total.
/// * It runs on whatever thread calls `scan` and checks `cancel()` as it goes.
final class DiskScanner: @unchecked Sendable {
    struct Snapshot: Sendable {
        var items = 0
        var bytes: Int64 = 0
        var unreadable = 0
        var current = ""
    }

    struct TopLevel: Sendable, Identifiable { var id: String { name }; var name: String; var size: Int64 }

    private let lock = NSLock()
    private var stop = false
    private var snapshot = Snapshot()
    private var topLevel: [TopLevel] = []
    private var seenLinks = Set<LinkKey>()
    private let keepPerFolder: Int

    private struct LinkKey: Hashable { var device: Int32; var inode: UInt64 }

    init(keepPerFolder: Int = 300) { self.keepPerFolder = keepPerFolder }

    func cancel() { lock.lock(); stop = true; lock.unlock() }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stop }

    func progress() -> (Snapshot, [TopLevel]) { lock.lock(); defer { lock.unlock() }; return (snapshot, topLevel) }

    static let packageExtensions: Set<String> = ["app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "photoslibrary", "musiclibrary",
                                                 "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band", "sparsebundle", "rtfd", "pkg", "xcarchive", "dsym"]

    /// Scans `path` (what is read) and names the root `displayPath` (what the user sees and acts on). They differ
    /// only for the startup disk, which is read at /System/Volumes/Data and shown as /.
    func scan(path: String, displayPath: String) -> DiskNode? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let root = scanDirectory(path: path, name: displayPath, device: info.st_dev, depth: 0, modified: info.st_mtimespec.seconds)
        return isCancelled ? nil : root
    }

    private func scanDirectory(path: String, name: String, device: dev_t, depth: Int, modified: Double) -> DiskNode {
        let node = DiskNode(name: name, isDirectory: true)
        node.newest = modified
        node.categoryBytes = Array(repeating: 0, count: DiskCategory.allCases.count)
        node.isPackage = DiskScanner.isPackageName(name)
        if isCancelled { return node }
        guard let dir = opendir(path) else {
            node.isUnreadable = true
            node.unreadableCount = 1
            lock.lock(); snapshot.unreadable += 1; lock.unlock()
            return node
        }

        struct FileEntry { var name: String; var size: Int64; var modified: Double; var category: DiskCategory; var link: Bool; var shared: Bool }
        struct SubFolder { var name: String; var modified: Double; var otherVolume: Bool }
        var files: [FileEntry] = []
        var folders: [SubFolder] = []
        var itemsHere = 0
        var bytesHere: Int64 = 0
        let fd = dirfd(dir)

        while let entry = readdir(dir) {
            let entryName: String = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if entryName == "." || entryName == ".." { continue }
            var st = stat()
            guard fstatat(fd, entryName, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            itemsHere += 1
            let kind = st.st_mode & S_IFMT
            if kind == S_IFDIR {
                folders.append(SubFolder(name: entryName, modified: st.st_mtimespec.seconds, otherVolume: st.st_dev != device))
                continue
            }
            var size = Int64(st.st_blocks) * 512
            var shared = false
            if kind == S_IFREG, st.st_nlink > 1 {
                let key = LinkKey(device: st.st_dev, inode: UInt64(st.st_ino))
                lock.lock()
                if seenLinks.contains(key) { shared = true } else { seenLinks.insert(key) }
                lock.unlock()
                if shared { size = 0 }
            }
            bytesHere += size
            files.append(FileEntry(name: entryName, size: size, modified: st.st_mtimespec.seconds,
                                   category: kind == S_IFREG ? DiskCategory.of(fileName: entryName) : .other,
                                   link: kind == S_IFLNK, shared: shared))
        }
        closedir(dir)

        lock.lock()
        snapshot.items += itemsHere
        snapshot.bytes += bytesHere
        snapshot.current = path
        lock.unlock()

        // Sub-folders: the first two levels run side by side.
        var built = [DiskNode?](repeating: nil, count: folders.count)
        let resultLock = NSLock()
        func buildFolder(_ i: Int) {
            let folder = folders[i]
            let child: DiskNode
            if folder.otherVolume {
                child = DiskNode(name: folder.name, isDirectory: true)
                child.isOtherVolume = true
                child.categoryBytes = Array(repeating: 0, count: DiskCategory.allCases.count)
                child.newest = folder.modified
            } else {
                child = scanDirectory(path: path == "/" ? "/" + folder.name : path + "/" + folder.name,
                                      name: folder.name, device: device, depth: depth + 1, modified: folder.modified)
            }
            resultLock.lock(); built[i] = child; resultLock.unlock()
            if depth == 0 {
                lock.lock(); topLevel.append(TopLevel(name: folder.name, size: child.size)); lock.unlock()
            }
        }
        if depth < 2, folders.count > 1 {
            DispatchQueue.concurrentPerform(iterations: folders.count, execute: buildFolder)
        } else {
            for i in folders.indices { buildFolder(i) }
        }

        files.sort { $0.size > $1.size }
        var foldedCount = 0
        var foldedBytes: Int64 = 0
        var foldedNewest: Double = 0
        for (index, file) in files.enumerated() {
            node.categoryBytes[file.category.rawValue] += file.size
            node.newest = max(node.newest, file.modified)
            node.size += file.size
            if index < (depth <= 2 ? keepPerFolder : max(40, keepPerFolder / 5)), file.size > 0 || file.link || file.shared {
                let child = DiskNode(name: file.name, isDirectory: false)
                child.size = file.size
                child.newest = file.modified
                child.category = file.category
                child.isSymlink = file.link
                child.isSharedLink = file.shared
                child.parent = node
                node.children.append(child)
            } else {
                foldedCount += 1
                foldedBytes += file.size
                foldedNewest = max(foldedNewest, file.modified)
            }
        }
        node.itemCount = files.count
        for child in built.compactMap({ $0 }) {
            child.parent = node
            node.children.append(child)
            node.size += child.size
            node.itemCount += child.itemCount + 1
            node.unreadableCount += child.unreadableCount
            node.newest = max(node.newest, child.newest)
            for i in child.categoryBytes.indices { node.categoryBytes[i] += child.categoryBytes[i] }
        }
        if foldedCount > 0 {
            let aggregate = DiskNode(name: foldedCount == 1 ? "1 smaller item" : "\(foldedCount.formatted()) smaller items", isDirectory: false)
            aggregate.isAggregate = true
            aggregate.size = foldedBytes
            aggregate.itemCount = foldedCount
            aggregate.newest = foldedNewest
            aggregate.parent = node
            node.children.append(aggregate)
        }
        node.children.sort { $0.size > $1.size }
        return node
    }

    static func isPackageName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return packageExtensions.contains(name[name.index(after: dot)...].lowercased())
    }
}

private extension timespec {
    var seconds: Double { Double(tv_sec) + Double(tv_nsec) / 1_000_000_000 }
}
