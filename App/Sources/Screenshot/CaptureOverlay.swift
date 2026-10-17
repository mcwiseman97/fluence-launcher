import AppKit
import ApplicationServices
import QuartzCore

/// What the chosen part of the screen is for. It decides the wording and which ways of choosing are offered.
enum CapturePurpose {
    case screenshot, text, phone, record, scroll

    var allowsWindow: Bool { self == .screenshot || self == .phone || self == .record }

    /// The button under an adjustable selection.
    var verb: String {
        switch self {
        case .screenshot: "Capture"
        case .text: "Copy Text"
        case .phone: "Send to Phone"
        case .record: "Record"
        case .scroll: "Start"
        }
    }

    var hint: String {
        switch self {
        case .screenshot, .phone: "Drag an area  ·  Space for a window  ·  ↩ whole screen  ·  ⌘ snaps  ·  Esc"
        case .record: "Drag an area to record  ·  Space for a window  ·  ↩ whole screen  ·  Esc"
        case .text: "Drag over the text to copy  ·  ⌘ snaps  ·  Esc"
        case .scroll: "Drag over the part that scrolls  ·  ⌘ snaps  ·  Esc"
        }
    }
}

/// What the person chose on the overlay.
enum CaptureSelection {
    /// An area of one screen (global AppKit coordinates, on whole pixels), with the frozen picture of that screen
    /// when the screen was held still while choosing.
    case area(CGRect, NSScreen, DisplaySnapshot?)
    case window(PickableWindow)
}

/// The dim layer with a crosshair, shown on every screen while choosing what to capture. Everything is drawn with
/// layers, so moving the pointer only moves layers instead of repainting whole screens.
///
/// Drag for an area; the area then stays adjustable (handles, arrow keys) until Return, a double-click or the
/// Capture button. Space switches to picking a window, ⌘ snaps edges to windows and controls, Esc cancels.
@MainActor
final class CaptureOverlay {
    let purpose: CapturePurpose
    private var panels: [OverlayPanel] = []
    private var completion: ((CaptureSelection?) -> Void)?
    private(set) var windows: [PickableWindow] = []
    private(set) var windowMode = false
    private(set) var hoveredWindow: PickableWindow?
    private var finished = false
    private(set) var snapshots: [CGDirectDisplayID: DisplaySnapshot] = [:]
    private var snapshotTask: Task<Void, Never>?

    enum Phase { case idle, dragging, adjusting, moving, resizing }
    enum Handle: CaseIterable { case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left }

    private(set) var phase: Phase = .idle
    /// The chosen area, in global coordinates, always on whole pixels of `selectionScreen`.
    private(set) var selection: CGRect?
    private(set) var selectionScreen: NSScreen?
    private var anchor: CGPoint = .zero
    private var dragStart: (point: CGPoint, rect: CGRect)?
    private var activeHandle: Handle?
    private(set) var pointer: CGPoint = NSEvent.mouseLocation
    /// Edges that were snapped to, drawn as guides: x values (vertical lines) and y values (horizontal lines).
    private(set) var guides: (xs: [CGFloat], ys: [CGFloat]) = ([], [])
    private(set) var hasDragged = false
    private(set) var commandHeld = false
    /// The control under the pointer while ⌘ is held, which a click picks as the area.
    private(set) var hoveredElement: CGRect?
    private var elementFrames: [CGRect] = []
    private var elementProbe: CGPoint?
    /// The control under a ⌘-click, picked if the mouse comes up without dragging.
    private var pendingElement: CGRect?
    /// Capture right on release instead of leaving the area adjustable.
    private let captureOnRelease = ScreenshotSettings.captureOnRelease
    private var keys: UUID?

    init(purpose: CapturePurpose) { self.purpose = purpose }

    func begin(startInWindowMode: Bool, completion: @escaping (CaptureSelection?) -> Void) {
        self.completion = completion
        windowMode = startInWindowMode && purpose.allowsWindow
        windows = WindowCatalog.windows()
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen: screen, overlay: self)
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        // The panel under the pointer takes the keys, so Esc and Space work at once.
        let mouse = NSEvent.mouseLocation
        pointer = mouse
        (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.set()
        keys = CaptureKeys.shared.push { [weak self] event in self?.keyDown(event) ?? false }
        updateHover(at: mouse)
        refresh()
        takeSnapshots()
    }

