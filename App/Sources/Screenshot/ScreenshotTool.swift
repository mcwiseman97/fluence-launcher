import AppKit
import SwiftUI

extension LauncherTool {
    @MainActor static let screenshot = LauncherTool(
        id: "screenshot", title: "Screenshot", summary: "Capture an area, a window or the whole screen, then mark it up",
        symbol: "camera.viewfinder", tint: .gray,
        keywords: ["screenshot", "screen shot", "capture", "snip", "snap", "screen capture", "annotate"],
        screen: { dismiss in AnyView(ScreenshotScreen(dismiss: dismiss)) },
        options: { AnyView(ScreenshotOptions()) }
    )

    @MainActor static let screenshotArea = LauncherTool(
        id: "screenshot-area", title: "Capture Area", summary: "Drag out part of the screen",
        symbol: "viewfinder", tint: .gray, keywords: ["screenshot area", "capture area", "snip", "region"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.captureArea() }
    )

    @MainActor static let screenshotFullscreen = LauncherTool(
        id: "screenshot-fullscreen", title: "Capture Full Screen", summary: "The whole screen under the pointer",
        symbol: "rectangle.dashed", tint: .gray, keywords: ["screenshot screen", "capture screen", "full screen", "fullscreen"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.captureFullscreen() }
    )

    @MainActor static let screenshotWindow = LauncherTool(
        id: "screenshot-window", title: "Capture Window", summary: "Click a window to capture it",
        symbol: "macwindow", tint: .gray, keywords: ["screenshot window", "capture window", "window shot"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.captureWindow() }
    )

    @MainActor static let screenshotAnnotate = LauncherTool(
        id: "screenshot-annotate", title: "Annotate Last Screenshot", summary: "Draw on the latest screenshot",
        symbol: "pencil.tip.crop.circle", tint: .gray, keywords: ["annotate", "markup", "edit screenshot", "draw on screenshot"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.annotateLast() }
    )

    @MainActor static let screenshotToPhone = LauncherTool(
        id: "screenshot-phone", title: "Send Screenshot to Phone", summary: "Drag out part of the screen and find it in Files on your iPhone",
        symbol: "iphone.and.arrow.forward", tint: .gray,
        keywords: ["screenshot to phone", "send screenshot", "phone", "iphone", "icloud screenshot"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { SendToPhoneService.shared.capture() }
    )
}

extension LauncherTool {
    @MainActor static let screenshotText = LauncherTool(
        id: "screenshot-text", title: "Capture Text", summary: "Drag over text anywhere on screen and copy it",
        symbol: "text.viewfinder", tint: .gray, keywords: ["capture text", "copy text from screen", "ocr area", "read text"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.captureText() }
    )

    @MainActor static let screenshotScroll = LauncherTool(
        id: "screenshot-scroll", title: "Scrolling Capture", summary: "Capture a page taller than the screen by scrolling it",
        symbol: "arrow.down.doc", tint: .gray, keywords: ["scrolling screenshot", "long screenshot", "full page", "scroll capture"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.startScrollingCapture() }
    )

    @MainActor static let screenshotRecord = LauncherTool(
        id: "screenshot-record", title: "Record Screen", summary: "Record an area, a window or the screen; trim and save as video or GIF",
        symbol: "record.circle", tint: .gray, keywords: ["record screen", "screen recording", "video", "gif", "capture video"],
        hasSettingsPage: false,
        screen: { _ in AnyView(EmptyView()) },
        directAction: { ScreenshotService.shared.startRecording() }
    )
}

/// The Screenshot tool's own screen in the launcher: the actions, then the latest captures.
struct ScreenshotScreen: View {
    let dismiss: () -> Void
    @Environment(LauncherNavigation.self) private var navigation

