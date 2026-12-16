import AppKit
import ApplicationServices

/// Avoid Dock Overlap: a window that reaches into the dock is trimmed to end at the dock's edge, when it opens,
/// moves, is resized, or when the dock itself changes. Apps that refuse a size are left alone.
@MainActor
final class FDOverlap {
    static let shared = FDOverlap()

    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var activation: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private var refused: [CGWindowID: Int] = [:]
    private var applying = false

    private var store: FDStore { FDStore.shared }
    var isRunning: Bool { activation != nil }

    func start() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { if let pid { self?.watch(pid: pid) } }
        }
        if let front = NSWorkspace.shared.frontmostApplication { watch(pid: front.processIdentifier) }
    }

    func stop() {
        if let a = activation { NSWorkspace.shared.notificationCenter.removeObserver(a); activation = nil }
        unwatch()
        pending?.cancel(); pending = nil
    }

    /// Called when the dock's size, edge or visibility changes.
    /// Only a change to the single app row counts: the shelf opening, the window's headroom or magnification don't.
    private var lastRow: CGRect?
    func dockChanged() {
        let row = FDController.shared.dockRectTopLeft()
        if row == lastRow { return }
        lastRow = row
        schedule()
    }

    private func unwatch() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil
        observedPID = 0
    }

    private func watch(pid: pid_t) {
        guard store.s.avoidOverlap, AXIsProcessTrusted(), pid != getpid() else { unwatch(); return }
        if pid == observedPID { schedule(); return }
        unwatch()
        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<FDOverlap>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.schedule() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(pid)
        let me = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
            AXObserverAddNotification(obs, app, n as CFString, me)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        observedPID = pid
        schedule()
    }

    func schedule() {
        guard store.s.avoidOverlap else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fit() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func fit() {
        pending = nil
        let s = store.s
        guard s.avoidOverlap, !applying, AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: observedPID),
              app.bundleIdentifier.map({ !s.noResizeApps.contains($0) }) ?? true,
              let dock = FDController.shared.dockRectTopLeft(), let w = FDWindowService.focusedWindow(of: app),
              !w.fullscreen, !w.minimized, (refused[w.id] ?? 0) < 3 else { return }
        let gap: CGFloat = s.flushToDock ? 0 : 8
        var f = w.frame
        // Only a window that actually reaches the dock matters.
        guard f.width > 120, f.height > 120, f.intersects(dock.insetBy(dx: 0, dy: -gap)) else { return }
        let old = f
        switch s.edge {
        case .bottom:
            let limit = dock.minY - gap
            if f.maxY <= limit { return }
            if f.minY < limit - 160 { f.size.height = limit - f.minY } else { f.origin.y = max(24, limit - f.height) }
        case .left:
            let limit = dock.maxX + gap
            if f.minX >= limit { return }
            if f.maxX > limit + 240 { f.size.width = f.maxX - limit; f.origin.x = limit } else { f.origin.x = limit }
        case .right:
            let limit = dock.minX - gap
            if f.maxX <= limit { return }
            if f.minX < limit - 240 { f.size.width = limit - f.minX } else { f.origin.x = limit - f.width }
        }
        applying = true
        var pos = f.origin, size = f.size
        if let sv = AXValueCreate(.cgSize, &size), let pv = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w.ax, kAXSizeAttribute as CFString, sv)
            AXUIElementSetAttributeValue(w.ax, kAXPositionAttribute as CFString, pv)
        }
        // An app that enforces its own size will fight back; after a few tries leave that window alone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applying = false
                if let after = FDWindowService.focusedWindow(of: app), after.id == w.id, abs(after.frame.height - old.height) < 1, abs(after.frame.minY - old.minY) < 1, abs(after.frame.width - old.width) < 1 {
                    self.refused[w.id, default: 0] += 1
                }
            }
        }
    }
}
