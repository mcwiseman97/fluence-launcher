import AppKit
import ApplicationServices
import SwiftUI
import UniformTypeIdentifiers

/// Something in the front window that can be clicked.
struct HopTarget: @unchecked Sendable {
    let element: AXUIElement
    /// On screen, in AppKit coordinates (origin bottom-left of the primary display).
    let frame: CGRect
    let role: String
    let name: String
    var label = ""
}

/// Finds what can be clicked in the front window, through accessibility.
enum HopScanner {
    /// The kinds of control a label is put on.
    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea",
        "AXComboBox", "AXDisclosureTriangle", "AXSlider", "AXIncrementor", "AXColorWell", "AXTab", "AXMenuBarItem", "AXSearchField",
        "AXSwitch", "AXToggle", "AXSegment", "AXDockItem",
    ]
    /// Rows of lists and tables are clickable too, but not the controls nested inside a row twice over.
    private static let rowRoles: Set<String> = ["AXRow", "AXCell", "AXOutlineRow"]
    nonisolated(unsafe) private static let attributes = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
                                     kAXTitleAttribute, kAXDescriptionAttribute, kAXEnabledAttribute, kAXSubroleAttribute] as CFArray

    /// Walks the focused window of `pid`. Runs off the main thread; gives up after `budget` seconds with what it has.
    static func scan(pid: pid_t, budget: TimeInterval = 0.6) -> [HopTarget] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Apps built on Chromium keep their controls to themselves until asked. This asks; apps that don't know
        // the attribute ignore it.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success
                || AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return [] }
        let window = value as! AXUIElement
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard let bounds = frame(of: window) else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        var found: [HopTarget] = []
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, found.count < 600, visited < 9000, Date() < deadline {
            let (element, depth) = queue.removeFirst()
            visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &raw) == .success,
                  let values = raw as? [Any], values.count == 8 else { continue }
            let role = values[0] as? String ?? ""
            var rect: CGRect?
            if let p = values[1] as CFTypeRef?, let s = values[2] as CFTypeRef?,
               CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() {
                var point = CGPoint.zero, size = CGSize.zero
                AXValueGetValue(p as! AXValue, .cgPoint, &point)
                AXValueGetValue(s as! AXValue, .cgSize, &size)
                rect = CGRect(origin: point, size: size)
            }
            // Anything scrolled out of the window can't be clicked and neither can what is inside it.
            if depth > 0, let rect, !rect.intersects(bounds) { continue }
            if let rect, rect.width >= 6, rect.height >= 6, (values[6] as? Bool) != false,
               roles.contains(role) || (rowRoles.contains(role) && rect.height < 90) {
                let visible = rect.intersection(bounds)
                if visible.width >= 6, visible.height >= 6 {
                    let name = (values[4] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (values[5] as? String) ?? ""
                    found.append(HopTarget(element: element, role: role, name: name,
                                           flipped: visible, primaryHeight: primaryHeight))
                }
            }
            // Controls don't hold further controls worth labelling, except rows and groups.
            if depth < 90, !roles.contains(role) || role == "AXMenuBarItem", let children = values[3] as? [AXUIElement] {
                for child in children.prefix(400) { queue.append((child, depth + 1)) }
            }
        }
        return dedupe(found)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, s: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// A row and the single control filling it would get two labels on top of each other; the control wins.
    private static func dedupe(_ targets: [HopTarget]) -> [HopTarget] {
        var kept: [HopTarget] = []
        for target in targets.sorted(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            let corner = CGPoint(x: target.frame.minX, y: target.frame.maxY)
            if kept.contains(where: { abs($0.frame.minX - corner.x) < 14 && abs($0.frame.maxY - corner.y) < 10 }) { continue }
            kept.append(target)
        }
        // Reading order: top to bottom, then left to right.
        return kept.sorted { abs($0.frame.maxY - $1.frame.maxY) > 8 ? $0.frame.maxY > $1.frame.maxY : $0.frame.minX < $1.frame.minX }
    }
}

private extension HopTarget {
    /// From accessibility's coordinates (origin top-left of the primary display) to AppKit's.
    init(element: AXUIElement, role: String, name: String, flipped rect: CGRect, primaryHeight: CGFloat) {
        self.init(element: element, frame: CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height),
                  role: role, name: name)
    }
}

