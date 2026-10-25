import AppKit
import Foundation

/// How a folder's items are ordered, as in the Dock's "Sort by".
enum FolderSort: String, Codable, CaseIterable, Identifiable {
    case name, dateAdded, dateModified, dateCreated, kind
    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: "Name"
        case .dateAdded: "Date Added"
        case .dateModified: "Date Modified"
        case .dateCreated: "Date Created"
        case .kind: "Kind"
        }
    }
}

/// What the tile shows, as in the Dock's "Display as".
enum FolderDisplay: String, Codable, CaseIterable, Identifiable {
    case folder, stack
    var id: String { rawValue }
    var title: String { self == .folder ? "Folder" : "Stack" }
}

/// How the contents open, as in the Dock's "View content as".
enum FolderView: String, Codable, CaseIterable, Identifiable {
    case fan, grid, list, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fan: "Fan"
        case .grid: "Grid"
        case .list: "List"
        case .automatic: "Automatic"
        }
    }
}

struct FolderOptions: Codable, Equatable {
    var sort = FolderSort.dateAdded
    var display = FolderDisplay.folder
    var view = FolderView.grid
}

/// Reading a folder's items in the order chosen.
enum FolderContents {
    /// Few enough items to fan out, which is what Automatic picks.
    static let fanLimit = 10

    static func items(in url: URL, sort: FolderSort) -> [URL] {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys,
                                                                     options: [.skipsHiddenFiles])) ?? []
        func values(_ item: URL) -> URLResourceValues? { try? item.resourceValues(forKeys: Set(keys)) }
        func byName(_ a: URL, _ b: URL) -> Bool { a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending }
        switch sort {
        case .name:
            return contents.sorted(by: byName)
        case .dateAdded:
            return contents.sorted { (values($0)?.addedToDirectoryDate ?? .distantPast) > (values($1)?.addedToDirectoryDate ?? .distantPast) }
        case .dateModified:
            return contents.sorted { (values($0)?.contentModificationDate ?? .distantPast) > (values($1)?.contentModificationDate ?? .distantPast) }
        case .dateCreated:
            return contents.sorted { (values($0)?.creationDate ?? .distantPast) > (values($1)?.creationDate ?? .distantPast) }
        case .kind:
            return contents.sorted {
                let a = values($0)?.localizedTypeDescription ?? "", b = values($1)?.localizedTypeDescription ?? ""
                return a == b ? byName($0, $1) : a.localizedStandardCompare(b) == .orderedAscending
            }
        }
    }

    /// The view that opens for a folder, with Automatic settled by how many items there are.
    static func resolved(_ view: FolderView, count: Int) -> FolderView {
        view == .automatic ? (count <= fanLimit ? .fan : .grid) : view
    }
}

// MARK: Dropping files on a folder

/// Files dropped on a folder's tile go into the folder: moved, or copied while Option is held. Nothing is ever
/// overwritten; a name already taken gets " 2", " 3" and so on, as Finder does. The last drop can be undone from the
/// toast that appears, or from the tile's right-click menu.
@MainActor
enum FolderDrop {
    struct Record {
        let original: URL
        let destination: URL
    }

    struct Batch {
        let folder: URL
        let records: [Record]
        let copied: Bool
        let date: Date
    }

    /// The most recent drop that did something, until it is undone or goes stale.
    private(set) static var last: Batch?
    private static let undoWindow: TimeInterval = 600

    static func transfer(_ files: [URL], into folder: URL) {
        let copy = NSEvent.modifierFlags.contains(.option)
        let target = folder.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            NSSound.beep()
            return
        }
        Task.detached(priority: .userInitiated) {
            let result = perform(files, into: target, copy: copy)
            await MainActor.run {
                if result.failures > 0 || result.records.isEmpty { NSSound.beep() }
                if result.failures > 0 { NSLog("Fluence Dock: %d of %d dropped item(s) could not be %@ into %@", result.failures, result.failures + result.records.count, copy ? "copied" : "moved", target.lastPathComponent) }
                guard !result.records.isEmpty else { return }
                let batch = Batch(folder: target, records: result.records, copied: copy, date: Date())
                last = batch
                let count = result.records.count
                let what = count == 1 ? "“\(result.records[0].destination.lastPathComponent)”" : "\(count) items"
                DockToast.shared.show("\(copy ? "Copied" : "Moved") \(what) to \(target.lastPathComponent)", actionTitle: "Undo") { undo() }
            }
        }
    }

    /// Puts the last drop back: moved files return to where they came from, copies go to the Trash. A file that has
    /// since changed place or whose original spot is taken is handled without overwriting anything.
    static func undo() {
        guard let batch = last, Date().timeIntervalSince(batch.date) < undoWindow else { last = nil; return }
        last = nil
        if batch.copied {
            let copies = batch.records.map(\.destination).filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !copies.isEmpty else { return }
            NSWorkspace.shared.recycle(copies) { _, error in
                if let error { NSLog("Fluence Dock: undo copy: %@", error.localizedDescription) }
            }
            DockToast.shared.show("Moved the copies to the Trash", duration: 4)
            return
        }
        Task.detached(priority: .userInitiated) {
            let restored = restore(batch.records)
            await MainActor.run {
                if restored < batch.records.count { NSSound.beep() }
                DockToast.shared.show(restored == 0 ? "Nothing could be put back" : "Put back \(restored) item\(restored == 1 ? "" : "s")", duration: 4)
            }
        }
    }

    private nonisolated static func restore(_ records: [Record]) -> Int {
        let manager = FileManager()
        var done = 0
        for record in records.reversed() {
            guard manager.fileExists(atPath: record.destination.path) else { continue }
            let home = record.original.deletingLastPathComponent()
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: home.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            var back = record.original
            if manager.fileExists(atPath: back.path) { back = uniqueURL(for: back.lastPathComponent, in: home, manager: manager) }
            do {
                try manager.moveItem(at: record.destination, to: back)
                done += 1
            } catch {
                NSLog("Fluence Dock: undo move: %@", error.localizedDescription)
            }
        }
        return done
    }

    private nonisolated static func perform(_ files: [URL], into target: URL, copy: Bool) -> (records: [Record], failures: Int) {
        let manager = FileManager()
        var records: [Record] = []
        var failures = 0
        let targetPath = target.resolvingSymlinksInPath().path
        for file in files where file.isFileURL {
            let source = file.standardizedFileURL
            let sourcePath = source.resolvingSymlinksInPath().path
            // Already in this folder, the folder itself, or a folder that contains it: nothing sensible to do.
            if source.deletingLastPathComponent().resolvingSymlinksInPath().path == targetPath { continue }
            if sourcePath == targetPath || targetPath.hasPrefix(sourcePath + "/") { continue }
            guard manager.fileExists(atPath: source.path) else { failures += 1; continue }
            var destination = target.appendingPathComponent(source.lastPathComponent)
            if manager.fileExists(atPath: destination.path) || (try? destination.checkResourceIsReachable()) == true {
                destination = uniqueURL(for: source.lastPathComponent, in: target, manager: manager)
            }
            do {
                if copy { try manager.copyItem(at: source, to: destination) } else { try manager.moveItem(at: source, to: destination) }
                records.append(Record(original: source, destination: destination))
            } catch {
                failures += 1
            }
        }
        return (records, failures)
    }

    /// "Report.pdf" → "Report 2.pdf", the first free name.
    private nonisolated static func uniqueURL(for name: String, in folder: URL, manager: FileManager) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            let url = folder.appendingPathComponent(candidate)
            if !manager.fileExists(atPath: url.path) { return url }
            index += 1
        }
    }
}
