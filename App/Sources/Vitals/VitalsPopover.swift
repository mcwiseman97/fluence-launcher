import AppKit
import SwiftUI

/// The panel that opens from the Vitals icon: one row per enabled reading, in the order chosen in Settings.
struct VitalsPopoverView: View {
    let openSettings: () -> Void
    let close: () -> Void

    @State private var settings = VitalsSettings.shared
    @State private var model = VitalsModel.shared
    @State private var stats = SystemStats.shared

    var body: some View {
        VStack(spacing: 4) {
            ForEach(settings.visibleRows) { row in
                VitalsRowView(row: row, model: model, stats: stats, showDetails: settings.showDetails,
                              hoverActions: settings.hoverActions, showName: settings.showNetworkName)
            }
            if settings.visibleRows.isEmpty {
                Text("Every row is switched off. Turn some on in Settings.")
                    .font(.callout).foregroundStyle(.secondary).padding(24)
            }
            HStack {
                Spacer()
                Button(action: openSettings) {
                    Label("Settings", systemImage: "gearshape")
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("vitals-open-settings")
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .padding(10)
        .frame(width: 352)
        .background { FrostedSurface(cornerRadius: 24) }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu Bar Vitals")
    }
}

private struct VitalsRowView: View {
    let row: VitalsRow
    let model: VitalsModel
    let stats: SystemStats
    let showDetails: Bool
    let hoverActions: Bool
    let showName: Bool
    @State private var hovering = false

    private struct Content {
        var value: String
        var detail: String?
        var fraction: Double?
        var symbol: String
        var action: (label: String, symbol: String, run: () -> Void)?
        var extra: [VitalsBluetoothDevice] = []
    }

    var body: some View {
        let c = content
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: c.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(row.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 13, weight: .semibold))
                    if showDetails, let detail = c.detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                if hoverActions, hovering, let action = c.action {
                    Button(action: action.run) { Label(action.label, systemImage: action.symbol).labelStyle(.titleAndIcon).font(.system(size: 11, weight: .medium)) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityIdentifier("vitals-action-\(row.rawValue)")
                } else {
                    Text(c.value).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if row == .volume || row == .display {
                slider
            } else if let fraction = c.fraction {
                ProgressView(value: min(max(fraction, 0), 1)).tint(row.tint).controlSize(.small)
            }
            if !c.extra.isEmpty {
                ForEach(c.extra) { device in
                    HStack(spacing: 8) {
                        Image(systemName: device.symbol).font(.system(size: 11)).frame(width: 16).foregroundStyle(.secondary)
                        Text(device.name).font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 6)
                        if let battery = device.battery { Text(battery).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) }
                    }
                    .padding(.leading, 38)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.white.opacity(hovering ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vitals-row-\(row.rawValue)")
    }

    @ViewBuilder private var slider: some View {
        let binding = Binding<Double>(
            get: { (row == .volume ? model.volume : model.brightness) ?? 0 },
            set: { row == .volume ? model.setVolume($0) : model.setBrightness($0) })
        if (row == .volume ? model.volume : model.brightness) != nil {
            Slider(value: binding, in: 0...1).controlSize(.small).tint(row.tint)
                .accessibilityIdentifier("vitals-slider-\(row.rawValue)")
        }
    }

    // MARK: Row content

    private var content: Content {
        switch row {
        case .battery: return battery
        case .wifi: return wifi
        case .bluetooth: return bluetooth
        case .volume:
            let v = model.volume
            return Content(value: v.map { "\(DockFormat.percent($0))%" } ?? "—",
                           detail: model.volumeDevice.isEmpty ? "No output device" : model.volumeDevice, fraction: nil,
                           symbol: (v ?? 0) <= 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           action: ("Sound", "gearshape", { Self.open("com.apple.Sound-Settings.extension") }))
        case .display:
            let screen = NSScreen.main
            let size = screen.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" }
            return Content(value: model.brightness.map { "\(DockFormat.percent($0))%" } ?? "—",
                           detail: [screen?.localizedName, size].compactMap { $0 }.joined(separator: " · "), fraction: nil, symbol: "sun.max.fill",
                           action: ("Displays", "gearshape", { Self.open("com.apple.Displays-Settings.extension") }))
        case .network:
            return Content(value: "↓ " + DockFormat.rate(stats.downloadRate), detail: "↑ " + DockFormat.rate(stats.uploadRate) + " upload",
                           fraction: nil, symbol: "arrow.up.arrow.down",
                           action: ("Network", "gearshape", { Self.open("com.apple.Network-Settings.extension") }))
        case .memory:
            let total = stats.memoryTotal, used = stats.memoryUsed
            return Content(value: "\(DockFormat.percent(total > 0 ? used / total : 0))%",
                           detail: "\(DockFormat.bytes(used)) of \(DockFormat.bytes(total)) used", fraction: total > 0 ? used / total : 0, symbol: "memorychip",
                           action: ("Activity Monitor", "chart.bar", { Self.openApp("com.apple.ActivityMonitor") }))
        case .cpu:
            var load = [Double](repeating: 0, count: 3)
            getloadavg(&load, 3)
            return Content(value: "\(DockFormat.percent(stats.cpu))%",
                           detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores · load \(String(format: "%.1f", load[0]))",
                           fraction: stats.cpu, symbol: "cpu",
                           action: ("Activity Monitor", "chart.bar", { Self.openApp("com.apple.ActivityMonitor") }))
        case .disk:
            let free = model.diskTotal - model.diskUsed
            return Content(value: "\(DockFormat.percent(model.diskFraction))%",
                           detail: "\(DockFormat.bytes(free)) free of \(DockFormat.bytes(model.diskTotal))", fraction: model.diskFraction, symbol: "internaldrive",
                           action: ("Storage", "gearshape", { Self.open("com.apple.settings.Storage") }))
        }
    }

    private var battery: Content {
        let b = model.battery
        guard b.present else {
            return Content(value: "No battery", detail: "This Mac runs on power", fraction: nil, symbol: "powerplug.fill",
                           action: ("Battery", "gearshape", { BatteryModel.openSystemSettings() }))
        }
        var detail: String
        func time(_ minutes: Int) -> String { minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m" }
        if b.charging { detail = "Charging" + (b.minutesLeft.map { " · \(time($0)) until full" } ?? "") }
        else if b.pluggedIn { detail = "Plugged in" + (b.percent >= 100 ? " · Fully charged" : "") }
        else { detail = "On battery" + (b.minutesLeft.map { " · \(time($0)) left" } ?? "") }
        if let health = b.health { detail += " · Health \(health)%" }
        return Content(value: "\(b.percent)%", detail: detail, fraction: Double(b.percent) / 100,
                       symbol: (b.charging || b.pluggedIn) ? "bolt.fill" : "battery.75percent",
                       action: ("Battery", "gearshape", { BatteryModel.openSystemSettings() }))
    }

    private var wifi: Content {
        let m = model
        let value: String = !m.wifiOn ? "Off" : !m.wifiConnected ? "Not connected" : (m.wifiName ?? "Connected")
        var parts: [String] = []
        if m.wifiConnected {
            parts.append("Signal \(m.wifiRSSI) dBm")
            if let rate = m.wifiRate, rate > 0 { parts.append("\(Int(rate)) Mbps") }
            if m.wifiName == nil, showName { parts.append(m.networkNameAuthorized ? "Network name unavailable" : "Allow Location for the name") }
        }
        return Content(value: value, detail: parts.isEmpty ? (m.wifiOn ? "Looking for a network" : "Wi-Fi is turned off") : parts.joined(separator: " · "),
                       fraction: nil, symbol: m.wifiOn ? "wifi" : "wifi.slash",
                       action: (m.wifiOn ? "Turn Off" : "Turn On", "power", { m.setWiFi(on: !m.wifiOn) }))
    }

    private var bluetooth: Content {
        let m = model
        let value = !m.bluetoothOn ? "Off" : m.bluetoothConnectedCount > 0 ? "\(m.bluetoothConnectedCount) connected" : "On"
        let detail = !m.bluetoothOn ? "Bluetooth is turned off" : m.bluetoothConnectedCount > 0 ? nil : "No devices connected"
        return Content(value: value, detail: detail, fraction: nil, symbol: "dot.radiowaves.right",
                       action: ("Bluetooth", "gearshape", { Self.open("com.apple.BluetoothSettings") }),
                       extra: m.bluetoothOn ? m.bluetoothDevices : [])
    }

    private static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
    private static func openApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