/// Short labels to type, home row first. All the same length, so no label is the start of another.
enum HopLabels {
    static let defaultLetters = "ASDFGHJKLQWERTYUIOPZXCVBNM"
    static let lettersKey = "hopLetters"

    static var letters: [Character] {
        let saved = (UserDefaults.standard.string(forKey: lettersKey) ?? "").uppercased().filter { $0.isLetter && $0.isASCII }
        var seen = Set<Character>()
        let unique = saved.filter { seen.insert($0).inserted }
        return Array(unique.count >= 4 ? unique : defaultLetters)
    }

    static func make(count: Int, letters: [Character] = HopLabels.letters) -> [String] {
        guard count > 0 else { return [] }
        if count <= letters.count { return letters.prefix(count).map(String.init) }
        var labels: [String] = []
        outer: for first in letters {
            for second in letters {
                labels.append(String([first, second]))
                if labels.count == count { break outer }
            }
        }
        return labels
    }
}

/// Hop: put a letter on everything clickable in the front window, and click by typing it.
@MainActor
final class HopService {
    static let shared = HopService()
    static let sizeKey = "hopLabelSize"

    private var panels: [HopPanel] = []
    private var model: HopModel?
    private var targetPID: pid_t = 0
    private var scanning = false
    private var shownAt = Date.distantPast
    /// Apps already asked to make their controls available, so only the first hop into each waits for them.
    private var opened: Set<pid_t> = []
    static let excludedKey = "hopExcludedApps"
    static var excluded: [String] { UserDefaults.standard.stringArray(forKey: excludedKey) ?? [] }

    var isShowing: Bool { !panels.isEmpty }

