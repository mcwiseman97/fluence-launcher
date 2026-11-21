import AppKit
import Observation
import SwiftUI

/// What a ring, center icon or bar can show.
enum VitalsMetric: String, CaseIterable, Identifiable {
    case none, battery, wifi, volume, brightness, cpu, memory, disk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "None"
        case .battery: "Battery"
        case .wifi: "Wi-Fi signal"
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        }
    }
    /// Changes without an event, so it is polled every couple of seconds.
    var needsFastPoll: Bool { self == .volume || self == .brightness }
}

enum VitalsCenter: String, CaseIterable, Identifiable {
    case bluetooth, wifi, battery, volume, brightness, fluence, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bluetooth: "Bluetooth"
        case .wifi: "Wi-Fi"
        case .battery: "Battery"
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .fluence: "Fluence"
        case .none: "None"
        }
    }
}

enum VitalsShape: String, CaseIterable, Identifiable {
    case circle, arc
    var id: String { rawValue }
    var title: String { self == .circle ? "Ring + bar" : "Open arc" }
}

enum VitalsRingStyle: String, CaseIterable, Identifiable {
    case solid, gradient, segmented
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum VitalsBarFill: String, CaseIterable, Identifiable {
    case fade, grow, snap
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum VitalsColorMode: String, CaseIterable, Identifiable {
    case menuBar, status, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .menuBar: "Match menu bar"
        case .status: "Status colors"
        case .custom: "Custom"
        }
    }
}

/// One row of the popover.
enum VitalsRow: String, CaseIterable, Identifiable {
    case battery, wifi, bluetooth, volume, display, network, memory, cpu, disk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .battery: "Battery"
        case .wifi: "Wi-Fi"
        case .bluetooth: "Bluetooth"
        case .volume: "Volume"
        case .display: "Display"
        case .network: "Network Activity"
        case .memory: "Memory"
        case .cpu: "CPU"
        case .disk: "Disk"
        }
    }
    var symbol: String {
        switch self {
        case .battery: "battery.75percent"
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.right"
        case .volume: "speaker.wave.2.fill"
        case .display: "sun.max.fill"
        case .network: "arrow.up.arrow.down"
        case .memory: "memorychip"
        case .cpu: "cpu"
        case .disk: "internaldrive"
        }
    }
    var tint: Color {
        switch self {
        case .battery: .green
        case .wifi: .blue
        case .bluetooth: .indigo
        case .volume: .pink
        case .display: .orange
        case .network: .teal
        case .memory: .purple
        case .cpu: .red
        case .disk: .gray
        }
    }
}

/// Every Menu Bar Vitals choice, kept in UserDefaults. A change redraws the icon at once.
@MainActor
@Observable
final class VitalsSettings {
    static let shared = VitalsSettings()
    private let defaults = UserDefaults.standard
    @ObservationIgnored var onChange: (() -> Void)?

