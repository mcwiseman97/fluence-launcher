import AppKit
import ApplicationServices
import Observation
import os
import SwiftUI

/// Cut and paste for files in Finder. Finder copies and pastes but won't move with ⌘X / ⌘V; this adds it.
///
/// ⌘X in Finder remembers what is selected (it is read the way ⌘C would, so it needs no Finder automation
/// permission), and ⌘V in a folder moves those items there. Both are left alone in text fields (renaming,
/// search) and in every other app. Nothing is deleted: files are moved, and a move can be undone for a while.
@MainActor
@Observable
final class FinderCutPaste {
    static let shared = FinderCutPaste()

    static let enabledKey = "finderCutPasteEnabled"
    static let panelKey = "finderCutPasteShowPanel"
    private static let finderID = "com.apple.finder"
    /// Stamped on the ⌘C this feature sends, so its own tap doesn't react to it.
    private static let syntheticMarker: Int64 = 0x4655_4C55   // "FULU"

    enum Status: Equatable {
        case off
        case needsAccessibility
        case ready
    }

    struct Move: Equatable {
        let from: URL
        let to: URL
    }

    /// What is waiting to be moved.
    private(set) var cutItems: [URL] = []
    /// A short result shown in the panel: what was moved, or why nothing was.
    private(set) var notice: String?
    private(set) var undo: [Move] = []

    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var tapSource: CFRunLoopSource?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let panel = FinderCutPanelController()

    var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    var showsPanel: Bool { UserDefaults.standard.object(forKey: Self.panelKey) as? Bool ?? true }

    var status: Status {
        guard isEnabled else { return .off }
        return AXIsProcessTrusted() && tapRunning ? .ready : .needsAccessibility
    }

    // MARK: Lifecycle

    /// Brings the feature in line with the settings; safe to call whenever they change.
    func sync() {
        if isEnabled {
            if !tapRunning { startTap() }
            if observer == nil {
                observer = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { note in
                    let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                    let isFinder = id == Self.finderID
                    FinderCutPaste.shared.frontIsFinder.withLock { $0 = isFinder }
                    MainActor.assumeIsolated { FinderCutPaste.shared.refreshPanel() }
                }
                let finderNow = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderID
                frontIsFinder.withLock { $0 = finderNow }
            }
        } else {
            stopTap()
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observer = nil
            cutItems = []
            notice = nil
            undo = []
        }
        refreshPanel()
    }

    @ObservationIgnored fileprivate let frontIsFinder = OSAllocatedUnfairLock(initialState: false)
    @ObservationIgnored private var routed = false
    private var tapRunning: Bool { routed || tap != nil }

    private func startTap() {
        guard AXIsProcessTrusted() else { return }
        if InputRouter.isEnabled {
            let inFinder = frontIsFinder
            let client = InputRouter.Client(
                id: "finder-cut", priority: 10,
                // Only ⌘X and ⌘V with nothing else held, and only while Finder is in front.
                wants: { type, event in
                    guard type == .keyDown else { return false }
                    let key = event.getIntegerValueField(.keyboardEventKeycode)
                    return (key == 7 || key == 9)
                        && event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand
                        && inFinder.withLock { $0 }
                },
                handle: { type, event in
                    FeatureMeter.shared.time(.finderCut) { FinderCutPaste.shared.handle(type: type, event: event) }
                },
                tapWasDisabled: { FeatureMeter.shared.noteTapDisabled(.finderCut) })
            if InputRouter.shared.register(client) { routed = true }
            return
        }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<FinderCutPaste>.fromOpaque(info).takeUnretainedValue()
            let pass = FeatureMeter.shared.time(.finderCut) { MainActor.assumeIsolated { service.handle(type: type, event: event) } }
            return pass ? Unmanaged.passUnretained(event) : nil
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        tapSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func stopTap() {
        if routed { InputRouter.shared.unregister("finder-cut"); routed = false }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tapSource = nil
        tap = nil
    }

    // MARK: Keys

    /// Returns true to let the key through, false to swallow it.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            FeatureMeter.shared.noteTapDisabled(.finderCut)
            return true
        }
        guard type == .keyDown, isEnabled else { return true }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker { return true }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderID else { return true }

        let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        guard event.flags.intersection(modifiers) == .maskCommand else { return true }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        guard key == 7 || key == 9 else { return true }   // X, V
        guard !Self.isEditingText() else { return true }