    func toggle() {
        if isShowing { return close() }
        guard AXIsProcessTrusted() else {
            WindowManager.requestAccess()
            WindowManager.openAccessibilitySettings()
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !Self.excluded.contains(app.bundleIdentifier ?? "") else {
            NSSound.beep()
            return
        }
        start(pid: app.processIdentifier)
    }

    private func start(pid: pid_t) {
        guard !scanning else { return }
        scanning = true
        targetPID = pid
        let began = CFAbsoluteTimeGetCurrent()
        Task {
            let fresh = !opened.contains(pid)
            opened.insert(pid)
            let targets = await Task.detached(priority: .userInitiated) { () -> [HopTarget] in
                var best = HopScanner.scan(pid: pid)
                // An app asked for the first time to make its controls available builds them a moment later.
                // Look again, briefly, for as long as more keep turning up.
                guard fresh else { return best }
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(120))
                    let again = HopScanner.scan(pid: pid)
                    if again.count <= best.count { break }
                    best = again
                }
                return best
            }.value
            scanning = false
            if CommandLine.arguments.contains("--hop-timing") {
                NSLog("hop-timing: %d targets in %.0f ms", targets.count, (CFAbsoluteTimeGetCurrent() - began) * 1000)
            }
            guard !targets.isEmpty else {
                NSSound.beep()
                return
            }
            show(targets)
        }
    }

    private func show(_ found: [HopTarget]) {
        close()
        var targets = found
        let labels = HopLabels.make(count: targets.count)
        targets = Array(targets.prefix(labels.count))
        for index in targets.indices { targets[index].label = labels[index] }
        let model = HopModel(targets: targets)
        self.model = model
        shownAt = Date()
        for screen in NSScreen.screens where targets.contains(where: { screen.frame.intersects($0.frame) }) {
            let panel = HopPanel(screen: screen, model: model)
            panel.onKey = { [weak self] event in self?.key(event) }
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        // The panel under the first label takes the keys.
        (panels.first { $0.frame.contains(targets[0].frame.origin) } ?? panels.first)?.makeKey()
    }

    func close() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        model = nil
    }

    // MARK: Keys

    private func key(_ event: NSEvent) {
        guard let model else { return }
        var flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
        // Right after starting Hop with both ⌘ keys, a ⌘ still on its way up doesn't count as a ⌘-click.
        if Date().timeIntervalSince(shownAt) < 0.6 { flags.remove(.command) }
        switch event.keyCode {
        case 53: // Esc: out of search first, then out altogether.
            if model.searching, !model.search.isEmpty || !model.typed.isEmpty { model.search = ""; model.typed = ""; model.searching = false; relabel() } else { close() }
            return
        case 51: // Delete
            if model.searching, model.typed.isEmpty {
                if !model.search.isEmpty { model.search.removeLast(); relabel() }
            } else if !model.typed.isEmpty {
                model.typed.removeLast()
            }
            return
        case 36, 76: // Return: the only match left, or the first.
            if let first = model.visible.first, model.searching || model.visible.count == 1 { act(on: first, flags: flags) }
            return
        case 126, 125, 49: // Up, Down, Space scroll the window, then the labels are placed again.
            scroll(lines: event.keyCode == 126 ? 6 : (event.keyCode == 125 ? -6 : (flags.contains(.shift) ? 18 : -18)))
            return
        default: break
        }
        guard let characters = event.charactersIgnoringModifiers, let character = characters.first else { return }
        if character == "/" , !model.searching {
            model.searching = true
            model.typed = ""
            return
        }
        if model.searching, model.typedLabelMode == false {
            // Words narrow the labels down; Tab switches to typing a label among those left.
            if event.keyCode == 48 { model.typedLabelMode = true; return }
            guard character.isLetter || character.isNumber || character == " " else { return }
            model.search.append(character)
            relabel()
            // One match left after at least two letters is clicked; a single letter always waits for Return.
            if model.search.count >= 2, model.visible.count == 1, let only = model.visible.first { act(on: only, flags: flags) }
            return
        }
        guard character.isLetter else { return }
        let next = model.typed + String(character).uppercased()
        let matches = model.visible.filter { $0.label.hasPrefix(next) }
        guard !matches.isEmpty else { NSSound.beep(); return }
        model.typed = next
        if matches.count == 1, matches[0].label == next { act(on: matches[0], flags: flags) }
    }

    /// After a search changes, the matches get fresh, short labels.
    private func relabel() {
        guard let model else { return }
        let needle = model.search.lowercased()
        var matches = needle.isEmpty ? model.all : model.all.filter { $0.name.lowercased().contains(needle) }
        let labels = HopLabels.make(count: matches.count)
        for index in matches.indices where index < labels.count { matches[index].label = labels[index] }
        model.visible = Array(matches.prefix(labels.count))
        model.typed = ""
    }

    // MARK: Acting

    private func act(on target: HopTarget, flags: NSEvent.ModifierFlags) {
        close()
        let centre = CGPoint(x: target.frame.midX, y: target.frame.midY)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let point = CGPoint(x: centre.x, y: primaryHeight - centre.y)
        // The app whose window it is comes back to the front before anything is sent to it.
        NSRunningApplication(processIdentifier: targetPID)?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            if flags.isEmpty, Self.pressable.contains(target.role),
               AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success { return }
            if flags.isEmpty, ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(target.role),
               AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success { return }
            Self.click(at: point, right: flags.contains(.shift), double: flags.contains(.option), command: flags.contains(.command))
        }
    }

    /// Controls that respond to being pressed through accessibility, with no pointer involved.
    private static let pressable: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink",
                                                 "AXDisclosureTriangle", "AXMenuBarItem", "AXSwitch", "AXToggle", "AXTab"]

    /// A real click at a point, after which the pointer goes back to where it was.
    private static func click(at point: CGPoint, right: Bool, double: Bool, command: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        let home = CGEvent(source: nil)?.location
        let down: CGEventType = right ? .rightMouseDown : .leftMouseDown, up: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = right ? .right : .left
        func post(_ type: CGEventType, clicks: Int64) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
            event.setIntegerValueField(.mouseEventClickState, value: clicks)
            if command { event.flags = .maskCommand }
            event.post(tap: .cghidEventTap)
        }
        post(down, clicks: 1); post(up, clicks: 1)
        if double { post(down, clicks: 2); post(up, clicks: 2) }
        // A right-click opens a menu at the pointer, so the pointer stays there for it.
        if !right, let home {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { CGWarpMouseCursorPosition(home) }
        }
    }

    private func scroll(lines: Int32) {
        guard let model, let anchor = model.all.first else { return }
        let pid = targetPID
        // Scrolled at the middle of the window's labelled area.
        let frames = model.all.map(\.frame)
        let area = frames.dropFirst().reduce(anchor.frame) { $0.union($1) }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        if let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0) {
            event.location = CGPoint(x: area.midX, y: primaryHeight - area.midY)
            event.post(tap: .cghidEventTap)
        }
        close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.start(pid: pid) }
    }
}

