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
}

/// The Screenshot tool's own screen in the launcher: the actions, then the latest captures.
struct ScreenshotScreen: View {
    let dismiss: () -> Void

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
                ToolItem(id: "annotate", title: "Annotate Last Screenshot", subtitle: "Arrows, boxes, text, blur and crop",
                         icon: .symbol("pencil.tip.crop.circle"), perform: run { ScreenshotService.shared.annotateLast() }),
            ]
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
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("⇧⌘3, ⇧⌘4 and the like work here, but macOS uses them first until you turn off its own screenshot shortcuts in System Settings › Keyboard › Keyboard Shortcuts › Screenshots.")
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
                    Picker("Format", selection: $format) {
                        ForEach(ScreenshotSettings.Format.allCases) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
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
        }
        .onAppear { allowed = ScreenGrabber.hasPermission; folder = ScreenshotSettings.folder }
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
