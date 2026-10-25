import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct WDImageItem: Identifiable, Hashable {
    let id = UUID()
    var url: URL
    var width: Int
    var height: Int
    var bytes: Int
    var thumbnail: NSImage?
    var name: String { url.lastPathComponent }
    static func == (a: WDImageItem, b: WDImageItem) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct WDImageOutput: Identifiable, Hashable {
    let id = UUID()
    var url: URL
    var format: String
    var width: Int
    var height: Int
    var bytes: Int
}

@MainActor
@Observable
final class WDImageModel {
    static let shared = WDImageModel()

    var items: [WDImageItem] = []
    var outputs: [UUID: [WDImageOutput]] = [:]
    var formats: Set<String> = ["webp", "jpeg"]
    var quality = 80.0
    var maxWidth = 0                 // 0 keeps the original size
    var widthsText = ""
    var outputFolder: URL?
    var running = false
    var message: String?
    var failed = false
    var iconSource: URL?
    var iconMessage: String?
    var iconOutputs: [URL] = []

    let cwebp: String? = WDShell.which("cwebp")

    init() {
        // Test copies can start with images already added.
        if let paths = ProcessInfo.processInfo.environment["FLUENCE_WEBDEV_IMAGES"] {
            add(paths.split(separator: ":").map { URL(filePath: String($0)) })
        }
    }

    var canWebP: Bool { cwebp != nil }

    func add(_ urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                add(children.filter { Self.isImage($0) })
                continue
            }
            guard Self.isImage(url), !items.contains(where: { $0.url == url }), let item = Self.load(url) else { continue }
            items.append(item)
        }
    }

    nonisolated static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    static func load(_ url: URL) -> WDImageItem? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&w, &h) }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96, kCGImageSourceCreateThumbnailWithTransform: true]
        let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        return WDImageItem(url: url, width: w, height: h, bytes: bytes, thumbnail: thumb)
    }

    func remove(_ item: WDImageItem) { items.removeAll { $0 == item }; outputs[item.id] = nil }
    func clear() { items = []; outputs = [:]; message = nil }

    func choose() {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            panel.allowedContentTypes = [.image]
            panel.prompt = "Add"
            if panel.runModal() == .OK { add(panel.urls) }
            AppDelegate.shared?.resumeLauncher()
        }
    }

    func chooseOutput() {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            panel.prompt = "Use Folder"
            if panel.runModal() == .OK { outputFolder = panel.url }
            AppDelegate.shared?.resumeLauncher()
        }
    }

    var targetWidths: [Int] {
        let list = widthsText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { (16...8000).contains($0) }
        return list.isEmpty ? [maxWidth] : Array(Set(list)).sorted()
    }

    func folder(for item: WDImageItem) -> URL { outputFolder ?? item.url.deletingLastPathComponent().appending(path: "optimized", directoryHint: .isDirectory) }

    // MARK: Optimizing

    func optimize() async {
        guard !items.isEmpty, !formats.isEmpty, !running else { return }
        running = true; failed = false; message = "Optimizing…"
        outputs = [:]
        let widths = targetWidths, q = quality / 100, formats = self.formats.sorted(), cwebp = self.cwebp
        var written = 0, problems: [String] = []
        for item in items {
            let dest = folder(for: item)
            let result = await Task.detached { () -> ([WDImageOutput], String?) in
                Self.process(item.url, widths: widths, formats: formats, quality: q, into: dest, cwebp: cwebp)
            }.value
            outputs[item.id] = result.0
            written += result.0.count
            if let error = result.1 { problems.append("\(item.name): \(error)") }
        }
        running = false
        failed = !problems.isEmpty && written == 0
        message = problems.isEmpty ? "Wrote \(wdPlural(written, "file")). Originals were not changed." : "Wrote \(wdPlural(written, "file")). " + problems.prefix(2).joined(separator: " ")
    }

    nonisolated static func process(_ url: URL, widths: [Int], formats: [String], quality: Double, into folder: URL, cwebp: String?) -> ([WDImageOutput], String?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return ([], "couldn't read the image") }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var ow = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, oh = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let o = props?[kCGImagePropertyOrientation] as? Int, o >= 5 { swap(&ow, &oh) }
        guard ow > 0 else { return ([], "unknown size") }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return ([], "couldn't create the output folder") }
        let base = url.deletingPathExtension().lastPathComponent
        var out: [WDImageOutput] = []
        var firstError: String?
        let multiple = widths.count > 1
        for requested in widths {
            let target = requested == 0 ? ow : min(requested, ow)       // never scale up
            let scale = Double(target) / Double(ow)
            let maxPixel = Int((Double(max(ow, oh)) * scale).rounded())
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceCreateThumbnailWithTransform: true]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { firstError = "couldn't resize"; continue }
            for format in formats {
                let ext = format == "jpeg" ? "jpg" : format
                var name = base + (multiple ? "-\(image.width)w" : "") + "." + ext
                var dest = folder.appending(path: name)
                var n = 2
                while FileManager.default.fileExists(atPath: dest.path) {      // never overwrite
                    name = base + (multiple ? "-\(image.width)w" : "") + "-\(n)." + ext
                    dest = folder.appending(path: name); n += 1
                }
                var ok = false
                switch format {
                case "webp":
                    ok = encodeWebP(image, to: dest, quality: quality, cwebp: cwebp)
                    if !ok { firstError = firstError ?? "WebP needs cwebp (brew install webp)" }
                default:
                    let type: String = format == "avif" ? "public.avif" : format == "png" ? "public.png" : "public.jpeg"
                    ok = encode(image, type: type, to: dest, quality: quality, flatten: format == "jpeg")
                    if !ok { firstError = firstError ?? "couldn't write \(format.uppercased())" }
                }
                if ok, let size = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    out.append(WDImageOutput(url: dest, format: format, width: image.width, height: image.height, bytes: size))
                }
            }
        }
        return (out, firstError)
    }

    nonisolated static func encode(_ image: CGImage, type: String, to url: URL, quality: Double, flatten: Bool) -> Bool {
        var source = image
        if flatten, image.alphaInfo != .none && image.alphaInfo != .noneSkipLast && image.alphaInfo != .noneSkipFirst, let flat = flattened(image) { source = flat }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, source, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    /// JPEG has no transparency: put the image on white.
    nonisolated static func flattened(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    nonisolated static func encodeWebP(_ image: CGImage, to url: URL, quality: Double, cwebp: String?) -> Bool {
        guard let cwebp else { return false }
        let temp = FileManager.default.temporaryDirectory.appending(path: "fluence-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard encode(image, type: "public.png", to: temp, quality: 1, flatten: false) else { return false }
        let process = Process()
        process.executableURL = URL(filePath: cwebp)
        process.arguments = ["-quiet", "-q", String(Int(quality * 100)), "-m", "5", temp.path, "-o", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: Markup

    func pictureMarkup(for item: WDImageItem) -> String? {
        guard let list = outputs[item.id], !list.isEmpty else { return nil }
        func srcset(_ format: String) -> String {
            list.filter { $0.format == format }.sorted { $0.width < $1.width }.map { "\($0.url.lastPathComponent) \($0.width)w" }.joined(separator: ", ")
        }
        let fallbackFormat = list.contains { $0.format == "jpeg" } ? "jpeg" : list.contains { $0.format == "png" } ? "png" : (list.first?.format ?? "jpeg")
        let fallback = list.filter { $0.format == fallbackFormat }.sorted { $0.width < $1.width }
        guard let largest = fallback.last ?? list.max(by: { $0.width < $1.width }) else { return nil }
        let multiple = Set(list.map(\.width)).count > 1
        let mime: [String: String] = ["avif": "image/avif", "webp": "image/webp"]
        var lines = ["<picture>"]
        for f in ["avif", "webp"] where list.contains(where: { $0.format == f }) {
            lines.append("  <source type=\"\(mime[f]!)\" srcset=\"\(srcset(f))\"" + (multiple ? " sizes=\"100vw\"" : "") + ">")
        }
        let imgSrcset = multiple ? " srcset=\"\(srcset(fallbackFormat))\" sizes=\"100vw\"" : ""
        lines.append("  <img src=\"\(largest.url.lastPathComponent)\"\(imgSrcset) alt=\"Describe the image\" width=\"\(largest.width)\" height=\"\(largest.height)\" loading=\"lazy\" decoding=\"async\">")
        lines.append("</picture>")
        return lines.joined(separator: "\n")
    }

    // MARK: Icons

    func generateIcons() async {
        guard let src = iconSource else { return }
        iconMessage = nil; iconOutputs = []
        let folder = (outputFolder ?? src.deletingLastPathComponent()).appending(path: "icons", directoryHint: .isDirectory)
        let result = await Task.detached { Self.makeIcons(from: src, into: folder) }.value
        iconOutputs = result.0
        iconMessage = result.1 ?? "Wrote \(wdPlural(result.0.count, "file")) to \(folder.lastPathComponent)/."
    }

    nonisolated static func makeIcons(from url: URL, into folder: URL) -> ([URL], String?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return ([], "Couldn't read the image.") }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return ([], "Couldn't create the icons folder.") }
        func square(_ size: Int) -> CGImage? {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size * 2, kCGImageSourceCreateThumbnailWithTransform: true]
            guard let big = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
            // Cover-crop to a square, then draw at the exact size.
            let side = min(big.width, big.height)
            guard let cropped = big.cropping(to: CGRect(x: (big.width - side) / 2, y: (big.height - side) / 2, width: side, height: side)),
                  let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: size, height: size))
            return ctx.makeImage()
        }
        var written: [URL] = []
        for (name, size) in [("favicon-32.png", 32), ("apple-touch-icon.png", 180), ("icon-192.png", 192), ("icon-512.png", 512)] {
            guard let image = square(size) else { continue }
            let dest = folder.appending(path: name)
            try? FileManager.default.removeItem(at: dest)
            if encode(image, type: "public.png", to: dest, quality: 1, flatten: false) { written.append(dest) }
        }
        let ico = folder.appending(path: "favicon.ico")
        try? FileManager.default.removeItem(at: ico)
        if let dest = CGImageDestinationCreateWithURL(ico as CFURL, "com.microsoft.ico" as CFString, 3, nil) {
            for size in [16, 32, 48] { if let image = square(size) { CGImageDestinationAddImage(dest, image, nil) } }
            if CGImageDestinationFinalize(dest) { written.insert(ico, at: 0) }
        }
        return (written, written.isEmpty ? "No icons could be written." : nil)
    }

    static let iconMarkup = """
    <link rel="icon" href="/favicon.ico" sizes="48x48">
    <link rel="icon" type="image/png" sizes="32x32" href="/favicon-32.png">
    <link rel="apple-touch-icon" href="/apple-touch-icon.png">
    <link rel="manifest" href="/site.webmanifest">

    <!-- site.webmanifest -->
    {
      "name": "My Site",
      "icons": [
        { "src": "/icon-192.png", "sizes": "192x192", "type": "image/png" },
        { "src": "/icon-512.png", "sizes": "512x512", "type": "image/png" }
      ]
    }
    """
}

