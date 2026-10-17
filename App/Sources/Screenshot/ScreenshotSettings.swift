import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where screenshots go and what happens after one is taken.
enum ScreenshotSettings {
    static let folderKey = "screenshotFolder"
    static let formatKey = "screenshotFormat"
    static let saveKey = "screenshotAutoSave"
    static let copyKey = "screenshotCopy"
    static let quickAccessKey = "screenshotQuickAccess"
    static let secondsKey = "screenshotQuickAccessSeconds"
    static let soundKey = "screenshotSound"
    static let nameTemplateKey = "screenshotNameTemplate"
    static let appFoldersKey = "screenshotAppFolders"
    static let windowShadowKey = "screenshotWindowShadow"
    static let freezeKey = "screenshotFreeze"
    static let loupeKey = "screenshotLoupe"
    static let recordAudioKey = "screenshotRecordSystemAudio"
    static let recordMicKey = "screenshotRecordMicrophone"
    static let recordClicksKey = "screenshotRecordShowClicks"
    static let captureOnReleaseKey = "screenshotCaptureOnRelease"
    static let hintKey = "screenshotShowHint"

    static let defaultNameTemplate = "Screenshot {date} at {time}"

    enum Format: String, CaseIterable, Identifiable {
        case png = "PNG", jpg = "JPG", heic = "HEIC", webp = "WebP"
        var id: String { rawValue }
        var fileExtension: String { rawValue.lowercased() }
        var type: UTType {
            switch self {
            case .png: .png
            case .jpg: .jpeg
            case .heic: .heic
            case .webp: .webP
            }
        }
        /// Lossy formats get a high quality setting; PNG is lossless.
        var quality: Double? { self == .png ? nil : 0.92 }
        /// What ImageIO on this Mac can write. WebP shows up here only once macOS can encode it.
        static var available: [Format] {
            let writable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
            return allCases.filter { writable.contains($0.type.identifier) }
        }
        init?(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "png": self = .png
            case "jpg", "jpeg": self = .jpg
            case "heic": self = .heic
            case "webp": self = .webp
            default: return nil
            }
        }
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
        let chosen = Format(rawValue: UserDefaults.standard.string(forKey: formatKey) ?? "") ?? .png
        return Format.available.contains(chosen) ? chosen : .png
    }
    static var autoSave: Bool { UserDefaults.standard.object(forKey: saveKey) as? Bool ?? true }
    static var copyToClipboard: Bool { UserDefaults.standard.object(forKey: copyKey) as? Bool ?? true }
    static var showQuickAccess: Bool { UserDefaults.standard.object(forKey: quickAccessKey) as? Bool ?? true }
    static var quickAccessSeconds: Double {
        let value = UserDefaults.standard.double(forKey: secondsKey)
        return value > 0 ? value : 8
    }
    static var playSound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }
    static var nameTemplate: String {
        let value = UserDefaults.standard.string(forKey: nameTemplateKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return value.isEmpty ? defaultNameTemplate : value
    }
    /// Saves each capture into a subfolder named after the app it came from.
    static var appFolders: Bool { UserDefaults.standard.bool(forKey: appFoldersKey) }
    /// Window captures keep the window's own shadow (on a transparent background).
    static var windowShadow: Bool { UserDefaults.standard.bool(forKey: windowShadowKey) }
    /// The screen holds still while an area is being chosen, so menus and hover states stay in the picture.
    static var freeze: Bool { UserDefaults.standard.object(forKey: freezeKey) as? Bool ?? true }
    static var loupe: Bool { UserDefaults.standard.object(forKey: loupeKey) as? Bool ?? true }
    static var recordSystemAudio: Bool { UserDefaults.standard.bool(forKey: recordAudioKey) }
    static var recordMicrophone: Bool { UserDefaults.standard.bool(forKey: recordMicKey) }
    /// Capture the moment the mouse is let go, instead of leaving the area adjustable first.
    static var captureOnRelease: Bool { UserDefaults.standard.bool(forKey: captureOnReleaseKey) }
    static var showsHint: Bool { UserDefaults.standard.object(forKey: hintKey) as? Bool ?? true }
    static var recordShowClicks: Bool { UserDefaults.standard.object(forKey: recordClicksKey) as? Bool ?? true }

    /// What a file name is made of, filled in from the template: "Screenshot {date} at {time}" →
    /// "Screenshot 2026-10-11 at 14.32.05". {app} and {window} come from the front app at capture time.
    struct NameContext {
        var date = Date()
        var app: String?
        var window: String?
    }

    static func newFileName(format: Format = ScreenshotSettings.format, context: NameContext = NameContext(), template: String? = nil) -> String {
        "\(baseName(context: context, template: template ?? nameTemplate)).\(format.fileExtension)"
    }

    static func baseName(context: NameContext, template: String) -> String {
        let day = DateFormatter(), time = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); time.locale = day.locale
        day.dateFormat = "yyyy-MM-dd"
        time.dateFormat = "HH.mm.ss"
        var name = template
            .replacingOccurrences(of: "{date}", with: day.string(from: context.date))
            .replacingOccurrences(of: "{time}", with: time.string(from: context.date))
            .replacingOccurrences(of: "{app}", with: context.app ?? "Screen")
            .replacingOccurrences(of: "{window}", with: String((context.window ?? "").prefix(60)))
        name = sanitized(name)
        return name.isEmpty ? "Screenshot" : name
    }

    /// File-system safe: no slashes or colons, no leading dots, collapsed spaces, a sensible length.
    static func sanitized(_ text: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\\0").union(.newlines).union(.controlCharacters)
        var result = String(text.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) })
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return String(result.prefix(150))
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

    /// Encodes straight from the bitmap with ImageIO, keeping its colour profile (Display P3 stays P3).
    nonisolated static func encode(_ image: CGImage, as format: Format) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if let quality = format.quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func encode(_ image: NSImage, as format: Format) -> Data? {
        guard let cg = image.bestCGImage else { return nil }
        return encode(cg, as: format)
    }
}

extension NSImage {
    /// The image's own bitmap when it has one (no re-render), else the largest rendering of it.
    var bestCGImage: CGImage? {
        if let rep = representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }), let cg = rep.cgImage {
            return cg
        }
        let pixelWidth = representations.map(\.pixelsWide).max() ?? 0
        var rect = CGRect(origin: .zero, size: pixelWidth > 0 ? CGSize(width: CGFloat(pixelWidth), height: size.height * CGFloat(pixelWidth) / max(size.width, 1)) : size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// Points per pixel of the image's bitmap: 2 for a Retina capture.
    var pixelScale: CGFloat {
        guard let cg = bestCGImage, size.width > 0 else { return 1 }
        return max(1, CGFloat(cg.width) / size.width)
    }

    /// An image whose point size is its pixel size divided by `scale`, so a Retina bitmap shows at its real size.
    convenience init(cgImage: CGImage, scale: CGFloat) {
        self.init(cgImage: cgImage, size: CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale))
    }
}

/// Small, cheap previews made once with ImageIO instead of drawing the full capture every time.
enum Thumbnailer {
    nonisolated static func make(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxPixel else { return image }
        let scale = CGFloat(maxPixel) / CGFloat(longest)
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    nonisolated static func make(fileURL: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
