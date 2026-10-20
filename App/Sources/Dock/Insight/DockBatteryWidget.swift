import AppKit
import IOKit
import IOKit.ps
import Observation
import SwiftUI
import UserNotifications

/// The battery at a glance, with a nudge to unplug at a level you choose. macOS has its own charge limit in
/// Battery settings, which is what actually stops the charging; this tile watches the level, tells you when it
/// reaches your mark, and takes you to that setting. It never touches the charging hardware itself.
extension BuiltInDockWidgets {
    static let battery = DockWidget(
        id: "battery", title: "Battery", symbol: "battery.75percent",
        tile: { AnyView(BatteryTile()) },
        detail: { AnyView(BatteryPopup()) },
        detailSize: CGSize(width: 340, height: 400),
        inline: { AnyView(BatteryInline()) },
        inlineWidth: 190
    )
}

@MainActor
@Observable
final class BatteryModel {
    static let shared = BatteryModel()
    static let upperOnKey = "batteryAlertUpperOn", upperKey = "batteryAlertUpper"
    static let lowerOnKey = "batteryAlertLowerOn", lowerKey = "batteryAlertLower"

    struct Reading: Equatable {
        var present = false
        var percent = 0
        var charging = false
        var pluggedIn = false
        /// Minutes until empty or full, when macOS has an estimate.
        var minutesLeft: Int?
        var cycles: Int?
        /// What the battery holds now against what it held new, as a percentage.
        var health: Int?
    }

    private(set) var reading = Reading()
    @ObservationIgnored private var timer: Timer?
    /// Each alert fires once, and is ready again after the level has moved back past its mark.
    @ObservationIgnored private var upperSent = false
    @ObservationIgnored private var lowerSent = false

