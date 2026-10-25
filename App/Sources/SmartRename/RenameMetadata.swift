import AVFoundation
import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Reads what Smart Rename's tokens can use out of a file: EXIF and container dates, camera, size, PDF fields,
/// and text read with Vision. Everything is read-only and off the main thread.
enum RenameMetadataReader {
    // MARK: Dates, camera, size

    static func read(_ url: URL) async -> RenameMetadata {
        var meta = RenameMetadata()
        meta.loaded = true
        let type = UTType(filenameExtension: url.pathExtension)
        if let type, type.conforms(to: .image) {
            readImage(url, into: &meta)
        } else if let type, type.conforms(to: .pdf) {
            readPDF(url, into: &meta)
        } else if let type, type.conforms(to: .audiovisualContent) {
            await readMedia(url, into: &meta)
        }
        return meta
    }

    /// "2024:03:09 14:22:05" in the camera's clock, kept as the same wall-clock digits.
    static func exifDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy:MM:dd HH:mm:ss", "yyyy:MM:dd HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy:MM:dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text.trimmingCharacters(in: .whitespaces)) { return date }
        }
        return nil
    }

    private static func readImage(_ url: URL, into meta: inout RenameMetadata) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        meta.width = props[kCGImagePropertyPixelWidth] as? Int
        meta.height = props[kCGImagePropertyPixelHeight] as? Int
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String
            if let original { meta.taken = exifDate(original) }
            meta.lens = exif[kCGImagePropertyExifLensModel] as? String
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            meta.make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            meta.model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if meta.taken == nil, let text = tiff[kCGImagePropertyTIFFDateTime] as? String { meta.taken = exifDate(text) }
        }
    }

    private static func readPDF(_ url: URL, into meta: inout RenameMetadata) {
        guard let document = PDFDocument(url: url), let attributes = document.documentAttributes else { return }
        meta.title = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        meta.author = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        meta.taken = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date
        if let page = document.page(at: 0) {
            let box = page.bounds(for: .mediaBox)
            meta.width = Int(box.width); meta.height = Int(box.height)
        }
    }

    private static func readMedia(_ url: URL, into meta: inout RenameMetadata) async {
        let asset = AVURLAsset(url: url)
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) { meta.taken = date }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) {
            let rotated = size.applying(transform)
            meta.width = Int(abs(rotated.width)); meta.height = Int(abs(rotated.height))
        }
    }

    // MARK: Text

    struct Text: Sendable { var title: String?; var all: String }

    /// The words in a picture or a PDF's first page. A PDF with real text uses it directly; everything else is read
    /// with Vision. `nil` for files that have no text to read.
    static func readText(_ url: URL) -> Text? {
        let type = UTType(filenameExtension: url.pathExtension)
        if let type, type.conforms(to: .pdf) {
            guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
            if let string = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), string.count > 20 {
                let lines = string.split(whereSeparator: \.isNewline).map { Line(text: String($0), height: 1, confidence: 1) }
                return Text(title: pickTitle(lines), all: lines.map(\.text).joined(separator: " "))
            }
            let box = page.bounds(for: .mediaBox)
            let scale = min(2.5, 2200 / max(box.width, box.height, 1))
            let image = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            return recognize(cg)
        }
        guard let type, type.conforms(to: .image),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return recognize(cg)
    }

    struct Line: Sendable { var text: String; var height: CGFloat; var confidence: Float }

    private static func recognize(_ image: CGImage) -> Text? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
        let observations = (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        let lines: [Line] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return Line(text: candidate.string, height: observation.boundingBox.height, confidence: candidate.confidence)
        }
        guard !lines.isEmpty else { return Text(title: nil, all: "") }
        return Text(title: pickTitle(lines), all: lines.map(\.text).joined(separator: " "))
    }

    /// The line that reads most like a title: near the top, large, mostly letters, not a lone number or a URL.
    static func pickTitle(_ lines: [Line]) -> String? {
        var best: (score: Double, text: String)?
        for (index, line) in lines.prefix(8).enumerated() {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 3 else { continue }
            let letters = text.filter(\.isLetter).count
            guard Double(letters) / Double(text.count) >= 0.5 else { continue }
            if text.lowercased().hasPrefix("http") || text.lowercased().hasPrefix("www.") || text.contains("@") { continue }
            let words = text.split(separator: " ").count
            var score = Double(line.height) * Double(line.confidence) * 100
            score -= Double(index) * 0.8          // earlier lines are likelier titles
            if words >= 2 { score += 1.5 }        // a phrase beats a lone word
            if text.count > 70 { score -= 2 }     // sentences are rarely titles
            if best == nil || score > best!.score { best = (score, text) }
        }
        guard let text = best?.text ?? lines.first?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return shorten(text, to: 80)
    }

    private static func shorten(_ text: String, to limit: Int) -> String {
        var cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-–—_|•*#\"'“”"))
        if cleaned.count > limit {
            let cut = cleaned.prefix(limit)
            if let space = cut.lastIndex(of: " ") { cleaned = String(cut[..<space]) } else { cleaned = String(cut) }
        }
        return cleaned
    }
}
