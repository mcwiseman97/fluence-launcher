import SwiftUI

/// Everything inside the notch window: the black shape at its current size, and the strip, peek or dashboard in it.
struct NotchRootView: View {
    @Environment(\.notchController) private var injected
    private var controller: NotchController { injected ?? NotchController.shared }
    private let activities = NotchActivityCenter.shared
    private let prefs = NotchPreferences.shared
    @State private var shelfTargeted = false
    /// Read so the notch repaints the moment the theme changes in Settings.
    @AppStorage(FluenceTheme.storageKey) private var appTheme = ThemeID.current.rawValue

    var body: some View {
        let presentation = controller.presentation
        let size = controller.shapeSize(for: presentation)
        let notchHeight = controller.metrics?.notchSize.height ?? 32
        let expanded = presentation == .expanded
        let visible = presentation != .hidden && (presentation != .collapsed || controller.collapsedShapeVisible)
        let theme = prefs.data.theme
        let scheme = theme.contentScheme(system: NotchSystemAppearance.shared.scheme)
        let isPill = controller.metrics?.isPill ?? false
        let topOffset = controller.metrics?.topOffset ?? 0
        let topRadius: CGFloat = isPill ? 0 : (expanded ? NotchLayout.shoulder : (presentation == .peek ? 10 : 6))
        let bottomRadius: CGFloat = isPill ? (expanded ? 30 : (presentation == .peek ? 24 : size.height / 2))
                                           : (expanded ? NotchLayout.cardRadius + NotchLayout.edge : (presentation == .peek ? 22 : 12))
        let outline = NotchOutline(topRadius: topRadius, bottomRadius: bottomRadius, isPill: isPill)
        // The black band: the whole strip when resting, the strip row in a peek, the header when open.
        let band: CGFloat = switch presentation {
        case .expanded: NotchDashboardShell.headerHeight(notchHeight: notchHeight, isPill: isPill)
        case .peek: notchHeight
        default: size.height
        }
        ZStack(alignment: .top) {
            Color.clear
            ZStack(alignment: .top) {
                // At rest the notch is plain black with no shadow or glass edge, so it matches the camera housing exactly.
                NotchSurface(theme: theme, tint: prefs.data.glassTint, scheme: scheme,
                             topRadius: topRadius, bottomRadius: bottomRadius, bandHeight: band, size: size,
                             blackCover: presentation == .collapsed ? 1 : 0,
                             dockGlass: appTheme == ThemeID.dockGlass.rawValue, isPill: isPill)
                    .shadow(color: .black.opacity(presentation == .collapsed ? 0 : (expanded ? 0.5 : 0.25)),
                            radius: presentation == .collapsed ? 0 : (expanded ? 24 : 6), y: expanded ? 12 : (presentation == .collapsed ? 0 : 2))
                content(presentation, notchHeight: notchHeight, isPill: isPill)
                    .shadow(color: Self.textLift, radius: 1.5, y: 0.5)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipShape(outline)
                if controller.alignmentPreview, presentation == .collapsed {
                    outline
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .opacity(visible ? 1 : 0)
            .contentShape(isPill ? NotchOutline(topRadius: 0, bottomRadius: 14, isPill: true) : NotchOutline(topRadius: 6, bottomRadius: 12))
            .onTapGesture { if presentation != .expanded { controller.expand(takeKeyboard: true) } }
            // Files dropped on the notch go on the Shelf, the same one the Dock widget and shake-to-open use.
            .onDrop(of: [.fileURL], isTargeted: $shelfTargeted) { providers in
                ShelfDrop.accept(providers)
                return true
            }
            .overlay {
                if shelfTargeted {
                    outline
                        .stroke(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("notch-shape")
            .accessibilityLabel(Text("Fluence Notch"))
            .padding(.top, topOffset)
            if expanded {
                NotchNavigationPill()
                    .offset(y: topOffset + size.height + NotchMetrics.pillGap)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -14)).animation(FluenceMotion.open.delay(0.06)),
                                            removal: .opacity.animation(FluenceMotion.exit)))
            }
        }
        .frame(width: NotchMetrics.canvasSize.width, height: NotchMetrics.canvasSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        .environment(\.notchContentScheme, scheme)
        .foregroundStyle(.white)
    }

    /// A soft shadow that lifts text and glyphs off bright backgrounds without muddying the glass.
    private static let textLift = Color.black.opacity(0.4)

    @ViewBuilder
    private func content(_ presentation: NotchPresentation, notchHeight: CGFloat, isPill: Bool) -> some View {
        switch presentation {
        case .hidden:
            EmptyView()
        case .collapsed:
            Group {
                if isPill { NotchPillView(pillHeight: notchHeight) } else { NotchStripView(notchHeight: notchHeight) }
            }
                // Gone at once when the notch opens, so the wings never sit on top of the open dashboard.
                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(FluenceMotion.exit)))
        case .peek:
            VStack(spacing: 0) {
                // The peek's own row already shows the call, the build or the track in full, so the compact wings
                // step aside instead of repeating it in miniature above.
                if isPill {
                    NotchPillView(pillHeight: notchHeight).frame(height: notchHeight)
                } else {
                    NotchStripView(notchHeight: notchHeight, showsActivity: !NotchPeekView.showsLiveContent)
                }
                NotchPeekView()
                    .frame(height: NotchMetrics.peekHeight)
                    .notchContent()
            }
            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                                    removal: .opacity.animation(FluenceMotion.exit)))
        case .expanded:
            NotchDashboardShell(notchHeight: notchHeight, isPill: isPill)
                .transition(.asymmetric(insertion: .opacity.animation(FluenceMotion.enter), removal: .opacity.animation(FluenceMotion.exit)))
        }
    }
}