    var upperOn: Bool { UserDefaults.standard.bool(forKey: Self.upperOnKey) }
    var lowerOn: Bool { UserDefaults.standard.bool(forKey: Self.lowerOnKey) }
    var upper: Int { Self.clamp(UserDefaults.standard.object(forKey: Self.upperKey) as? Int ?? 80, 50...100) }
    var lower: Int { Self.clamp(UserDefaults.standard.object(forKey: Self.lowerKey) as? Int ?? 20, 5...50) }
    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// Starts watching. Reading the battery is cheap, so it is looked at twice a minute.
    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in FeatureMeter.shared.time(.systemStats) { MainActor.assumeIsolated { self?.refresh() } } }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// At launch: only watch in the background when an alert is wanted. The tile starts it otherwise.
    func startIfAlertsWanted() { if upperOn || lowerOn { start() } }

    func refresh() {
        let fresh = Self.read()
        if fresh != reading { reading = fresh }
        guard fresh.present else { return }
        if upperOn, fresh.pluggedIn, fresh.percent >= upper {
            if !upperSent {
                upperSent = true
                notify("Battery at \(fresh.percent)%", "It has reached your \(upper)% mark. Unplug to stop here.")
            }
        } else if fresh.percent < upper - 2 || !fresh.pluggedIn {
            upperSent = false
        }
        if lowerOn, !fresh.pluggedIn, fresh.percent <= lower {
            if !lowerSent {
                lowerSent = true
                notify("Battery at \(fresh.percent)%", "It is down to your \(lower)% mark. Time to plug in.")
            }
        } else if fresh.percent > lower + 2 || fresh.pluggedIn {
            lowerSent = false
        }
    }

    func alertsChanged() {
        upperSent = false
        lowerSent = false
        if upperOn || lowerOn {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            start()
        }
        refresh()
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "battery-" + title, content: content, trigger: nil))
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    private static func read() -> Reading {
        var result = Reading()
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return result }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (info[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            result.present = true
            let current = info[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(info[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            result.percent = min(100, max(0, Int((Double(current) / Double(maximum) * 100).rounded())))
            result.charging = info[kIOPSIsChargingKey] as? Bool ?? false
            result.pluggedIn = (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let minutes = (result.charging ? info[kIOPSTimeToFullChargeKey] : info[kIOPSTimeToEmptyKey]) as? Int ?? -1
            result.minutesLeft = minutes > 0 ? minutes : nil
        }
        // Cycle count and wear aren't in the power-source summary; the battery's own registry entry has them.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            result.cycles = property("CycleCount") as? Int
            if let data = property("BatteryData") as? [String: Any],
               let full = data["FullChargeCapacity"] as? Int, let design = data["DesignCapacity"] as? Int, design > 0 {
                result.health = min(100, Int((Double(full) / Double(design) * 100).rounded()))
            }
        }
        return result
    }

    var symbol: String {
        guard reading.present else { return "powerplug" }
        if reading.charging { return "battery.100percent.bolt" }
        switch reading.percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var stateText: String {
        guard reading.present else { return "No battery" }
        if reading.charging { return "Charging" }
        return reading.pluggedIn ? "Plugged in" : "On battery"
    }

    var timeText: String? {
        guard let minutes = reading.minutesLeft else { return nil }
        let text = minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
        return reading.charging ? "\(text) until full" : "\(text) left"
    }
}

private struct BatteryTile: View {
    @State private var model = BatteryModel.shared
    var body: some View {
        let reading = model.reading
        // Charging and plugged in show in the symbol, so the caption is only the level.
        DockTileLabel(symbol: model.symbol, caption: reading.present ? "\(reading.percent)%" : "Mains",
                      tint: reading.present && !reading.pluggedIn && reading.percent <= 20 ? .orange : nil)
            .onAppear { model.start() }
    }
}

private struct BatteryInline: View {
    @State private var model = BatteryModel.shared
    var body: some View {
        DockInlineLabel(symbol: model.symbol, title: model.reading.present ? "\(model.reading.percent)%" : "Mains power",
                        detail: model.timeText ?? model.stateText)
            .onAppear { model.start() }
    }
}

private struct BatteryPopup: View {
    @State private var model = BatteryModel.shared
    @AppStorage(BatteryModel.upperOnKey) private var upperOn = false
    @AppStorage(BatteryModel.upperKey) private var upper = 80
    @AppStorage(BatteryModel.lowerOnKey) private var lowerOn = false
    @AppStorage(BatteryModel.lowerKey) private var lower = 20

    var body: some View {
        let reading = model.reading
        DockPopoverContent(title: "Battery", symbol: "battery.75percent") {
            VStack(alignment: .leading, spacing: 14) {
                if reading.present {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(reading.percent)%").font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.stateText).font(.callout.weight(.medium))
                            if let time = model.timeText { Text(time).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("battery-level")
                    ProgressView(value: Double(reading.percent), total: 100)
                        .tint(reading.percent <= 20 && !reading.pluggedIn ? .orange : .green)
                        .accessibilityHidden(true)
                    HStack(spacing: 18) {
                        if let health = reading.health { fact("Health", "\(health)%") }
                        if let cycles = reading.cycles { fact("Cycles", "\(cycles)") }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Tell me to unplug at", isOn: $upperOn).accessibilityIdentifier("battery-upper-on")
                        if upperOn {
                            Stepper("\(upper)%", value: $upper, in: 50...100, step: 5).accessibilityIdentifier("battery-upper")
                        }
                        Toggle("Tell me to plug in at", isOn: $lowerOn).accessibilityIdentifier("battery-lower-on")
                        if lowerOn {
                            Stepper("\(lower)%", value: $lower, in: 5...50, step: 5).accessibilityIdentifier("battery-lower")
                        }
                    }
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: upperOn) { model.alertsChanged() }
                    .onChange(of: lowerOn) { model.alertsChanged() }
                    .onChange(of: upper) { model.alertsChanged() }
                    .onChange(of: lower) { model.alertsChanged() }
                    Text("These are reminders. To have the Mac itself stop charging at a level, set a charge limit in Battery settings.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("This Mac has no battery.").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Open Battery Settings") { BatteryModel.openSystemSettings() }
                    .accessibilityIdentifier("battery-open-settings")
            }
        }
        .onAppear { model.start(); model.refresh() }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
