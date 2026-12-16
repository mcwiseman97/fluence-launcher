import CoreServices
import Darwin
import FluenceFiles
import Foundation
import UniformTypeIdentifiers

/// A file's device and inode: who it is, whatever it is called.
struct FRIdentity: Codable, Hashable, Sendable {
    var device: UInt64
    var inode: UInt64
    var key: String { "\(device):\(inode)" }

    static func of(_ path: String) -> FRIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return FRIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }
}

/// Reads the details rules check first (name, kind, dates, tags, where it came from). Nothing here reads the content.
enum FRFileFacts {
    struct Stat: Equatable, Sendable { var size: Int64; var modified: TimeInterval; var exists: Bool }

    static func stat(_ path: String) -> Stat {
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { return Stat(size: 0, modified: 0, exists: false) }
        let m = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return Stat(size: Int64(info.st_size), modified: m, exists: true)
    }

    static func isSymlink(_ path: String) -> Bool {
        var info = Darwin.stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    /// Details for one item, or nil if it is gone or is a link.
    static func read(_ path: String, root: String) -> FRFacts? {
        guard !isSymlink(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .totalFileAllocatedSizeKey, .addedToDirectoryDateKey,
                                         .creationDateKey, .contentModificationDateKey, .contentAccessDateKey, .tagNamesKey, .contentTypeKey,
                                         .isAliasFileKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isAliasFile != true else { return nil }
        let isDir = values.isDirectory == true && values.isPackage != true
        let subs = FRPaths.subfolders(of: path, under: root) ?? []
        var facts = FRFacts(path: path, name: url.lastPathComponent, isFolder: isDir, size: Int64(values.fileSize ?? 0),
                            added: values.addedToDirectoryDate, created: values.creationDate, modified: values.contentModificationDate,
                            tags: values.tagNames ?? [], depth: subs.count, subfolders: subs)
        if let item = MDItemCreateWithURL(nil, url as CFURL) {
            func attr<T>(_ key: CFString) -> T? { MDItemCopyAttribute(item, key) as? T }
            facts.lastOpened = attr(kMDItemLastUsedDate)
            facts.sourceURLs = (attr(kMDItemWhereFroms) as [String]?) ?? []
            facts.isScreenshot = (attr("kMDItemIsScreenCapture" as CFString) as Bool?) == true
            facts.width = attr(kMDItemPixelWidth)
            facts.height = attr(kMDItemPixelHeight)
            facts.taken = attr(kMDItemContentCreationDate) as Date? ?? nil
            let make: String? = attr(kMDItemAcquisitionMake), model: String? = attr(kMDItemAcquisitionModel)
            if let model { facts.camera = (make.map { model.lowercased().hasPrefix($0.lowercased()) ? model : $0 + " " + model }) ?? model }
            // Content creation is only a capture date for photos and videos.
            if !(values.contentType?.conforms(to: .image) == true || values.contentType?.conforms(to: .movie) == true) { facts.taken = nil }
        }
        if facts.sourceURLs.isEmpty, let quarantine = quarantineSource(path) { facts.sourceURLs = [quarantine] }
        if !facts.isScreenshot, isDir == false, looksLikeScreenshot(facts.name) { facts.isScreenshot = true }
        facts.kind = kind(of: values.contentType, name: facts.name, isFolder: isDir, isPackage: values.isPackage == true, screenshot: facts.isScreenshot)
        return facts
    }

    static func looksLikeScreenshot(_ name: String) -> Bool {
        let lower = name.lowercased()
        let image = ["png", "jpg", "jpeg", "heic", "tiff"].contains((lower as NSString).pathExtension)
        return image && (lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || lower.hasPrefix("cleanshot") || lower.hasPrefix("capture d’écran"))
    }

    /// The download page recorded by the quarantine flag, when Spotlight hasn't indexed the file yet.
    static func quarantineSource(_ path: String) -> String? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0, size < 4096 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(path, "com.apple.quarantine", &buffer, size, 0, 0) == size else { return nil }
        let fields = String(decoding: buffer, as: UTF8.self).split(separator: ";").map(String.init)
        // flags;time;agent;uuid — the agent is the app; the page itself isn't stored here.
        return fields.count > 2 && !fields[2].isEmpty ? "app:" + fields[2] : nil
    }

    static func kind(of type: UTType?, name: String, isFolder: Bool, isPackage: Bool, screenshot: Bool) -> FRKind {
        if isFolder { return .folder }
        let ext = (name as NSString).pathExtension.lowercased()
        if ["dmg", "pkg", "mpkg", "iso"].contains(ext) { return .installer }
        if isPackage, ext == "app" { return .installer }
        guard let type = type ?? UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return screenshot ? .screenshot : .image }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"].contains(ext) { return .archive }
        if type.conforms(to: .spreadsheet) || ["xls", "xlsx", "numbers", "csv", "tsv"].contains(ext) { return .spreadsheet }
        if type.conforms(to: .presentation) || ["ppt", "pptx", "key"].contains(ext) { return .presentation }
        if type.conforms(to: .sourceCode) || ["swift", "py", "js", "ts", "tsx", "jsx", "rb", "go", "rs", "c", "h", "m", "cpp", "java", "kt", "sh", "css", "scss"].contains(ext) { return .code }
        if ["rtf", "rtfd", "doc", "docx", "pages", "odt", "html", "htm", "epub"].contains(ext) || type.conforms(to: .rtf) { return .document }
        if type.conforms(to: .plainText) || type.conforms(to: .text) { return .text }
        return .other
    }

    // MARK: iCloud

    enum CloudState: Equatable { case local, cloudOnly, downloading, uploading, notICloud }

    static func cloudState(_ path: String) -> CloudState {
        let url = URL(fileURLWithPath: path)
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadingKey,
                                                         .ubiquitousItemIsDownloadingKey]), v.isUbiquitousItem == true else { return .notICloud }
        if v.ubiquitousItemIsUploading == true { return .uploading }
        if v.ubiquitousItemIsDownloading == true { return .downloading }
        if v.ubiquitousItemDownloadingStatus == .notDownloaded { return .cloudOnly }
        return .local
    }
}
