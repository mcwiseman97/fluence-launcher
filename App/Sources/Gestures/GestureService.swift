import AppKit
import QuartzCore

/// Watches for a shape drawn with the pointer while ⌘ is held on its own, and runs the gesture it matches.
///
/// It only listens: nothing is taken away from other apps. A gesture starts when ⌘ goes down with no other key or
/// button, and is dropped the moment anything else happens (a key, a click, a scroll, another modifier), so
/// ⌘-click, ⌘-drag, ⌘Tab and every ⌘ shortcut work exactly as before.
@MainActor
final class GestureService {
    static let shared = GestureService()

    private var monitors: [Any] = []
    private var armed = false
    private var path: [CGPoint] = []
    private var startedAt = Date()
    private var trail: GestureTrailWindow?
    private var showing = false

    /// Makes the listeners match the setting. They exist only while there is at least one gesture to draw.
    func apply() {
        let store = GestureStore.shared
        store.onChange = { [weak self] in self?.apply() }
        let wanted = store.isEnabled && !store.gestures.isEmpty
        if wanted, monitors.isEmpty {
            let handler: (NSEvent) -> Void = { [weak self] event in
                let type = event.type
                let flags = event.modifierFlags
                FeatureMeter.shared.time(.gestures) { MainActor.assumeIsolated { self?.handle(type, flags) } }
            }
            let mask: NSEvent.EventTypeMask = [.flagsChanged, .mouseMoved, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                               .leftMouseDragged, .scrollWheel]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in handler(event); return event }) { monitors.append(local) }
        } else if !wanted, !monitors.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            cancel()
        }
    }

    private func handle(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) {
        let held = flags.intersection([.command, .option, .control, .shift])
        switch type {
        case .flagsChanged:
            if held == .command, !armed {
                // ⌘ alone, and no mouse button already down.
                guard NSEvent.pressedMouseButtons == 0 else { return }
                armed = true
                path = [NSEvent.mouseLocation]
                startedAt = Date()
            } else if armed, !held.contains(.command) {
                finish()
            } else if armed, held != .command {
                cancel()
            }
        case .mouseMoved:
            guard armed else { return }
            // The window switcher has the screen, or ⌘ has been down too long to be the start of a gesture.
            if WindowSwitcher.shared.isHeld || Date().timeIntervalSince(startedAt) > 8 || held != .command { return cancel() }
            let point = NSEvent.mouseLocation
            if let last = path.last, hypot(point.x - last.x, point.y - last.y) < 2 { return }
            path.append(point)
            if path.count > 1200 { return cancel() }
            if !showing, GestureRecognizer.length(path) > 50 { showing = true }
            if showing { showTrail() }
        default:
            // A key, a click, a drag or a scroll: this ⌘ is for something else.
            if armed { cancel() }
        }
    }

    private func cancel() {
        armed = false
        showing = false
        path = []
        trail?.fade()
    }

    private func finish() {
        let drawn = path
        armed = false
        showing = false
        path = []
        guard GestureRecognizer.length(drawn) >= GestureRecognizer.minimumLength,
              // Stored shapes have y running down the screen, as they are drawn in Settings.
              let shape = GestureRecognizer.normalize(drawn.map { CGPoint(x: $0.x, y: -$0.y) }) else {
            trail?.fade()
            return
        }
        let began = CFAbsoluteTimeGetCurrent()
        let found = GestureStore.shared.match(shape)
        if CommandLine.arguments.contains("--gesture-timing") { NSLog("gesture-timing: match took %.1f ms", (CFAbsoluteTimeGetCurrent() - began) * 1000) }
        guard let gesture = found else {
            // A real attempt that matched nothing says so, rather than vanishing as if it was never seen.
            if GestureRecognizer.length(drawn) >= 220 { trail?.confirm("No matching gesture", at: drawn.last ?? NSEvent.mouseLocation) } else { trail?.fade() }
            return
        }
        // It runs at once; the name of what matched shows beside the pointer as it does.
        trail?.confirm(gesture.action.title, at: drawn.last ?? NSEvent.mouseLocation)
        gesture.action.perform()
    }

    private func showTrail() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(path.last ?? .zero) }) ?? NSScreen.main else { return }
        if trail == nil { trail = GestureTrailWindow() }
        trail?.show(path, on: screen)
    }
}