// MARK: - Screen

enum WDImageTab: String { case optimize, icons }

struct WDImageScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation
    @State private var model = WDImageModel.shared
    @State private var tab: WDImageTab = .optimize
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        WDPage(title: "Image Prep", subtitle: "Resize, compress and convert images for the web") {
            VStack(spacing: 8) {
                WDSegmented(options: [(WDImageTab.optimize, "Optimize"), (.icons, "Icons")], selection: $tab, identifier: "img-tab")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if tab == .optimize { optimize } else { icons }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            let target = WDImageModel.shared
            let forIcons = tab == .icons
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in if forIcons { target.iconSource = url } else { target.add([url]) } }
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.accentColor.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay { Label("Drop images or a folder", systemImage: "photo.on.rectangle").font(.title3.weight(.semibold)) }
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Optimize

    private var optimize: some View {
        @Bindable var model = model
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                WDLabel("Output formats")
                HStack(spacing: 5) {
                    ForEach([("avif", "AVIF"), ("webp", "WebP"), ("jpeg", "JPEG"), ("png", "PNG")], id: \.0) { f, label in
                        Button(label) { if model.formats.contains(f) { model.formats.remove(f) } else { model.formats.insert(f) } }
                            .buttonStyle(WDChipStyle(prominent: model.formats.contains(f)))
                            .disabled(f == "webp" && !model.canWebP)
                            .help(f == "webp" && !model.canWebP ? "WebP needs the cwebp tool: brew install webp" : label)
                            .accessibilityIdentifier("img-format-" + f)
                    }
                }
                if !model.canWebP { Text("WebP needs cwebp (brew install webp).").font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary) }
                HStack {
                    WDLabel("Quality")
                    Slider(value: $model.quality, in: 30...100, step: 1).accessibilityIdentifier("img-quality")
                    Text("\(Int(model.quality))").font(.system(size: 11, design: .monospaced)).frame(width: 26)
                }
                HStack(spacing: 6) {
                    WDLabel("Max width")
                    Menu {
                        ForEach([(0, "Original"), (2400, "2400 px"), (1600, "1600 px"), (1200, "1200 px"), (800, "800 px"), (400, "400 px")], id: \.0) { w, label in Button(label) { model.maxWidth = w } }
                    } label: { Text(model.maxWidth == 0 ? "Original" : "\(model.maxWidth) px") }
                    .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("img-maxwidth")
                }
                VStack(alignment: .leading, spacing: 3) {
                    WDLabel("Responsive sizes (optional)")
                    WDField(prompt: "400, 800, 1200", text: $model.widthsText, mono: true, identifier: "img-widths")
                }
                HStack(spacing: 6) {
                    WDLabel("Save to")
                    Text(model.outputFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "an “optimized” folder next to each original").font(.system(size: 11)).foregroundStyle(WDStyle.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    WDButton(title: "Choose folder…", id: "img-output") { model.chooseOutput() }
                    if model.outputFolder != nil { WDButton(title: "Reset") { model.outputFolder = nil } }
                }
                Spacer(minLength: 0)
                WDButton(title: model.running ? "Working…" : "Optimize \(model.items.count) image\(model.items.count == 1 ? "" : "s")", symbol: "wand.and.stars", prominent: true, id: "img-run") { Task { await model.optimize() } }
                    .disabled(model.items.isEmpty || model.formats.isEmpty || model.running)
                if let message = model.message { Text(message).font(.system(size: 11)).foregroundStyle(model.failed ? WDStyle.danger : WDStyle.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("img-message") }
                Text("Originals are never changed or overwritten. Metadata (like location) is not copied.").font(.system(size: 10)).foregroundStyle(WDStyle.tertiary)
            }
            .frame(width: 250)
            VStack(spacing: 6) {
                HStack {
                    WDButton(title: "Add images…", symbol: "plus", id: "img-add") { model.choose() }
                    if !model.items.isEmpty { WDButton(title: "Clear", id: "img-clear") { model.clear() } }
                    Spacer()
                }
                if model.items.isEmpty {
                    WDEmpty(symbol: "photo.on.rectangle.angled", title: "Drop images here", message: "Or choose files or a folder. JPEG, PNG, HEIC, TIFF and more are read; AVIF, WebP, JPEG and PNG are written.")
                } else {
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(model.items) { item in itemRow(item) }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func itemRow(_ item: WDImageItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Group {
                    if let t = item.thumbnail { Image(nsImage: t).resizable().scaledToFill() } else { Color.gray.opacity(0.2) }
                }
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text("\(item.width) × \(item.height) · \(ByteCountFormatter.string(fromByteCount: Int64(item.bytes), countStyle: .file))").font(.system(size: 10.5)).foregroundStyle(WDStyle.secondary)
                }
                Spacer(minLength: 4)
                Button { model.remove(item) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(WDStyle.tertiary).accessibilityLabel("Remove \(item.name)")
            }
            if let outs = model.outputs[item.id], !outs.isEmpty {
                ForEach(outs) { o in
                    HStack(spacing: 6) {
                        Text(o.format.uppercased()).font(.system(size: 9.5, weight: .bold)).foregroundStyle(WDStyle.accent).frame(width: 36, alignment: .leading)
                        Text("\(o.width) × \(o.height)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                        Spacer(minLength: 4)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(o.bytes), countStyle: .file)).font(.system(size: 10.5))
                        let saved = item.bytes > 0 ? 100 - Int(Double(o.bytes) / Double(item.bytes) * 100) : 0
                        WDBadge(text: saved >= 0 ? "−\(saved)%" : "+\(-saved)%", tint: saved >= 0 ? WDStyle.good : WDStyle.warn)
                    }
                }
                HStack(spacing: 6) {
                    WDButton(title: "Show in Finder", symbol: "folder", id: "img-reveal") { NSWorkspace.shared.activateFileViewerSelecting(outs.map(\.url)) }
                    if let markup = model.pictureMarkup(for: item) { WDButton(title: "Copy <picture>", symbol: "doc.on.doc", id: "img-markup") { wdCopy(markup, navigation, message: "Markup copied") } }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityIdentifier("img-item")
    }

    // MARK: Icons

    private var icons: some View {
        @Bindable var model = model
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                WDLabel("Source image (square works best)")
                HStack(spacing: 8) {
                    Group {
                        if let url = model.iconSource, let image = NSImage(contentsOf: url) { Image(nsImage: image).resizable().scaledToFill() } else { Color.gray.opacity(0.2) }
                    }
                    .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.iconSource?.lastPathComponent ?? "None chosen").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        WDButton(title: "Choose…", id: "icon-choose") { chooseIcon() }
                    }
                }
                Text("Makes favicon.ico (16, 32, 48), favicon-32.png, apple-touch-icon.png (180), and icon-192.png / icon-512.png for a web app manifest. Non-square images are cropped from the center.").font(.system(size: 11)).foregroundStyle(WDStyle.secondary)
                WDButton(title: "Generate icons", symbol: "app.badge", prominent: true, id: "icon-run") { Task { await model.generateIcons() } }.disabled(model.iconSource == nil)
                if let message = model.iconMessage { Text(message).font(.system(size: 11)).foregroundStyle(WDStyle.secondary) }
                if !model.iconOutputs.isEmpty { WDButton(title: "Show in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting(model.iconOutputs) } }
            }
            .frame(width: 280)
            VStack(alignment: .leading, spacing: 6) {
                WDLabel("Add to your <head>")
                WDCodeBlock(text: WDImageModel.iconMarkup, language: .html)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func chooseIcon() {
        AppDelegate.shared?.suspendLauncher()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]; panel.prompt = "Choose"
            if panel.runModal() == .OK { model.iconSource = panel.url }
            AppDelegate.shared?.resumeLauncher()
        }
    }
}
