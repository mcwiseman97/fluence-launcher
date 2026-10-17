import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Things that can be done to a handful of files: compress, extract, convert, shrink, merge, rename, send.
/// Results are written beside the originals, the way Finder's own Compress does, and the originals are left as
/// they were (renaming aside).
enum FileActions {
    enum Failure: LocalizedError {
        case nothingToDo(String)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .nothingToDo(let why), .failed(let why): why
            }
        }
    }

    enum ImageFormat: String, CaseIterable, Identifiable {
        case png = "PNG", jpeg = "JPEG", heic = "HEIC"
        var id: String { rawValue }
        var type: UTType { self == .png ? .png : (self == .jpeg ? .jpeg : .heic) }
        var fileExtension: String { self == .png ? "png" : (self == .jpeg ? "jpg" : "heic") }
    }

    static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }
    static func isArchive(_ url: URL) -> Bool { url.pathExtension.lowercased() == "zip" }

    /// A name in `folder` that nothing has yet: "Name.zip", then "Name 2.zip".
    static func freeURL(in folder: URL, name: String, ext: String) -> URL {
        var candidate = folder.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(name) \(index)" : "\(name) \(index).\(ext)")
            index += 1
        }
        return candidate
    }

    /// The folder results go in: beside the first file, or Downloads when that folder can't be written to.
    private static func outputFolder(for urls: [URL]) -> URL {
        let beside = urls[0].deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: beside.path) { return beside }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? beside
    }

    private static func run(_ tool: String, _ arguments: [String], in directory: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw Failure.failed(text.split(separator: "\n").last.map(String.init) ?? "It didn't finish.")
        }
    }

    // MARK: Archives

    /// One zip of everything: "Name.zip" for a single item, "Archive.zip" for several.
    static func compress(_ urls: [URL]) throws -> URL {
        guard !urls.isEmpty else { throw Failure.nothingToDo("There is nothing to compress.") }
        let folder = outputFolder(for: urls)
        let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archive"
        let archive = freeURL(in: folder, name: name, ext: "zip")
        do {
            if urls.count == 1 {
                // The same archive Finder makes: resource forks kept, and the item itself at the top.
                try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, archive.path])
            } else {
                // Files can come from different folders; each folder's items are added from inside it, so the
                // archive holds the items themselves and not the folders they happened to be in.
                let byFolder = Dictionary(grouping: urls) { $0.deletingLastPathComponent() }
                for (parent, group) in byFolder {
                    try run("/usr/bin/zip", ["-r", "-q", "-y", archive.path, "--"] + group.map(\.lastPathComponent), in: parent)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: archive)
            throw error
        }
        return archive
    }

    /// Unpacks each archive into a folder of its own, beside it.
    static func extract(_ urls: [URL]) throws -> [URL] {
        let archives = urls.filter(isArchive)
        guard !archives.isEmpty else { throw Failure.nothingToDo("There is no zip archive here.") }
        return try archives.map { archive in
            let folder = freeURL(in: outputFolder(for: [archive]), name: archive.deletingPathExtension().lastPathComponent, ext: "")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                try run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path])
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return folder
        }
    }

    // MARK: Images

    /// Writes each image again in another format, or smaller, beside the original.
    /// `longestSide` nil keeps the size; `format` nil keeps the format.
    static func remakeImages(_ urls: [URL], format: ImageFormat?, longestSide: Int?) throws -> [URL] {
        let images = urls.filter(isImage)
        guard !images.isEmpty else { throw Failure.nothingToDo("There are no images here.") }
        var results: [URL] = []
        for url in images {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.failed("\(url.lastPathComponent) couldn't be read.") }
            let image: CGImage?
            if let longestSide {
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: longestSide,
                ] as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            guard let image else { throw Failure.failed("\(url.lastPathComponent) couldn't be read.") }
            let sourceType = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
            // A format this Mac can't write (some raw and vector kinds) becomes a JPEG.
            let writable = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
            let type = format?.type ?? sourceType.flatMap { writable.contains($0.identifier) ? $0 : nil } ?? .jpeg
            let ext = format?.fileExtension ?? (type == sourceType ? url.pathExtension : (type.preferredFilenameExtension ?? "jpg"))
            let base = url.deletingPathExtension().lastPathComponent + (longestSide != nil ? " small" : "")
            let output = freeURL(in: outputFolder(for: [url]), name: base, ext: ext)
            guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else {
                throw Failure.failed("This Mac can't write \(type.localizedDescription ?? ext) files.")
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: output)
                throw Failure.failed("\(url.lastPathComponent) couldn't be written.")
            }
            results.append(output)
        }
        return results
    }

    // MARK: PDFs

    /// One PDF holding every page of the PDFs given, in order.
    static func mergePDFs(_ urls: [URL]) throws -> URL {
        let files = urls.filter(isPDF)
        guard files.count > 1 else { throw Failure.nothingToDo("Merging needs two or more PDFs.") }
        let merged = PDFDocument()
        for file in files {
            guard let document = PDFDocument(url: file) else { throw Failure.failed("\(file.lastPathComponent) couldn't be read.") }
            guard !document.isLocked else { throw Failure.failed("\(file.lastPathComponent) is locked with a password.") }
            for index in 0..<document.pageCount {
                if let page = document.page(at: index)?.copy() as? PDFPage { merged.insert(page, at: merged.pageCount) }
            }
        }
        let output = freeURL(in: outputFolder(for: files), name: "Merged", ext: "pdf")
        guard merged.write(to: output) else { throw Failure.failed("The merged PDF couldn't be written.") }
        return output
    }

    // MARK: Names

    /// Renames the files in place to "Base 1", "Base 2"…, keeping each file's extension.
    /// Returns old → new. Stops at the first file that can't be renamed, leaving the rest untouched.
    static func rename(_ urls: [URL], to base: String) throws -> [(old: URL, new: URL)] {
        let clean = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.contains("/"), !clean.contains(":"), !clean.hasPrefix(".") else {
            throw Failure.nothingToDo("That name can't be used for files.")
        }
        var results: [(URL, URL)] = []
        for (index, url) in urls.enumerated() {
            let name = urls.count == 1 ? clean : "\(clean) \(index + 1)"
            let target = freeURL(in: url.deletingLastPathComponent(), name: name, ext: url.pathExtension)
            do {
                try FileManager.default.moveItem(at: url, to: target)
            } catch {
                throw Failure.failed("\(url.lastPathComponent) couldn't be renamed: \(error.localizedDescription)")
            }
            results.append((url, target))
        }
        return results
    }

    // MARK: Phone

    /// Puts a copy of each file in an iCloud Drive folder, where the Files app on the phone shows it.
    static func sendToPhone(_ urls: [URL]) throws -> Int {
        guard !urls.isEmpty else { throw Failure.nothingToDo("There is nothing to send.") }
        let files = FileManager.default
        guard files.fileExists(atPath: ICloudDriveChannel.drive.path) else { throw ICloudDriveChannel.Failure.driveUnavailable }
        let folder = ICloudDriveChannel.drive.appendingPathComponent("Fluence Files", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in urls {
            let target = freeURL(in: folder, name: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension)
            try files.copyItem(at: url, to: target)
        }
        return urls.count
    }
}

