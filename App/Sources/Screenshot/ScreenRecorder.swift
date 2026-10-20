import AVFoundation
import AVKit
import AppKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Records an area, a window or a whole screen to a movie with ScreenCaptureKit, then opens a small editor to trim
/// it and save it as a video or a GIF. While recording, the area is outlined, a control sits beside it, and
/// "Recording" stays in the menu bar; the shortcut again, the menu bar item or Stop ends it.
@MainActor
final class ScreenRecorder: NSObject {
    static let shared = ScreenRecorder()

    private(set) var isActive = false
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var fileURL: URL?
    private var started: Date?
    private var statusItem: NSStatusItem?
    private var outline: NSPanel?
    private var controls: NSPanel?
    private var timer: Timer?
    private var discarding = false
    private let controlState = RecordingControlState()
    /// Self-tests take the finished file here instead of opening the editor.
    var onFinishedForTest: ((URL?) -> Void)?

    func start(_ selection: CaptureSelection) {
        guard !isActive else { return }
        isActive = true
        Task { @MainActor in
            if ScreenshotSettings.recordMicrophone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            do {
                try await begin(selection)
            } catch {
                cleanUp()
                CaptureToast.show("Recording couldn't start: \(error.localizedDescription)", symbol: "exclamationmark.triangle")
            }
        }
    }

    private func begin(_ selection: CaptureSelection) async throws {
        let filter: SCContentFilter
        let configuration = SCStreamConfiguration()
        switch selection {
        case .area(let rect, let screen, _):
            let outer = rect.integral.intersection(screen.frame)
            // The outline and the controls go up first, so the recording can leave them out.
            showChrome(around: outer)
            guard let displayFilter = await ScreenGrabber.freshDisplayFilter(for: screen) else { throw CocoaError(.featureUnsupported) }
            filter = displayFilter
            let scale = CGFloat(filter.pointPixelScale) > 0 ? CGFloat(filter.pointPixelScale) : screen.backingScaleFactor
            configuration.sourceRect = CGRect(x: outer.minX - screen.frame.minX, y: screen.frame.maxY - outer.maxY, width: outer.width, height: outer.height)
            // Video encoders want even sizes.
            configuration.width = max(2, Int((outer.width * scale).rounded()) & ~1)
            configuration.height = max(2, Int((outer.height * scale).rounded()) & ~1)
        case .window(let window):
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.windows.first(where: { $0.windowID == window.id }) else { throw CocoaError(.featureUnsupported) }
            showChrome(around: window.frame)
            filter = SCContentFilter(desktopIndependentWindow: target)
            let scale = CGFloat(filter.pointPixelScale) > 0 ? CGFloat(filter.pointPixelScale) : 2
            configuration.width = max(2, Int((filter.contentRect.width * scale).rounded()) & ~1)
            configuration.height = max(2, Int((filter.contentRect.height * scale).rounded()) & ~1)
            configuration.ignoreShadowsSingleWindow = true
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = true
        configuration.showMouseClicks = ScreenshotSettings.recordShowClicks
        configuration.capturesAudio = ScreenshotSettings.recordSystemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = ScreenshotSettings.recordMicrophone && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        configuration.queueDepth = 6

        let url = ScreenshotService.scratchFolder.appendingPathComponent("Recording-\(UUID().uuidString).mov")
        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = url
        recording.outputFileType = .mov
        recording.videoCodecType = .hevc
        let output = SCRecordingOutput(configuration: recording, delegate: self)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        self.stream = stream
        self.output = output
        fileURL = url
        started = Date()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in FeatureMeter.shared.time(.recorder) { MainActor.assumeIsolated { self?.tick() } } }
    }

    /// Ends the recording and opens the editor.
    func stop() { finish(discard: false) }

    /// Ends the recording and throws it away.
    func discard() { finish(discard: true) }

    private func finish(discard: Bool) {
        guard isActive else { return }
        discarding = discard
        timer?.invalidate()
        timer = nil
        hideChrome()
        guard let stream else { cleanUp(); return }
        Task { @MainActor in
            try? await stream.stopCapture()
            // The file is complete once the recording output says it has finished (see the delegate below);
            // a stream that never got a frame never says so, so this checks after a moment as well.
            try? await Task.sleep(for: .seconds(1.5))
            if self.isActive { self.handOver() }
        }
    }

