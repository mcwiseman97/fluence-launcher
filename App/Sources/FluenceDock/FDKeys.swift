import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Keyboard side of the dock: the window switcher, the preview navigator, Glance and the dock shortcuts.
/// Runs from one event tap that exists only while shortcuts are on and Accessibility is granted.
@MainActor
final class FDKeys {
    static let shared = FDKeys()

    private enum Mode { case all, app }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    private var observer: NSObjectProtocol?
    private var mru: [pid_t] = []

    private var active = false
    private var mode: Mode = .all
    private var all: [FDWindow] = []
    private var shown: [FDWindow] = []
    private var index = 0
    private var query = ""
    private var showWork: DispatchWorkItem?
    private var panelShown = false

    private var glanceCount = 0
    private var glanceApps: [NSRunningApplication] = []
    private var glanceWindow = 0
    private var letterCursor: [String: Int] = [:]

    private var store: FDStore { FDStore.shared }

    // MARK: Lifecycle

    func start() {
        guard store.s.shortcutsEnabled || store.s.glanceEnabled || store.s.minimizeIntoDock || store.s.quitAfterLastWindow else { stop(); return }
        if observer == nil {
            mru = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
            if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { touch(front) }
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated { if let pid { self?.touch(pid) } }
            }
        }
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else {
            // Permission may arrive later; look again without spinning.
            if retry == nil {
                retry = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.start() } }
            }
            return
        }
        retry?.invalidate(); retry = nil
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<FDKeys>.fromOpaque(info).takeUnretainedValue()
            let consume = MainActor.assumeIsolated { keys.handle(type, event) }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                                        callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    func stop() {
        cancel()
        retry?.invalidate(); retry = nil
        if let o = observer { NSWorkspace.shared.notificationCenter.removeObserver(o); observer = nil }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        tap = nil; source = nil
    }

    private func touch(_ pid: pid_t) {
        mru.removeAll { $0 == pid }
        mru.insert(pid, at: 0)
    }

    // MARK: Event handling

    private func held(_ event: CGEvent, _ m: FDModifier) -> Bool {
        guard event.flags.contains(m.flag) else { return false }
        let raw = event.flags.rawValue
        switch store.s.modifierSide {
        case .either: return true
        case .left: return raw & m.leftBit != 0
        case .right: return raw & m.rightBit != 0
        }
    }

    private func character(_ event: CGEvent) -> String {
        NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased() ?? ""
    }

    /// Returns true to swallow the event.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        let s = store.s
        if type == .leftMouseDown { return FDController.shared.features.minimize.interceptMouseDown(at: event.location) }
        if type == .leftMouseUp { return FDController.shared.features.minimize.interceptMouseUp() }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown {
            if FDController.shared.features.minimize.interceptKey(code: code, flags: event.flags) { return true }
            if s.quitAfterLastWindow, code == kVK_ANSI_W, event.flags.contains(.maskCommand), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                FDWindowService.quitIfWindowless(pid: pid)
            }
        }

        if type == .flagsChanged {
            if active, !held(event, s.initializerKey) {
                if s.windowActivation == .onRelease { commit() } else if !panelShown { commit() }
            }
            if glanceCount > 0, !event.flags.contains(.maskCommand) { endGlance() }
            return false
        }
        guard type == .keyDown else { return active && type == .keyUp }
        if event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty, !active,
           FDController.shared.features.previews.handleHoverKey(code) { return true }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Glance rides on the native Command-Tab without taking it over.
        if s.glanceEnabled, event.flags.contains(.maskCommand), !(s.shortcutsEnabled && s.switcherEnabled && s.initializerKey == .command) {
            if code == kVK_Tab { advanceGlance(back: event.flags.contains(.maskShift)); return false }
            if glanceCount > 0, character(event) == s.glanceCycleKey { glanceWindow += 1; showGlance(); return true }
        }
        guard s.shortcutsEnabled else { return false }

        if active {
            // Safety: if the initializer key is no longer down, never keep swallowing keys.
            if s.windowActivation == .onRelease, !held(event, s.initializerKey) { cancel(); return false }
            return handleActive(code: code, event: event, isRepeat: isRepeat)
        }
        guard held(event, s.initializerKey) else { return false }
        let ch = character(event)
        if code == kVK_Tab, s.switcherEnabled { begin(.all, back: event.flags.contains(.maskShift)); return true }
        if ch == s.currentAppKey || code == kVK_ANSI_Grave && s.currentAppKey == "`" { begin(.app, back: event.flags.contains(.maskShift)); return true }
        if ch == s.navigatorKey { begin(.app, back: false); return true }
        if isRepeat { return false }
        if ch == s.cycleProfileKey { store.cycleProfile(); return true }
        if ch == s.controlCenterKey { FDController.shared.toggleControlCenter(); return true }
        if ch == s.toggleHiddenKey { FDController.shared.toggleHiddenManually(); return true }
        if ch == s.hideActiveKey { NSWorkspace.shared.frontmostApplication?.hide(); return true }
        if s.directProfileShortcuts, let n = Int(ch), n >= 1 {
            let enabled = store.profiles.filter(\.enabled)
            if enabled.indices.contains(n - 1) { store.activeProfileID = enabled[n - 1].id; return true }
        }
        if s.letterNavigation, ch.count == 1, ch.first!.isLetter { return FDController.shared.jump(toLetter: ch, cursor: &letterCursor) }
        return false
    }

    private func handleActive(code: Int, event: CGEvent, isRepeat: Bool) -> Bool {
        let s = store.s
        switch code {
        case kVK_Escape: cancel(); return true
        case kVK_Return: commit(); return true
        case kVK_Tab: move(event.flags.contains(.maskShift) ? -1 : 1); return true
        case kVK_RightArrow, kVK_DownArrow: move(1); return true
        case kVK_LeftArrow, kVK_UpArrow: move(-1); return true
        case kVK_Delete:
            if !query.isEmpty { query.removeLast(); filter() }
            return true
        default: break
        }
        let ch = character(event)
        if s.switcherBackKey == .grave, code == kVK_ANSI_Grave { move(-1); return true }
        if mode == .app, shown.indices.contains(index) {
            let w = shown[index]
            switch ch {
            case "q": FDWindowService.close(w); cancel(); return true
            case "m": FDWindowService.toggleMinimize(w); cancel(); return true
            case "f": FDWindowService.toggleFullscreen(w); cancel(); return true
            default: break
            }
        }
        if mode == .all, s.switcherSearch, ch.count == 1, !event.flags.contains(.maskCommand), !event.flags.contains(.maskControl) {
            query += ch
            filter()
        }
        return true
    }

    // MARK: Switcher

    private func begin(_ m: Mode, back: Bool) {
        mode = m
        active = true
        query = ""
        panelShown = false
        let s = store.s
        var opts = s
        opts.windowsCurrentSpaceOnly = s.switcherCurrentSpaceOnly
        opts.windowsIncludeHidden = s.switcherIncludeMinimized
        opts.windowsCurrentMonitorOnly = false
        let apps = orderedApps(onlyFront: m == .app)
        var list: [FDWindow] = []
        for app in apps { list += FDWindowService.windows(for: app, settings: opts) }
        if s.switcherPinnedFirst, m == .all, list.count > 1 {
            let pinned = Set(store.active.items.compactMap(\.bundleID))
            let head = list[0]
            let rest = list.dropFirst()
            func isPinned(_ w: FDWindow) -> Bool { NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier.map(pinned.contains) ?? false }
            list = [head] + rest.filter(isPinned) + rest.filter { !isPinned($0) }
        }
        all = list
        shown = list
        guard !list.isEmpty else { active = false; return }
        index = list.count > 1 ? (back ? list.count - 1 : 1) : 0
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.present() } }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + s.switcherDelay, execute: work)
    }

    private func orderedApps(onlyFront: Bool) -> [NSRunningApplication] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
        if onlyFront { return NSWorkspace.shared.frontmostApplication.map { [$0] } ?? [] }
        let byPID = Dictionary(uniqueKeysWithValues: running.map { ($0.processIdentifier, $0) })
        var out = mru.compactMap { byPID[$0] }
        out += running.filter { app in !mru.contains(app.processIdentifier) }
        return out
    }

    private func present() {
        guard active else { return }
        panelShown = true
        FDController.shared.features.previews.onClose = { [weak self] in self?.reset() }
        FDController.shared.features.previews.showList(shown, settings: store.s, mode: .switcher, selected: shown.indices.contains(index) ? shown[index].id : nil, query: query)
    }

    private func move(_ d: Int) {
        guard !shown.isEmpty else { return }
        index = (index + d + shown.count) % shown.count
        if panelShown { FDController.shared.features.previews.select(shown[index].id) }
    }

    private func filter() {
        let q = query.lowercased()
        shown = q.isEmpty ? all : all.filter { w in
            w.title.lowercased().contains(q) || (NSRunningApplication(processIdentifier: w.pid)?.localizedName?.lowercased().contains(q) ?? false)
        }
        index = 0
        if panelShown { FDController.shared.features.previews.showList(shown, settings: store.s, mode: .switcher, selected: shown.first?.id, query: query) }
    }

    private func commit() {
        let target = shown.indices.contains(index) ? shown[index] : nil
        reset()
        FDController.shared.features.previews.hide()
        if let target { FDWindowService.raise(target) }
    }

    private func cancel() {
        guard active else { return }
        reset()
        FDController.shared.features.previews.hide()
    }

    private func reset() {
        showWork?.cancel()
        active = false; panelShown = false; all = []; shown = []; query = ""
        FDController.shared.features.previews.onClose = nil
    }

    // MARK: Glance

    private func advanceGlance(back: Bool) {
        if glanceCount == 0 {
            glanceApps = orderedApps(onlyFront: false)
            glanceWindow = 0
        }
        glanceCount += back ? -1 : 1
        glanceWindow = 0
        showGlance()
    }

    private func showGlance() {
        guard !glanceApps.isEmpty else { return }
        let n = glanceApps.count
        let app = glanceApps[((glanceCount % n) + n) % n]
        var opts = store.s
        opts.ignoreSingleWindowApps = opts.glanceIgnoreSingle
        let wins = FDWindowService.windows(for: app, settings: opts)
        guard !wins.isEmpty else { FDController.shared.features.previews.hide(); return }
        FDController.shared.features.previews.showList(wins, settings: store.s, mode: .glance, selected: wins[glanceWindow % wins.count].id)
    }

    private func endGlance() {
        glanceCount = 0; glanceApps = []
        FDController.shared.features.previews.hide()
    }
}