/// A see-through, click-through window that draws the line being made and, at the end, what it matched.
@MainActor
final class GestureTrailWindow: NSPanel {
    private let line = CAShapeLayer()
    private let label = NSTextField(labelWithString: "")
    private let pill = NSView()
    private var fadeWork: DispatchWorkItem?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        identifier = ScreenGrabber.chromeIdentifier
        let view = NSView()
        view.wantsLayer = true
        line.fillColor = nil
        line.strokeColor = NSColor.controlAccentColor.cgColor
        line.lineWidth = 5
        line.lineCap = .round
        line.lineJoin = .round
        line.shadowColor = NSColor.black.cgColor
        line.shadowOpacity = 0.35
        line.shadowRadius = 3
        line.shadowOffset = .zero
        view.layer?.addSublayer(line)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.92).cgColor
        pill.layer?.cornerRadius = 15
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        pill.layer?.borderWidth = 0.5
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        pill.addSubview(label)
        pill.isHidden = true
        view.addSubview(pill)
        contentView = view
        setAccessibilityLabel("Gesture")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ points: [CGPoint], on screen: NSScreen) {
        fadeWork?.cancel()
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        pill.isHidden = true
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            let local = CGPoint(x: point.x - screen.frame.minX, y: point.y - screen.frame.minY)
            if index == 0 { path.move(to: local) } else { path.addLine(to: local) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.path = path
        line.opacity = 1
        CATransaction.commit()
        alphaValue = 1
        if !isVisible { orderFrontRegardless() }
    }

    /// The line was matched: say what it will do, beside where the drawing ended.
    func confirm(_ title: String, at point: CGPoint) {
        label.stringValue = title
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 26, height: 30)
        var origin = CGPoint(x: point.x - frame.minX - size.width / 2, y: point.y - frame.minY + 18)
        origin.x = min(max(origin.x, 8), max(8, frame.width - size.width - 8))
        origin.y = min(max(origin.y, 8), max(8, frame.height - size.height - 8))
        pill.frame = CGRect(origin: origin, size: size)
        label.frame.origin = CGPoint(x: 13, y: (size.height - label.frame.height) / 2)
        pill.isHidden = false
        fade(after: 0.6)
    }

    func fade(after delay: TimeInterval = 0) {
        fadeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.18
                    self.animator().alphaValue = 0
                }, completionHandler: { MainActor.assumeIsolated { self.orderOut(nil); self.line.path = nil; self.pill.isHidden = true } })
            }
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// `--gesture-selftest`: checks that the recogniser tells a few plain shapes apart and logs the result.
enum GestureSelfTest {
    static func run() {
        func shape(_ make: (CGFloat) -> CGPoint, wobble: CGFloat = 0, scale: CGFloat = 1, shift: CGPoint = .zero) -> [CGPoint] {
            let raw = (0...60).map { step -> CGPoint in
                let t = CGFloat(step) / 60
                let p = make(t)
                return CGPoint(x: (p.x + sin(t * 31) * wobble) * scale + shift.x, y: (p.y + cos(t * 23) * wobble) * scale + shift.y)
            }
            return GestureRecognizer.normalize(raw)!
        }
        let circle: (CGFloat) -> CGPoint = { CGPoint(x: cos($0 * 2 * .pi) * 100, y: sin($0 * 2 * .pi) * 100) }
        let line: (CGFloat) -> CGPoint = { CGPoint(x: $0 * 200, y: 0) }
        let back: (CGFloat) -> CGPoint = { CGPoint(x: -$0 * 200, y: 0) }
        let vee: (CGFloat) -> CGPoint = { $0 < 0.5 ? CGPoint(x: $0 * 200, y: $0 * 300) : CGPoint(x: $0 * 200, y: (1 - $0) * 300) }
        let ell: (CGFloat) -> CGPoint = { $0 < 0.5 ? CGPoint(x: 0, y: $0 * 300) : CGPoint(x: ($0 - 0.5) * 300, y: 150) }
        let named: [(String, (CGFloat) -> CGPoint)] = [("circle", circle), ("line", line), ("back", back), ("vee", vee), ("ell", ell)]
        let gestures = named.map { (id: $0.0, samples: [shape($0.1), shape($0.1, wobble: 3), shape($0.1, wobble: 5, scale: 0.6)]) }
        var failures: [String] = []
        for (name, make) in named {
            // Drawn again: a different size, somewhere else, with an unsteady hand.
            let attempt = shape(make, wobble: 6, scale: 1.7, shift: CGPoint(x: 400, y: -120))
            let found = GestureRecognizer.match(attempt, in: gestures)
            if found?.id != name { failures.append("\(name) read as \(found?.id ?? "nothing")") }
        }
        // A "C" as it is drawn in the open: tilted, unsteady, with a tail where ⌘ went down early and came up late.
        let cee: (CGFloat) -> CGPoint = { CGPoint(x: cos(0.9 + $0 * 4.6) * 100, y: -sin(0.9 + $0 * 4.6) * 100) }
        let trained = (id: "cee", samples: [shape(cee), shape(cee, wobble: 3), shape(cee, wobble: 4, scale: 0.7)])
        let sloppy: [CGPoint] = {
            var raw = (0..<8).map { CGPoint(x: 150 - CGFloat($0) * 9, y: -120 + CGFloat($0) * 5) }
            raw += (0...60).map { step -> CGPoint in
                let t = CGFloat(step) / 60, p = cee(t * 0.93 + 0.02), tilt: CGFloat = 0.25
                return CGPoint(x: (p.x * cos(tilt) - p.y * sin(tilt)) * 1.9 + sin(t * 29) * 9, y: (p.x * sin(tilt) + p.y * cos(tilt)) * 1.6 + cos(t * 17) * 9)
            }
            raw += (1..<7).map { CGPoint(x: raw[raw.count - 1].x + CGFloat($0) * 7, y: raw[raw.count - 1].y - CGFloat($0) * 6) }
            return GestureRecognizer.normalize(raw)!
        }()
        let all = gestures + [trained]
        if GestureRecognizer.match(sloppy, in: all)?.id != "cee" {
            failures.append("sloppy C scored \(String(format: "%.2f", GestureRecognizer.score(sloppy, against: trained.samples)))")
        }
        for (name, make) in named where GestureRecognizer.match(shape(make, wobble: 6, scale: 1.7), in: all)?.id != name {
            failures.append("\(name) lost beside the C")
        }
        let scribble = shape({ CGPoint(x: sin($0 * 19) * 100, y: cos($0 * 7) * 60 + $0 * 40) })
        if let wrong = GestureRecognizer.match(scribble, in: gestures) { failures.append("scribble read as \(wrong.id)") }
        NSLog("gesture-selftest: %@ %@", failures.isEmpty ? "PASS" : "FAIL", failures.joined(separator: "; "))
    }
}

