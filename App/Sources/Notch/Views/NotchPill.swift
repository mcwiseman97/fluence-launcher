import AppKit
import IOKit.ps
import Observation
import SwiftUI

/// The battery, for the pill's ring. Watches the power sources only while a pill is on screen.
@MainActor
@Observable
final class PillPowerMonitor {
    static let shared = PillPowerMonitor()

    /// 0...1, or nil on a Mac with no battery.
    private(set) var level: Double?
    private(set) var isCharging = false
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var users = 0

    /// Whether the ring should show: charging, or running low.
    var isNotable: Bool { level.map { isCharging || $0 <= 0.2 } ?? false }

    func retain() {
        users += 1
        guard source == nil else { return }
        refresh()
        guard let new = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { PillPowerMonitor.shared.refresh() } }
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), new, .defaultMode)
        source = new
    }

    func release() {
        users = max(users - 1, 0)
        guard users == 0, let source else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        self.source = nil
    }

    private func refresh() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(description[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            level = Double(current) / Double(maximum)
            isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            return
        }
        level = nil
        isCharging = false
    }
}

/// What a pill shows at rest, beside or instead of the clock.
enum NotchPillItem: Equatable {
    case clock
    case media
    case meeting(id: String, text: String, tint: Color)
    case moon
    case battery(level: Double, charging: Bool)
    /// Other live things (a Pomodoro, a timer, unread notifications): a dot each, opening the matching module.
    case dots([NotchPillDot])

    var width: CGFloat {
        switch self {
        case .clock: 44
        case .media: 50
        case .meeting(_, let text, _): 22 + CGFloat(text.count) * 6.5
        case .moon: 14
        case .battery: 18
        case .dots(let dots): CGFloat(dots.count) * 7 + CGFloat(max(dots.count - 1, 0)) * 4
        }
    }
}

struct NotchPillDot: Equatable, Identifiable {
    let id: String
    let tint: Color
    let module: NotchModuleID?
    let label: String
}

enum NotchPill {
    /// Spacing between items and the pill's padding either side.
    static let spacing: CGFloat = 9
    static let padding: CGFloat = 14

    /// Everything the resting pill shows, in order. Always at least the clock.
    @MainActor
    static func items(isSnoozed: Bool) -> [NotchPillItem] {
        var result: [NotchPillItem] = []
        let center = NotchActivityCenter.shared
        let media = NowPlayingService.shared
        if !isSnoozed, media.isPlaying { result.append(.media) }
        if !isSnoozed, let event = center.imminentEvent {
            let text = event.start > Date() ? NotchFormat.relativeShort(to: event.start) : String(localized: "Now")
            result.append(.meeting(id: event.id, text: text, tint: event.colorHex.flatMap(Color.init(notchHex:)) ?? .red))
        }
        result.append(.clock)
        if isSnoozed || FocusBridge.shared.isOn || FocusBridge.shared.systemFocusName != nil { result.append(.moon) }
        let power = PillPowerMonitor.shared
        if power.isNotable, let level = power.level { result.append(.battery(level: level, charging: power.isCharging)) }
        if !isSnoozed {
            let handled: Set<String> = ["media"]
            let others = center.activities.filter { activity in
                !handled.contains(activity.id) && !activity.id.hasPrefix("event-") && !activity.id.hasPrefix("flash-")
                    && !activity.id.hasPrefix("call-") && !activity.id.hasPrefix("level-")
            }
            if !others.isEmpty {
                result.append(.dots(others.prefix(3).map { NotchPillDot(id: $0.id, tint: $0.tint, module: $0.module, label: $0.accessibilityText) }))
            }
        }
        return result
    }

    /// The resting width for a set of items: wide enough for all of them, shifted by the Width alignment setting.
    @MainActor
    static func restingWidth(base: CGFloat, items: [NotchPillItem]) -> CGFloat {
        let content = items.reduce(0) { $0 + $1.width } + CGFloat(max(items.count - 1, 0)) * spacing + padding * 2
        return max(content, NotchMetrics.pillRestingWidth) + (base - NotchMetrics.pillRestingWidth)
    }

    /// The width while a call or a flash is showing in the pill.
    static let bannerWidth: CGFloat = 188

    @MainActor
    static var banner: NotchActivity? {
        let center = NotchActivityCenter.shared
        return center.activities.first { $0.id.hasPrefix("call-") || $0.id.hasPrefix("flash-") || $0.id.hasPrefix("level-") }
    }
}

/// The resting pill: a small clock by default, with music, the next meeting, Focus, charging and other live things
/// beside it. A call or a short flash (a notification, a text, volume) takes the whole pill for a moment.
struct NotchPillView: View {
    let pillHeight: CGFloat
    @Environment(\.notchController) private var injected
    @State private var power = PillPowerMonitor.shared

    private var owner: NotchController { injected ?? NotchController.shared }