// MARK: - Resting strip

/// The wings either side of the notch: what is live, at a glance.
struct NotchStripView: View {
    let notchHeight: CGFloat
    var showsActivity = true
    private let center = NotchActivityCenter.shared
    @Environment(\.notchController) private var injected
    private var controller: NotchController { injected ?? NotchController.shared }

    var body: some View {
        let snoozed = controller.isSnoozed
        let activity = showsActivity && !snoozed && NotchPreferences.shared.data.showActivitiesInStrip ? center.primary : nil
        let notchWidth = controller.metrics?.notchSize.width ?? 190
        HStack(spacing: 0) {
            leading(activity)
                .frame(width: NotchMetrics.wingWidth, height: notchHeight)
            Spacer(minLength: notchWidth)
            trailing(activity)
                .frame(width: NotchMetrics.wingWidth, height: notchHeight)
        }
        .frame(height: notchHeight)
        .animation(FluenceMotion.pop, value: activity?.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snoozed ? String(localized: "Fluence Notch, snoozed. Click to wake.")
                                    : (activity?.accessibilityText ?? String(localized: "Fluence Notch")))
        .accessibilityIdentifier(snoozed ? "notch-strip-snoozed" : "notch-strip")
    }

    /// What a tap on the wing does: pause or resume music or the Pomodoro, join a meeting that is starting.
    @MainActor private static func microAction(for id: String) -> (() -> Void)? {
        if id == "media" { return { NowPlayingService.shared.send(.togglePlayPause) } }
        if id == "pomodoro" { return { PomodoroEngine.shared.toggle() } }
        if id.hasPrefix("event-") {
            let eventID = String(id.dropFirst(6))
            guard let event = NotchServicesHub.shared.todayEvents.first(where: { $0.id == eventID }), event.joinURL != nil else { return nil }
            return { MeetingJoiner.join(event) }
        }
        return nil
    }

    @MainActor private static func microActionHint(for id: String) -> String? {
        if id == "media" { return String(localized: "Click to pause or resume") }
        if id == "pomodoro" { return String(localized: "Click to pause or resume the timer") }
        if id.hasPrefix("event-"), microAction(for: id) != nil { return String(localized: "Click to join the call") }
        return nil
    }

