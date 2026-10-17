import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// Where today went: time in each app, how often you switched, and your longest unbroken stretch. Counted only
/// while you are actually at the keyboard, kept on this Mac, and never leaves it.
extension BuiltInDockWidgets {
    static let focusLedger = DockWidget(
        id: "focus-ledger", title: "Focus Ledger", symbol: "hourglass",
        tile: { AnyView(LedgerTile()) },
        detail: { AnyView(LedgerPopup()) },
        detailSize: CGSize(width: 400, height: 520),
        inline: { AnyView(LedgerInline()) },
        inlineWidth: 180
    )
}

struct LedgerApp: Codable, Equatable {
    var name: String
    var seconds: Double
}

struct LedgerDay: Codable, Equatable {
    var apps: [String: LedgerApp] = [:]
    var switches = 0
    var longestStreak: Double = 0
    var longestStreakApp = ""
    var total: Double { apps.values.reduce(0) { $0 + $1.seconds } }
}

@MainActor
@Observable
final class FocusLedger {
    static let shared = FocusLedger()
    static let keepDays = 14
    /// Time with no keyboard or mouse input after which you count as away.
    static let idleLimit: TimeInterval = 120

    private(set) var days: [String: LedgerDay] = [:]
    private(set) var currentApp: String?
    private(set) var streak: Double = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var currentName = ""
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastTick = Date()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(for date: Date) -> String { formatter.string(from: date) }
    var today: LedgerDay { days[Self.key(for: Date())] ?? LedgerDay() }

    func start() {
        guard !started else { return }
        started = true
        days = DockWidgetStore.load([String: LedgerDay].self, widget: "focus-ledger", file: "days.json") ?? [:]
        track(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { FocusLedger.shared.activated(app) }
        }
        lastTick = Date()
        let ticker = Timer(timeInterval: 5, repeats: true) { _ in
            FeatureMeter.shared.time(.focusLedger) { MainActor.assumeIsolated { FocusLedger.shared.tick() } }
        }
        ticker.tolerance = 1
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    private func track(_ app: NSRunningApplication?) {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier, app.activationPolicy == .regular else {
            currentApp = nil
            return
        }
        currentApp = app.bundleIdentifier ?? app.localizedName
        currentName = app.localizedName ?? app.bundleIdentifier ?? "App"
    }

    private func activated(_ app: NSRunningApplication?) {
        let previous = currentApp
        track(app)
        if currentApp != nil, currentApp != previous {
            var day = today
            day.switches += 1
            days[Self.key(for: Date())] = day
            streak = 0
        }
    }

    private var idle: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        // Time is counted from the clock rather than one second per tick, so a slower tick loses nothing.
        let now = Date()
        let elapsed = min(max(now.timeIntervalSince(lastTick), 0), 15)
        lastTick = now
        guard let app = currentApp else { return }
        guard idle < Self.idleLimit else { streak = 0; return }
        let key = Self.key(for: Date())
        var day = days[key] ?? LedgerDay()
        var record = day.apps[app] ?? LedgerApp(name: currentName, seconds: 0)
        record.seconds += elapsed
        record.name = currentName
        day.apps[app] = record
        streak += elapsed
        if streak > day.longestStreak {
            day.longestStreak = streak
            day.longestStreakApp = currentName
        }
        days[key] = day
        if Date().timeIntervalSince(lastSave) > 30 { save() }
    }

    private func save() {
        lastSave = Date()
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.keepDays, to: Date()).map(Self.key(for:)) ?? ""
        days = days.filter { $0.key >= cutoff }
        DockWidgetStore.save(days, widget: "focus-ledger", file: "days.json")
    }

    func clearAll() {
        days = [:]
        streak = 0
        save()
    }

    /// The last seven days, oldest first, for the small chart.
    func week() -> [(label: String, seconds: Double)] {
        let calendar = Calendar.current
        let weekday = DateFormatter()
        weekday.dateFormat = "EEEEE"
        return (0..<7).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            return (weekday.string(from: date), days[Self.key(for: date)]?.total ?? 0)
        }
    }
}

enum LedgerFormat {
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds < 10 ? "0m" : "<1m" }
        return minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "\(minutes)m"
    }
}

private struct LedgerInline: View {
    @State private var ledger = FocusLedger.shared
    var body: some View {
        DockInlineLabel(symbol: "hourglass", title: LedgerFormat.duration(ledger.today.total), detail: "active today")
    }
}

private struct LedgerTile: View {
    @State private var ledger = FocusLedger.shared
    var body: some View {
        DockTileLabel(symbol: "hourglass", caption: LedgerFormat.duration(ledger.today.total))
            .onAppear { ledger.start() }
    }
}

private struct LedgerPopup: View {
    @State private var ledger = FocusLedger.shared
    @State private var confirmingClear = false

    var body: some View {
        let day = ledger.today
        let apps = day.apps.sorted { $0.value.seconds > $1.value.seconds }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Focus Ledger", systemImage: "hourglass").font(.headline)
                Spacer()
                Text("Today").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(LedgerFormat.duration(day.total))
                    .font(.system(size: 38, weight: .semibold, design: .rounded))
                    .accessibilityIdentifier("ledger-total")
                Text("active at the keyboard").foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                stat("Switches", "\(day.switches)", id: "ledger-switches")
                stat("Longest stretch", LedgerFormat.duration(day.longestStreak),
                     detail: day.longestStreakApp.isEmpty ? nil : day.longestStreakApp, id: "ledger-streak")
            }
            Text("MOST USED").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            if apps.isEmpty {
                Text("Nothing yet. Switch to another app and it starts counting.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 8) {
                    let top = apps.first?.value.seconds ?? 1
                    ForEach(apps.prefix(6), id: \.key) { entry in
                        HStack(spacing: 10) {
                            Image(nsImage: icon(for: entry.key)).resizable().frame(width: 22, height: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(entry.value.name).lineLimit(1)
                                    Spacer()
                                    Text(LedgerFormat.duration(entry.value.seconds)).monospacedDigit().foregroundStyle(.secondary)
                                }
                                GeometryReader { proxy in
                                    Capsule().fill(.white.opacity(0.10))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(Color.accentColor)
                                                .frame(width: max(4, proxy.size.width * entry.value.seconds / max(top, 1)))
                                        }
                                }
                                .frame(height: 5)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ledger-app-" + entry.key)
                    }
                }
            }
            Spacer(minLength: 0)
            week
            HStack {
                Text("Kept on this Mac only. Time is counted while you're using it.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if confirmingClear {
                    Button("Erase history") { ledger.clearAll(); confirmingClear = false }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                } else {
                    Button("Reset") { confirmingClear = true }.controlSize(.small)
                        .accessibilityIdentifier("ledger-reset")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var week: some View {
        let data = ledger.week()
        let top = max(data.map(\.seconds).max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(data.enumerated()), id: \.offset) { index, entry in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index == data.count - 1 ? Color.accentColor : .white.opacity(0.25))
                        .frame(height: max(3, 44 * entry.seconds / top))
                    Text(entry.label).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .help(LedgerFormat.duration(entry.seconds))
            }
        }
        .frame(height: 64, alignment: .bottom)
    }

    private func stat(_ title: String, _ value: String, detail: String? = nil, id: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func icon(for key: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
}