    var body: some View {
        let snoozed = owner.isSnoozed
        Group {
            if let banner = NotchPill.banner, !snoozed {
                bannerView(banner)
            } else {
                HStack(spacing: NotchPill.spacing) {
                    ForEach(Array(NotchPill.items(isSnoozed: snoozed).enumerated()), id: \.offset) { _, item in
                        view(for: item)
                    }
                }
                .padding(.horizontal, NotchPill.padding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { power.retain() }
        .onDisappear { power.release() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(snoozed ? "notch-strip-snoozed" : "notch-strip")
        .accessibilityLabel(snoozed ? String(localized: "Fluence Notch, snoozed. Click to wake.") : String(localized: "Fluence Notch"))
    }

    // MARK: Items

    @ViewBuilder
    private func view(for item: NotchPillItem) -> some View {
        switch item {
        case .clock:
            Text(NotchActivityCenter.shared.clock, format: .dateTime.hour().minute())
                .font(.system(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white.opacity(0.92)).lineLimit(1).fixedSize()
                .accessibilityIdentifier("notch-pill-clock")
        case .media:
            HStack(spacing: 6) {
                NotchArtwork(size: pillHeight - 10, corner: 4)
                if NotchPreferences.shared.data.visualizer != .off {
                    NotchVisualizer(style: NotchPreferences.shared.data.visualizer == .spectrum ? .spectrum : .bars, barCount: 4,
                                    tint: NowPlayingService.shared.palette.accent)
                        .frame(width: 18, height: (pillHeight - 10) * 0.7)
                }
            }
            .frame(width: item.width, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { NowPlayingService.shared.send(.togglePlayPause) }
            .help(String(localized: "Click to pause or resume"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NowPlayingService.shared.track?.title ?? String(localized: "Music"))
            .accessibilityIdentifier("notch-pill-media")
        case .meeting(let id, let text, let tint):
            HStack(spacing: 4) {
                Image(systemName: "calendar").font(.system(size: 10, weight: .semibold)).foregroundStyle(tint)
                Text(text).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(tint).lineLimit(1).fixedSize()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let event = NotchServicesHub.shared.todayEvents.first(where: { $0.id == id }), event.joinURL != nil {
                    MeetingJoiner.join(event)
                } else {
                    owner.expand(to: .calendar, takeKeyboard: true)
                }
            }
            .help(String(localized: "Click to join the call"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Next meeting \(text)"))
            .accessibilityIdentifier("notch-pill-meeting")
        case .moon:
            Image(systemName: "moon.zzz.fill").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.indigo)
                .help(owner.isSnoozed ? String(localized: "Snoozed. Click to wake.") : String(localized: "Focus is on"))
                .accessibilityLabel(owner.isSnoozed ? String(localized: "Snoozed") : String(localized: "Focus is on"))
                .accessibilityIdentifier("notch-pill-moon")
        case .battery(let level, let charging):
            NotchRing(progress: level, tint: charging ? .green : (level <= 0.1 ? .red : .yellow), lineWidth: 2) {
                if charging { Image(systemName: "bolt.fill").font(.system(size: 6.5, weight: .bold)).foregroundStyle(.green) }
            }
            .frame(width: 15, height: 15)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(charging ? String(localized: "Charging, \(Int(level * 100))%") : String(localized: "Battery \(Int(level * 100))%"))
            .accessibilityIdentifier("notch-pill-battery")
        case .dots(let dots):
            HStack(spacing: 4) {
                ForEach(dots) { dot in
                    Circle().fill(dot.tint).frame(width: 7, height: 7)
                        .padding(3)
                        .contentShape(Circle())
                        .onTapGesture { owner.expand(to: dot.module, takeKeyboard: true) }
                        .help(dot.label)
                        .accessibilityLabel(dot.label)
                        .accessibilityIdentifier("notch-pill-dot-" + dot.id)
                }
            }
            .padding(-3)
        }
    }

    // MARK: Banner

    private func bannerView(_ activity: NotchActivity) -> some View {
        HStack(spacing: 8) {
            Group {
                switch activity.leading {
                case .symbol(let symbol): Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(activity.tint)
                case .artwork: NotchArtwork(size: pillHeight - 10, corner: 4)
                case .ring(let progress, let symbol):
                    NotchRing(progress: progress, tint: activity.tint, lineWidth: 2) {
                        Image(systemName: symbol).font(.system(size: 7, weight: .bold)).foregroundStyle(activity.tint)
                    }
                case .image(let image): Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                case .usageRing(let week, let window): NotchUsageRing(week: week, window: window, tint: activity.tint)
                case .ringing(let symbol): NotchRingingGlyph(symbol: symbol, tint: activity.tint)
                }
            }
            .frame(width: pillHeight - 10, height: pillHeight - 10)
            switch activity.trailing {
            case .text(let text):
                Text(text).font(.system(size: 11.5, weight: .semibold, design: .rounded)).foregroundStyle(activity.tint.opacity(0.95))
                    .lineLimit(1).truncationMode(.tail)
            case .countdown(let date):
                Text(timerInterval: Date()...max(date, Date()), countsDown: true)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(activity.tint)
            case .level(let value):
                Capsule().fill(Color.white.opacity(0.2)).frame(height: 5)
                    .overlay(alignment: .leading) { GeometryReader { Capsule().fill(activity.tint).frame(width: $0.size.width * value) } }
            case .visualizer, .none:
                EmptyView()
            }
        }
        .padding(.horizontal, NotchPill.padding)
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activity.accessibilityText)
        .accessibilityIdentifier("notch-pill-banner")
    }
}

extension EnvironmentValues {
    /// The controller of the display a notch view is drawn on; views outside a notch window fall back to the active one.
    @Entry var notchController: NotchController?
}