/// Starts Hop when both ⌘ keys are pressed together, with nothing else. It only listens; no key is taken from
/// other apps, and a single ⌘ (or ⌘ with any other key) is never affected.
@MainActor
final class HopChord {
    static let shared = HopChord()
    static let enabledKey = "hopBothCommandKeys"

    private var monitors: [Any] = []
    /// True from the moment both keys are down until both are up, so one press starts Hop once.
    private var fired = false

    var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true) && ToolSettings.shared.isEnabled(.hop)
    }

    func apply() {
        if isEnabled, monitors.isEmpty {
            let handler: (NSEvent) -> Void = { [weak self] event in
                let raw = event.modifierFlags.rawValue
                FeatureMeter.shared.time(.hop) { MainActor.assumeIsolated { self?.flags(raw) } }
            }
            if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) { monitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in handler(event); return event }) { monitors.append(local) }
        } else if !isEnabled, !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            fired = false
        }
    }

    private func flags(_ raw: UInt) {
        // The left and right ⌘ keys report separately in the low bits of the flags.
        let left = raw & 0x08 != 0, right = raw & 0x10 != 0
        let others = NSEvent.ModifierFlags(rawValue: raw).intersection([.shift, .option, .control])
        if left, right, others.isEmpty {
            guard !fired else { return }
            fired = true
            HopService.shared.toggle()
        } else if !left, !right {
            fired = false
        }
    }
}

@MainActor
@Observable
final class HopModel {
    let all: [HopTarget]
    var visible: [HopTarget]
    /// The label letters typed so far.
    var typed = ""
    var searching = false
    var search = ""
    /// While searching: false = typing words, true = typing a label among the matches.
    var typedLabelMode = false

    init(targets: [HopTarget]) {
        all = targets
        visible = targets
    }
}

/// A see-through window over one screen that shows the labels and takes the keys.
final class HopPanel: NSPanel {
    var onKey: ((NSEvent) -> Void)?

    init(screen: NSScreen, model: HopModel) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        identifier = ScreenGrabber.chromeIdentifier
        let host = NSHostingView(rootView: HopOverlay(model: model, origin: screen.frame.origin, height: screen.frame.height))
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentView = host
        setFrame(screen.frame, display: false)
        setAccessibilityLabel("Hop labels")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) { onKey?(event) }
    /// ⌘ with a letter arrives as a shortcut rather than a key press; it is a label being typed all the same.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        onKey?(event)
        return true
    }
    override func cancelOperation(_ sender: Any?) { MainActor.assumeIsolated { HopService.shared.close() } }
    override func resignKey() {
        super.resignKey()
        // Clicking elsewhere, or another window taking the keys, ends it.
        MainActor.assumeIsolated { if HopService.shared.isShowing { HopService.shared.close() } }
    }
}

private struct HopOverlay: View {
    let model: HopModel
    let origin: CGPoint
    let height: CGFloat
    @AppStorage(HopService.sizeKey) private var size = 12.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(model.visible.enumerated()), id: \.offset) { _, target in
                let dimmed = !model.typed.isEmpty && !target.label.hasPrefix(model.typed)
                HopBadge(label: target.label, typed: dimmed ? "" : model.typed, size: size)
                    .opacity(dimmed ? 0.18 : 1)
                    // Top-left corner of the control, nudged inside it.
                    .offset(x: target.frame.minX - origin.x + 2, y: height - (target.frame.maxY - origin.y) + 2)
            }
            if model.searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text(model.search.isEmpty ? "Type part of a name" : model.search).foregroundStyle(model.search.isEmpty ? .secondary : .primary)
                    Text("\(model.visible.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 14).frame(height: 36)
                .background { FrostedSurface(cornerRadius: 18) }
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 120)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// One label: dark letters on yellow, readable over anything. Letters already typed are faded.
private struct HopBadge: View {
    let label: String
    let typed: String
    let size: Double