    /// The window listing and a still of every screen start at once, while the person is still choosing: the
    /// stills hold the screen still (when that is on), feed the magnifier, and make the area capture instant.
    private func takeSnapshots() {
        ScreenGrabber.prefetchContent()
        let wanted = ScreenshotSettings.freeze || ScreenshotSettings.loupe
        guard wanted, ScreenGrabber.hasPermission else { return }
        snapshotTask = Task { @MainActor [weak self] in
            for screen in NSScreen.screens {
                guard let self, !self.finished, let id = ScreenGrabber.displayID(of: screen) else { return }
                if let snapshot = await ScreenGrabber.snapshot(of: screen), !self.finished {
                    self.snapshots[id] = snapshot
                    self.refresh()
                }
            }
        }
    }

    func snapshot(for screen: NSScreen) -> DisplaySnapshot? {
        ScreenGrabber.displayID(of: screen).flatMap { snapshots[$0] }
    }

    func refresh() { panels.forEach { $0.overlayView.update() } }

    // MARK: Pointer

    func mouseMoved(to point: CGPoint) {
        pointer = point
        updateHover(at: point)
        if commandHeld, phase == .idle, !windowMode { probeElements(at: point) }
        refresh()
    }

    func mouseDown(at point: CGPoint, on screen: NSScreen, clickCount: Int) {
        pointer = point
        if windowMode { return }
        if let selection, phase == .adjusting {
            if clickCount >= 2, selection.insetBy(dx: -4, dy: -4).contains(point) { confirm(); return }
            if let handle = handle(at: point, in: selection) {
                phase = .resizing
                activeHandle = handle
                dragStart = (point, selection)
                return
            }
            if selection.contains(point) {
                phase = .moving
                dragStart = (point, selection)
                NSCursor.closedHand.set()
                return
            }
        }
        // ⌘-click picks the control under the pointer; ⌘-drag draws an area that snaps.
        pendingElement = commandHeld ? hoveredElement : nil
        phase = .dragging
        selectionScreen = screen
        anchor = snapped(point, screen: screen)
        selection = nil
        refresh()
    }

    func mouseDragged(to point: CGPoint) {
        pointer = point
        guard let screen = selectionScreen else { return }
        switch phase {
        case .dragging:
            hasDragged = true
            let current = snapped(clamp(point, to: screen.frame), screen: screen)
            let rect = CGRect(x: min(anchor.x, current.x), y: min(anchor.y, current.y),
                              width: abs(anchor.x - current.x), height: abs(anchor.y - current.y))
            selection = ScreenGrabber.pixelAligned(rect, on: screen)
        case .moving:
            guard let start = dragStart else { return }
            var rect = start.rect.offsetBy(dx: point.x - start.point.x, dy: point.y - start.point.y)
            rect.origin.x = min(max(rect.minX, screen.frame.minX), screen.frame.maxX - rect.width)
            rect.origin.y = min(max(rect.minY, screen.frame.minY), screen.frame.maxY - rect.height)
            selection = ScreenGrabber.pixelAligned(rect, on: screen)
        case .resizing:
            guard let start = dragStart, let handle = activeHandle else { return }
            let target = snapped(clamp(point, to: screen.frame), screen: screen)
            selection = ScreenGrabber.pixelAligned(resized(start.rect, handle: handle, to: target), on: screen)
        default: break
        }
        refresh()
    }

    func mouseUp(at point: CGPoint) {
        pointer = point
        guides = ([], [])
        if windowMode { chooseHoveredWindow(); return }
        switch phase {
        case .dragging:
            if let element = pendingElement, (selection.map { $0.width < 4 || $0.height < 4 } ?? true),
               let target = ScreenGrabber.screen(containing: point) {
                pendingElement = nil
                select(element.intersection(target.frame), on: target)
                return
            }
            pendingElement = nil
            guard let selection, let screen = selectionScreen, selection.width >= 4, selection.height >= 4 else {
                phase = .idle
                self.selection = nil
                refresh()
                return
            }
            select(selection, on: screen)
        case .moving, .resizing:
            phase = .adjusting
            activeHandle = nil
            dragStart = nil
            NSCursor.crosshair.set()
            refresh()
        default: break
        }
    }

    private func select(_ rect: CGRect, on screen: NSScreen) {
        selection = ScreenGrabber.pixelAligned(rect, on: screen).intersection(screen.frame)
        selectionScreen = screen
        hasDragged = true
        if captureOnRelease { confirm(); return }
        phase = .adjusting
        refresh()
    }