    @ViewBuilder
    private func leading(_ activity: NotchActivity?) -> some View {
        if let activity {
            Group {
                switch activity.leading {
                case .symbol(let symbol):
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(activity.tint)
                        .symbolEffect(.bounce, value: activity.id)
                case .artwork:
                    NotchArtwork(size: notchHeight - 10, corner: 5)
                case .ring(let progress, let symbol):
                    NotchRing(progress: progress, tint: activity.tint, lineWidth: 2.5) {
                        Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(activity.tint)
                    }
                    .frame(width: notchHeight - 12, height: notchHeight - 12)
                case .image(let image):
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: notchHeight - 10, height: notchHeight - 10)
                case .usageRing(let week, let window):
                    NotchUsageRing(week: week, window: window, tint: activity.tint)
                        .frame(width: notchHeight - 6, height: notchHeight - 6)
                case .ringing(let symbol):
                    NotchRingingGlyph(symbol: symbol, tint: activity.tint)
                        .frame(width: notchHeight - 8, height: notchHeight - 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            .contentShape(Rectangle())
            // A tap on the left wing does the obvious thing for what it shows, instead of opening the notch.
            .onTapGesture { if let action = Self.microAction(for: activity.id) { action() } else { controller.expand(takeKeyboard: true) } }
            .help(Self.microActionHint(for: activity.id) ?? "")
            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.6)),
                                    removal: .opacity.animation(FluenceMotion.exit)))
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func trailing(_ activity: NotchActivity?) -> some View {
        if let activity {
            Group {
                switch activity.trailing {
                case .text(let text):
                    Text(text).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(activity.tint).lineLimit(1).minimumScaleFactor(0.7)
                case .countdown(let date):
                    Text(timerInterval: Date()...max(date, Date()), countsDown: true)
                        .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(activity.tint).lineLimit(1)
                case .visualizer:
                    NotchVisualizer(style: NotchPreferences.shared.data.visualizer == .spectrum ? .spectrum : .bars, barCount: 5, tint: activity.tint)
                        .frame(width: 26, height: notchHeight * 0.45)
                case .level(let value):
                    NotchLevelBar(value: value, tint: activity.tint)
                        .frame(width: NotchMetrics.wingWidth - 30, height: 6)
                case .none:
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 14)
            .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(FluenceMotion.exit)))
        } else if controller.isSnoozed {
            // Snoozed: a quiet moon, so the notch is still there and plainly says why it is silent.
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.indigo)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 14)
                .help(String(localized: "Snoozed. Click to wake."))
        } else {
            Color.clear
        }
    }
}

// MARK: - Peek

/// What the strip shows when the pointer rests on it: transport controls while music plays, otherwise a summary.
struct NotchPeekView: View {
    private let media = NowPlayingService.shared
    private let hub = NotchServicesHub.shared
    private let weather = WeatherService.shared
    private let center = NotchActivityCenter.shared

    /// Whether the peek shows something live (a call, a build, the track) rather than the clock-and-weather summary.
    @MainActor static var showsLiveContent: Bool {
        if NotchActivityCenter.shared.call != nil { return true }
        let media = NowPlayingService.shared
        if !media.isPlaying, NotchPreferences.shared.data.showAIUsageWhileBuilding, !AIUsageMonitor.shared.building.isEmpty { return true }
        return media.track != nil && NotchPreferences.shared.data.peekTransportOnHover
    }

