import AppKit
import SwiftUI

// The shelf, reorder drags and the scroll gesture that opens it.
extension FDController {
    func internalDragBegan() {
        internalDrag = true
        scrollLog("internal drag began")
        setPointer(nil)
        FDController.shared.features.previews.hide(); hoverIntent.cancel()
    }

    func internalDragEnded() {
        internalDrag = false
        model.dragging = nil
        if reordering { reordering = false; DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.rebuildTiles() } } }
    }

    /// Reorder drag: the insertion index comes from the pointer against the real laid-out tile midpoints, with a little
    /// hysteresis so the gap never flickers; the new order is applied to the tiles at once and saved without a rebuild.
    func dragUpdate(along x: CGFloat) {
        guard let id = model.dragging, let i = model.tiles.firstIndex(where: { $0.id == id }) else { return }
        let slots = model.layout().slots
        guard slots.count == model.tiles.count else { return }
        let hyst: CGFloat = 7
        var j = 0   // how many of the other tiles sit before the dragged one's new position
        for (k, slot) in slots.enumerated() where k != i {
            let mid = slot.along + slot.length / 2
            let before = k < i ? x > mid - hyst : x > mid + hyst
            if before { j += 1 }
        }
        // Pinned tiles only move among their own kind; everything else keeps its place.
        var rest = model.tiles
        let dragged = rest.remove(at: i)
        j = min(max(j, 0), rest.count)
        guard j != i else { return }
        reordering = true
        rest.insert(dragged, at: j)
        let next = rest.indices.contains(j + 1) ? rest[(j + 1)...].first { $0.item != nil && $0.pinned }?.id : nil
        model.tiles = rest
        FDActions.moveItem(id, beforeTile: next)
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD drag reorder %@ -> index %d", dragged.name, j) }
    }

    /// After a drag that opened the shelf ends, it closes shortly unless the pointer is on the dock.
    func endShelfDrag() {
        guard shelfByDrag else { return }
        shelfByDrag = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.shelfOpen, let panel = self.panel, !panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.setShelf(false)
                if self.model.expanded { self.setExpanded(false) } else { self.relayout() }
            }
        }
    }

    /// Opens or closes the shelf: the dock grows into a second row of the same glass.
    func setShelf(_ on: Bool) {
        if on { scrollLog("setShelf(true) internalDrag=\(internalDrag) buttons=\(NSEvent.pressedMouseButtons)") }
        guard store.s.edge == .bottom, store.s.trayEnabled || !on, model.shelfOpen != on else { return }
        if on, internalDragActive { return }
        shelfShrink?.cancel(); shelfShrink = nil
        let spring = FDMotion.shelf
        if on {
            FDController.shared.features.previews.hide(); FDController.shared.features.widgets.close()
            let defaults = [NSHomeDirectory() + "/Documents", NSHomeDirectory() + "/Downloads"]
            FDController.shared.features.tray.model.loadFolders(Array((store.s.trayPinnedFolders.isEmpty ? defaults : store.s.trayPinnedFolders).prefix(3)))
            setExpandedForShelf()
            // The window is made tall first, instantly and anchored to the bottom edge; the glass and rows then grow inside it.
            model.shelfFrame = true
            relayout()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { guard let self, self.model.shelfFrame else { return }; withAnimation(spring) { self.model.shelfOpen = true } }
            }
        } else {
            withAnimation(spring) { model.shelfOpen = false }
            // Shrink the window only once the animation has played out, unless the shelf is reopened first.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.model.shelfOpen else { return }
                    self.model.shelfFrame = false
                    self.relayout()
                }
            }
            shelfShrink = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
        }
    }

    func setExpandedForShelf() { if !model.expanded { model.expanded = true } }

    func scrollLog(_ m: @autoclosure () -> String) {
        if CommandLine.arguments.contains("--fdd-debug") { NSLog("FDD scroll %@", m()) }
    }

    /// A deliberate two-finger swipe over any non-widget part of the dock: up opens the shelf, down closes it.
    func handleShelfScroll(_ event: NSEvent) {
        guard let panel, panel.isVisible, panel.frame.contains(NSEvent.mouseLocation) else { return }
        if let t = tileAtPointer(), t.kind == .stack { scrollLog("skip: over a widget stack"); return }
        guard event.momentumPhase == [] else { return }
        if !event.hasPreciseScrollingDeltas {
            // A notched mouse wheel: no phases, so one toggle per burst of notches.
            let dy = event.deltaY != 0 ? event.deltaY : event.scrollingDeltaY
            guard abs(dy) > 0.01, abs(dy) >= abs(event.deltaX) else { return }
            guard Date().timeIntervalSince(lastWheelToggle) > 0.25 else { lastWheelToggle = Date(); scrollLog("skip: wheel burst"); return }
            lastWheelToggle = Date()
            let up = event.isDirectionInvertedFromDevice ? -dy : dy
            scrollLog(String(format: "wheel dy=%.1f up=%.1f shelf=%d", dy, up, model.shelfOpen ? 1 : 0))
            guard !internalDragActive, store.s.trayEnabled, store.s.trayScrollOpen, store.s.edge == .bottom else { return }
            if up > 0, !model.shelfOpen { setShelf(true) } else if up < 0, model.shelfOpen { setShelf(false) }
            return
        }
        if Date().timeIntervalSince(lastShelfEvent) > 0.33 { shelfScrollReset() }
        lastShelfEvent = Date()
        if event.phase == .began || event.phase == .mayBegin { shelfScrollReset() }
        defer { if event.phase == .ended || event.phase == .cancelled { shelfGestureEnded() } }
        if shelfFiredThisGesture { scrollLog("skip: already fired this gesture"); return }
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) * 1.6 else { scrollLog("skip: sideways"); return }
        let raw = event.scrollingDeltaY
        let up = event.isDirectionInvertedFromDevice ? -raw : raw
        scrollLog(String(format: "dy=%.1f up=%.1f acc=%.1f phase=%d shelf=%d", raw, up, shelfScroll, Int(event.phase.rawValue), model.shelfOpen ? 1 : 0))
        shelfScroll(up)
    }

    func shelfScrollReset() { shelfScroll = 0; shelfFiredThisGesture = false }

    func shelfGestureEnded() {
        shelfScroll = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.shelfFiredThisGesture = false }
    }

    /// Scroll up over the dock opens the shelf, scroll down closes it. `d` is positive for an upward scroll.
    func shelfScroll(_ d: CGFloat) {
        guard store.s.trayEnabled, store.s.trayScrollOpen, store.s.edge == .bottom else { return }
        shelfScroll += d * store.s.scrollSensitivity
        if shelfScroll > 36, !model.shelfOpen { shelfScroll = 0; shelfFiredThisGesture = true; setShelf(true) }
        else if shelfScroll < -36, model.shelfOpen { shelfScroll = 0; shelfFiredThisGesture = true; setShelf(false) }
    }
}