    func handle(at point: CGPoint, in rect: CGRect) -> Handle? {
        for handle in Handle.allCases where hypot(point.x - Self.position(of: handle, in: rect).x, point.y - Self.position(of: handle, in: rect).y) <= 9 {
            return handle
        }
        return nil
    }

    static func position(of handle: Handle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .top: CGPoint(x: rect.midX, y: rect.maxY)
        case .topLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func resized(_ rect: CGRect, handle: Handle, to p: CGPoint) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case .bottomLeft: minX = p.x; minY = p.y
        case .bottom: minY = p.y
        case .bottomRight: maxX = p.x; minY = p.y
        case .right: maxX = p.x
        case .topRight: maxX = p.x; maxY = p.y
        case .top: maxY = p.y
        case .topLeft: minX = p.x; maxY = p.y
        case .left: minX = p.x
        }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: max(2, abs(maxX - minX)), height: max(2, abs(maxY - minY)))
    }

    private func clamp(_ point: CGPoint, to frame: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, frame.minX), frame.maxX), y: min(max(point.y, frame.minY), frame.maxY))
    }

    // MARK: Snapping (hold ⌘)

    /// With ⌘ held, a point within a few points of a window or control edge lands on it.
    private func snapped(_ point: CGPoint, screen: NSScreen) -> CGPoint {
        guard commandHeld else { guides = ([], []); return point }
        if elementProbe.map({ hypot($0.x - point.x, $0.y - point.y) > 24 }) ?? true { probeElements(at: point) }
        var frames = windows.map(\.frame).filter { $0.intersects(screen.frame) }
        frames.append(contentsOf: elementFrames)
        frames.append(screen.frame)
        let threshold: CGFloat = 8
        var result = point
        var xs: [CGFloat] = [], ys: [CGFloat] = []
        if let x = frames.flatMap({ [$0.minX, $0.maxX] }).min(by: { abs($0 - point.x) < abs($1 - point.x) }), abs(x - point.x) <= threshold {
            result.x = x; xs = [x]
        }
        if let y = frames.flatMap({ [$0.minY, $0.maxY] }).min(by: { abs($0 - point.y) < abs($1 - point.y) }), abs(y - point.y) <= threshold {
            result.y = y; ys = [y]
        }
        guides = (xs, ys)
        return result
    }

    /// The control under the point and the views that hold it, read through accessibility from the app that owns
    /// the window there. Each answer is waited on only briefly, so a busy app can't stall the overlay.
    private func probeElements(at point: CGPoint) {
        elementProbe = point
        elementFrames = []
        hoveredElement = nil
        guard AXIsProcessTrusted(), let window = windows.first(where: { $0.frame.contains(point) }), window.pid > 0 else { return }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(mainHeight - point.y), &element) == .success, var current = element else { return }
        for _ in 0..<12 {
            if let frame = Self.frame(of: current, mainHeight: mainHeight), frame.width >= 6, frame.height >= 6, window.frame.insetBy(dx: -2, dy: -2).contains(frame) {
                if elementFrames.last != frame { elementFrames.append(frame) }
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success, let next = parent,
                  CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            current = next as! AXUIElement
        }
        hoveredElement = elementFrames.first
    }

    private static func frame(of element: AXUIElement, mainHeight: CGFloat) -> CGRect? {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position), AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(x: position.x, y: mainHeight - position.y - size.height, width: size.width, height: size.height)
    }

    func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        let held = flags.contains(.command)
        guard held != commandHeld else { return }
        commandHeld = held
        if held, phase == .idle, !windowMode { probeElements(at: pointer) } else if !held { hoveredElement = nil; guides = ([], []) }
        refresh()
    }

    // MARK: Keys

    /// Returns true when the key was used.
    @discardableResult
    func keyDown(_ event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) { return false }
        switch event.keyCode {
        case 53: cancel()                                                     // Esc
        case 49:                                                              // Space
            guard purpose.allowsWindow, phase != .dragging else { return true }
            toggleMode()
        case 36, 76:                                                          // Return, Enter
            if windowMode { chooseHoveredWindow() } else if phase == .adjusting { confirm() } else if phase == .idle { chooseWholeScreen() }
        case 123: let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1; nudge(dx: -step, dy: 0, grow: event.modifierFlags.contains(.option))
        case 124: let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1; nudge(dx: step, dy: 0, grow: event.modifierFlags.contains(.option))
        case 125: let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1; nudge(dx: 0, dy: -step, grow: event.modifierFlags.contains(.option))
        case 126: let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1; nudge(dx: 0, dy: step, grow: event.modifierFlags.contains(.option))
        case 8:                                                               // C copies the colour under the pointer
            copyColor()
        default: return false
        }
        return true
    }

    /// Arrow keys move the area a point at a time (Shift: ten); with ⌥ they grow or shrink its right and top edges.
    private func nudge(dx: CGFloat, dy: CGFloat, grow: Bool) {
        guard phase == .adjusting, var rect = selection, let screen = selectionScreen else { return }
        let unit = 1 / (snapshot(for: screen)?.scale ?? screen.backingScaleFactor)
        let ddx = dx == 0 ? 0 : (abs(dx) == 1 ? unit : 10 * unit) * (dx < 0 ? -1 : 1)
        let ddy = dy == 0 ? 0 : (abs(dy) == 1 ? unit : 10 * unit) * (dy < 0 ? -1 : 1)
        if grow {
            rect.size.width = max(unit * 4, rect.width + ddx)
            rect.size.height = max(unit * 4, rect.height + ddy)
        } else {
            rect = rect.offsetBy(dx: ddx, dy: ddy)
        }
        rect.origin.x = min(max(rect.minX, screen.frame.minX), screen.frame.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, screen.frame.minY), screen.frame.maxY - rect.height)
        selection = ScreenGrabber.pixelAligned(rect, on: screen)
        refresh()
    }

    private func copyColor() {
        guard let screen = ScreenGrabber.screen(containing: pointer), let color = snapshot(for: screen)?.color(at: pointer) else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(color.hexString, forType: .string)
        copiedColor = color.hexString
        refresh()
    }
    private(set) var copiedColor: String?

    func toggleMode() {
        windowMode.toggle()
        hoveredWindow = nil
        phase = .idle
        selection = nil
        updateHover(at: pointer)
        refresh()
    }

    func updateHover(at point: CGPoint) {
        guard windowMode else { return }
        let hit = windows.first { $0.frame.contains(point) }
        if hit?.id != hoveredWindow?.id { hoveredWindow = hit }
    }

    var highlightedWindow: PickableWindow? { windowMode ? hoveredWindow : nil }

    /// The rectangles of the Capture and Cancel buttons under an adjustable area, in global coordinates.
    func actionButtons() -> (confirm: CGRect, cancel: CGRect)? {
        guard phase == .adjusting || phase == .moving || phase == .resizing, let selection, let screen = selectionScreen else { return nil }
        let confirmWidth = PillLayer.width(for: purpose.verb + "  ↩") , cancelWidth: CGFloat = 30, height: CGFloat = 28, gap: CGFloat = 6
        let total = confirmWidth + gap + cancelWidth
        var x = selection.maxX - total
        x = min(max(x, screen.frame.minX + 8), screen.frame.maxX - total - 8)
        var y = selection.minY - height - 10
        if y < screen.frame.minY + 8 { y = selection.maxY + 10 }
        if y + height > screen.frame.maxY - 8 { y = selection.minY + 10 }
        return (CGRect(x: x, y: y, width: confirmWidth, height: height), CGRect(x: x + confirmWidth + gap, y: y, width: cancelWidth, height: height))
    }

    /// True when the click landed on one of the buttons (and acted on it).
    func clickButtons(at point: CGPoint) -> Bool {
        guard let buttons = actionButtons() else { return false }
        if buttons.confirm.contains(point) { confirm(); return true }
        if buttons.cancel.contains(point) { cancel(); return true }
        return false
    }

    // MARK: Finishing

    func confirm() {
        guard let selection, let screen = selectionScreen, selection.width >= 1, selection.height >= 1 else { return }
        finish(.area(selection, screen, ScreenshotSettings.freeze ? snapshot(for: screen) : nil))
    }

    private func chooseWholeScreen() {
        guard let screen = ScreenGrabber.screen(containing: pointer) else { return }
        finish(.area(screen.frame, screen, ScreenshotSettings.freeze ? snapshot(for: screen) : nil))
    }

    func chooseHoveredWindow() {
        if let hoveredWindow { finish(.window(hoveredWindow)) }
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: CaptureSelection?) {
        guard !finished else { return }
        finished = true
        CaptureKeys.shared.remove(keys)
        keys = nil
        snapshotTask?.cancel()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        NSCursor.arrow.set()
        let completion = completion
        self.completion = nil
        completion?(selection)
        // The full-resolution stills of every display go as soon as the overlay is done; a frozen area carries its own.
        snapshots.removeAll()
        MemoryRelief.schedule(after: 3)
    }
}