    var body: some View {
        ItemListScreen(prompt: "Screenshot", empty: "", refresh: .seconds(2)) { _ in
            func run(_ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
                {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { action() } }
                }
            }
            var rows: [ToolItem] = [
                ToolItem(id: "area", title: "Capture Area", subtitle: "Drag out part of the screen", icon: .symbol("viewfinder"),
                         perform: run { ScreenshotService.shared.captureArea() }),
                ToolItem(id: "window", title: "Capture Window", subtitle: "Click a window", icon: .symbol("macwindow"),
                         perform: run { ScreenshotService.shared.captureWindow() }),
                ToolItem(id: "full", title: "Capture Full Screen", subtitle: "The screen under the pointer", icon: .symbol("rectangle.dashed"),
                         perform: run { ScreenshotService.shared.captureFullscreen() }),
                ToolItem(id: "repeat", title: "Capture the Same Area Again", subtitle: "Reuses the last area you dragged", icon: .symbol("arrow.counterclockwise"),
                         perform: run { ScreenshotService.shared.repeatLastArea() }),
                ToolItem(id: "text", title: "Capture Text", subtitle: "Drag over text; it is read on this Mac and copied", icon: .symbol("text.viewfinder"),
                         perform: run { ScreenshotService.shared.captureText() }),
                ToolItem(id: "scroll", title: "Scrolling Capture", subtitle: "Pick the part that scrolls; Fluence scrolls and joins it", icon: .symbol("arrow.down.doc"),
                         perform: run { ScreenshotService.shared.startScrollingCapture() }),
                ToolItem(id: "record", title: ScreenRecorder.shared.isActive ? "Stop Recording" : "Record Screen",
                         subtitle: "Area, window or screen; trim, then save as video or GIF", icon: .symbol("record.circle"),
                         perform: run { ScreenshotService.shared.startRecording() }),
                ToolItem(id: "phone", title: "Send Screenshot to Phone", subtitle: "Drag out an area; it lands in iCloud Drive › \(ICloudDriveChannel.folderName)",
                         icon: .symbol("iphone.and.arrow.forward"), perform: run { SendToPhoneService.shared.capture() }),
                ToolItem(id: "annotate", title: "Annotate Last Screenshot", subtitle: "Arrows, boxes, text, blur and crop",
                         icon: .symbol("pencil.tip.crop.circle"), perform: run { ScreenshotService.shared.annotateLast() }),
            ]
            rows.append(ToolItem(id: "history", title: "Screenshot History", subtitle: "Browse and search every screenshot by its text",
                                 icon: .symbol("photo.on.rectangle.angled")) {
                navigation.path.append(.tool("screenshot-history"))
            })
            for url in ScreenshotService.shared.recent.prefix(6) {
                rows.append(ToolItem(id: "recent:" + url.path, title: url.lastPathComponent, subtitle: "Recent · ↩ shows it in Finder",
                                     icon: .symbol("photo")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    dismiss()
                })
            }
            return rows
        }
    }
}

/// Everything configurable about screenshots, shown on the tool's Settings page.
struct ScreenshotOptions: View {
    @AppStorage(ScreenshotSettings.saveKey) private var autoSave = true
    @AppStorage(ScreenshotSettings.copyKey) private var copy = true
    @AppStorage(ScreenshotSettings.quickAccessKey) private var quickAccess = true
    @AppStorage(ScreenshotSettings.secondsKey) private var seconds = 8.0
    @AppStorage(ScreenshotSettings.soundKey) private var sound = true
    @AppStorage(ScreenshotSettings.formatKey) private var format = ScreenshotSettings.Format.png.rawValue
    @AppStorage(ScreenshotService.delayKey) private var delay = 0
    @AppStorage(ScreenshotSettings.freezeKey) private var freeze = true
    @AppStorage(ScreenshotSettings.loupeKey) private var loupe = true
    @AppStorage(ScreenshotSettings.captureOnReleaseKey) private var captureOnRelease = false
    @AppStorage(ScreenshotSettings.hintKey) private var hint = true
    @AppStorage(ScreenshotSettings.windowShadowKey) private var windowShadow = false
    @AppStorage(ScreenshotSettings.appFoldersKey) private var appFolders = false
    @AppStorage(ScreenshotSettings.nameTemplateKey) private var nameTemplate = ""
    @AppStorage(ScreenshotSettings.recordAudioKey) private var recordAudio = false
    @AppStorage(ScreenshotSettings.recordMicKey) private var recordMic = false
    @AppStorage(ScreenshotSettings.recordClicksKey) private var recordClicks = true
    @State private var folder = ScreenshotSettings.folder
    @State private var allowed = ScreenGrabber.hasPermission

