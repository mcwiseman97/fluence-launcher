import AppKit
import OSLog
import ScreenCaptureKit
import SwiftUI

/// Works out whether the wallpaper behind a dock is light or dark, so the dock's labels, glyphs and dots can switch
/// to whichever reads better.
///
/// It never captures the screen. It reads the wallpaper file, takes the strip the dock sits over, and averages its
/// luminance on a background thread, so no Screen Recording permission is needed and the dock's own glass is not
/// sampled. There is no timer: a result is reused until the wallpaper, the dock's place or the appearance changes,
/// and those changes are the only things that ask for a new one. Wallpapers that can't be read as a single still
/// picture (dynamic and aerial ones) give no answer, and the dock keeps its normal look.
@MainActor
final class DockContrast {
    static let shared = DockContrast()

    /// These are linear luminance, where white text and black text contrast equally with a background at about 0.18 (a
    /// mid-grey picture is only 0.21). Below the first reads as dark wallpaper, above the second as light, and between
    /// them the last answer holds, so a wallpaper sitting near the crossover can't make the dock flicker.
    private static let darkBelow = 0.14
    private static let lightAbove = 0.24

    private var cache: [String: Double] = [:]
    private var inFlight = Set<String>()
    /// The last answer per display, which the band between the two thresholds holds on to.
    private var held: [String: ColorScheme] = [:]
    private var started = false
    /// Bumped by every event that can change what is behind the dock, so earlier readings stop applying.
    private var epoch = 0
    nonisolated static let log = Logger(subsystem: "com.fluence.launcher", category: "DockContrast")
    private var debounce: Task<Void, Never>?
    private var watch: DispatchSourceFileSystemObject?

    /// Calls `apply` with the scheme the dock's content should use on this display, now if the answer is known and
    /// again when it has been worked out. `nil` means leave the dock's normal look.
    func resolve(displayID: String, screen: NSScreen, dockFrame: NSRect, apply: @escaping @MainActor (ColorScheme?) -> Void) {
        start()
        let screenFrame = screen.frame
        // Top-left origin, to match image coordinates; bucketed so a small nudge reuses the answer.
        let rect = NSRect(x: dockFrame.minX - screenFrame.minX, y: screenFrame.maxY - dockFrame.maxY,
                          width: dockFrame.width, height: dockFrame.height)
        func bucket(_ value: CGFloat) -> Int { Int((value / 16).rounded()) }
        let place = "\(Int(screenFrame.width))x\(Int(screenFrame.height))|\(bucket(rect.minX)),\(bucket(rect.minY)),\(bucket(rect.width)),\(bucket(rect.height))"

        // The wallpaper as it is drawn right now is the truth: it follows the Space, live and third-party wallpapers,
        // and anything the wallpaper file would get wrong. It needs the Screen Recording permission Fluence already
        // asks for, and never prompts for it here.
        let capturing = CGPreflightScreenCaptureAccess()
        DockContrast.log.notice("resolve \(displayID, privacy: .public) screenCapturePermission=\(capturing) strip=\(NSStringFromRect(rect), privacy: .public)")
        let key: String
        if capturing {
            key = "capture|\(displayID)|\(epoch)|\(place)"
        } else {
            guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { apply(nil); return }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
            key = "file|\(displayID)|\(url.path)|\(modified)|\(epoch)|\(place)"
        }

        if let luminance = cache[key] {
            apply(decide(luminance, display: displayID))
            return
        }
        // Not known yet: the dock keeps its look until it is.
        apply(held[displayID])
        guard inFlight.insert(key).inserted else { return }
        let size = screenFrame.size
        let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let wallpaper = capturing ? nil : NSWorkspace.shared.desktopImageURL(for: screen)
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let scaling = (options[.imageScaling] as? UInt).flatMap(NSImageScaling.init(rawValue:)) ?? .scaleProportionallyUpOrDown
        let clips = (options[.allowClipping] as? Bool) ?? true
        Task.detached(priority: .utility) {
            var luminance: Double?
            if capturing, let number {
                luminance = await DockContrast.captureLuminance(display: number, strip: rect)
            } else if let wallpaper {
                luminance = DockContrast.measure(url: wallpaper, screenSize: size, strip: rect, scaling: scaling, clips: clips)
            }
            await MainActor.run {
                let me = DockContrast.shared
                me.inFlight.remove(key)
                guard let luminance else {
                    DockContrast.log.notice("no reading for \(displayID, privacy: .public) (capture: \(capturing))")
                    apply(nil)
                    return
                }
                me.cache[key] = luminance
                if me.cache.count > 64 { me.cache = [key: luminance] }
                let scheme = me.decide(luminance, display: displayID)
                DockContrast.log.notice("\(displayID, privacy: .public): luminance \(luminance, format: .fixed(precision: 3)) -> \(scheme == .dark ? "light content" : "dark content", privacy: .public) (capture: \(capturing))")
                apply(scheme)
            }
        }
    }

    /// Forgets what was measured so the next layout measures again, after the wallpaper or appearance changed.
    func invalidate(_ reason: String, settle: UInt64 = 350_000_000) {
        debounce?.cancel()
        debounce = Task { [weak self] in
            // A change of Space slides the wallpaper in, so the reading waits for it to land.
            try? await Task.sleep(nanoseconds: settle)
            guard !Task.isCancelled, let self else { return }
            DockContrast.log.notice("re-sampling: \(reason, privacy: .public)")
            epoch += 1
            cache.removeAll()
            FluenceDockController.shared.layout()
        }
    }