extension NSColor {
    /// "#1A2B3C", from the colour's sRGB components.
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

// MARK: - Panels and drawing

private final class OverlayPanel: NSPanel {
    let overlayView: OverlayView

    init(screen: NSScreen, overlay: CaptureOverlay) {
        overlayView = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), overlay: overlay, screen: screen)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        identifier = ScreenGrabber.chromeIdentifier
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        contentView = overlayView
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A small dark, rounded label drawn as layers, in the same quiet style as the rest of Fluence.
final class PillLayer: CALayer {
    private let textLayer = CATextLayer()
    private let iconLayer = CALayer()
    static var font: NSFont { NSFont.systemFont(ofSize: 12, weight: .medium) }
    private var currentText = ""
    private var currentIcon: NSImage?

    override init() {
        super.init()
        backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        borderWidth = 1
        textLayer.font = Self.font
        textLayer.fontSize = Self.font.pointSize
        textLayer.foregroundColor = NSColor.white.cgColor
        textLayer.alignmentMode = .left
        addSublayer(textLayer)
        addSublayer(iconLayer)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    static func width(for text: String, icon: Bool = false) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + 20 + (icon ? 22 : 0)
    }

    /// Sets the text (and an optional icon) and sizes the pill around them, centred on `center`.
    func set(_ text: String, icon: NSImage? = nil, center: CGPoint, scale: CGFloat) {
        if text != currentText || icon !== currentIcon {
            currentText = text
            currentIcon = icon
            textLayer.string = text
            iconLayer.contents = icon
            iconLayer.isHidden = icon == nil
        }
        contentsScale = scale; textLayer.contentsScale = scale; iconLayer.contentsScale = scale
        let textSize = (text as NSString).size(withAttributes: [.font: Self.font])
        let width = ceil(textSize.width) + 20 + (icon == nil ? 0 : 22), height = ceil(textSize.height) + 10
        frame = CGRect(x: (center.x - width / 2).rounded(), y: (center.y - height / 2).rounded(), width: width, height: height)
        cornerRadius = height / 2
        let textX: CGFloat = icon == nil ? 10 : 32
        iconLayer.frame = CGRect(x: 10, y: (height - 18) / 2, width: 18, height: 18)
        textLayer.frame = CGRect(x: textX, y: 5 - 1, width: ceil(textSize.width) + 2, height: ceil(textSize.height))
    }
}

private final class OverlayView: NSView {
    unowned let overlay: CaptureOverlay
    let screen: NSScreen

