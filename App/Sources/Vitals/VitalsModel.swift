import AppKit
import CoreAudio
import CoreLocation
import CoreWLAN
import IOBluetooth
import IOKit.ps
import Observation

struct VitalsBluetoothDevice: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let connected: Bool
    /// "85%", or "L 80%  R 78%  Case 40%" for earbuds.
    let battery: String?
    let symbol: String
}

/// The readings behind the menu bar icon and the popover. Everything cheap is read on the main actor; the Bluetooth
/// battery detail comes from `system_profiler` on a background queue, and only while the popover is open.
@MainActor
@Observable
final class VitalsModel: NSObject {
    static let shared = VitalsModel()

    // Battery
    private(set) var battery = BatteryModel.Reading()
    // Wi-Fi
    private(set) var wifiOn = false
    private(set) var wifiConnected = false
    private(set) var wifiSignal = 0.0
    private(set) var wifiName: String?
    private(set) var wifiRate: Double?
    private(set) var wifiRSSI = 0
    // Bluetooth
    private(set) var bluetoothOn = false
    private(set) var bluetoothConnectedCount = 0
    private(set) var bluetoothDevices: [VitalsBluetoothDevice] = []
    // Output
    private(set) var volume: Double?
    private(set) var volumeDevice = ""
    private(set) var brightness: Double?
    // Disk
    private(set) var diskUsed = 0.0
    private(set) var diskTotal = 0.0

    @ObservationIgnored private var locationManager: CLLocationManager?

    var diskFraction: Double { diskTotal > 0 ? diskUsed / diskTotal : 0 }

    /// 0...1 for a metric, nil when it has no reading.
    func value(_ metric: VitalsMetric) -> Double? {
        switch metric {
        case .none: nil
        case .battery: battery.present ? Double(battery.percent) / 100 : nil
        case .wifi: wifiOn && wifiConnected ? wifiSignal : (wifiOn ? 0 : nil)
        case .volume: volume
        case .brightness: brightness
        case .cpu: SystemStats.shared.cpu
        case .memory: SystemStats.shared.memoryTotal > 0 ? SystemStats.shared.memoryUsed / SystemStats.shared.memoryTotal : nil
        case .disk: diskFraction
        }
    }

    // MARK: Cheap readings

    func refresh() {
        BatteryModel.shared.refresh()
        battery = BatteryModel.shared.reading
        readWiFi()
        readBluetoothState()
        volume = SystemLevels.volume
        brightness = SystemLevels.brightness
    }

    func refreshBluetoothState() { readBluetoothState() }

    func setVolume(_ value: Double) { SystemLevels.volume = value; volume = SystemLevels.volume }
    func setBrightness(_ value: Double) { SystemLevels.brightness = value; brightness = SystemLevels.brightness }

    /// What the popover refreshes each second: everything except the slower Bluetooth lookup.
    func refreshLive() {
        BatteryModel.shared.refresh()
        battery = BatteryModel.shared.reading
        readWiFi()
        volume = SystemLevels.volume
        brightness = SystemLevels.brightness
        refreshDisk()
    }

    func refreshBattery() {
        BatteryModel.shared.refresh()
        battery = BatteryModel.shared.reading
    }

    func refreshDisk() {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        guard let total = values?.volumeTotalCapacity, let free = values?.volumeAvailableCapacityForImportantUsage else { return }
        diskTotal = Double(total)
        diskUsed = Double(total) - Double(free)
    }

    private func readWiFi() {
        guard let interface = CWWiFiClient.shared().interface() else { wifiOn = false; wifiConnected = false; return }
        wifiOn = interface.powerOn()
        let rssi = interface.rssiValue()
        wifiRSSI = rssi
        let name = interface.ssid()
        wifiName = name
        wifiConnected = wifiOn && (rssi != 0 || name != nil)
        wifiSignal = wifiConnected ? min(max(Double(rssi + 90) / 50, 0.05), 1) : 0
        wifiRate = wifiConnected ? interface.transmitRate() : nil
    }

    func setWiFi(on: Bool) {
        try? CWWiFiClient.shared().interface()?.setPower(on)
        readWiFi()
    }

    /// Asks for location once, which is what lets macOS tell this app the Wi-Fi network's name.
    func requestNetworkNameAccess() {
        let manager = locationManager ?? CLLocationManager()
        locationManager = manager
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    var networkNameAuthorized: Bool {
        let status = CLLocationManager().authorizationStatus
        return status == .authorizedAlways || status == .authorized
    }

    private static var bluetoothAllowed: Bool {
        ProcessInfo.processInfo.environment["FLUENCE_TEST_NO_BLUETOOTH"] == nil
    }

    private func readBluetoothState() {
        guard Self.bluetoothAllowed else { return }
        bluetoothOn = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        bluetoothConnectedCount = bluetoothOn ? paired.filter { $0.isConnected() }.count : 0
    }

    // MARK: Output device

    func readOutputDeviceName() {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else {
            volumeDevice = ""; return
        }
        var name: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, &name) == noErr, let name {
            volumeDevice = name.takeRetainedValue() as String
        }
    }

    // MARK: Bluetooth detail

    @ObservationIgnored private var bluetoothTask: Task<Void, Never>?

    func refreshBluetoothDetail() {
        guard Self.bluetoothAllowed, bluetoothTask == nil else { return }
        bluetoothTask = Task { [weak self] in
            let devices = await Task.detached(priority: .utility) { Self.loadBluetoothDevices() }.value
            guard let self else { return }
            self.bluetoothDevices = devices
            self.bluetoothTask = nil
        }
    }

    nonisolated private static func loadBluetoothDevices() -> [VitalsBluetoothDevice] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let section = (root["SPBluetoothDataType"] as? [[String: Any]])?.first else { return [] }
        func parse(_ list: Any?, connected: Bool) -> [VitalsBluetoothDevice] {
            guard let list = list as? [[String: Any]] else { return [] }
            return list.compactMap { entry in
                guard let (name, raw) = entry.first, let info = raw as? [String: Any] else { return nil }
                func level(_ key: String) -> String? {
                    guard let text = info[key] as? String else { return nil }
                    return text.hasSuffix("%") ? text : text + "%"
                }
                var parts: [String] = []
                if let main = level("device_batteryLevelMain") { parts.append(main) }
                if let l = level("device_batteryLevelLeft") { parts.append("L " + l) }
                if let r = level("device_batteryLevelRight") { parts.append("R " + r) }
                if let c = level("device_batteryLevelCase") { parts.append("Case " + c) }
                let minor = (info["device_minorType"] as? String ?? "").lowercased()
                let lower = name.lowercased()
                let symbol: String
                if lower.contains("airpods") { symbol = lower.contains("max") ? "airpodsmax" : "airpods" }
                else if minor.contains("head") { symbol = "headphones" }
                else if minor.contains("keyboard") { symbol = "keyboard" }
                else if minor.contains("mouse") { symbol = "computermouse" }
                else if minor.contains("trackpad") { symbol = "rectangle.and.hand.point.up.left" }
                else { symbol = "dot.radiowaves.right" }
                return VitalsBluetoothDevice(name: name, connected: connected, battery: parts.isEmpty ? nil : parts.joined(separator: "  "), symbol: symbol)
            }
        }
        return parse(section["device_connected"], connected: true)
    }
}