    var body: some View {
        Group {
            if let call = center.call {
                HStack(spacing: 12) {
                    NotchRingingGlyph(symbol: "phone.fill", tint: .green).frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        NotchMarquee(text: call.caller, font: .system(size: 13, weight: .semibold))
                        Text(call.app).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    NotchIconButton(symbol: "phone.down.fill", label: String(localized: "Decline"), size: 34, tint: .red, filled: true,
                                    identifier: "peek-call-decline") { NotificationHub.shared.respondToCall(accept: false) }
                    NotchIconButton(symbol: "phone.fill", label: String(localized: "Accept"), size: 34, tint: .green, filled: true,
                                    identifier: "peek-call-accept") { NotificationHub.shared.respondToCall(accept: true) }
                }
            } else if !media.isPlaying, NotchPreferences.shared.data.showAIUsageWhileBuilding, !AIUsageMonitor.shared.building.isEmpty {
                HStack(spacing: 18) {
                    ForEach(AIUsageMonitor.shared.building, id: \.name) { item in
                        let fraction = AIUsageMonitor.shared.fraction(for: item.name)
                        let tint: Color = item.name == "Claude" ? .orange : .green
                        HStack(spacing: 8) {
                            Image(systemName: item.symbol).foregroundStyle(tint).font(.system(size: 13, weight: .semibold))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.system(size: 12, weight: .semibold))
                                    Text(fraction.map { "\(AIUsageFormat.percent($0))%" }
                                         ?? AIUsageFormat.tokens(item.provider.blockTokens > 0 ? item.provider.blockTokens : item.provider.tokensToday))
                                        .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit().foregroundStyle(tint)
                                }
                                UsageBar(fraction: fraction ?? 0, tint: tint).frame(width: 90)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Text("Building").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.55))
                }
                .onTapGesture { NotchController.shared.expand(to: .developer) }
            } else if let track = media.track, NotchPreferences.shared.data.peekTransportOnHover {
                HStack(spacing: 10) {
                    NotchArtwork(size: 34, corner: 7)
                    VStack(alignment: .leading, spacing: 1) {
                        NotchMarquee(text: track.title, font: .system(size: 12.5, weight: .semibold))
                        Text(track.artist).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    NotchIconButton(symbol: "backward.fill", label: String(localized: "Previous"), size: 28, identifier: "peek-previous") { media.send(.previousTrack) }
                    NotchIconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", label: track.isPlaying ? String(localized: "Pause") : String(localized: "Play"),
                                    size: 32, tint: .primary, filled: true, identifier: "peek-play") { media.send(.togglePlayPause) }
                    NotchIconButton(symbol: "forward.fill", label: String(localized: "Next"), size: 28, identifier: "peek-next") { media.send(.nextTrack) }
                }
            } else {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(center.clock, format: .dateTime.hour().minute()).font(.system(size: 17, weight: .semibold, design: .rounded))
                        Text(center.clock, format: .dateTime.weekday(.wide).month().day()).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                    }
                    if let event = hub.todayEvents.first(where: { $0.end > Date() && !$0.isAllDay }) {
                        Divider().frame(height: 26).overlay(Color.primary.opacity(0.15))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(event.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(event.start > Date() ? NotchFormat.relativeShort(to: event.start) : String(localized: "Now"))
                                .font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.6))
                        }
                    }
                    Spacer(minLength: 0)
                    if let report = weather.report {
                        HStack(spacing: 5) {
                            Image(systemName: report.condition.symbol(isDay: report.isDay)).symbolRenderingMode(.multicolor)
                            Text(weather.temperature(report.temperature)).font(.system(size: 15, weight: .semibold, design: .rounded))
                        }
                    }
                }
            }
        }
        // The peek's shoulders are 10pt; content keeps the same 14pt margin past them as the open notch.
        .padding(.horizontal, 10 + NotchLayout.edge)
        .padding(.bottom, 10)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-peek")
    }
}

/// A short level bar for volume, brightness and battery in the strip.
private struct NotchLevelBar: View {
    let value: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint).frame(width: max(proxy.size.width * value, proxy.size.height))
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: value)
        .accessibilityHidden(true)
    }
}

/// A phone glyph with rings pulsing out of it, for a call that is ringing.
struct NotchRingingGlyph: View {
    let symbol: String
    let tint: Color

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2, id: \.self) { ring in
                    let phase = (t * 0.9 + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1)
                    Circle().stroke(tint.opacity(0.7 * (1 - phase)), lineWidth: 1.5)
                        .scaleEffect(0.55 + phase * 0.75)
                }
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
                    // A little shake, like a ringing handset.
                    .rotationEffect(.degrees(sin(t * 28) * (sin(t * 3) > 0 ? 14 : 0)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Usage at a glance: the ring is how much of the week is used, the percentage inside is how much of the current
/// window (the 5 hours) is used. A missing yardstick leaves the ring empty and shows a dash.
struct NotchUsageRing: View {
    let week: Double?
    let window: Double?
    let tint: Color
    var lineWidth: CGFloat = 2.5

    var body: some View {
        let used = min(max(week ?? 0, 0), 1)
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: lineWidth)
            Circle().trim(from: 0, to: used)
                .stroke(used > 0.9 ? Color.red : used > 0.75 ? Color.yellow : tint,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            let percent = window.map { AIUsageFormat.percent($0) }
            Text(percent.map(String.init) ?? "–")
                .font(.system(size: (percent ?? 0) >= 100 ? 7.5 : 8.5, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.6).lineLimit(1)
                .padding(lineWidth + 1)
        }
        .animation(FluenceMotion.value, value: used)
        .accessibilityHidden(true)
    }
}
