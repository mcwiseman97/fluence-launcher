import AppKit
import Foundation

/// Where screenshots go and what happens after one is taken.
enum ScreenshotSettings {
    static let folderKey = "screenshotFolder"
    static let formatKey = "screenshotFormat"
    static let saveKey = "screenshotAutoSave"
    static let copyKey = "screenshotCopy"
    static let quickAccessKey = "screenshotQuickAccess"
    static let secondsKey = "screenshotQuickAccessSeconds"
    static let soundKey = "screenshotSound"

    enum Format: String, CaseIterable, Identifiable {
        case png = "PNG", jpg = "JPG"
        var id: String { rawValue }
        var fileExtension: String { rawValue.lowercased() }
    }

    static var folder: URL {
        get {
            if let path = UserDefaults.standard.string(forKey: folderKey), !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
        }
        set { UserDefaults.standard.set(newValue.path, forKey: folderKey) }
    }

    static var format: Format {
        Format(rawValue: UserDefaults.standard.string(forKey: formatKey) ?? "") ?? .png
    }
    static var autoSave: Bool { UserDefaults.standard.object(forKey: saveKey) as? Bool ?? true }
    static var copyToClipboard: Bool { UserDefaults.standard.object(forKey: copyKey) as? Bool ?? true }
    static var showQuickAccess: Bool { UserDefaults.standard.object(forKey: quickAccessKey) as? Bool ?? true }
    static var quickAccessSeconds: Double {
        let value = UserDefaults.standard.double(forKey: secondsKey)
        return value > 0 ? value : 8
    }
    static var playSound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }

    /// "Screenshot 2026-10-11 at 14.32.05.png"
    static func newFileName(format: Format = ScreenshotSettings.format) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(formatter.string(from: Date())).\(format.fileExtension)"
    }

    /// A name that doesn't overwrite an existing file.
    static func uniqueURL(in folder: URL, name: String) -> URL {
        var candidate = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(index).\(ext)")
            index += 1
        }
        return candidate
    }

    static func encode(_ image: NSImage, as format: Format) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        switch format {
        case .png: return rep.representation(using: .png, properties: [:])
        case .jpg: return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
        }
    }
}