    var body: some View {
        HStack(spacing: 0) {
            Text(String(label.prefix(typed.count))).foregroundStyle(.black.opacity(0.35))
            Text(String(label.dropFirst(typed.count))).foregroundStyle(.black)
        }
        .font(.system(size: size, weight: .bold, design: .rounded))
        .padding(.horizontal, 4)
        .frame(height: size + 6)
        .background(Color(red: 1.0, green: 0.84, blue: 0.2), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.black.opacity(0.35), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
        .fixedSize()
    }
}

extension LauncherTool {
    @MainActor static let hop = LauncherTool(
        id: "hop", title: "Hop", summary: "Put a letter on everything clickable in the front window, and click by typing it",
        symbol: "character.cursor.ibeam", tint: .yellow,
        keywords: ["hop", "keyboard click", "click hints", "keyboard navigation", "hints", "keyhop", "vimium"],
        screen: { _ in AnyView(EmptyView()) },
        directAction: { HopService.shared.toggle() },
        options: { AnyView(HopOptions()) }
    )
}

struct HopOptions: View {
    @AppStorage(HopLabels.lettersKey) private var letters = HopLabels.defaultLetters
    @AppStorage(HopService.sizeKey) private var size = 12.0
    @State private var excluded = HopService.excluded
    @AppStorage(HopChord.enabledKey) private var bothCommands = true

    private func name(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundleID
    }

    private func save() { UserDefaults.standard.set(excluded, forKey: HopService.excludedKey) }

    var body: some View {
        Section {
            Toggle("Press both ⌘ keys together to start Hop", isOn: $bothCommands)
                .accessibilityIdentifier("hop-both-commands")
                .onChange(of: bothCommands) { HopChord.shared.apply() }
        } header: {
            Text("Quick Start")
        } footer: {
            Text("Press the left and right ⌘ keys at the same time, with nothing else. Press them again, or Esc, to dismiss. This works alongside any global shortcut set above.")
        }
        Section {
            LabeledContent("Letters") {
                TextField("Letters", text: $letters)
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 280)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityIdentifier("hop-letters")
            }
            Picker("Label size", selection: $size) {
                Text("Small").tag(11.0)
                Text("Medium").tag(12.0)
                Text("Large").tag(14.0)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("hop-size")
            HStack {
                Spacer()
                Button("Reset Letters") { letters = HopLabels.defaultLetters }
                    .disabled(letters == HopLabels.defaultLetters)
            }
        } header: {
            Text("Labels")
        } footer: {
            Text("Give Hop a global shortcut above. Press it and every button, link, tab, field and row in the front window gets a label; type the label to click it. Letters are used in the order given, so put the easiest keys first. ⇧ with the last letter right-clicks, ⌥ double-clicks and ⌘ ⌘-clicks. / searches by name, ↑ ↓ and Space scroll, Esc cancels. It needs the Accessibility permission, and sees only what an app makes available to it.")
        }
        Section {
            if excluded.isEmpty { Text("Hop works in every app.").foregroundStyle(.secondary) }
            ForEach(excluded, id: \.self) { bundleID in
                HStack {
                    Text(name(bundleID))
                    Spacer()
                    Button { excluded.removeAll { $0 == bundleID }; save() } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Allow Hop in \(name(bundleID))")
                }
            }
            Button("Add App…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                panel.allowsMultipleSelection = true
                panel.prompt = "Exclude"
                guard panel.runModal() == .OK else { return }
                for url in panel.urls {
                    if let id = Bundle(url: url)?.bundleIdentifier, !excluded.contains(id) { excluded.append(id) }
                }
                save()
            }
            .accessibilityIdentifier("hop-exclude-add")
        } header: {
            Text("Apps Where Hop Stays Off")
        } footer: {
            Text("In these apps the shortcut does nothing but beep, so the keys stay with the app.")
        }
    }
}