/// `--gesture-eval`: draws the user's own first gesture many times over, each a little differently, and counts
/// how often the old rule and the new one recognise it, and how often other shapes are mistaken for it.
extension GestureSelfTest {
    @MainActor static func evaluate() {
        guard let gesture = GestureStore.shared.gestures.first else { NSLog("gesture-eval: no gestures"); return }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func random(_ range: ClosedRange<CGFloat>) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + CGFloat(Double(seed >> 11) / Double(1 << 53)) * (range.upperBound - range.lowerBound)
        }
        func plain(_ a: [CGPoint], _ b: [CGPoint]) -> Double {
            max(0, 1 - Double(zip(a, b).reduce(CGFloat(0)) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) } / CGFloat(a.count)) / 0.5)
        }
        /// One more go at a shape, as a hand would make it: tilted, squashed, wobbly, cut short or with tails.
        func attempt(_ base: [CGPoint], amount: CGFloat) -> [CGPoint] {
            let tilt = random(-0.32...0.32) * amount, sx = 1 + random(-0.22...0.28) * amount, sy = 1 + random(-0.22...0.28) * amount
            let wobble = random(0...0.05) * amount, f1 = random(2...5), f2 = random(2...5), p1 = random(0...6), p2 = random(0...6)
            let cutHead = Int(random(0...5) * amount), cutTail = Int(random(0...5) * amount)
            var points = Array(base[cutHead..<(base.count - cutTail)]).enumerated().map { index, p -> CGPoint in
                let t = CGFloat(index) / CGFloat(base.count)
                let x = p.x * sx, y = p.y * sy
                return CGPoint(x: x * cos(tilt) - y * sin(tilt) + sin(t * f1 * 2 + p1) * wobble, y: x * sin(tilt) + y * cos(tilt) + cos(t * f2 * 2 + p2) * wobble)
            }
            if random(0...1) < 0.6 * amount {   // ⌘ went down early
                let length = random(0.05...0.3), angle = random(0...6.28)
                points.insert(contentsOf: (1...5).reversed().map { CGPoint(x: points[0].x + cos(angle) * length * CGFloat($0) / 5, y: points[0].y + sin(angle) * length * CGFloat($0) / 5) }, at: 0)
            }
            if random(0...1) < 0.6 * amount {   // ⌘ came up late
                let length = random(0.05...0.3), angle = random(0...6.28), end = points[points.count - 1]
                points += (1...5).map { CGPoint(x: end.x + cos(angle) * length * CGFloat($0) / 5, y: end.y + sin(angle) * length * CGFloat($0) / 5) }
            }
            return GestureRecognizer.normalize(points) ?? base
        }
        let own = [(id: gesture.id, samples: gesture.samples)]
        var oldHits = 0, newHits = 0
        let tries = 300
        for index in 0..<tries {
            let drawing = attempt(gesture.samples[index % gesture.samples.count], amount: 1)
            if (gesture.samples.map { plain(drawing, $0) }.max() ?? 0) >= 0.80 { oldHits += 1 }
            if GestureRecognizer.match(drawing, in: own) != nil { newHits += 1 }
        }
        // Shapes that are not this gesture.
        func make(_ f: (CGFloat) -> CGPoint) -> [CGPoint] { GestureRecognizer.normalize((0...60).map { f(CGFloat($0) / 60) })! }
        let first = gesture.samples[0]
        let others: [(String, [CGPoint])] = [
            ("circle", make { CGPoint(x: cos($0 * 6.283), y: sin($0 * 6.283)) }),
            ("line right", make { CGPoint(x: $0, y: 0) }), ("line left", make { CGPoint(x: -$0, y: 0) }),
            ("line down", make { CGPoint(x: 0, y: $0) }), ("line up", make { CGPoint(x: 0, y: -$0) }),
            ("diagonal", make { CGPoint(x: $0, y: $0) }),
            ("S", make { CGPoint(x: sin($0 * 6.283) * 0.5, y: $0 * 1.4) }),
            ("V", make { CGPoint(x: $0, y: $0 < 0.5 ? $0 * 2 : (1 - $0) * 2) }),
            ("zigzag", make { CGPoint(x: $0 * 2, y: abs(($0 * 4).truncatingRemainder(dividingBy: 2) - 1)) }),
            ("scribble", make { CGPoint(x: sin($0 * 19), y: cos($0 * 7) * 0.6 + $0 * 0.4) }),
            ("same shape, drawn backwards", Array(first.reversed())),
            ("same shape, quarter turn", first.map { CGPoint(x: -$0.y, y: $0.x) }),
            ("same shape, mirrored", GestureRecognizer.normalize(first.map { CGPoint(x: -$0.x, y: $0.y) })!),
        ]
        var wrong: [String] = []
        var falseHits = 0, falseTries = 0
        for (name, shape) in others {
            var hits = 0
            for _ in 0..<30 {
                falseTries += 1
                if GestureRecognizer.match(attempt(shape, amount: 0.7), in: own) != nil { hits += 1 }
            }
            falseHits += hits
            if hits > 0 { wrong.append("\(name) \(hits)/30") }
        }
        NSLog("gesture-eval: own shape recognised old %d/%d new %d/%d; other shapes mistaken %d/%d %@", oldHits, tries, newHits, tries, falseHits, falseTries, wrong.joined(separator: ", "))
    }
}