    private let frozen = CALayer()
    private let dims = (0..<4).map { _ in CALayer() }
    private let windowShade = CAShapeLayer()
    private let border = CALayer()
    private let windowBorder = CAShapeLayer()
    private let handles = (0..<8).map { _ in CALayer() }
    private let crossH = CALayer(), crossV = CALayer()
    private let guideLayer = CAShapeLayer()
    private let elementLayer = CALayer()
    private let sizePill = PillLayer()
    private let hintPill = PillLayer()
    private let windowPill = PillLayer()
    private let confirmPill = PillLayer()
    private let cancelPill = PillLayer()
    private let loupe = CALayer()
    private let loupeImage = CALayer()
    private let loupeGrid = CAShapeLayer()
    private let loupeCenter = CALayer()
    private let loupeLabel = PillLayer()
    private var hintHidden = false

    private static let loupeSize: CGFloat = 126
    private static let loupeCells = 21

    init(frame: NSRect, overlay: CaptureOverlay, screen: NSScreen) {
        self.overlay = overlay
        self.screen = screen
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        let root = layer!
        let scale = screen.backingScaleFactor
        root.contentsScale = scale

        frozen.frame = bounds
        frozen.contentsGravity = .resize
        frozen.isHidden = true
        root.addSublayer(frozen)

        for dim in dims {
            dim.backgroundColor = NSColor.black.withAlphaComponent(0.30).cgColor
            root.addSublayer(dim)
        }
        windowShade.fillRule = .evenOdd
        windowShade.fillColor = NSColor.black.withAlphaComponent(0.38).cgColor
        root.addSublayer(windowShade)

        border.borderColor = NSColor.white.withAlphaComponent(0.95).cgColor
        border.borderWidth = 1
        border.shadowColor = NSColor.black.cgColor
        border.shadowOpacity = 0.4
        border.shadowRadius = 1.5
        border.shadowOffset = .zero
        root.addSublayer(border)

        windowBorder.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        windowBorder.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor
        windowBorder.lineWidth = 1.5
        root.addSublayer(windowBorder)

        elementLayer.borderColor = NSColor.controlAccentColor.cgColor
        elementLayer.borderWidth = 2
        elementLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        elementLayer.cornerRadius = 3
        root.addSublayer(elementLayer)

        for handle in handles {
            handle.backgroundColor = NSColor.white.cgColor
            handle.borderColor = NSColor.black.withAlphaComponent(0.35).cgColor
            handle.borderWidth = 0.5
            handle.cornerRadius = 4
            handle.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            handle.shadowColor = NSColor.black.cgColor
            handle.shadowOpacity = 0.3
            handle.shadowRadius = 2
            handle.shadowOffset = .zero
            root.addSublayer(handle)
        }

        for line in [crossH, crossV] {
            line.backgroundColor = NSColor.white.withAlphaComponent(0.5).cgColor
            root.addSublayer(line)
        }
        guideLayer.strokeColor = NSColor.controlAccentColor.cgColor
        guideLayer.lineWidth = 1
        guideLayer.lineDashPattern = [5, 3]
        guideLayer.fillColor = nil
        root.addSublayer(guideLayer)

        for pill in [sizePill, hintPill, windowPill, confirmPill, cancelPill] { root.addSublayer(pill) }
        confirmPill.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.92).cgColor