    private func handOver() {
        let url = fileURL
        let discard = discarding
        cleanUp()
        guard let url else { return }
        if let test = onFinishedForTest {
            onFinishedForTest = nil
            test(FileManager.default.fileExists(atPath: url.path) ? url : nil)
            return
        }
        if discard || !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
            if !discard { CaptureToast.show("Nothing was recorded", symbol: "record.circle") }
            return
        }
        RecordingEditor.open(url)
    }

    private func cleanUp() {
        stream = nil
        output = nil
        fileURL = nil
        started = nil
        isActive = false
        discarding = false
        hideChrome()
    }

    private func tick() {
        let seconds = Int(Date().timeIntervalSince(started ?? Date()))
        let text = String(format: "%d:%02d", seconds / 60, seconds % 60)
        statusItem?.button?.title = " \(text)"
        controlState.elapsed = text
    }

    // MARK: Chrome

    private func showChrome(around area: CGRect) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
        item.button?.contentTintColor = .systemRed
        item.button?.imagePosition = .imageLeading
        item.button?.title = " 0:00"
        item.button?.toolTip = "Fluence Launcher is recording the screen. Click to stop."
        item.button?.setAccessibilityLabel("Stop recording")
        item.button?.setAccessibilityIdentifier("screen-recording-indicator")
        item.button?.target = self
        item.button?.action = #selector(statusClicked)
        statusItem = item

        let screen = ScreenGrabber.screen(containing: CGPoint(x: area.midX, y: area.midY)) ?? NSScreen.main
        if let screen, area.insetBy(dx: 2, dy: 2) != screen.frame.insetBy(dx: 2, dy: 2) {
            let outline = NSPanel(contentRect: area.insetBy(dx: -3, dy: -3), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            outline.identifier = ScreenGrabber.chromeIdentifier
            outline.level = .screenSaver
            outline.isOpaque = false
            outline.backgroundColor = .clear
            outline.ignoresMouseEvents = true
            outline.hasShadow = false
            outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = NSView()
            view.wantsLayer = true
            view.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
            view.layer?.borderWidth = 2
            view.layer?.cornerRadius = 3
            outline.contentView = view
            outline.orderFrontRegardless()
            self.outline = outline
        }

        let size = NSSize(width: 196, height: 40)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.identifier = ScreenGrabber.chromeIdentifier
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: RecordingControls(state: controlState, stop: { [weak self] in self?.stop() }, discard: { [weak self] in self?.discard() }))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        if let screen {
            // Under the area when there is room, else inside its bottom edge; never off screen.
            let visible = screen.dockClearFrame
            var origin = NSPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 10)
            if origin.y < visible.minY + 8 { origin.y = max(visible.minY + 8, area.minY + 10) }
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()
        controls = panel
    }

    private func hideChrome() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        outline?.orderOut(nil)
        outline = nil
        controls?.orderOut(nil)
        controls = nil
    }

    @objc private func statusClicked() { stop() }
}

extension ScreenRecorder: SCRecordingOutputDelegate {
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in if self.isActive { self.handOver() } }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in
            NSLog("Recording failed: %@", error.localizedDescription)
            if self.isActive {
                self.discarding = true
                self.handOver()
                CaptureToast.show("Recording stopped: \(error.localizedDescription)", symbol: "exclamationmark.triangle")
            }
        }
    }
}

@MainActor
@Observable
private final class RecordingControlState {
    var elapsed = "0:00"
}

private struct RecordingControls: View {
    let state: RecordingControlState
    let stop: () -> Void
    let discard: () -> Void

    var body: some View {
        ZStack {
            FrostedSurface(cornerRadius: 20)
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(state.elapsed).monospacedDigit().font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Spacer(minLength: 0)
                Button(action: stop) {
                    Label("Stop", systemImage: "stop.fill").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .accessibilityIdentifier("recording-stop")
                Button(action: discard) { Image(systemName: "trash") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.75))
                    .help("Discard the recording")
                    .accessibilityLabel("Discard recording")
            }
            .padding(.horizontal, 14)
        }
        .frame(width: 196, height: 40)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Trimming and saving

/// The recording, ready to trim (the player's own trimmer), then saved as a video or a GIF, or copied.
@MainActor
enum RecordingEditor {
    private static var windows: [URL: NSWindow] = [:]

    static func open(_ url: URL) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let playerView = AVPlayerView()
        playerView.player = player
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false

        let model = RecordingModel(url: url, item: item)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Screen Recording"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: RecordingEditorView(model: model, player: playerView, close: { window.close() }))
        window.contentView = host
        window.minSize = NSSize(width: 520, height: 360)
        window.center()
        windows[url] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                player.pause()
                windows[url] = nil
                // The raw recording lives in the private scratch folder and goes with its window; what was saved stays.
                try? FileManager.default.removeItem(at: url)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        player.play()
    }
}

