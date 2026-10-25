import SwiftUI

/// The notch outline: square shoulders that curve out into the menu bar at the top, and rounded corners at the bottom,
/// like the camera housing it grows out of. Both radii animate, so it opens smoothly from the resting strip.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let top = min(topRadius, rect.width / 4, rect.height / 2)
        let bottom = min(bottomRadius, (rect.width - top * 2) / 2, rect.height - top)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top, y: rect.minY + top), control: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + top, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top + bottom, y: rect.maxY), control: CGPoint(x: rect.minX + top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom), control: CGPoint(x: rect.maxX - top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// A pill's outline: four round corners and no flare at the top. Only `bottomRadius` is used, so the same two animated
/// radii the notch shape takes drive both.
struct PillShape: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(radius, rect.height / 2, rect.width / 2), style: .continuous)
    }
}

/// The notch shape on a display with a camera housing, the pill shape on one without.
struct NotchOutline: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var isPill = false

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        isPill ? PillShape(radius: bottomRadius).path(in: rect) : NotchShape(topRadius: topRadius, bottomRadius: bottomRadius).path(in: rect)
    }
}

/// The one set of measurements every part of the open notch is laid out with, so spacing is the same everywhere.
enum NotchLayout {
    /// The open notch's top corner radius: the curved shoulders the side walls start after.
    static let shoulder: CGFloat = 14
    /// The margin between the notch's walls and everything inside it, on every side.
    static let edge: CGFloat = 14
    /// Content's distance from the shape's outer frame: past the shoulder, then the margin.
    static let sideInset: CGFloat = shoulder + edge
    /// The space between cards, and between groups of controls.
    static let gap: CGFloat = 10
    /// The space inside a card, on every side.
    static let cardPadding: CGFloat = 12
    /// Card corners, concentric with the notch's bottom corners at `edge` inside them.
    static let cardRadius: CGFloat = 18
}

/// A soft panel inside the dashboard.
struct NotchCard<Content: View>: View {
    var padding: CGFloat = NotchLayout.cardPadding
    var tint: Color?
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(tint.map { AnyShapeStyle($0.opacity(0.14)) } ?? AnyShapeStyle(Color.primary.opacity(0.055)))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.07), lineWidth: 1))
            }
    }
}

/// Small caps heading used across modules.
struct NotchHeading: View {
    let text: LocalizedStringKey
    var trailing: AnyView?

    init(_ text: LocalizedStringKey, trailing: AnyView? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(text).font(.system(size: 10.5, weight: .semibold)).textCase(.uppercase).tracking(0.6)
                .foregroundStyle(.primary.opacity(0.5))
            Spacer(minLength: 4)
            if let trailing { trailing }
        }
    }
}

/// A round icon button in the notch's style.
struct NotchIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 28
    var tint: Color = .primary
    var filled = false
    var identifier: String?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(filled ? (tint == .primary ? scheme.notchInverse : .white) : tint)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.16 : 0.08))))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressStyle())
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "notch-button-" + label)
    }
}

/// Shrinks a little while pressed.
struct NotchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A capsule button with a label, for the main action in a module.
struct NotchPillButton: View {
    let title: String
    var symbol: String?
    var tint: Color = .primary
    var prominent = false
    var identifier: String?
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    /// Colored labels darken a little on light glass so they stay readable.
    private var readableTint: Color { scheme == .light && tint != .primary ? tint.mix(with: .black, by: 0.35) : tint }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(prominent ? (tint == .primary ? scheme.notchInverse : .white) : readableTint)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(prominent ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(scheme == .light ? 0.16 : 0.14))))
            .contentShape(Capsule())
        }
        .buttonStyle(NotchPressStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier ?? "notch-pill-" + title)
    }
}

/// A progress ring with a symbol or text in the middle.
struct NotchRing<Center: View>: View {
    let progress: Double
    let tint: Color
    var lineWidth: CGFloat = 6
    @ViewBuilder var center: Center

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.5), value: progress)
            // Past the goal, a second lap in a brighter tone.
            if progress > 1 {
                Circle()
                    .trim(from: 0, to: min(progress - 1, 1))
                    .stroke(tint.mix(with: .white, by: 0.35), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            center
        }
    }
}

/// Album art, or the playing app's icon, or a music note.
struct NotchArtwork: View {
    var size: CGFloat
    var corner: CGFloat = 8
    private let media = NowPlayingService.shared

