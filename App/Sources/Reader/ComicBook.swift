import AppKit
import ImageIO

/// A CBZ (a ZIP of page images): the pages in natural order, plus optional ComicInfo.xml details.
final class ComicBook: @unchecked Sendable {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "tif", "tiff", "heic", "avif", "jp2"]
    static let maxPageSize = 60 * 1_048_576

    let archive: ZipArchive
    let pages: [ZipArchive.Entry]
    let title: String
    let series: String?
    let number: String?
    let writer: String?
    let rightToLeft: Bool

    init(url: URL) throws {
        let zip = try ZipArchive(url: url)
        archive = zip
        let images = zip.entries.filter { e in
            guard !e.isDirectory else { return false }
            let name = (e.name as NSString).lastPathComponent
            guard !name.hasPrefix("."), !e.name.hasPrefix("__MACOSX/"), !e.name.contains("/__MACOSX/") else { return false }
            return Self.imageExtensions.contains((name as NSString).pathExtension.lowercased())
        }
        guard !images.isEmpty else { throw ZipError(message: "No page images were found in this comic.") }
        pages = images.sorted { Self.naturalLess($0.name, $1.name) }
        var title = url.deletingPathExtension().lastPathComponent
        var series: String?, number: String?, writer: String?, manga = false
        if let info = zip.entries.first(where: { $0.name.lowercased().hasSuffix("comicinfo.xml") }), let data = try? zip.read(info, maxSize: 2_000_000), let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) {
            func text(_ n: String) -> String? { (try? doc.nodes(forXPath: "//\(n)"))?.first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank }
            if let t = text("Title") { title = t }
            series = text("Series"); number = text("Number"); writer = text("Writer")
            manga = (text("Manga") ?? "").lowercased().contains("righttoleft")
        }
        self.title = title; self.series = series; self.number = number; self.writer = writer; rightToLeft = manga
    }

    /// "page2" before "page10": digits compare as numbers.
    static func naturalLess(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric, .caseInsensitive], range: nil, locale: nil) == .orderedAscending
    }

    /// A decoded page, shrunk so a huge scan can't use a gigabyte of memory (2400 px is sharp on a retina display and about
    /// 15 MB; 3600 px was about 35 MB a page, times a dozen cached pages).
    func image(at index: Int, maxPixels: Int = 2400) -> NSImage? {
        guard pages.indices.contains(index), let data = try? archive.read(pages[index], maxSize: Self.maxPageSize) else { return nil }
        return Self.decode(data, maxPixels: maxPixels)
    }

    /// Trims the plain-coloured border (white or black margins around the art) from a scanned page. The detection runs on a small
    /// copy; the crop is applied to the full image.
    static func autoCrop(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 40, cg.height > 40 else { return image }
        let scale = 200.0 / Double(max(cg.width, cg.height))
        let w = max(8, Int(Double(cg.width) * scale)), h = max(8, Int(Double(cg.height) * scale))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func lum(_ x: Int, _ y: Int) -> Int { let i = (y * w + x) * 4; return (Int(pixels[i]) * 3 + Int(pixels[i + 1]) * 6 + Int(pixels[i + 2])) / 10 }
        // The border colour is what the four corners agree on.
        let corners = [lum(0, 0), lum(w - 1, 0), lum(0, h - 1), lum(w - 1, h - 1)]
        let bg = corners.sorted()[1]
        guard corners.allSatisfy({ abs($0 - bg) < 40 }) else { return image }
        func rowIsBlank(_ y: Int) -> Bool { (0..<w).filter { abs(lum($0, y) - bg) > 28 }.count <= max(1, w / 150) }
        func colIsBlank(_ x: Int) -> Bool { (0..<h).filter { abs(lum(x, $0) - bg) > 28 }.count <= max(1, h / 150) }
        var top = 0, bottom = h - 1, left = 0, right = w - 1
        while top < h - 1, rowIsBlank(top) { top += 1 }
        while bottom > top, rowIsBlank(bottom) { bottom -= 1 }
        while left < w - 1, colIsBlank(left) { left += 1 }
        while right > left, colIsBlank(right) { right -= 1 }
        // Keep a sliver of margin; skip when there is nothing worth trimming or the page is nearly blank.
        let pad = 2
        top = max(0, top - pad); left = max(0, left - pad); bottom = min(h - 1, bottom + pad); right = min(w - 1, right + pad)
        guard right - left > w / 4, bottom - top > h / 4 else { return image }
        let trimmed = (top + (h - 1 - bottom) + left + (w - 1 - right))
        guard trimmed > 4 else { return image }
        let rect = CGRect(x: Double(left) / scale, y: Double(top) / scale, width: Double(right - left + 1) / scale, height: Double(bottom - top + 1) / scale).integral
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let cropped = cg.cropping(to: rect) else { return image }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }

    static func decode(_ data: Data, maxPixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