        // The magnifier: the frozen screen, enlarged without smoothing, under a pixel grid.
        loupe.bounds = CGRect(x: 0, y: 0, width: Self.loupeSize, height: Self.loupeSize)
        loupe.cornerRadius = 14
        loupe.masksToBounds = true
        loupe.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        loupe.borderWidth = 1.5
        loupe.backgroundColor = NSColor.black.cgColor
        loupeImage.frame = loupe.bounds
        loupeImage.magnificationFilter = .nearest
        loupe.addSublayer(loupeImage)
        let cell = Self.loupeSize / CGFloat(Self.loupeCells)
        let grid = CGMutablePath()
        for index in 1..<Self.loupeCells {
            let offset = CGFloat(index) * cell
            grid.move(to: CGPoint(x: offset, y: 0)); grid.addLine(to: CGPoint(x: offset, y: Self.loupeSize))
            grid.move(to: CGPoint(x: 0, y: offset)); grid.addLine(to: CGPoint(x: Self.loupeSize, y: offset))
        }
        loupeGrid.path = grid
        loupeGrid.strokeColor = NSColor.black.withAlphaComponent(0.18).cgColor
        loupeGrid.lineWidth = 0.5
        loupeGrid.frame = loupe.bounds
        loupe.addSublayer(loupeGrid)
        let middle = CGFloat(Self.loupeCells / 2) * cell
        loupeCenter.frame = CGRect(x: middle, y: middle, width: cell, height: cell)
        loupeCenter.borderColor = NSColor.white.cgColor
        loupeCenter.borderWidth = 1.5
        loupeCenter.shadowColor = NSColor.black.cgColor
        loupeCenter.shadowOpacity = 0.6
        loupeCenter.shadowRadius = 1
        loupeCenter.shadowOffset = .zero
        loupe.addSublayer(loupeCenter)
        loupe.shadowColor = NSColor.black.cgColor
        root.addSublayer(loupe)
        root.addSublayer(loupeLabel)

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override var wantsUpdateLayer: Bool { true }

