import SwiftUI

// MARK: - Presets and snippets

enum WDCSSLibrary {
    struct Preset { let name: String; let html: String; let css: String }

    static let presets: [Preset] = [
        Preset(name: "Card with hover", html: WDCSSDefaults.html, css: WDCSSDefaults.css),
        Preset(name: "Loading spinner", html: "<div class=\"spinner\" role=\"status\" aria-label=\"Loading\"></div>", css: """
        body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #0f172a; }
        .spinner {
          width: 56px; aspect-ratio: 1; border-radius: 50%;
          border: 6px solid #334155; border-top-color: #38bdf8;
          animation: spin 0.9s linear infinite;
        }
        @keyframes spin { to { rotate: 360deg; } }
        @media (prefers-reduced-motion: reduce) { .spinner { animation-duration: 3s; } }
        """),
        Preset(name: "Toggle button states", html: "<button class=\"toggle\" aria-pressed=\"false\" onclick=\"this.setAttribute('aria-pressed', this.getAttribute('aria-pressed') !== 'true')\">Notifications</button>", css: """
        body { margin: 0; min-height: 100vh; display: grid; place-items: center; font-family: system-ui; }
        .toggle {
          padding: 0.7rem 1.2rem; border-radius: 999px; border: 2px solid #4f46e5;
          background: white; color: #4f46e5; font: 600 1rem system-ui; cursor: pointer;
          transition: background 0.25s, color 0.25s, transform 0.15s;
          &[aria-pressed="true"] { background: #4f46e5; color: white; }
          &:active { transform: scale(0.96); }
          &:focus-visible { outline: 3px solid #a5b4fc; outline-offset: 3px; }
        }
        """),
        Preset(name: "Responsive card grid", html: "<ul class=\"grid\"><li>One</li><li>Two</li><li>Three</li><li>Four</li><li>Five</li></ul>", css: """
        body { margin: 1rem; font-family: system-ui; }
        .grid {
          list-style: none; margin: 0; padding: 0; display: grid; gap: 1rem;
          grid-template-columns: repeat(auto-fit, minmax(120px, 1fr));
          li { padding: 1.5rem; text-align: center; border-radius: 0.75rem; background: #e0e7ff; color: #3730a3; font-weight: 600; }
        }
        """),
        Preset(name: "Dark mode with light-dark()", html: "<main><h1>Hello</h1><p>Switch your Mac between light and dark.</p></main>", css: """
        :root { color-scheme: light dark; }
        body {
          margin: 0; min-height: 100vh; display: grid; place-content: center; text-align: center; font-family: system-ui;
          background: light-dark(#ffffff, #111827);
          color: light-dark(#111827, #f9fafb);
        }
        """),
    ]

    struct Snippet { let name: String; let code: String }

    static let snippets: [Snippet] = [
        Snippet(name: "Nesting", code: ".card {\n  padding: 1rem;\n\n  &:hover { background: #eef; }\n  .title { font-weight: 700; }\n  @media (width < 600px) { padding: 0.5rem; }\n}\n"),
        Snippet(name: "Transition", code: "transition: transform 0.3s var(--ease, ease), opacity 0.3s;\n"),
        Snippet(name: "Keyframes: fade in", code: "@keyframes fade-in {\n  from { opacity: 0; translate: 0 8px; }\n  to { opacity: 1; translate: 0 0; }\n}\n.fade-in { animation: fade-in 0.5s var(--ease, ease-out) both; }\n"),
        Snippet(name: "Keyframes: pulse", code: "@keyframes pulse {\n  50% { scale: 1.08; }\n}\n.pulse { animation: pulse 1.4s ease-in-out infinite; }\n"),
        Snippet(name: "Keyframes: shake", code: "@keyframes shake {\n  20%, 60% { translate: -6px 0; }\n  40%, 80% { translate: 6px 0; }\n}\n.shake { animation: shake 0.4s; }\n"),
        Snippet(name: "@starting-style entry", code: ".toast {\n  transition: opacity 0.3s, translate 0.3s;\n  @starting-style { opacity: 0; translate: 0 12px; }\n}\n"),
        Snippet(name: "Container query", code: ".wrapper { container-type: inline-size; }\n@container (width > 400px) {\n  .card { display: flex; gap: 1rem; }\n}\n"),
        Snippet(name: ":has() parent selector", code: "label:has(input:invalid) { color: crimson; }\n.card:has(img) { padding: 0; }\n"),
        Snippet(name: "color-mix()", code: ".btn:hover { background: color-mix(in oklch, var(--accent) 85%, black); }\n"),
        Snippet(name: "@layer order", code: "@layer reset, base, components, utilities;\n@layer base { body { font-family: system-ui; } }\n"),
        Snippet(name: "Respect reduced motion", code: "@media (prefers-reduced-motion: reduce) {\n  *, *::before, *::after { animation-duration: 0.01ms !important; transition-duration: 0.01ms !important; }\n}\n"),
    ]
}