    private func decide(_ luminance: Double, display: String) -> ColorScheme {
        // The glass lifts the wallpaper a little, so what the content sits on is a touch lighter than the picture.
        let seen = luminance * 0.95 + 0.03
        let scheme: ColorScheme
        if seen < Self.darkBelow { scheme = .dark } else if seen > Self.lightAbove { scheme = .light } else {
            scheme = held[display] ?? (seen < 0.18 ? .dark : .light)
        }
        held[display] = scheme
        return scheme
    }

    // MARK: Events

    private func start() {
        guard !started else { return }
        started = true
        // The appearance changing is the one moment a dynamic wallpaper or the glass can read differently.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate("appearance changed") }
        }
        // Moving to another Space is the usual way the wallpaper behind the dock changes.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate("Space changed", settle: 700_000_000) }
        }
        // Choosing a new wallpaper rewrites the wallpaper store, which is the one signal that it happened. Moving to
        // another Space, or a display change, already lays the docks out again, and the layout notices a new picture.
        let store = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store")
        let descriptor = open(store.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .attrib], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.invalidate("wallpaper store changed") } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watch = source
    }

    // MARK: Sampling

    /// Mean relative luminance, 0 (black) to 1 (white), of the part of the wallpaper under `strip`, or nil if the
    /// picture can't be read as a single still.
    nonisolated static func measure(url: URL, screenSize: CGSize, strip: NSRect, scaling: NSImageScaling, clips: Bool) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0, screenSize.width > 0, screenSize.height > 0 else { return nil }

        // Decode a reduced copy: the strip only needs a handful of pixels.
        let reduced = 768.0
        let factor = min(1, reduced / max(width, height))
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height) * factor,
        ] as CFDictionary) else { return nil }

        // Where the picture lands on the screen, in points from the top-left.
        let pw = Double(picture.width), ph = Double(picture.height)
        var scaleX = screenSize.width / pw, scaleY = screenSize.height / ph
        switch scaling {
        case .scaleAxesIndependently: break
        default:
            let s = clips ? max(scaleX, scaleY) : min(scaleX, scaleY)
            scaleX = s; scaleY = s
        }
        let offsetX = (screenSize.width - pw * scaleX) / 2, offsetY = (screenSize.height - ph * scaleY) / 2
        let crop = CGRect(x: (strip.minX - offsetX) / scaleX, y: (strip.minY - offsetY) / scaleY,
                          width: strip.width / scaleX, height: strip.height / scaleY)
            .intersection(CGRect(x: 0, y: 0, width: pw, height: ph))
        guard !crop.isNull, crop.width >= 1, crop.height >= 1, let piece = picture.cropping(to: crop.integral) else { return nil }

        return average(piece)
    }

    /// Mean relative luminance of a picture, read down to a few dozen samples.
    nonisolated static func average(_ piece: CGImage) -> Double? {
        let columns = 32, rows = 8
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(piece, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            return true
        }
        guard drawn else { return nil }

        func linear(_ byte: UInt8) -> Double {
            let c = Double(byte) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var total = 0.0
        for i in 0..<(columns * rows) {
            let o = i * 4
            let alpha = Double(pixels[o + 3]) / 255
            // Premultiplied: undo it, treating transparent pixels as black.
            let divisor = max(alpha, 0.0001)
            let r = linear(UInt8(min(255, Double(pixels[o]) / divisor)))
            let g = linear(UInt8(min(255, Double(pixels[o + 1]) / divisor)))
            let b = linear(UInt8(min(255, Double(pixels[o + 2]) / divisor)))
            total += (0.2126 * r + 0.7152 * g + 0.0722 * b) * alpha
        }
        return total / Double(columns * rows)
    }

    /// Mean luminance of what the wallpaper itself shows under `strip` (points from the display's top-left),
    /// leaving every window, the dock's own glass included, out of the picture.
    nonisolated static func captureLuminance(display number: CGDirectDisplayID, strip: NSRect) async -> Double? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == number }) else { return nil }
        // Wallpaper lives at the desktop window level; icons and everything above it are left out.
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        let wallpaper = content.windows.filter { $0.windowLayer <= desktop }
        guard !wallpaper.isEmpty else { log.notice("no wallpaper windows found"); return nil }
        let config = SCStreamConfiguration()
        config.sourceRect = strip.intersection(CGRect(x: 0, y: 0, width: display.width, height: display.height))
        guard config.sourceRect.width >= 1, config.sourceRect.height >= 1 else { return nil }
        config.width = 64
        config.height = 16
        config.showsCursor = false
        config.captureResolution = .nominal
        let filter = SCContentFilter(display: display, including: wallpaper)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return average(image)
    }
}

private struct DockContentSchemeKey: EnvironmentKey { static let defaultValue: ColorScheme? = nil }

extension EnvironmentValues {
    /// The scheme the dock has picked to suit its wallpaper, when contrast adaptation is on. Widgets that choose their
    /// own colours for the tile on the dock use this in place of their own scheme, so they follow the rest of the dock.
    var dockContentScheme: ColorScheme? {
        get { self[DockContentSchemeKey.self] }
        set { self[DockContentSchemeKey.self] = newValue }
    }
}

/// Applies a widget's own scheme to a tile unless the dock has picked one for the wallpaper.
struct DockSchemeOverride<Content: View>: View {
    @Environment(\.dockContentScheme) private var dock
    let fallback: ColorScheme
    @ViewBuilder var content: Content
    var body: some View { content.environment(\.colorScheme, dock ?? fallback) }
}