    private func local(_ global: CGRect) -> CGRect { global.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
    private func local(_ global: CGPoint) -> CGPoint { CGPoint(x: global.x - screen.frame.minX, y: global.y - screen.frame.minY) }

    /// Moves the layers to match the overlay's state. No animation: everything follows the pointer exactly.
    func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let scale = screen.backingScaleFactor
        let snapshot = overlay.snapshot(for: screen)
        if ScreenshotSettings.freeze, let snapshot {
            if frozen.contents == nil { frozen.contents = snapshot.image }
            frozen.isHidden = false
        }

        let onThisScreen = overlay.selectionScreen == screen
        let area: CGRect? = overlay.windowMode ? nil : (onThisScreen ? overlay.selection.map(local) : nil)
        let pointerHere = screen.frame.contains(overlay.pointer)

        // The dim, as four plain rectangles around the hole: moving them costs nothing. Window mode dims with a
        // shape instead, so the hole can follow the window's rounded corners.
        let full = bounds
        if overlay.windowMode {
            dims.forEach { $0.frame = .zero }
        } else if let hole = area {
            dims[0].frame = CGRect(x: 0, y: hole.maxY, width: full.width, height: max(0, full.maxY - hole.maxY))
            dims[1].frame = CGRect(x: 0, y: 0, width: full.width, height: max(0, hole.minY))
            dims[2].frame = CGRect(x: 0, y: hole.minY, width: max(0, hole.minX), height: hole.height)
            dims[3].frame = CGRect(x: hole.maxX, y: hole.minY, width: max(0, full.maxX - hole.maxX), height: hole.height)
        } else {
            dims[0].frame = full
            for dim in dims.dropFirst() { dim.frame = .zero }
        }

        // Window mode: the window's own rounded shape, its app icon and name.
        if overlay.windowMode, let window = overlay.highlightedWindow, window.frame.intersects(screen.frame) {
            let target = local(window.frame)
            let shape = CGPath(roundedRect: target.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 14, cornerHeight: 14, transform: nil)
            let shade = CGMutablePath()
            shade.addRect(full)
            shade.addPath(shape)
            windowShade.path = shade
            windowShade.isHidden = false
            windowBorder.path = shape
            windowBorder.isHidden = false
            windowPill.isHidden = false
            windowPill.set(window.owner.isEmpty ? "Window" : window.owner, icon: window.appIcon,
                           center: CGPoint(x: target.midX, y: target.midY), scale: scale)
        } else {
            windowShade.isHidden = !overlay.windowMode
            if overlay.windowMode { windowShade.path = CGPath(rect: full, transform: nil) }
            windowBorder.isHidden = true
            windowPill.isHidden = true
        }

        // The area's outline, size and handles.
        if let area, area.width > 0 {
            border.isHidden = false
            border.frame = area.insetBy(dx: -1, dy: -1)
            let pixelScale = snapshot?.scale ?? scale
            sizePill.isHidden = false
            sizePill.set("\(Int((area.width * pixelScale).rounded())) × \(Int((area.height * pixelScale).rounded()))",
                         center: CGPoint(x: area.midX, y: area.maxY + 22 > full.maxY - 8 ? area.maxY - 20 : area.maxY + 20), scale: scale)
            let adjustable = overlay.phase == .adjusting || overlay.phase == .moving || overlay.phase == .resizing
            for (index, handle) in CaptureOverlay.Handle.allCases.enumerated() {
                handles[index].isHidden = !adjustable
                handles[index].position = CaptureOverlay.position(of: handle, in: area)
                handles[index].contentsScale = scale
            }
        } else {
            border.isHidden = true
            sizePill.isHidden = true
            handles.forEach { $0.isHidden = true }
        }

        // The Capture and Cancel buttons under an adjustable area.
        if onThisScreen, let buttons = overlay.actionButtons() {
            confirmPill.isHidden = false
            cancelPill.isHidden = false
            let confirm = local(buttons.confirm), cancel = local(buttons.cancel)
            confirmPill.set(overlay.purpose.verb + "  ↩", center: CGPoint(x: confirm.midX, y: confirm.midY), scale: scale)
            cancelPill.set("✕", center: CGPoint(x: cancel.midX, y: cancel.midY), scale: scale)
        } else {
            confirmPill.isHidden = true
            cancelPill.isHidden = true
        }

        // ⌘: the control under the pointer, and the edges snapped to.
        if pointerHere, overlay.commandHeld, overlay.phase == .idle, !overlay.windowMode, let element = overlay.hoveredElement {
            elementLayer.isHidden = false
            elementLayer.frame = local(element)
        } else {
            elementLayer.isHidden = true
        }
        let guides = CGMutablePath()
        for x in overlay.guides.xs where x >= screen.frame.minX && x <= screen.frame.maxX {
            guides.move(to: CGPoint(x: x - screen.frame.minX, y: 0)); guides.addLine(to: CGPoint(x: x - screen.frame.minX, y: full.height))
        }
        for y in overlay.guides.ys where y >= screen.frame.minY && y <= screen.frame.maxY {
            guides.move(to: CGPoint(x: 0, y: y - screen.frame.minY)); guides.addLine(to: CGPoint(x: full.width, y: y - screen.frame.minY))
        }
        guideLayer.path = guides

        // Crosshair guides while nothing is chosen yet.
        let point = local(overlay.pointer)
        let showCross = pointerHere && !overlay.windowMode && overlay.phase == .idle
        crossH.isHidden = !showCross
        crossV.isHidden = !showCross
        if showCross {
            let hair = 1 / scale
            crossH.frame = CGRect(x: 0, y: point.y, width: full.width, height: hair)
            crossV.frame = CGRect(x: point.x, y: 0, width: hair, height: full.height)
        }

        updateLoupe(at: point, snapshot: snapshot, visible: pointerHere && !overlay.windowMode
                    && (overlay.phase == .idle || overlay.phase == .dragging || overlay.phase == .resizing), scale: scale)

        // The hint, on the screen with the pointer; it leaves once something has been dragged.
        if overlay.hasDragged && !overlay.windowMode { hintHidden = true }
        if pointerHere && !hintHidden && ScreenshotSettings.showsHint {
            hintPill.isHidden = false
            hintPill.set(overlay.windowMode ? "Click a window  ·  Space for an area  ·  Esc" : overlay.purpose.hint,
                         center: CGPoint(x: full.midX, y: screen.dockClearFrame.minY - screen.frame.minY + 30), scale: scale)
        } else {
            hintPill.isHidden = true
        }
    }