    var body: some View {
        Group {
            Section {
                if !allowed {
                    HStack {
                        Label("Needs Screen Recording access", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { ScreenGrabber.requestPermission() }
                        Button("Retry") { allowed = ScreenGrabber.hasPermission }
                    }
                }
                LabeledContent("Capture area") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-area")) }
                LabeledContent("Capture window") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-window")) }
                LabeledContent("Capture full screen") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-fullscreen")) }
                LabeledContent("Annotate last screenshot") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-annotate")) }
                LabeledContent("Send screenshot to phone") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-phone")) }
                LabeledContent("Capture text") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-text")) }
                LabeledContent("Scrolling capture") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-scroll")) }
                LabeledContent("Record screen (again to stop)") { ShortcutRecorder(id: ShortcutStore.toolKey("screenshot-record")) }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("⇧⌘3, ⇧⌘4 and the like work here, but macOS uses them first until you turn off its own screenshot shortcuts in System Settings › Keyboard › Keyboard Shortcuts › Screenshots.")
            }

            Section {
                LabeledContent("Goes to") {
                    HStack {
                        Text("iCloud Drive › \(ICloudDriveChannel.folderName)").foregroundStyle(.secondary)
                            .lineLimit(1).fixedSize()
                        Button("Show in Finder") {
                            try? FileManager.default.createDirectory(at: ICloudDriveChannel.folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(ICloudDriveChannel.folder)
                        }
                        .disabled(!FileManager.default.fileExists(atPath: ICloudDriveChannel.drive.path))
                        .accessibilityIdentifier("screenshot-phone-folder")
                    }
                }
            } header: {
                Text("Send to Phone")
            } footer: {
                Text("Drag out an area and the PNG is saved to iCloud Drive, where the Files app on your iPhone shows it. The word “Screenshot” stays in the menu bar while the capture is under way. Any preview card can send its picture the same way from its ⋯ menu.")
            }

            Section {
                Toggle("Hold the screen still while choosing", isOn: $freeze).accessibilityIdentifier("screenshot-freeze")
                Toggle("Show the magnifier", isOn: $loupe).accessibilityIdentifier("screenshot-loupe")
                Toggle("Capture as soon as you let go", isOn: $captureOnRelease).accessibilityIdentifier("screenshot-release")
                Toggle("Show the hints", isOn: $hint)
                Toggle("Keep the window's shadow in window captures", isOn: $windowShadow).accessibilityIdentifier("screenshot-shadow")
            } header: {
                Text("While choosing")
            } footer: {
                Text("Holding the screen still keeps menus and hover states in the picture and makes the capture instant. Without “capture as soon as you let go”, the area stays adjustable: drag its handles, nudge it with the arrow keys (⌥ resizes), then press Return or double-click. Hold ⌘ to snap to windows and controls, ⌘-click to pick a control, C copies the colour under the magnifier.")
            }

            Section("After a capture") {
                Toggle("Copy to the clipboard", isOn: $copy).accessibilityIdentifier("screenshot-copy")
                Toggle("Save to a folder", isOn: $autoSave).accessibilityIdentifier("screenshot-save")
                if autoSave {
                    LabeledContent("Folder") {
                        HStack {
                            Text(folder.abbreviatedPath).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                            Button("Choose…") { chooseFolder() }
                        }
                    }
                    Toggle("A subfolder for each app", isOn: $appFolders).accessibilityIdentifier("screenshot-app-folders")
                    Picker("Format", selection: $format) {
                        ForEach(ScreenshotSettings.Format.available) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("File name") {
                        VStack(alignment: .trailing, spacing: 4) {
                            TextField("", text: $nameTemplate, prompt: Text(ScreenshotSettings.defaultNameTemplate))
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 260)
                                .accessibilityIdentifier("screenshot-name-template")
                            Text(namePreview).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                Toggle("Show a preview card", isOn: $quickAccess).accessibilityIdentifier("screenshot-preview")
                if quickAccess {
                    HStack {
                        Text("Keep it for").frame(width: 130, alignment: .leading)
                        Slider(value: $seconds, in: 3...20, step: 1)
                        Text("\(Int(seconds)) s").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
                Toggle("Play the shutter sound", isOn: $sound)
                Picker("Delay", selection: $delay) {
                    Text("None").tag(0)
                    Text("3 seconds").tag(3)
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                }
            }

            Section {
                Toggle("Record the Mac's sound", isOn: $recordAudio).accessibilityIdentifier("screenshot-record-audio")
                Toggle("Record the microphone", isOn: $recordMic).accessibilityIdentifier("screenshot-record-mic")
                Toggle("Show clicks", isOn: $recordClicks)
            } header: {
                Text("Screen recording")
            } footer: {
                Text("Recordings open in a small editor to trim, then save as an MP4 or a GIF into the screenshots folder. Fluence's own sounds are left out.")
            }
        }
        .onAppear { allowed = ScreenGrabber.hasPermission; folder = ScreenshotSettings.folder }
    }

    /// What the next file would be called, from the template: {date}, {time}, {app} and {window} are filled in.
    private var namePreview: String {
        var context = ScreenshotSettings.NameContext()
        context.app = "Safari"
        context.window = "Apple"
        let template = nameTemplate.trimmingCharacters(in: .whitespaces).isEmpty ? ScreenshotSettings.defaultNameTemplate : nameTemplate
        return "e.g. " + ScreenshotSettings.newFileName(format: ScreenshotSettings.Format(rawValue: format) ?? .png, context: context, template: template)
            + "  ·  {date} {time} {app} {window}"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ScreenshotSettings.folder = url
        folder = url
    }
}

private extension URL {
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}
