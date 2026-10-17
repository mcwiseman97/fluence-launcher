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
/// overwritten; a name already taken gets " 2", " 3" and so on, as Finder does.
@MainActor
enum FolderDrop {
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
                if result.failures > 0 || result.done == 0 { NSSound.beep() }
                if result.failures > 0 { NSLog("Fluence Dock: %d of %d dropped item(s) could not be %@ into %@", result.failures, result.failures + result.done, copy ? "copied" : "moved", target.lastPathComponent) }
            }
        }
    }

    private nonisolated static func perform(_ files: [URL], into target: URL, copy: Bool) -> (done: Int, failures: Int) {
        let manager = FileManager()
        var done = 0, failures = 0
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
                done += 1
            } catch {
                failures += 1
            }
        }
        return (done, failures)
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