    var body: some View {
        Group {
            if let artwork = media.artwork {
                // Letterbox bars baked into the picture are trimmed and the rest is cropped to a square.
                Image(nsImage: DockArtCache.art(for: artwork)?.square ?? artwork).resizable().aspectRatio(contentMode: .fill)
            } else if let icon = media.playerIcon {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).padding(size * 0.08)
            } else {
                Image(systemName: "music.note").font(.system(size: size * 0.45)).foregroundStyle(.primary.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.08))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The audio visualizer: bars or a filled spectrum, from `AudioSpectrum`.
struct NotchVisualizer: View {
    var style: NotchVisualizerStyle
    var barCount = 5
    var tint: Color
    private let spectrum = AudioSpectrum.shared

    var body: some View {
        Group {
            switch style {
            case .bars, .off: bars
            case .spectrum: curve
            }
        }
        .onAppear { spectrum.attach() }
        .onDisappear { spectrum.detach() }
        .accessibilityHidden(true)
    }

    private var bars: some View {
        GeometryReader { proxy in
            let levels = Self.resample(spectrum.bands, to: barCount)
            let spacing = max(proxy.size.width / CGFloat(barCount) * 0.28, 1.5)
            let width = (proxy.size.width - spacing * CGFloat(barCount - 1)) / CGFloat(barCount)
            HStack(alignment: .center, spacing: spacing) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: max(width, 1), height: max(proxy.size.height * CGFloat(levels[index]), width))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private var curve: some View {
        GeometryReader { proxy in
            let levels = spectrum.bands
            let path = Path { path in
                let step = proxy.size.width / CGFloat(max(levels.count - 1, 1))
                path.move(to: CGPoint(x: 0, y: proxy.size.height))
                var previous = CGPoint(x: 0, y: proxy.size.height * (1 - CGFloat(levels.first ?? 0)))
                path.addLine(to: previous)
                for index in levels.indices.dropFirst() {
                    let point = CGPoint(x: CGFloat(index) * step, y: proxy.size.height * (1 - CGFloat(levels[index])))
                    let mid = CGPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
                    path.addQuadCurve(to: mid, control: previous)
                    previous = point
                }
                path.addLine(to: previous)
                path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height))
                path.closeSubpath()
            }
            path.fill(LinearGradient(colors: [tint, tint.opacity(0.15)], startPoint: .top, endPoint: .bottom))
        }
    }

    /// Averages the 24 bands into `count` bars, weighting the bass less so the bars move evenly.
    static func resample(_ bands: [Float], to count: Int) -> [Float] {
        guard count > 0, !bands.isEmpty else { return [] }
        let chunk = Double(bands.count) / Double(count)
        return (0..<count).map { index in
            let start = Int(Double(index) * chunk), end = max(Int(Double(index + 1) * chunk), start + 1)
            let slice = bands[start..<min(end, bands.count)]
            return min(slice.reduce(0, +) / Float(slice.count) * 1.1, 1)
        }
    }
}

/// A one-line label that scrolls slowly when it doesn't fit.
struct NotchMarquee: View {
    let text: String
    var font: Font = .system(size: 13, weight: .semibold)
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let overflow = textWidth - proxy.size.width
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: overflow <= 0)) { context in
                let travel = overflow + 40
                let period = max(Double(travel) / 22, 1) + 3
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period * 2)
                let progress = overflow > 0 ? max(0, min((phase < period ? phase : period * 2 - phase) - 1.5, period - 3) / (period - 3)) : 0
                Text(text).font(font).lineLimit(1).fixedSize()
                    .background(GeometryReader { inner in Color.clear.onAppear { textWidth = inner.size.width }
                        .onChange(of: text) { _, _ in textWidth = inner.size.width } })
                    .offset(x: -CGFloat(progress) * max(overflow, 0))
            }
            .frame(width: proxy.size.width, alignment: .leading)
            .clipped()
            .mask(LinearGradient(stops: overflow > 0 ? [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                                        .init(color: .black, location: 0.92), .init(color: .clear, location: 1)]
                                 : [.init(color: .black, location: 0), .init(color: .black, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .frame(height: 18)
        .accessibilityLabel(text)
    }
}

/// Shown where a module needs a permission or setup before it can work.
struct NotchEmptyState: View {
    let symbol: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .medium)).foregroundStyle(.primary.opacity(0.5))
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(message).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                NotchPillButton(title: actionTitle, tint: .primary, prominent: true, action: action).padding(.top, 4)
            }
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A text field styled for the black notch, which tells the controller while it is being typed in.
struct NotchTextField: View {
    let prompt: String
    @Binding var text: String
    var identifier: String
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(.primary.opacity(0.35)))
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(focused ? 0.12 : 0.07)))
            .focused($focused)
            .onSubmit(onSubmit)
            .onChange(of: focused) { _, value in NotchController.shared.isEditing = value }
            .accessibilityLabel(prompt)
            .accessibilityIdentifier(identifier)
    }
}
