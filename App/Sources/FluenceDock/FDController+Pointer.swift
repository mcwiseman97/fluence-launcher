import AppKit
import SwiftUI

// Event monitors and pointer tracking.
extension FDController {
    func installMonitors() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }) { monitors.append(m) }
        let pinch: (NSEvent) -> Void = { [weak self] e in MainActor.assumeIsolated { self?.magnify(e) } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .magnify, handler: pinch) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .magnify, handler: { e in pinch(e); return e }) { monitors.append(m) }
        // Scroll is read both when it is delivered to Fluence (local) and when another app is in front (global).
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleShelfScroll(event) }
            return event
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleShelfScroll(event) }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown, handler: { [weak self] event in
            guard let self, MainActor.assumeIsolated({ self.store.s.rightClickMenus == .cards }) else { return event }
            let handled: Bool = MainActor.assumeIsolated {
                guard let tile = self.tileAtPointer() ?? (self.model.expanded ? nil : nil), tile.kind != .profile else { return false }
                let entries = FDMenus.entries(for: tile)
                guard !entries.isEmpty else { return false }
                FDController.shared.features.cardMenu.show(entries, at: NSEvent.mouseLocation)
                return true
            }
            return handled ? nil : event
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.suppressClick = false
                self.pressBeganInDock = true
                self.dragCountAtDown = NSPasteboard(name: .drag).changeCount
                self.holdTask?.cancel()
                let s = self.store.s
                guard s.previewsEnabled, s.openPanelsWith == .longPress, let tile = self.tileAtPointer(), tile.kind == .app, tile.running != nil else { return }
                self.holdTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(s.longPressDelay))
                    if !Task.isCancelled { self.suppressClick = true; self.showPreviews(for: tile) }
                }
            }
            return event
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pressBeganInDock = false; self?.dragCountAtDown = NSPasteboard(name: .drag).changeCount }
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.endShelfDrag() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp, .leftMouseUp], handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .otherMouseUp { self?.middleClick() } else { self?.model.dragging = nil; self?.endShelfDrag() }
            }
            return event
        }) { monitors.append(m) }
    }

    func pointerMoved() {
        guard started, let panel, !menuTracking else { return }
        let p = NSEvent.mouseLocation
        // Pointer events arrive faster than the screen refreshes; handle them at most 60 times a second.
        let nowT = Date()
        if nowT.timeIntervalSince(lastMove) < 1.0 / 60.0, NSEvent.pressedMouseButtons == 0 {
            // Don't lose the last position of a burst: look again once the interval has passed.
            if moveFlush == nil {
                let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.moveFlush = nil; self?.pointerMoved() } }
                moveFlush = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: w)
            }
            return
        }
        lastMove = nowT
        // A file being dragged toward the dock opens the shelf before it arrives.
        // A real file drag from outside the dock: the drag pasteboard changed since the button went down (so a window drag
        // or a stale earlier drag doesn't count), carries file URLs, and isn't one of the dock's own icons being reordered.
        let dragPB = NSPasteboard(name: .drag)
        if NSEvent.pressedMouseButtons & 1 != 0, store.s.trayEnabled, store.s.openOnFileDrag, store.s.dockDrop == .tray, store.s.edge == .bottom, !model.shelfOpen,
           !internalDragActive, !pressBeganInDock, dragPB.changeCount != dragCountAtDown, dragPB.types?.contains(.fileURL) == true {
            var zone = frame(expanded: false, hidden: false)
            zone.size.height += 80
            zone = zone.insetBy(dx: -50, dy: 0)
            if zone.contains(p) { scrollLog("shelf via file-drag path pressInDock=\(pressBeganInDock)"); shelfByDrag = true; setShelf(true) }
        }
        let nowFrozen = FDController.shared.features.controlCenter.isOpen || FDController.shared.features.widgets.isOpen || internalDragActive
        if model.frozen != nowFrozen { model.frozen = nowFrozen; if nowFrozen { FDController.shared.features.previews.hide() } }
        if FDController.shared.features.previews.isOpen, FDController.shared.features.previews.contains(p) {
            FDController.shared.features.previews.cancelHide(); collapseWork?.cancel(); collapseWork = nil
            return
        }
        let collapsed = frame(expanded: false, hidden: false)
        let s = store.s
        // The area that keeps the dock lively: the bar, plus the height magnified icons reach.
        var hot = collapsed
        if model.expanded {
            let grow = model.headroom + 14
            switch s.edge {
            case .bottom: hot.size.height += grow
            case .left: hot.size.width += grow
            case .right: hot.origin.x -= grow; hot.size.width += grow
            }
            let wide = model.maxGrowth / 2
            if s.edge.vertical { hot = hot.insetBy(dx: 0, dy: -wide) } else { hot = hot.insetBy(dx: -wide, dy: 0) }
        }
        if hidden {
            if edgeTrigger(p) { reveal() }
            return
        }
        if hot.contains(p), tracks(p) {
            collapseWork?.cancel(); collapseWork = nil; hideWork?.cancel(); hideWork = nil
            if !model.expanded {
                // Settle the enlarged window first; magnification starts on the next turn so nothing animates from the old geometry.
                setExpanded(true)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { guard let self, let panel = self.panel, self.model.expanded else { return }; self.setPointer(self.along(NSEvent.mouseLocation, in: panel.frame)) }
                }
                return
            }
            let f = panel.frame
            let a = along(p, in: f)
            if abs(a - lastAlong) >= 0.75 || model.pointer == nil { lastAlong = a; setPointer(a) }
            updateHover()
            if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD p=%@ frame=%@ along=%f panelLength=%f", NSStringFromPoint(p), NSStringFromRect(f), model.pointer ?? -1, model.panelLength) }
        } else if model.dragging == nil {
            setPointer(nil)
            hoverIntent.cancel()
            if FDController.shared.features.previews.isOpen { FDController.shared.features.previews.scheduleHide(after: store.s.panelHideDelay) }
            if model.expanded, collapseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        self?.collapseWork = nil
                        guard let self, self.model.dragging == nil, !self.menuTracking else { return }
                        self.setShelf(false)
                        if self.model.expanded { self.setExpanded(false) } else { self.relayout() }
                    }
                }
                collapseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
            }
            if s.autoHide, !hidden, hideWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        self?.hideWork = nil
                        guard let self, !self.menuTracking, self.model.dragging == nil else { return }
                        self.conceal()
                    }
                }
                hideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
            }
        }
    }

    /// Once the dock is magnified, the pointer only keeps it so while it is over the bar or the icon it has raised,
    /// not anywhere in the empty space around it.
    func tracks(_ p: NSPoint) -> Bool {
        guard model.expanded, let panel else { return true }
        let f = panel.frame
        let a = along(p, in: f)
        let (slots, start, len) = model.layout(length: store.s.edge.vertical ? f.height : f.width)
        if a < start - 10 || a > start + len + 10 { return false }
        let cross: CGFloat
        switch store.s.edge {
        case .bottom: cross = p.y - f.minY
        case .left: cross = p.x - f.minX
        case .right: cross = f.maxX - p.x
        }
        let under = slots.first { a >= $0.along - model.gap / 2 && a <= $0.along + $0.length + model.gap / 2 }
        return cross <= model.shelfOffset + model.pad + max(model.size, under?.length ?? 0) + 8
    }

    func edgeTrigger(_ p: NSPoint) -> Bool {
        guard let screen else { return false }
        let sf = screen.frame
        switch store.s.edge {
        case .bottom: return p.y <= sf.minY + 1.5 && p.x >= sf.minX && p.x <= sf.maxX
        case .left: return p.x <= sf.minX + 1.5 && p.y >= sf.minY && p.y <= sf.maxY
        case .right: return p.x >= sf.maxX - 1.5 && p.y >= sf.minY && p.y <= sf.maxY
        }
    }
}
