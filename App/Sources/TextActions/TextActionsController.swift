import AppKit
import ApplicationServices
import FluenceTools
import SwiftUI

/// Shows the action bar when text is selected and the palette on request, and applies what is chosen.
@MainActor
final class TextActionsController {
    static let shared = TextActionsController()

    private var barPanel: TextActionsPanel?
    private var palettePanel: TextActionsPanel?
    private var barModel: TextActionsModel?
    private var monitors: [Any] = []
    private var downPoint = NSPoint.zero
    private var readTask: Task<Void, Never>?
    private var hideTimer: Timer?
    private var hoveringBar = false

    // MARK: Lifecycle

    /// Starts or stops watching for selections to match the setting and Accessibility access.
    func sync() {
        let wanted = TextActionsSettings.barEnabled && AXIsProcessTrusted()
        if wanted, monitors.isEmpty { install() } else if !wanted, !monitors.isEmpty { uninstall() }
    }

    private func install() {
        let down = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.downPoint = NSEvent.mouseLocation
                self?.hideBar()
            }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            let clicks = event.clickCount
            FeatureMeter.shared.time(.textActions) { MainActor.assumeIsolated { self?.mouseUp(clicks: clicks) } }
        }
        let dismissers = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideBar() }
        }
        monitors = [down, up, dismissers].compactMap { $0 }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.hideBar() } }
    }

    private func uninstall() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        hideBar()
    }

    /// Test runs only: shows the bar or palette for given text without needing a real selection.
    func debugShow(mode: String, text: String) {
        let mouse = NSEvent.mouseLocation
        let fake = SelectedText(text: text, bounds: NSRect(x: mouse.x, y: mouse.y, width: 120, height: 18), canReplace: false,
                                appName: "Test", bundleID: nil, pid: 0)
        if mode == "bar" { showBar(for: fake, near: mouse) } else { present(TextActionsModel(text: text, source: mode == "palette-edit" ? nil : fake)) }
    }

    // MARK: Selection → bar

    private func mouseUp(clicks: Int) {
        let up = NSEvent.mouseLocation
        let dragged = hypot(up.x - downPoint.x, up.y - downPoint.y) > 8
        guard dragged || clicks >= 2 else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !TextActionsSettings.excluded.contains(app.bundleIdentifier ?? "") else { return }
        readTask?.cancel()
        readTask = Task { @MainActor [weak self] in
            // Let the app finish updating its selection.
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled, let self else { return }
            guard let selection = await SelectionReader.read(), !Task.isCancelled else { return }
            let trimmed = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 20_000 else { return }
            self.showBar(for: selection, near: NSEvent.mouseLocation)
        }
    }

    private func showBar(for selection: SelectedText, near mouse: NSPoint) {
        guard palettePanel == nil else { return }
        let model = TextActionsModel(text: selection.text, source: selection)
        model.close = { [weak self] in self?.hideBar() }
        barModel = model
        let view = TextActionBarView(
            model: model,
            hover: { [weak self] inside in self?.hoveringBar = inside },
            choose: { [weak self] row, replace in self?.perform(row, in: model, replace: replace) },
            more: { [weak self] in self?.openPalette(from: model) }
        )
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []
        let size = host.fittingSize
        let panel = barPanel ?? TextActionsPanel(canBecomeKey: false)
        barPanel = panel
        panel.contentView = host
        panel.setContentSize(size)
        panel.setFrameOrigin(Self.origin(for: size, selection: selection.bounds, mouse: mouse))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        hoveringBar = false
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        hideTimer?.tolerance = 0.25
        idle = 0
    }

    private var idle: Double = 0
    private func tick() {
        if hoveringBar { idle = 0; return }
        idle += 1
        if idle >= TextActionsSettings.barSeconds { hideBar() }
    }

    /// Above the selection when there is room, else below; kept on screen.
    private static func origin(for size: NSSize, selection: NSRect?, mouse: NSPoint) -> NSPoint {
        let anchor = selection ?? NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var x = anchor.minX
        var y = anchor.maxY + 8
        if y + size.height > visible.maxY - 4 { y = anchor.minY - size.height - 8 }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        y = min(max(y, visible.minY + 8), visible.maxY - size.height - 4)
        return NSPoint(x: x, y: y)
    }

    func hideBar() {
        readTask?.cancel()
        hideTimer?.invalidate()
        hideTimer = nil
        barModel = nil
        guard let panel = barPanel, panel.isVisible else { return }
        panel.orderOut(nil)
        panel.contentView = nil
    }

    // MARK: Palette

    /// Opens the palette for what is selected now (or the clipboard when nothing is).
    func openPaletteForSelection() {
        hideBar()
        Task { @MainActor in
            if let selection = await SelectionReader.read(copyFallback: true) {
                present(TextActionsModel(text: selection.text, source: selection))
            } else {
                // Nothing selected: start from what is on the clipboard, so conversions still work.
                let clip = NSPasteboard.general.string(forType: .string) ?? ""
                present(TextActionsModel(text: clip, source: nil))
            }
        }
    }

    private func openPalette(from model: TextActionsModel) {
        hideBar()
        present(TextActionsModel(text: model.text, source: model.source))
    }

    private func present(_ model: TextActionsModel) {
        palettePanel?.orderOut(nil)
        model.close = { [weak self] in self?.closePalette() }
        let view = TextActionsPaletteView(
            model: model,
            editable: model.source == nil,
            choose: { [weak self] row, replace in self?.perform(row, in: model, replace: replace) },
            dismiss: { [weak self] in self?.closePalette() }
        )
        let panel = TextActionsPanel(canBecomeKey: true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 520)
        panel.contentView = host
        panel.setContentSize(NSSize(width: 460, height: 520))
        let anchor = model.source?.bounds
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: (anchor?.minX ?? mouse.x) - 10, y: (anchor?.minY ?? mouse.y) - 520 - 10)
        if origin.y < visible.minY + 8 { origin.y = min((anchor?.maxY ?? mouse.y) + 10, visible.maxY - 520 - 8) }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - 460 - 8)
        panel.setFrameOrigin(origin)
        palettePanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func closePalette() {
        palettePanel?.orderOut(nil)
        palettePanel?.contentView = nil
        palettePanel = nil
    }

    // MARK: Doing things

    /// Fixes the spelling of the selection and puts it back, with no window in between.
    func fixSelectionDirectly() {
        hideBar()
        Task { @MainActor in
            guard let selection = await SelectionReader.read(copyFallback: true) else { NSSound.beep(); return }
            let fixed = SpellFixer.fix(selection.text)
            guard !fixed.fixes.isEmpty, fixed.text != selection.text else {
                Toast.show("No typos found", near: selection.bounds)
                return
            }
            commit(fixed.text, source: selection, replace: true, message: fixed.fixes.count == 1 ? "Fixed 1 typo" : "Fixed \(fixed.fixes.count) typos")
        }
    }

    func perform(_ row: TextActionRow, in model: TextActionsModel, replace: Bool) {
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch row.id {
        case "util-search":
            if let url = WebSearchSettings.engine.url(for: text) { WebOpener.open(url) }
            closeAll()
        case "util-define":
            if let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), let url = URL(string: "dict://" + encoded) {
                NSWorkspace.shared.open(url)
            }
            closeAll()
        case "util-open":
            if let url = TextActionsModel.link(in: text) { WebOpener.open(url) }
            closeAll()
        case "util-ai":
            closeAll()
            AppDelegate.shared?.askAI(about: model.text)
        default:
            guard let result = row.result else { return }
            commit(result, source: model.source, replace: replace, message: replace && (model.source?.canReplace ?? false) ? "Replaced" : "Copied")
        }
    }

    func closeAll() {
        hideBar()
        closePalette()
    }

    /// Puts `text` on the clipboard and, when asked and possible, pastes it over the selection.
    private func commit(_ text: String, source: SelectedText?, replace: Bool, message: String) {
        closeAll()
        let pasteboard = NSPasteboard.general
        let saved = Clipboard.snapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ours = pasteboard.changeCount
        let willPaste = replace && (source?.canReplace ?? false) && AXIsProcessTrusted()
        if CommandLine.arguments.contains("--text-actions-log") {
            let line = "commit replace=\(replace) canReplace=\(source?.canReplace ?? false) trusted=\(AXIsProcessTrusted()) pid=\(source?.pid ?? -1) willPaste=\(willPaste)\n"
            try? line.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ta.log"), atomically: true, encoding: .utf8)
        }
        if willPaste {
            // The panel has to be gone, and the app that owns the selection in front, so the paste lands there.
            if let pid = source?.pid, pid > 0 { NSRunningApplication(processIdentifier: pid)?.activate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                Keys.post(keyCode: 9, flags: .maskCommand)
            }
            if !TextActionsSettings.keepResult {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    if NSPasteboard.general.changeCount == ours { Clipboard.restore(saved, to: NSPasteboard.general) }
                }
            }
        }
        Toast.show(willPaste ? message : "Copied", near: source?.bounds)
    }
}

/// A borderless, non-activating panel: keeps the app you are working in in front.
final class TextActionsPanel: NSPanel {
    private let allowsKey: Bool

    init(canBecomeKey: Bool) {
        allowsKey = canBecomeKey
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated { TextActionsController.shared.closeAll() }
    }
}

/// A short confirmation near the text: "Replaced", "Copied".
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var work: DispatchWorkItem?

    static func show(_ text: String, near rect: NSRect?) {
        work?.cancel()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        let size = NSSize(width: label.intrinsicContentSize.width + 26, height: 28)
        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.panel = panel
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let box = NSView(frame: NSRect(origin: .zero, size: size))
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        box.layer?.cornerRadius = size.height / 2
        label.frame = NSRect(x: 13, y: (size.height - label.intrinsicContentSize.height) / 2, width: label.intrinsicContentSize.width, height: label.intrinsicContentSize.height)
        box.addSubview(label)
        panel.contentView = box
        panel.setContentSize(size)
        let mouse = NSEvent.mouseLocation
        let anchor = rect ?? NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + 8)
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        panel.setFrameOrigin(origin)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let item = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: item)
    }
}