        if key == 7 {
            Task { await cut() }
            return false
        }
        // ⌘V only belongs to us while something is waiting to be moved; otherwise it is Finder's paste (a copy).
        guard !cutItems.isEmpty else { return true }
        Task { await paste() }
        return false
    }

    /// True while a text field has the keyboard (renaming a file, the search field), where ⌘X / ⌘V must edit text.
    private static func isEditingText() -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element as! AXUIElement, kAXRoleAttribute as CFString, &role)
        let name = role as? String ?? ""
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(name)
    }

    // MARK: Cut

    private func cut() async {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        Self.sendCopy()
        // Finder takes a moment to answer ⌘C.
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(50))
            if pasteboard.changeCount != before { break }
        }
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self],
                                           options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard pasteboard.changeCount != before, !urls.isEmpty else {
            announce("Nothing is selected to cut.")
            return
        }
        cutItems = urls
        undo = []
        announce(nil)
        refreshPanel()
    }

    private static func sendCopy() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: down)   // C
            event?.flags = .maskCommand
            event?.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Paste

    private func paste() async {
        let path = await Task.detached(priority: .userInitiated) { Self.frontFinderFolderPath() }.value
        guard let path, !path.isEmpty else {
            announce("Open the folder you want to move them to first.")
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            announce("That window isn't a folder you can move files into.")
            return
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let items = cutItems
        var moves: [Move] = []
        var failures: [String] = []
        let fm = FileManager.default
        for source in items {
            let name = source.lastPathComponent
            guard fm.fileExists(atPath: source.path) else { failures.append("\(name) is no longer there"); continue }
            if source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { continue }
            // A folder can't move into itself or something inside it.
            if folder.standardizedFileURL.path.hasPrefix(source.standardizedFileURL.path + "/") || folder.standardizedFileURL == source.standardizedFileURL {
                failures.append("\(name) can't move into itself")
                continue
            }
            let destination = Self.uniqueDestination(for: name, in: folder)
            do {
                try fm.moveItem(at: source, to: destination)
                moves.append(Move(from: source, to: destination))
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        cutItems = []
        undo = moves
        let folderName = folder.lastPathComponent
        if failures.isEmpty {
            announce(moves.isEmpty ? "Already in \(folderName)." : "Moved \(moves.count) item\(moves.count == 1 ? "" : "s") to \(folderName).", keepFor: 3.5)
        } else {
            announce("Moved \(moves.count), \(failures.count) couldn't be: \(failures[0])", keepFor: 6)
        }
        refreshPanel()
    }

    /// "name", then "name copy", "name copy 2"… the way Finder avoids overwriting.
    nonisolated static func uniqueDestination(for name: String, in folder: URL) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var index = 1
        repeat {
            let suffix = index == 1 ? " copy" : " copy \(index)"
            candidate = folder.appendingPathComponent(ext.isEmpty ? base + suffix : base + suffix + "." + ext)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    /// The folder shown in Finder's front window (or the Desktop when no window is open), as a path.
    /// Finder's windows don't publish their folder through Accessibility, so it is asked of Finder itself. The
    /// first time, macOS asks whether Fluence Launcher may control Finder.
    nonisolated private static func frontFinderFolderPath() -> String? {
        // `--cutpaste-destination <folder>` stands in for the Finder window, so a test run can't be held up by the
        // one-time macOS permission prompt.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--cutpaste-destination"), arguments.indices.contains(index + 1) {
            return arguments[index + 1]
        }
        let script = """
        tell application "Finder"
            if (count of Finder windows) is 0 then return POSIX path of (desktop as alias)
            try
                return POSIX path of (target of front Finder window as alias)
            on error
                return ""
            end try
        end tell
        """
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    // MARK: Panel and undo

    func clearCut() {
        cutItems = []
        refreshPanel()
    }

    func undoLastMove() {
        let fm = FileManager.default
        var restored = 0
        for move in undo.reversed() where fm.fileExists(atPath: move.to.path) {
            let back = Self.uniqueDestination(for: move.from.lastPathComponent, in: move.from.deletingLastPathComponent())
            if (try? fm.moveItem(at: move.to, to: back)) != nil { restored += 1 }
        }
        undo = []
        announce("Put \(restored) item\(restored == 1 ? "" : "s") back.", keepFor: 2.5)
        refreshPanel()
    }

    private func announce(_ text: String?, keepFor seconds: Double = 3) {
        noticeTask?.cancel()
        notice = text
        guard text != nil else { return }
        refreshPanel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.notice = nil
            self?.undo = []
            self?.refreshPanel()
        }
    }

    func refreshPanel() {
        let finderActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderID
        let hasContent = !cutItems.isEmpty || notice != nil
        let visible = isEnabled && showsPanel && hasContent && (finderActive || notice != nil)
        if visible { panel.show() } else { panel.hide() }
    }
}

// MARK: - Floating panel

@MainActor
final class FinderCutPanelController {
    private var panel: NSPanel?

    func show() {
        if panel == nil {
            let panel = FinderCutPanel()
            let host = NSHostingView(rootView: FinderCutPanelView())
            host.sizingOptions = []
            panel.contentView = host
            self.panel = panel
        }
        guard let panel else { return }
        let size = CGSize(width: 420, height: 74)
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let origin = CGPoint(x: screen.frame.midX - size.width / 2, y: screen.dockClearFrame.minY + 28)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() { panel?.orderOut(nil) }
}

private final class FinderCutPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FinderCutPanelView: View {
    @State private var model = FinderCutPaste.shared

    var body: some View {
        HStack(spacing: 12) {
            if let notice = model.notice {
                Image(systemName: model.undo.isEmpty ? "info.circle" : "checkmark.circle.fill")
                    .foregroundStyle(model.undo.isEmpty ? Color.secondary : Color.green)
                Text(notice).lineLimit(2)
                Spacer(minLength: 8)
                if !model.undo.isEmpty {
                    Button("Undo") { model.undoLastMove() }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                        .accessibilityIdentifier("cutpaste-undo")
                }
            } else {
                ZStack {
                    ForEach(Array(model.cutItems.prefix(3).enumerated().reversed()), id: \.offset) { index, url in
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable().frame(width: 34, height: 34)
                            .offset(x: CGFloat(index) * 5, y: CGFloat(index) * -3)
                    }
                }
                .frame(width: 46, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("Open a folder and press ⌘V to move them there")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button { model.clearCut() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Forget the cut items")
                .accessibilityLabel("Forget the cut items")
                .accessibilityIdentifier("cutpaste-clear")
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { FrostedSurface(cornerRadius: 22) }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cutpaste-panel")
    }

    private var title: String {
        let items = model.cutItems
        guard let first = items.first else { return "" }
        return items.count == 1 ? "Cut \u{201C}\(first.lastPathComponent)\u{201D}" : "Cut \(items.count) items"
    }
}