    private func updateLoupe(at point: CGPoint, snapshot: DisplaySnapshot?, visible: Bool, scale: CGFloat) {
        guard visible, ScreenshotSettings.loupe, let snapshot else {
            loupe.isHidden = true
            loupeLabel.isHidden = true
            return
        }
        loupe.isHidden = false
        loupeLabel.isHidden = false
        // The pixels around the pointer, cut from the frozen screen (top-left pixel coordinates) and drawn into a
        // tiny bitmap, so the magnifier is right at the edges of the screen too.
        let cells = Self.loupeCells
        let px = Int((point.x * snapshot.scale).rounded(.down)), py = Int((point.y * snapshot.scale).rounded(.down))
        let row = snapshot.image.height - 1 - py
        let wanted = CGRect(x: px - cells / 2, y: row - cells / 2, width: cells, height: cells)
        let available = wanted.intersection(CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height))
        if let piece = available.isNull ? nil : snapshot.image.cropping(to: available),
           let context = CGContext(data: nil, width: cells, height: cells, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: snapshot.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: cells, height: cells))
            context.interpolationQuality = .none
            // Bitmap contexts count rows from the bottom.
            context.draw(piece, in: CGRect(x: available.minX - wanted.minX, y: wanted.maxY - available.maxY,
                                           width: available.width, height: available.height))
            loupeImage.contents = context.makeImage()
        }
        let height = CGFloat(snapshot.image.height)
        // Beside the pointer, flipping to the other side near an edge.
        let size = Self.loupeSize, gap: CGFloat = 22
        var origin = CGPoint(x: point.x + gap, y: point.y - gap - size)
        if origin.x + size > bounds.maxX - 8 { origin.x = point.x - gap - size }
        if origin.y < 40 { origin.y = point.y + gap }
        loupe.frame = CGRect(origin: origin, size: CGSize(width: size, height: size))
        let global = CGPoint(x: point.x + screen.frame.minX, y: point.y + screen.frame.minY)
        let hex = snapshot.color(at: global)?.hexString ?? ""
        let copied = overlay.copiedColor == hex ? "  ✓ copied" : "  ·  C copies"
        loupeLabel.set("\(px), \(Int(height) - 1 - py)  ·  \(hex)\(hex.isEmpty ? "" : copied)",
                       center: CGPoint(x: origin.x + size / 2, y: origin.y - 19), scale: scale)
    }

    // MARK: Events

    private func global(_ event: NSEvent) -> CGPoint { NSEvent.mouseLocation }

    override func mouseMoved(with event: NSEvent) { overlay.mouseMoved(to: global(event)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = global(event)
        if overlay.clickButtons(at: point) { return }
        overlay.mouseDown(at: point, on: screen, clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) { overlay.mouseDragged(to: global(event)) }
    override func mouseUp(with event: NSEvent) { overlay.mouseUp(at: global(event)) }
    override func keyDown(with event: NSEvent) { overlay.keyDown(event) }
    override func flagsChanged(with event: NSEvent) { overlay.modifiersChanged(event.modifierFlags) }
    override func rightMouseDown(with event: NSEvent) { overlay.cancel() }
}