// MARK: - Playground

struct WDPlayground: View {
    @Bindable var model: WDCSSModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var editing: Pane = .css
    @State private var width: PreviewWidth = .fit
    @State private var handle = WDEditorHandle()

    enum Pane: String { case html, css }
    enum PreviewWidth: Hashable { case fit, tablet, phone
        var points: CGFloat? { switch self { case .fit: nil; case .tablet: 768; case .phone: 375 } }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                WDSegmented(options: [(Pane.css, "CSS"), (.html, "HTML")], selection: $editing, identifier: "css-pane")
                Menu {
                    ForEach(WDCSSLibrary.snippets, id: \.name) { s in
                        Button(s.name) { editing = .css; handle.insert(s.code) }
                    }
                } label: { Label("Snippets", systemImage: "text.badge.plus") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("css-snippets")
                Menu {
                    ForEach(WDCSSLibrary.presets, id: \.name) { p in
                        Button(p.name) { model.state.html = p.html; model.state.css = p.css }
                    }
                } label: { Label("Examples", systemImage: "square.stack") }
                .menuStyle(.button).buttonStyle(WDChipStyle()).fixedSize().accessibilityIdentifier("css-examples")
                Spacer(minLength: 4)
                WDSegmented(options: [(PreviewWidth.fit, "Fit"), (.tablet, "768"), (.phone, "375")], selection: $width, identifier: "css-width")
                WDIconButton(symbol: "doc.on.doc", label: "Copy CSS") { wdCopy(model.state.css, navigation, message: "CSS copied") }
                WDIconButton(symbol: "arrow.counterclockwise", label: "Reset Playground") {
                    model.state.html = WDCSSDefaults.html; model.state.css = WDCSSDefaults.css
                }
            }
            HStack(spacing: 8) {
                editor
                preview
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var editor: some View {
        Group {
            if editing == .css {
                WDCodeEditor(text: $model.state.css, language: .css, handle: handle, identifier: "css-editor")
            } else {
                WDCodeEditor(text: $model.state.html, language: .html, handle: handle, identifier: "html-editor")
            }
        }
        .id(editing)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .frame(maxWidth: .infinity)
    }

    private var preview: some View {
        GeometryReader { geo in
            let w = width.points.map { min($0, geo.size.width) } ?? geo.size.width
            ZStack {
                Color.white
                WDWebView(html: model.previewDocument(), allowScripts: false, identifier: "css-preview")
                    .frame(width: w)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Easing editor

struct WDEasing: Equatable {
    var x1 = 0.34, y1 = 1.56, x2 = 0.64, y2 = 1.0

    static let presets: [(String, WDEasing)] = [
        ("linear", WDEasing(x1: 0, y1: 0, x2: 1, y2: 1)),
        ("ease", WDEasing(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)),
        ("ease-in", WDEasing(x1: 0.42, y1: 0, x2: 1, y2: 1)),
        ("ease-out", WDEasing(x1: 0, y1: 0, x2: 0.58, y2: 1)),
        ("ease-in-out", WDEasing(x1: 0.42, y1: 0, x2: 0.58, y2: 1)),
        ("out-quint", WDEasing(x1: 0.22, y1: 1, x2: 0.36, y2: 1)),
        ("out-expo", WDEasing(x1: 0.16, y1: 1, x2: 0.3, y2: 1)),
        ("in-out-cubic", WDEasing(x1: 0.65, y1: 0, x2: 0.35, y2: 1)),
        ("out-back", WDEasing(x1: 0.34, y1: 1.56, x2: 0.64, y2: 1)),
        ("in-back", WDEasing(x1: 0.36, y1: 0, x2: 0.66, y2: -0.56)),
        ("snappy", WDEasing(x1: 0.2, y1: 0.9, x2: 0.1, y2: 1)),
    ]

    var css: String {
        func f(_ v: Double) -> String { WDColor.trim(v, 3) }
        if self == WDEasing.presets[0].1 { return "linear" }
        return "cubic-bezier(\(f(x1)), \(f(y1)), \(f(x2)), \(f(y2)))"
    }

    /// Progress (y) for time (x) along the curve, solving the Bézier by bisection.
    func value(at x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * x1 + 3 * (1 - t) * t * t * x2 + t * t * t }
        func by(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * y1 + 3 * (1 - t) * t * t * y2 + t * t * t }
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if bx(mid) < x { lo = mid } else { hi = mid }
        }
        return by((lo + hi) / 2)
    }
}

/// A damped spring turned into CSS `linear()` points.
struct WDSpring: Equatable {
    var bounce = 0.35      // 0 = no overshoot, 1 = very springy
    var duration = 0.8

    var damping: Double { 1 - min(max(bounce, 0), 0.95) * 0.9 }   // damping ratio

    func value(at u: Double) -> Double {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let z = damping
        let w0 = 4.6 / (z * 0.55)       // settles by about u = 0.55 of the span, then eases to rest
        let t = u
        if z >= 0.999 { return 1 - (1 + w0 * t) * exp(-w0 * t) }
        let wd = w0 * sqrt(1 - z * z)
        return 1 - exp(-z * w0 * t) * (cos(wd * t) + z * w0 / wd * sin(wd * t))
    }

    var css: String {
        let n = 28
        let points = (0...n).map { i -> String in
            let v = i == n ? 1.0 : value(at: Double(i) / Double(n))
            return WDColor.trim(v, 3)
        }
        return "linear(" + points.joined(separator: ", ") + ")"
    }
}

struct WDEasingEditor: View {
    @Bindable var model: WDCSSModel
    @Environment(LauncherNavigation.self) private var navigation
    @State private var mode: Mode = .bezier
    @State private var bezier = WDEasing()
    @State private var spring = WDSpring()
    @State private var duration = 0.8
    enum Mode: String { case bezier, spring }

    private func value(_ u: Double) -> Double { mode == .bezier ? bezier.value(at: u) : spring.value(at: u) }
    private var cssValue: String { mode == .bezier ? bezier.css : spring.css }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 8) {
                WDSegmented(options: [(Mode.bezier, "Cubic Bézier"), (.spring, "Spring / bounce")], selection: $mode, identifier: "ease-mode")
                if mode == .bezier {
                    WDBezierCanvas(easing: $bezier).frame(width: 210, height: 210)
                } else {
                    WDSpringCanvas(spring: spring).frame(width: 210, height: 210)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                WDEasingPreview(value: value, duration: duration)
                    .frame(height: 58)
                HStack(spacing: 8) {
                    WDLabel("Duration")
                    Slider(value: $duration, in: 0.2...2.0).frame(maxWidth: 160).accessibilityIdentifier("ease-duration")
                    Text(String(format: "%.1fs", duration)).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                }
                if mode == .bezier {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(WDEasing.presets, id: \.0) { name, e in
                                Button(name) { bezier = e }
                                    .buttonStyle(WDChipStyle(prominent: bezier == e))
                                    .accessibilityIdentifier("ease-preset-" + name)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                } else {
                    HStack(spacing: 8) {
                        WDLabel("Bounce")
                        Slider(value: $spring.bounce, in: 0...0.95).frame(maxWidth: 160).accessibilityIdentifier("ease-bounce")
                        Text(WDColor.trim(spring.bounce, 2)).font(.system(size: 11, design: .monospaced)).foregroundStyle(WDStyle.secondary)
                    }
                }
                WDCodeBlock(text: "transition-timing-function: \(cssValue);", language: .css, maxHeight: 74)
                    .accessibilityIdentifier("ease-output")
                HStack(spacing: 6) {
                    WDButton(title: "Use in Playground", symbol: "arrow.right.circle", prominent: true, id: "ease-apply") {
                        model.setRootVariable("--ease", cssValue)
                        model.state.easing = cssValue
                        navigation.show("Set --ease in the playground. Use transition: … var(--ease).")
                    }
                    WDButton(title: "Copy", symbol: "doc.on.doc", id: "ease-copy") { wdCopy(cssValue, navigation, message: "Easing copied") }
                }
                if mode == .spring {
                    Text("linear() is a modern CSS easing: it can describe springs and bounces that cubic-bezier can't.")
                        .font(.system(size: 10.5)).foregroundStyle(WDStyle.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct WDEasingPreview: View {
    let value: (Double) -> Double
    let duration: Double

    var body: some View {
        TimelineView(.animation) { timeline in
            let span = duration + 0.6
            let t = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: span)
            let u = min(t / duration, 1)
            GeometryReader { geo in
                let travel = geo.size.width - 34
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08)).frame(height: 4).padding(.horizontal, 17)
                    Circle().fill(WDStyle.accent.gradient).frame(width: 30, height: 30)
                        .offset(x: 2 + travel * value(u))
                        .scaleEffect(1 + 0.0 * u)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 6)
        .background(WDStyle.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75))
        .accessibilityHidden(true)
    }
}

struct WDBezierCanvas: View {
    @Binding var easing: WDEasing
    private let yMin = -0.6, yMax = 1.6

    var body: some View {
        GeometryReader { geo in draw(geo.size) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Easing curve editor")
        .accessibilityValue(easing.css)
        .accessibilityIdentifier("ease-canvas")
    }

    private func draw(_ size: CGSize) -> some View {
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: 14 + x * (size.width - 28), y: size.height - 14 - (y - yMin) / (yMax - yMin) * (size.height - 28))
            }
            func unpoint(_ p: CGPoint) -> (Double, Double) {
                (min(max((p.x - 14) / (size.width - 28), 0), 1),
                 min(max(yMin + (size.height - 14 - p.y) / (size.height - 28) * (yMax - yMin), -1), 2))
            }
            return ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WDStyle.cardFill)
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75)
                // The 0 and 1 guides.
                Path { p in
                    p.move(to: point(0, 0)); p.addLine(to: point(1, 0))
                    p.move(to: point(0, 1)); p.addLine(to: point(1, 1))
                    p.move(to: point(0, 0)); p.addLine(to: point(0, 1))
                    p.move(to: point(1, 0)); p.addLine(to: point(1, 1))
                }.stroke(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                // Handles' tethers.
                Path { p in
                    p.move(to: point(0, 0)); p.addLine(to: point(easing.x1, easing.y1))
                    p.move(to: point(1, 1)); p.addLine(to: point(easing.x2, easing.y2))
                }.stroke(WDStyle.secondary.opacity(0.7), lineWidth: 1.5)
                Path { p in
                    p.move(to: point(0, 0))
                    p.addCurve(to: point(1, 1), control1: point(easing.x1, easing.y1), control2: point(easing.x2, easing.y2))
                }.stroke(WDStyle.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                handle(point(easing.x1, easing.y1)).gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("bezier")).onChanged { v in
                    let (x, y) = unpoint(v.location); easing.x1 = x; easing.y1 = y
                })
                handle(point(easing.x2, easing.y2)).gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("bezier")).onChanged { v in
                    let (x, y) = unpoint(v.location); easing.x2 = x; easing.y2 = y
                })
            }
            .coordinateSpace(name: "bezier")
    }

    private func handle(_ p: CGPoint) -> some View {
        Circle().fill(Color.white).overlay(Circle().strokeBorder(WDStyle.accent, lineWidth: 3))
            .frame(width: 18, height: 18).position(p).shadow(radius: 1.5)
    }
}

struct WDSpringCanvas: View {
    let spring: WDSpring
    var body: some View {
        GeometryReader { geo in draw(geo.size) }
        .accessibilityHidden(true)
    }

    private func draw(_ size: CGSize) -> some View {
            let yMin = -0.1, yMax = 1.6
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: 14 + x * (size.width - 28), y: size.height - 14 - (y - yMin) / (yMax - yMin) * (size.height - 28))
            }
            return ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WDStyle.cardFill)
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WDStyle.cardStroke, lineWidth: 0.75)
                Path { p in
                    p.move(to: point(0, 0)); p.addLine(to: point(1, 0))
                    p.move(to: point(0, 1)); p.addLine(to: point(1, 1))
                }.stroke(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                Path { p in
                    p.move(to: point(0, 0))
                    for i in 1...120 { let u = Double(i) / 120; p.addLine(to: point(u, spring.value(at: u))) }
                }.stroke(WDStyle.accent, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
            }
    }
}