@MainActor
@Observable
final class RecordingModel {
    let url: URL
    let item: AVPlayerItem
    var status: String?
    var busy = false
    var lastSaved: URL?

    private var duration: CMTime = .zero

    init(url: URL, item: AVPlayerItem) {
        self.url = url
        self.item = item
        Task { @MainActor [weak self] in
            if let duration = try? await item.asset.load(.duration) { self?.duration = duration }
        }
    }

    /// The part kept by the trimmer, or the whole recording.
    var range: CMTimeRange {
        let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero
        let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime : duration
        return CMTimeRange(start: start, end: end)
    }

    private func destination(_ ext: String, in chosen: URL? = nil) -> URL {
        let folder = chosen ?? ScreenshotSettings.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var context = ScreenshotSettings.NameContext()
        context.app = NSWorkspace.shared.frontmostApplication?.localizedName
        let base = ScreenshotSettings.baseName(context: context, template: ScreenshotSettings.nameTemplate)
            .replacingOccurrences(of: "Screenshot", with: "Recording")
        return ScreenshotSettings.uniqueURL(in: folder, name: "\(base).\(ext)")
    }

    func saveVideo(into folder: URL? = nil) async {
        busy = true
        status = "Saving video…"
        defer { busy = false }
        let target = destination("mp4", in: folder)
        guard let session = AVAssetExportSession(asset: item.asset, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            status = "Couldn't save the video"; return
        }
        session.timeRange = range
        do {
            try await session.export(to: target, as: .mp4)
            finish(target, "Video saved")
        } catch {
            status = "Couldn't save the video: \(error.localizedDescription)"
        }
    }

    /// A looping GIF at up to 15 frames a second and 960 pixels wide, which keeps files a sensible size.
    func saveGIF(into folder: URL? = nil) async {
        busy = true
        status = "Making GIF…"
        defer { busy = false }
        let target = destination("gif", in: folder)
        let asset = item.asset
        let range = range
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 960, height: 960)
            generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
            let fps = 15.0
            let seconds = max(0.1, range.duration.seconds)
            let count = min(Int(seconds * fps), 900)
            guard count > 0, let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.gif.identifier as CFString, count, nil) else { return false }
            CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps, kCGImagePropertyGIFUnclampedDelayTime: 1 / fps]] as CFDictionary
            for index in 0..<count {
                let time = CMTimeAdd(range.start, CMTime(seconds: Double(index) / fps, preferredTimescale: 600))
                guard let image = try? await generator.image(at: time).image else { continue }
                CGImageDestinationAddImage(destination, image, frame)
            }
            return CGImageDestinationFinalize(destination)
        }.value
        if ok { finish(target, "GIF saved") } else { status = "Couldn't make the GIF" }
    }

    private func finish(_ url: URL, _ message: String) {
        lastSaved = url
        status = "\(message) to \(url.deletingLastPathComponent().lastPathComponent)"
        // Only pictures go in the screenshot history.
        if ScreenshotSettings.Format(fileExtension: url.pathExtension) != nil { ScreenshotService.shared.remember(url) }
    }

    func copyFile() {
        guard let saved = lastSaved else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([saved as NSURL])
        status = "Copied the file"
    }
}

private struct PlayerHost: NSViewRepresentable {
    let view: AVPlayerView
    func makeNSView(context: Context) -> AVPlayerView { view }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

private struct RecordingEditorView: View {
    let model: RecordingModel
    let player: AVPlayerView
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PlayerHost(view: player)
            HStack(spacing: 10) {
                Button {
                    if player.canBeginTrimming {
                        player.beginTrimming { _ in }
                    }
                } label: { Label("Trim", systemImage: "timeline.selection") }
                .accessibilityIdentifier("recording-trim")
                if let status = model.status {
                    Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if model.lastSaved != nil {
                    Button("Copy File") { model.copyFile() }
                    Button("Show in Finder") { if let url = model.lastSaved { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                }
                Button("Save as GIF") { Task { await model.saveGIF() } }
                    .disabled(model.busy)
                    .accessibilityIdentifier("recording-save-gif")
                Button("Save Video") { Task { await model.saveVideo() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
                    .accessibilityIdentifier("recording-save-video")
            }
            .padding(12)
            .background(Color(nsColor: NSColor(white: 0.145, alpha: 1)))
        }
    }
}