/// Makes a few sample files in a scratch folder and puts each action through its paces, logging what happened.
enum FileActionsSelfTest {
    static func run(in folder: URL) {
        let files = FileManager.default
        func log(_ name: String, _ ok: Bool, _ detail: String = "") { NSLog("file-actions-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, detail) }
        do {
            try files.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
            let a = folder.appendingPathComponent("a.txt"), b = folder.appendingPathComponent("sub/b.txt")
            try "alpha".write(to: a, atomically: true, encoding: .utf8)
            try "beta".write(to: b, atomically: true, encoding: .utf8)
            let image = NSImage(size: NSSize(width: 2400, height: 1200), flipped: false) { rect in NSColor.systemTeal.setFill(); rect.fill(); return true }
            let picture = folder.appendingPathComponent("pic.png")
            if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try rep.representation(using: .png, properties: [:])?.write(to: picture) }
            var pdfs: [URL] = []
            for name in ["one", "two"] {
                let url = folder.appendingPathComponent("\(name).pdf")
                let document = PDFDocument()
                if let page = PDFPage(image: image) { document.insert(page, at: 0) }
                document.write(to: url)
                pdfs.append(url)
            }

            let single = try FileActions.compress([a])
            log("compress one", single.lastPathComponent == "a.zip" && files.fileExists(atPath: single.path))
            let many = try FileActions.compress([a, b, picture])
            log("compress several", many.lastPathComponent == "Archive.zip")
            let again = try FileActions.compress([a])
            log("unique name", again.lastPathComponent == "a 2.zip")
            let out = try FileActions.extract([many])
            let names = Set((try? files.contentsOfDirectory(atPath: out[0].path)) ?? [])
            log("extract", names == ["a.txt", "b.txt", "pic.png"], names.sorted().joined(separator: ","))
            let jpeg = try FileActions.remakeImages([picture], format: .jpeg, longestSide: nil)
            log("convert", jpeg[0].pathExtension == "jpg" && files.fileExists(atPath: jpeg[0].path))
            let small = try FileActions.remakeImages([picture], format: nil, longestSide: 1600)
            let width = NSBitmapImageRep(data: (try? Data(contentsOf: small[0])) ?? Data())?.pixelsWide ?? 0
            log("shrink", small[0].lastPathComponent == "pic small.png" && width == 1600, "width \(width)")
            let merged = try FileActions.mergePDFs(pdfs)
            log("merge", PDFDocument(url: merged)?.pageCount == 2)
            let renamed = try FileActions.rename(pdfs, to: "Paper")
            log("rename", renamed.map(\.new.lastPathComponent) == ["Paper 1.pdf", "Paper 2.pdf"] && !files.fileExists(atPath: pdfs[0].path))
            log("originals kept", files.fileExists(atPath: a.path) && files.fileExists(atPath: picture.path))
            do { _ = try FileActions.rename([a], to: "bad/name"); log("bad name refused", false) } catch { log("bad name refused", true) }
            do { _ = try FileActions.mergePDFs([merged]); log("merge needs two", false) } catch { log("merge needs two", true) }
        } catch {
            log("setup", false, error.localizedDescription)
        }
    }
}

/// Reads what is selected in Finder and puts it on the Shelf, where the file actions are.
enum FinderSelection {
    /// The selected items' paths. Finder is asked directly; the first time, macOS asks whether Fluence Launcher
    /// may control Finder.
    nonisolated static func paths() -> [String] {
        let script = """
        tell application "Finder"
            set chosen to selection as alias list
            set output to ""
            repeat with one in chosen
                set output to output & POSIX path of one & linefeed
            end repeat
            return output
        end tell
        """
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Adds the selection to the Shelf and opens it, or says there was nothing selected.
    @MainActor static func shelve() {
        Task {
            let paths = await Task.detached { paths() }.value
            guard !paths.isEmpty else {
                let alert = NSAlert()
                alert.messageText = "Nothing is selected in Finder"
                alert.informativeText = "Select one or more files in a Finder window, then run this again. If macOS asked whether Fluence Launcher may control Finder and it was declined, allow it in System Settings › Privacy & Security › Automation."
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
                return
            }
            ShelfModel.shared.add(paths.map { URL(fileURLWithPath: $0) })
            DockBarController.shared.setPopup(true, for: "shelf")
        }
    }
}

extension LauncherTool {
    @MainActor static let shelveSelection = LauncherTool(
        id: "shelve-selection", title: "Shelve Finder Selection",
        summary: "Put the files selected in Finder on the Shelf to compress, convert, merge, rename or send",
        symbol: "tray.and.arrow.down", tint: .gray,
        keywords: ["compress", "zip", "unzip", "convert image", "resize image", "merge pdf", "rename files", "shelf", "file actions"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { FinderSelection.shelve() }
    )
}