    private func save(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: "vitals." + key)
        onChange?()
    }
    private func string(_ key: String) -> String? { defaults.string(forKey: "vitals." + key) }
    private func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: "vitals." + key) as? Bool ?? fallback }
    private func double(_ key: String, _ fallback: Double) -> Double { defaults.object(forKey: "vitals." + key) as? Double ?? fallback }

    // MARK: Indicator

    var enabled: Bool { didSet { save(enabled, "enabled") } }
    var ring: VitalsMetric { didSet { save(ring.rawValue, "ring") } }
    var shape: VitalsShape { didSet { save(shape.rawValue, "shape") } }
    var ringStyle: VitalsRingStyle { didSet { save(ringStyle.rawValue, "ringStyle") } }
    var showPercentage: Bool { didSet { save(showPercentage, "percent") } }
    var center: VitalsCenter { didSet { save(center.rawValue, "center") } }
    var bar: VitalsMetric { didSet { save(bar.rawValue, "bar") } }
    var barFill: VitalsBarFill { didSet { save(barFill.rawValue, "barFill") } }
    var thickness: Double { didSet { save(thickness, "thickness") } }
    var iconSize: Double { didSet { save(iconSize, "size") } }
    var roundness: Double { didSet { save(roundness, "roundness") } }
    var showTracks: Bool { didSet { save(showTracks, "tracks") } }
    var colorMode: VitalsColorMode { didSet { save(colorMode.rawValue, "colorMode") } }
    var ringColorHex: String { didSet { save(ringColorHex, "ringColor") } }
    var barColorHex: String { didSet { save(barColorHex, "barColor") } }

    // MARK: Popover

    var rowOrder: [VitalsRow] { didSet { save(rowOrder.map(\.rawValue), "rowOrder") } }
    var hiddenRows: Set<VitalsRow> { didSet { save(hiddenRows.map(\.rawValue), "hiddenRows") } }
    var showDetails: Bool { didSet { save(showDetails, "details") } }
    var hoverActions: Bool { didSet { save(hoverActions, "hover") } }

    // MARK: General

    var momentPlugIn: Bool { didSet { save(momentPlugIn, "momentPlug") } }
    var momentAirPods: Bool { didSet { save(momentAirPods, "momentAirPods") } }
    var showNetworkName: Bool { didSet { save(showNetworkName, "networkName") } }

    var visibleRows: [VitalsRow] { rowOrder.filter { !hiddenRows.contains($0) } }

    var ringColor: Color {
        get { Color(nsColor: NSColor(vitalsHex: ringColorHex) ?? .systemGreen) }
        set { ringColorHex = NSColor(newValue).vitalsHexString }
    }
    var barColor: Color {
        get { Color(nsColor: NSColor(vitalsHex: barColorHex) ?? .systemBlue) }
        set { barColorHex = NSColor(newValue).vitalsHexString }
    }

    /// Any slot wanting the CPU, memory or network figures keeps the one-second sampler running.
    var wantsSampler: Bool { [ring, bar].contains { $0 == .cpu || $0 == .memory } }
    var wantsFastPoll: Bool {
        [ring, bar].contains { $0.needsFastPoll } || center == .volume || center == .brightness
    }

    init() {
        let d = UserDefaults.standard
        func s(_ k: String) -> String? { d.string(forKey: "vitals." + k) }
        func b(_ k: String, _ f: Bool) -> Bool { d.object(forKey: "vitals." + k) as? Bool ?? f }
        func n(_ k: String, _ f: Double) -> Double { d.object(forKey: "vitals." + k) as? Double ?? f }
        enabled = b("enabled", true)
        ring = s("ring").flatMap(VitalsMetric.init) ?? .battery
        shape = s("shape").flatMap(VitalsShape.init) ?? .circle
        ringStyle = s("ringStyle").flatMap(VitalsRingStyle.init) ?? .solid
        showPercentage = b("percent", false)
        center = s("center").flatMap(VitalsCenter.init) ?? .bluetooth
        bar = s("bar").flatMap(VitalsMetric.init) ?? .wifi
        barFill = s("barFill").flatMap(VitalsBarFill.init) ?? .grow
        thickness = n("thickness", 2.5)
        iconSize = n("size", 20)
        roundness = n("roundness", 1)
        showTracks = b("tracks", true)
        colorMode = s("colorMode").flatMap(VitalsColorMode.init) ?? .menuBar
        ringColorHex = s("ringColor") ?? "#34C759"
        barColorHex = s("barColor") ?? "#0A84FF"
        let saved = (d.array(forKey: "vitals.rowOrder") as? [String])?.compactMap(VitalsRow.init) ?? []
        rowOrder = saved + VitalsRow.allCases.filter { !saved.contains($0) }
        hiddenRows = Set((d.array(forKey: "vitals.hiddenRows") as? [String])?.compactMap(VitalsRow.init) ?? [])
        showDetails = b("details", true)
        hoverActions = b("hover", true)
        momentPlugIn = b("momentPlug", true)
        momentAirPods = b("momentAirPods", true)
        showNetworkName = b("networkName", false)
    }
}

extension NSColor {
    convenience init?(vitalsHex hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
    var vitalsHexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()))
    }
}
