import AVFoundation
import AppKit
import CryptoKit
import FluenceFiles
import FluenceXPC
import ImageIO
import PDFKit
import Speech
import UniformTypeIdentifiers
import Vision

// Folder Rules' analysis helper. It runs sandboxed with no file or network access: it only reads the one file handle
// the launcher passes in, and only decodes it. Files come from anywhere (Downloads), so a decoder crash stays here.
// After 30 seconds with nothing to do it exits, so it costs no memory between batches.

final class Analyzer: NSObject, FolderRulesAnalyzerProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "folder-rules-analyzer", qos: .utility)

    func processIdentifier(reply: @escaping @Sendable (Int32) -> Void) {
        reply(ProcessInfo.processInfo.processIdentifier)
    }

    func analyze(_ file: FileHandle, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        IdleExit.shared.begin()
        queue.async {
            defer { try? file.close(); IdleExit.shared.end() }
            guard let req = try? JSONDecoder().decode(FRAnalysisRequest.self, from: request) else {
                reply(nil, "The request couldn't be read."); return
            }
            let content = autoreleasepool { Self.read(file, req) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            reply(try? encoder.encode(content), nil)
        }
    }

    // MARK: Reading

    static func read(_ file: FileHandle, _ req: FRAnalysisRequest) -> FRContent {
        // Recordings and videos are big, so they are streamed to a scratch copy instead of being held in memory.
        if let kind = FRKind(rawValue: req.kind), kind == .audio || kind == .video { return readMedia(file, req, video: kind == .video) }
        guard req.fileSize <= FRAnalysisRequest.maxReadBytes else {
            return FRContent(digest: "size-\(req.fileSize)-" + req.fileName, note: "Too large to read; described from its details.")
        }
        let data: Data
        do { data = try file.readToEnd() ?? Data() } catch { return FRContent(digest: "", note: "The file couldn't be read.") }
        var content = FRContent(digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        let kind = FRKind(rawValue: req.kind) ?? .other
        switch kind {
        case .image, .screenshot: readImage(data, req, screenshot: kind == .screenshot, into: &content)
        case .pdf: readPDF(data, req, into: &content)
        case .text, .code: content.text = clip(String(decoding: data.prefix(256 * 1024), as: UTF8.self), req.maxTextCharacters)
        case .document, .spreadsheet, .presentation: readDocument(data, req, into: &content)
        default: break
        }
        return content
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) : t
    }

    static func readImage(_ data: Data, _ req: FRAnalysisRequest, screenshot: Bool, into content: inout FRContent) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            content.note = "Not a picture this Mac can read."; return
        }
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            content.width = props[kCGImagePropertyPixelWidth] as? Int
            content.height = props[kCGImagePropertyPixelHeight] as? Int
            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
               let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String {
                content.taken = exifDate(original)
            }
            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let camera = model.lowercased().hasPrefix(make.lowercased()) ? model : [make, model].filter { !$0.isEmpty }.joined(separator: " ")
                if !camera.isEmpty { content.camera = camera }
            }
        }
        // Never decode the full picture: a thumbnail is enough to see and read it.
        let maxPixels = screenshot ? 2400 : 1280
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return }
        see(image, req, accurateText: screenshot, into: &content)
    }

    static func readPDF(_ data: Data, _ req: FRAnalysisRequest, into content: inout FRContent) {
        guard let document = PDFDocument(data: data) else { content.note = "Not a PDF this Mac can read."; return }
        if document.isLocked { content.note = "The PDF is password-protected."; content.pageCount = document.pageCount; return }
        content.pageCount = document.pageCount
        if let attributes = document.documentAttributes {
            content.title = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            content.author = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var text = ""
        for i in 0..<min(3, document.pageCount) {
            if let s = document.page(at: i)?.string { text += s + "\n" }
            if text.count > req.maxTextCharacters { break }
        }
        content.text = clip(text, req.maxTextCharacters)
        guard let page = document.page(at: 0) else { return }
        let needsOCR = content.text.filter(\.isLetter).count < 20
        if needsOCR || req.wantPreview {
            let thumb = page.thumbnail(of: NSSize(width: needsOCR ? 1800 : 900, height: needsOCR ? 1800 : 900), for: .mediaBox)
            if let image = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                var seen = FRContent()
                see(image, FRAnalysisRequest(kind: "pdf", fileName: req.fileName, fileSize: req.fileSize, wantText: needsOCR,
                                             wantLabels: false, wantPreview: req.wantPreview, maxTextCharacters: req.maxTextCharacters, wantVector: false),
                    accurateText: true, into: &seen)
                if needsOCR { content.text = seen.text }
                content.preview = seen.preview
            }
        }
    }

    static func readDocument(_ data: Data, _ req: FRAnalysisRequest, into content: inout FRContent) {
        let ext = (req.fileName as NSString).pathExtension.lowercased()
        let type: NSAttributedString.DocumentType?
        switch ext {
        case "rtf": type = .rtf
        case "docx": type = .officeOpenXML
        case "doc": type = .docFormat
        case "odt": type = .openDocument
        case "html", "htm":
            let html = String(decoding: data.prefix(512 * 1024), as: UTF8.self)
            let stripped = html.replacingOccurrences(of: #"<(script|style)[\s\S]*?</\1>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            content.text = clip(stripped.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression), req.maxTextCharacters)
            return
        case "csv", "tsv", "txt", "md", "json", "xml":
            content.text = clip(String(decoding: data.prefix(256 * 1024), as: UTF8.self), req.maxTextCharacters); return
        default: type = nil
        }
        guard let type, let s = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) else { return }
        content.text = clip(s.string, req.maxTextCharacters)
    }

    // MARK: Audio and video

    final class Box: @unchecked Sendable { var value = FRContent() }

    /// Reads a recording or video: how long it is, what is said in the first 90 seconds (transcribed on this Mac), and
    /// for a video a frame to look at. The media frameworks need a real file, so the handle is copied into the helper's
    /// own temporary folder and that copy is removed again; the person's file is only ever read.
    static func readMedia(_ file: FileHandle, _ req: FRAnalysisRequest, video: Bool) -> FRContent {
        guard req.fileSize <= FRAnalysisRequest.maxMediaBytes else {
            return FRContent(digest: "size-\(req.fileSize)-" + req.fileName, note: "Too large to read; described from its details.")
        }
        let ext = (req.fileName as NSString).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let copy = FileManager.default.temporaryDirectory.appending(path: "frmedia-" + UUID().uuidString + "." + ext)
        defer { try? FileManager.default.removeItem(at: copy) }
        var hasher = SHA256()
        do {
            guard FileManager.default.createFile(atPath: copy.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let out = try FileHandle(forWritingTo: copy)
            defer { try? out.close() }
            while let chunk = try file.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
                try out.write(contentsOf: chunk)
            }
        } catch { return FRContent(digest: "", note: "The file couldn't be read.") }

        let box = Box()
        box.value.digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await media(copy, req, video: video, into: box)
            done.signal()
        }
        if done.wait(timeout: .now() + 150) == .timedOut { return FRContent(digest: "", note: "Reading it took too long.") }
        return box.value
    }

    static func media(_ url: URL, _ req: FRAnalysisRequest, video: Bool, into box: Box) async {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 else {
            box.value.note = "Not a recording this Mac can play."; return
        }
        box.value.duration = duration.seconds
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        func tag(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: metadata, withKey: key, keySpace: .common).first else { return nil }
            return try? await item.load(.stringValue)
        }
        let title = await tag(.commonKeyTitle), artist = await tag(.commonKeyArtist)
        box.value.title = title
        box.value.author = artist

        if video {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            if let frame = try? await generator.image(at: CMTime(seconds: duration.seconds * 0.3, preferredTimescale: 600)).image {
                var seen = FRContent()
                see(frame, FRAnalysisRequest(kind: "video", fileName: req.fileName, fileSize: req.fileSize, wantText: false,
                                             wantLabels: true, wantPreview: true), accurateText: false, into: &seen)
                box.value.labels = seen.labels
                box.value.preview = seen.preview
                box.value.width = frame.width
                box.value.height = frame.height
            }
        }
        do { box.value.text = clip(try await transcribe(asset, seconds: min(90, duration.seconds)), req.maxTextCharacters) }
        catch { box.value.note = "No words could be transcribed." }
    }

    /// The words in the first `seconds` of the sound, with Apple's on-device transcriber.
    static func transcribe(_ asset: AVURLAsset, seconds: Double) async throws -> String {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return "" }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading(), let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else { return "" }
        let sound = FileManager.default.temporaryDirectory.appending(path: "frsound-" + UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: sound) }
        do {
            let writer = try AVAudioFile(forWriting: sound, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            while let sample = output.copyNextSampleBuffer() {
                let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
                guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
                buffer.frameLength = frames
                guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else { continue }
                try writer.write(from: buffer)
            }
        }
        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        // The speech model is a system download shared with dictation; if it isn't there, say nothing was heard.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let words = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
        if let last = try await analyzer.analyzeSequence(from: try AVAudioFile(forReading: sound)) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await words
    }

    // MARK: Vision

    /// Labels and text from a picture, plus a small JPEG for models that look at pictures.
    static func see(_ image: CGImage, _ req: FRAnalysisRequest, accurateText: Bool, into content: inout FRContent) {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        var requests: [VNRequest] = []
        let classify = VNClassifyImageRequest()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = accurateText ? .accurate : .fast
        text.usesLanguageCorrection = accurateText
        if req.wantLabels { requests.append(classify) }
        if req.wantText { requests.append(text) }
        if !requests.isEmpty { try? handler.perform(requests) }
        if req.wantLabels {
            content.labels = (classify.results ?? [])
                .filter { $0.confidence >= 0.2 }
                .sorted { $0.confidence > $1.confidence }
                .prefix(12)
                .map { FRLabel(name: $0.identifier.replacingOccurrences(of: "_", with: " "), confidence: Double($0.confidence)) }
        }
        if req.wantText {
            let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.3 }.map(\.string)
            content.text = clip(lines.joined(separator: "\n"), req.maxTextCharacters)
        }
        if req.wantPreview { content.preview = jpeg(image, maxPixels: 1024) }
        if req.wantVector { content.vector = featurePrint(image) }
    }

    /// Vision's feature print, the picture's "look" as a vector, for grouping and near-duplicate checks.
    static func featurePrint(_ image: CGImage) -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let print = request.results?.first, print.elementType == .float else { return nil }
        return print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(print.elementCount)) }
    }

    /// A JPEG with no metadata at all: no location, no camera, no dates.
    static func jpeg(_ image: CGImage, maxPixels: Int) -> Data? {
        let scale = min(1, Double(maxPixels) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    static func exifDate(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        for format in ["yyyy:MM:dd HH:mm:ss", "yyyy:MM:dd HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy:MM:dd"] {
            f.dateFormat = format
            if let d = f.date(from: text.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }
}

/// Exits the helper once it has had nothing to do for 30 seconds.
final class IdleExit: @unchecked Sendable {
    static let shared = IdleExit()
    private let lock = NSLock()
    private var active = 0
    private var generation = 0

    init() { schedule() }

    func begin() { lock.lock(); active += 1; generation += 1; lock.unlock() }
    func end() { lock.lock(); active -= 1; generation += 1; lock.unlock(); schedule() }

    private func schedule() {
        lock.lock(); let mine = generation; lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { [self] in
            lock.lock(); let idle = active == 0 && generation == mine; lock.unlock()
            if idle { exit(0) }
        }
    }
}

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: FolderRulesAnalyzerProtocol.self)
        connection.exportedObject = Analyzer()
        connection.resume()
        return true
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
