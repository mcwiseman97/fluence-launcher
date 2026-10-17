import AVFoundation
import AppKit
import ImageIO
import SwiftUI

/// Test runs: `--capture-selftest <folder>` checks the capture pipeline without touching the screen, the mouse,
/// the keyboard or the clipboard, logs "capture-selftest: PASS/FAIL …" lines, and writes rendered samples
/// (editor, card, Beautify) into the folder for a look.
@MainActor
enum CaptureSelfTest {
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { failures += 1 }
        NSLog("capture-selftest: %@ %@ %@", ok ? "PASS" : "FAIL", name, ok ? "" : detail())
    }

    static func run(in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            failures = 0
            formats(folder)
            naming()
            snapshotCrop()
            combine()
            beautify(folder)
            document()
            renderTools(folder)
            await redaction()
            scrolling()
            pasteboard()
            hitTesting()
            thumbnails()
            renderEditor(folder)
            await recording(folder)
            NSLog("capture-selftest: DONE failures=%d", failures)
        }
    }

    // MARK: Samples

    /// A Display P3 picture with text, colour blocks and fine lines, at 2× like a Retina capture.
    static func sample(width: Int = 640, height: Int = 400, text: String = "Fluence capture sample") -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: space, components: [0.97, 0.97, 0.99, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(colorSpace: space, components: [1, 0.1, 0.1, 1])!)
        context.fill(CGRect(x: 20, y: 20, width: 120, height: 80))
        context.setFillColor(CGColor(colorSpace: space, components: [0.1, 0.5, 1, 1])!)
        context.fill(CGRect(x: 160, y: 20, width: 120, height: 80))
        for x in stride(from: 300, to: width - 20, by: 4) {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: x, y: 20, width: 1, height: 80))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 24, y: CGFloat(height) - 90),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return NSImage(cgImage: context.makeImage()!, scale: 2)
    }

    // MARK: Checks

    private static func formats(_ folder: URL) {
        let image = sample()
        guard let cg = image.bestCGImage else { check("sample bitmap", false); return }
        for format in ScreenshotSettings.Format.available {
            guard let data = ScreenshotSettings.encode(cg, as: format) else { check("encode \(format.rawValue)", false, "no data"); continue }
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let decoded = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            let profile = (source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any])?[kCGImagePropertyProfileName] as? String ?? ""
            check("encode \(format.rawValue) keeps size", decoded?.width == cg.width && decoded?.height == cg.height, "\(decoded?.width ?? 0)")
            check("encode \(format.rawValue) keeps P3 profile", profile.contains("P3"), profile)
            try? data.write(to: folder.appendingPathComponent("format.\(format.fileExtension)"))
        }
        check("WebP offered only when writable", ScreenshotSettings.Format.available.contains(.webp)
              == ((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []).contains("org.webmproject.webp"))
    }

    private static func naming() {
        var context = ScreenshotSettings.NameContext()
        context.date = Date(timeIntervalSince1970: 1_760_000_000)
        context.app = "Safari"
        context.window = "Bank: login / secret"
        let name = ScreenshotSettings.newFileName(format: .png, context: context, template: "{app} – {window} {date}")
        check("template fills tokens", name.hasPrefix("Safari – Bank- login - secret 2025-"), name)
        check("template strips slashes and colons", !name.contains("/") && !name.contains(":"), name)
        let dotted = ScreenshotSettings.newFileName(format: .jpg, context: context, template: "../../{app}")
        check("template can't climb folders", !dotted.hasPrefix("."), dotted)
        check("empty template falls back", ScreenshotSettings.newFileName(format: .png, context: context, template: "   ").hasSuffix(".png"))
    }

    private static func snapshotCrop() {
        let image = sample().bestCGImage!
        let snapshot = DisplaySnapshot(image: image, screenFrame: CGRect(x: 100, y: 50, width: 320, height: 200), scale: 2)
        let cropped = snapshot.crop(CGRect(x: 110, y: 60, width: 100.5, height: 40))
        check("snapshot crop is pixel exact", cropped?.bestCGImage?.width == 201 && cropped?.bestCGImage?.height == 80,
              "\(cropped?.bestCGImage?.width ?? 0)×\(cropped?.bestCGImage?.height ?? 0)")
        check("snapshot crop keeps Retina point size", cropped?.size == CGSize(width: 100.5, height: 40), "\(String(describing: cropped?.size))")
        // The bottom-left of the screen holds the red block (20…140 × 20…100 pixels, from the bottom).
        let red = snapshot.color(at: CGPoint(x: 100 + 30, y: 50 + 20))
        check("snapshot colour under a point", (red?.redComponent ?? 0) > 0.9 && (red?.greenComponent ?? 1) < 0.3, red?.hexString ?? "nil")
    }

    private static func combine() {
        let a = sample(width: 400, height: 200), b = sample(width: 200, height: 400)
        let side = Combiner.combine([a, b], stacked: false)?.bestCGImage
        check("combine side by side shares a height", side?.height == 400 && side?.width == 800 + 200 + 24, "\(side?.width ?? 0)×\(side?.height ?? 0)")
        let stacked = Combiner.combine([a, b], stacked: true)?.bestCGImage
        check("combine stacked shares a width", stacked?.width == 400 && stacked?.height == 200 + 800 + 24, "\(stacked?.width ?? 0)×\(stacked?.height ?? 0)")
    }

    private static func beautify(_ folder: URL) {
        var settings = BeautifySettings()
        settings.aspect = .wide
        let image = sample()
        let layout = Beautifier.layout(for: image.size, settings: settings)
        check("beautify 16:9 shape", abs(layout.canvas.width / layout.canvas.height - 16.0 / 9) < 0.01, "\(layout.canvas)")
        check("beautify never crops", layout.picture.width == image.size.width && layout.canvas.width >= image.size.width)
        let rendered = Beautifier.render(image, settings: settings)
        check("beautify keeps Retina density", rendered.pixelScale == 2, "\(rendered.pixelScale)")
        check("beautify keeps P3", rendered.bestCGImage?.colorSpace?.name == CGColorSpace.displayP3, "\(String(describing: rendered.bestCGImage?.colorSpace?.name))")
        write(rendered, to: folder.appendingPathComponent("beautify.png"))
    }

    private static func document() {
        let document = AnnotationDocument(image: sample())
        let arrow = Annotation(tool: .arrow, points: [CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 90)], color: .systemRed, lineWidth: 4)
        document.add(arrow)
        document.add(Annotation(tool: .counter, points: [CGPoint(x: 200, y: 100)], color: .systemBlue, lineWidth: 4))
        document.add(Annotation(tool: .counter, points: [CGPoint(x: 240, y: 100)], color: .systemBlue, lineWidth: 4))
        check("counters number themselves", document.annotations.filter { $0.tool == .counter }.map(\.number) == [1, 2])
        // A drag is many live updates and one undo step.
        for step in 1...10 { document.updateLive(arrow.moved(by: CGFloat(step), 0)) }
        document.commitLive()
        check("drag moved the mark", document.annotations.first?.points.first?.x == 30)
        document.undo()
        check("one undo takes back the whole drag", document.annotations.first?.points.first?.x == 20)
        document.redo()
        check("redo puts it back", document.annotations.first?.points.first?.x == 30)
        document.selectedID = arrow.id
        document.setColor(.systemGreen)
        check("colour applies to the selected mark", document.annotations.first?.color == .systemGreen)
        document.deleteSelected()
        check("delete removes the selected mark", !document.annotations.contains { $0.id == arrow.id } && document.selectedID == nil)
        document.undo()
        check("undo restores a deleted mark", document.annotations.contains { $0.id == arrow.id })
        var settings = BeautifySettings()
        document.setBeautify(settings)
        settings.padding = 0.2
        document.setBeautify(settings)
        settings.padding = 0.25
        document.setBeautify(settings)
        check("beautify adjustments are live", document.beautify?.padding == 0.25)
        document.undo()
        check("undo after adjusting returns to before the adjustment", document.beautify?.padding == 0.12, "\(String(describing: document.beautify?.padding))")
        document.undo()
        check("undo turns the background off", document.beautify == nil)
        let before = document.annotations.count
        document.replaceImage(sample(width: 300, height: 300))
        check("new base clears marks", document.annotations.isEmpty)
        document.undo()
        check("undo brings back the marks and the picture", document.annotations.count == before && document.image.size.width == 320)
    }

    private static func renderTools(_ folder: URL) {
        let document = AnnotationDocument(image: sample())
        let size = document.image.size
        func box(_ tool: AnnotationTool, _ rect: CGRect, _ color: NSColor = .systemRed) -> Annotation {
            Annotation(tool: tool, points: [rect.origin, CGPoint(x: rect.maxX, y: rect.maxY)], color: color, lineWidth: 3)
        }
        var text = Annotation(tool: .text, points: [CGPoint(x: 160, y: 60)], color: .systemOrange, lineWidth: 4)
        text.text = "Look here"
        document.add([
            box(.rectangle, CGRect(x: 8, y: 8, width: 60, height: 40)),
            box(.ellipse, CGRect(x: 80, y: 8, width: 60, height: 40), .systemGreen),
            box(.pixelate, CGRect(x: 150, y: 10, width: 60, height: 40)),
            box(.blur, CGRect(x: 10, y: 120, width: 140, height: 40)),
            box(.redact, CGRect(x: 160, y: 120, width: 120, height: 30)),
            box(.spotlight, CGRect(x: 4, y: 4, width: 300, height: 170)),
            Annotation(tool: .arrow, points: [CGPoint(x: 260, y: 160), CGPoint(x: 200, y: 110)], color: .systemRed, lineWidth: 4),
            Annotation(tool: .pen, points: (0..<20).map { CGPoint(x: 220 + CGFloat($0) * 4, y: 40 + sin(CGFloat($0)) * 10) }, color: .systemPurple, lineWidth: 3),
            Annotation(tool: .highlighter, points: [CGPoint(x: 20, y: 175), CGPoint(x: 200, y: 175)], color: .systemYellow, lineWidth: 4),
            text,
        ])
        document.add(Annotation(tool: .counter, points: [CGPoint(x: 290, y: 20)], color: .systemBlue, lineWidth: 4))
        let rendered = AnnotationRenderer.render(document)
        check("render keeps pixel size", rendered.bestCGImage?.width == 640, "\(rendered.bestCGImage?.width ?? 0)")
        check("render keeps P3", rendered.bestCGImage?.colorSpace?.name == CGColorSpace.displayP3)
        // The redaction box is solid black right through.
        if let cg = rendered.bestCGImage, let pixel = DisplaySnapshot(image: cg, screenFrame: CGRect(origin: .zero, size: size), scale: 2).color(at: CGPoint(x: 220, y: 135)) {
            check("redaction is solid black", pixel.redComponent < 0.01 && pixel.greenComponent < 0.01 && pixel.blueComponent < 0.01, pixel.hexString)
        } else {
            check("redaction is solid black", false, "no pixel")
        }
        write(rendered, to: folder.appendingPathComponent("annotated.png"))
        document.setCrop(CGRect(x: 10, y: 10, width: 100, height: 50))
        let cropped = AnnotationRenderer.render(document).bestCGImage
        check("crop is applied at full resolution", cropped?.width == 200 && cropped?.height == 100, "\(cropped?.width ?? 0)×\(cropped?.height ?? 0)")
    }

    private static func redaction() async {
        let image = sample(width: 1600, height: 500, text: "")
        let canvas = AnnotationRenderer.bitmap(points: image.size, scale: 2, space: CGColorSpace(name: CGColorSpace.sRGB)!) { context in
            context.draw(image.bestCGImage!, in: CGRect(origin: .zero, size: image.size))
            let lines = ["Write to jane.doe@example.com today", "API key sk-ant-api03-AbC123dEf456GhI789", "Card 4242 4242 4242 4242 expires 12/29"]
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 20, y: 200 - CGFloat(index) * 60),
                                        withAttributes: [.font: NSFont.systemFont(ofSize: 30, weight: .regular), .foregroundColor: NSColor.black])
            }
        }
        let findings = await Redactor.find(in: canvas.bestCGImage!, size: canvas.size)
        let kinds = Set(findings.map(\.kind))
        check("redaction finds the email", kinds.contains("email"), "\(findings.map(\.kind))")
        check("redaction finds the API key", kinds.contains("key") || kinds.contains("secret"), "\(findings.map(\.kind))")
        check("redaction finds the card number", kinds.contains("card"), "\(findings.map(\.kind))")
        check("redaction boxes sit on the text", findings.allSatisfy { $0.rect.minY > 50 && $0.rect.maxY < 260 }, "\(findings.map(\.rect))")
    }

    /// Two overlapping "screens" of a long page with a header and footer that stay put.
    private static func scrolling() {
        let width = 200, height = 600, header = 40, footer = 30, moved = 137
        var generator = SystemRandomNumberGenerator()
        let page = (0..<(height * 3 * width)).map { _ in UInt8.random(in: 0...255, using: &generator) }
        func screen(offset: Int) -> CGImage {
            var pixels = [UInt8](repeating: 0, count: width * height)
            for row in 0..<height {
                for column in 0..<width {
                    let value: UInt8
                    if row < header { value = 200 } else if row >= height - footer { value = 60 } else { value = page[(row + offset) * width + column] }
                    pixels[row * width + column] = value
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)!
        }
        let first = RowSignatures(screen(offset: 0)), second = RowSignatures(screen(offset: moved))
        let staticBottom = first.staticRows(comparedTo: second, fromBottom: true)
        let staticTop = first.staticRows(comparedTo: second, fromBottom: false)
        check("scrolling finds the fixed footer", staticBottom == footer, "\(staticBottom)")
        check("scrolling finds the fixed header", staticTop == header, "\(staticTop)")
        let shift = first.shift(to: second, header: staticTop, footer: staticBottom)
        check("scrolling measures how far the page moved", shift == moved, "\(String(describing: shift))")
        check("scrolling notices the end of the page", first.staticRows(comparedTo: RowSignatures(screen(offset: 0)), fromBottom: true) == height)

        // A chat-like page: mostly plain background with a few lines of text, where a hover highlight is the only change.
        func chat(offset: Int, hover: Bool) -> CGImage {
            var pixels = [UInt8](repeating: 30, count: width * height)
            for row in 0..<height {
                let line = row + offset
                if line % 90 < 14 {
                    var seed = UInt32(truncatingIfNeeded: line &* 2_654_435_761)
                    for column in 0..<width {
                        seed = seed &* 1_103_515_245 &+ 12_345
                        if (seed >> 16) % 3 == 0 { pixels[row * width + column] = 220 }
                    }
                }
                if hover, (200..<230).contains(row) { for column in 150..<190 { pixels[row * width + column] = 120 } }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false,
                           intent: .defaultIntent)!
        }
        let resting = RowSignatures(chat(offset: 0, hover: false))
        check("a hover highlight alone isn't taken for a scroll",
              resting.shift(to: RowSignatures(chat(offset: 0, hover: true)), header: 0, footer: 0) == nil)
        check("a mostly blank page still measures its move",
              resting.shift(to: RowSignatures(chat(offset: 201, hover: true)), header: 0, footer: 0) == 201,
              "\(String(describing: resting.shift(to: RowSignatures(chat(offset: 201, hover: true)), header: 0, footer: 0)))")
    }

    private static func pasteboard() {
        let board = NSPasteboard(name: NSPasteboard.Name("fluence-capture-selftest"))
        ScreenshotService.copy(sample(), to: board)
        let png = board.data(forType: .png)
        let decoded = png.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        check("clipboard PNG is made when asked for", decoded?.width == 640, "\(decoded?.width ?? 0)")
        check("clipboard offers TIFF too", board.data(forType: .tiff) != nil)
        board.releaseGlobally()
    }

    private static func hitTesting() {
        let arrow = Annotation(tool: .arrow, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], color: .red, lineWidth: 4)
        check("arrow is picked near its line", arrow.contains(CGPoint(x: 52, y: 48), slop: 4))
        check("arrow isn't picked far from its line", !arrow.contains(CGPoint(x: 80, y: 20), slop: 4))
        let frame = Annotation(tool: .rectangle, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 60)], color: .red, lineWidth: 4)
        check("rectangle is picked on its edge", frame.contains(CGPoint(x: 1, y: 30), slop: 4))
        check("rectangle isn't picked in its empty middle", !frame.contains(CGPoint(x: 50, y: 30), slop: 4))
        let fill = Annotation(tool: .redact, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 60)], color: .black, lineWidth: 4)
        check("filled boxes are picked anywhere inside", fill.contains(CGPoint(x: 50, y: 30), slop: 4))
    }

    private static func thumbnails() {
        let big = sample(width: 3000, height: 1000)
        let small = Thumbnailer.make(big.bestCGImage!, maxPixel: 560)
        check("thumbnail is small", small.map { max($0.width, $0.height) == 560 } ?? false, "\(small?.width ?? 0)")
        let shot = ShotItem(image: big)
        check("card shows the thumbnail, not the full picture", (shot.thumbnail?.bestCGImage?.width ?? 3000) <= 560)
        check("card picture follows the shape", QuickAccessController.pictureHeight(for: shot) == 92
              && QuickAccessController.pictureHeight(for: ShotItem(image: sample(width: 400, height: 1200))) == 232)
    }

    // MARK: Rendered views, for a look

    private static func renderEditor(_ folder: URL) {
        let shot = ShotItem(image: sample(width: 1280, height: 720))
        let document = AnnotationDocument(image: shot.image)
        document.add(Annotation(tool: .arrow, points: [CGPoint(x: 400, y: 300), CGPoint(x: 260, y: 200)], color: .systemRed, lineWidth: 5))
        var settings = BeautifySettings()
        settings.style = .ocean
        document.setBeautify(settings)
        let view = AnnotationEditorView(document: document, shot: shot) {}
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI lay out once before drawing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { check("editor renders", false); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        write(image, to: folder.appendingPathComponent("editor.png"))
        check("editor renders", rep.pixelsWide > 0)
    }

    /// Records a small corner of the screen for two seconds, then makes a GIF and an MP4 from it.
    private static func recording(_ folder: URL) async {
        guard let screen = NSScreen.main else { return }
        let rect = CGRect(x: screen.frame.minX + 40, y: screen.frame.maxY - 260, width: 240, height: 160)
        let url: URL? = await withCheckedContinuation { continuation in
            ScreenRecorder.shared.onFinishedForTest = { continuation.resume(returning: $0) }
            ScreenRecorder.shared.start(.area(rect, screen, nil))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.5))
                ScreenRecorder.shared.stop()
            }
        }
        guard let url else { check("recording writes a movie", false); return }
        check("recording writes a movie", true)
        let model = RecordingModel(url: url, item: AVPlayerItem(url: url))
        try? await Task.sleep(for: .milliseconds(300))
        check("recording is about as long as it ran", model.range.duration.seconds > 1.5 && model.range.duration.seconds < 4, "\(model.range.duration.seconds)")
        await model.saveGIF(into: folder)
        check("recording saves a GIF", model.lastSaved?.pathExtension == "gif" && FileManager.default.fileExists(atPath: model.lastSaved?.path ?? ""), model.status ?? "")
        await model.saveVideo(into: folder)
        check("recording saves an MP4", model.lastSaved?.pathExtension == "mp4" && FileManager.default.fileExists(atPath: model.lastSaved?.path ?? ""), model.status ?? "")
        try? FileManager.default.removeItem(at: url)
    }

    private static func write(_ image: NSImage, to url: URL) {
        if let data = ScreenshotSettings.encode(image, as: .png) { try? data.write(to: url) }
    }
}
