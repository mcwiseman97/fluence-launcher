import Foundation

/// What a file is, in the handful of groups the treemap colors by.
enum DiskCategory: Int, CaseIterable, Sendable {
    case image, video, audio, document, archive, code, app, other

    var title: String {
        switch self {
        case .image: "Images"
        case .video: "Video"
        case .audio: "Audio"
        case .document: "Documents"
        case .archive: "Archives & disk images"
        case .code: "Code & developer"
        case .app: "Apps & libraries"
        case .other: "Other"
        }
    }

    private static let table: [String: DiskCategory] = {
        var map: [String: DiskCategory] = [:]
        func add(_ category: DiskCategory, _ list: String) { for e in list.split(separator: " ") { map[String(e)] = category } }
        add(.image, "jpg jpeg png gif heic heif tif tiff bmp webp raw cr2 cr3 nef arw dng psd ai svg ico icns exr avif jxl")
        add(.video, "mov mp4 m4v avi mkv webm wmv flv mpg mpeg mts m2ts prores braw r3d")
        add(.audio, "mp3 m4a aac wav aif aiff flac ogg opus wma caf mid midi band logicx")
        add(.document, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv epub mobi odt ods odp html htm pages-tef")
        add(.archive, "zip gz tgz bz2 xz 7z rar tar dmg iso pkg img sparseimage sparsebundle cpgz lzma zst")
        add(.code, "swift m h c cc cpp hpp rs go py rb js ts jsx tsx java kt cs php sh zsh json xml yml yaml toml plist o a d dSYM xcarchive log sql db sqlite sqlite3 map pyc class jar")
        add(.app, "app framework dylib bundle appex kext xpc prefPane saver plugin component")
        return map
    }()

    static func of(fileName: String) -> DiskCategory {
        guard let dot = fileName.lastIndex(of: "."), dot != fileName.startIndex else { return .other }
        return table[fileName[fileName.index(after: dot)...].lowercased()] ?? .other
    }
}

/// One file or folder in a scanned tree. The tree is built once on a background thread and only changed on the
/// main actor afterwards (when something is moved away), so reads need no locking.
final class DiskNode: Identifiable, Hashable, @unchecked Sendable {
    let name: String
    let isDirectory: Bool
    var isPackage = false
    var isSymlink = false
    /// Stands for many small files folded together to keep the tree small. It can't be acted on.
    var isAggregate = false
    /// A second link to a file already counted elsewhere: it takes no extra space.
    var isSharedLink = false
    /// A folder that couldn't be opened (no permission).
    var isUnreadable = false
    /// A mount point or other volume inside the scan: not entered.
    var isOtherVolume = false

    /// Space on disk, not the length of the contents: what deleting it frees.
    var size: Int64 = 0
    /// Every file and folder inside, counting folded files.
    var itemCount = 0
    /// Folders inside that couldn't be read.
    var unreadableCount = 0
    /// Last change to this file, or the newest change anywhere inside a folder (seconds since 1970).
    var newest: Double = 0
    var category: DiskCategory = .other
    /// Bytes per category inside a folder.
    var categoryBytes: [Int64] = []
    var children: [DiskNode] = []
    weak var parent: DiskNode?

    init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }
    static func == (a: DiskNode, b: DiskNode) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    var isRoot: Bool { parent == nil }

    /// The folder's dominant category, or the file's own.
    var dominantCategory: DiskCategory {
        guard isDirectory, !categoryBytes.isEmpty else { return category }
        var best = 0
        for i in categoryBytes.indices where categoryBytes[i] > categoryBytes[best] { best = i }
        return categoryBytes[best] > 0 ? (DiskCategory(rawValue: best) ?? .other) : .other
    }

    var path: String {
        guard let parent else { return name }
        let base = parent.path
        return base == "/" ? "/" + name : base + "/" + name
    }
    var url: URL { URL(fileURLWithPath: path) }

    /// Child folders and files you can act on (not the folded "smaller items" stand-in).
    var realChildren: [DiskNode] { children.filter { !$0.isAggregate } }

    func ancestors() -> [DiskNode] {
        var chain: [DiskNode] = []
        var node: DiskNode? = self
        while let n = node { chain.append(n); node = n.parent }
        return chain.reversed()
    }

    func isInside(_ other: DiskNode) -> Bool {
        var node: DiskNode? = self
        while let n = node { if n === other { return true }; node = n.parent }
        return false
    }

    /// Takes this node out of the tree and takes its size off every folder above it.
    func detach() {
        guard let parent, let index = parent.children.firstIndex(where: { $0 === self }) else { return }
        parent.children.remove(at: index)
        var node: DiskNode? = parent
        while let n = node {
            n.size -= size
            n.itemCount -= itemCount + 1
            n.unreadableCount -= unreadableCount
            if n.categoryBytes.count == categoryBytes.count, isDirectory {
                for i in categoryBytes.indices { n.categoryBytes[i] -= categoryBytes[i] }
            } else if n.categoryBytes.indices.contains(category.rawValue) {
                n.categoryBytes[category.rawValue] -= size
            }
            node = n.parent
        }
        self.parent = nil
    }
}

enum ExplorerFormat {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, value), countStyle: .file)
    }

    static func count(_ value: Int) -> String { value.formatted(.number) }

    static func age(_ time: Double) -> String {
        guard time > 0 else { return "Unknown" }
        return Date(timeIntervalSince1970: time).formatted(.relative(presentation: .named))
    }
}
