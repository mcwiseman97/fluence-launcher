import AppKit
import IOKit.hid
import Combine

@MainActor final class PeripheralMatrixModel: ObservableObject {
    @Published var editingProfiles = false
    @Published var devices: [PeripheralSnapshot] = []
    @Published var layers: [LayerConnection] = []
    @Published var bluetoothEnabled = false
    @Published var bridgeEnabled = false
    @Published var theme: DockWidgetTheme?
    @Published var error: String?
    @Published var bridgeTestResult: String?
    @Published var profileNames: [String: [String: String]] = [:]
    private var context: DockWidgetContext?
    private let bluetooth = BluetoothBattery()
    private let bridge = LayerBridge()
    private var poll: Task<Void, Never>?
    private let readRegistry: @Sendable () async -> [PeripheralSnapshot]
    private var registryTask: Task<Void, Never>?
    private var lastRegistryRead = Date.distantPast
    private var registry: [PeripheralSnapshot] = []
    private var visible = false
    // What the user switched on is remembered across relaunches and app refreshes.
    private static let bluetoothKey = "dockPeripheral.bluetoothEnabled"
    private static let bridgeKey = "dockPeripheral.bridgeEnabled"
    private var resumeBluetooth = UserDefaults.standard.bool(forKey: PeripheralMatrixModel.bluetoothKey)
    private var resumeBridge = UserDefaults.standard.bool(forKey: PeripheralMatrixModel.bridgeKey)
    init(readRegistry: (@Sendable () async -> [PeripheralSnapshot])? = nil) {
        let reader = RegistryReader()
        self.readRegistry = readRegistry ?? { await reader.read() }
    }
    func waitForRegistryRefresh() async { await registryTask?.value }
    var lowestPeripheral: PeripheralSnapshot? {
        devices.filter { PeripheralSnapshot.batteryPercent($0.battery) != nil }.min {
            if $0.battery != $1.battery { return ($0.battery ?? 101) < ($1.battery ?? 101) }
            return $0.id < $1.id
        }
    }
    var lowestBattery: Int? { lowestPeripheral?.battery }
    var dockIcon: String { lowestPeripheral?.icon ?? "keyboard" }
    func configure(_ context: DockWidgetContext) {
        theme = context.theme
        guard self.context == nil else { return }
        self.context = context
        if let data = try? Data(contentsOf: context.dataDirectory.appendingPathComponent("profile-names.json")),
           let names = try? JSONDecoder().decode([String: [String: String]].self, from: data) { profileNames = names }
        bluetooth.onChange = { [weak self] in self?.publish() }
        bluetooth.onError = { [weak self] in self?.error = $0 }
        bridge.onChange = { [weak self] in self?.publish(layerChanged: true) }
        bridge.onError = { [weak self] in self?.error = $0 }
        refresh()
    }
    func start() {
        guard !visible else { return }
        visible = true
        if resumeBluetooth { bluetooth.start(); bluetoothEnabled = bluetooth.enabled }
        if resumeBridge { bridge.start(); bridgeEnabled = bridge.enabled }
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await WidgetPolling.sleep(widget: "peripheral-matrix", fast: 2, slow: 20)
                guard !Task.isCancelled, let self else { return }
                self.refresh(forceRegistry: false)
            }
        }
        refresh()
    }
    func hide() {
        guard visible else { return }
        visible = false; poll?.cancel(); poll = nil
        registryTask?.cancel(); registryTask = nil
        resumeBluetooth = bluetoothEnabled; resumeBridge = bridgeEnabled
        bluetooth.stop(); bridge.stop(); bluetoothEnabled = false; bridgeEnabled = false
    }
    func close() { hide() }
    func setBluetooth(_ enabled: Bool) {
        error = nil
        enabled ? bluetooth.start() : bluetooth.stop()
        bluetoothEnabled = bluetooth.enabled; resumeBluetooth = bluetoothEnabled
        UserDefaults.standard.set(resumeBluetooth, forKey: Self.bluetoothKey)
        publish()
    }
    func setBridge(_ enabled: Bool) {
        error = nil
        enabled ? bridge.start() : bridge.stop()
        bridgeEnabled = bridge.enabled; resumeBridge = bridgeEnabled
        UserDefaults.standard.set(resumeBridge, forKey: Self.bridgeKey)
        publish()
    }
    func testBridge() {
        guard bridgeEnabled else { return }
        error = nil
        bridgeTestResult = "Testing keyboard reply…"
        // Retry the bounded handshake without interrupting input registrations.
        bridge.testConnections()
        publish(layerChanged: true)
    }
    func refresh() { refresh(forceRegistry: true) }
    private func refresh(forceRegistry: Bool) {
        if registryTask == nil && (forceRegistry || Date().timeIntervalSince(lastRegistryRead) >= (WidgetPolling.isOpen("peripheral-matrix") ? 30 : 120)) {
            registryTask = Task { [weak self, readRegistry] in
                let snapshot = await readRegistry()
                guard !Task.isCancelled, let self else { return }
                self.registryTask = nil
                self.lastRegistryRead = Date()
                self.registry = snapshot
                self.publish()
            }
        }
        if visible { bluetooth.refresh(); bridge.refresh() }
    }
    private func publish(layerChanged: Bool = false) {
        let updatedDevices = PeripheralInventory.merge(registry, batteries: Array(bluetooth.snapshots.values))
        if devices != updatedDevices { devices = updatedDevices }
        let updatedLayers = bridge.connections.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if layers.map(\.id) != updatedLayers.map(\.id) { layers = updatedLayers }
        else if layerChanged { objectWillChange.send() }
        if bridgeTestResult != nil {
            let access = CGPreflightListenEventAccess() ? "granted" : "not granted"
            let details = updatedLayers.map { connection in
                let state = connection.state.map { "Confirmed \($0.count) layers; active \(name(connection, layer: $0.active))." } ?? "Waiting for bridge reply."
                return "\(connection.name): \(state) Requests sent: \(connection.requestsSent); reports received: \(connection.reportsReceived); last report: \(connection.lastReportLength) bytes; HID result: \(connection.lastSendResult.map(String.init) ?? "none")."
            }.joined(separator: "\n")
            let result = "Input Monitoring: \(access).\n" + (details.isEmpty ? "No Raw HID keyboard interface found." : details)
            if bridgeTestResult != result { bridgeTestResult = result }
        }
    }
    func name(_ connection: LayerConnection, layer: UInt8) -> String {
        let vendor = IOHIDDeviceGetProperty(connection.device, kIOHIDVendorIDKey as CFString) as? NSNumber
        let product = IOHIDDeviceGetProperty(connection.device, kIOHIDProductIDKey as CFString) as? NSNumber
        return profileNames[profileKey(connection)]?[String(layer)] ?? LayerProtocol.defaultName(
            layer: layer, vendor: vendor?.uint32Value ?? 0, product: product?.uint32Value ?? 0)
    }
    private func profileKey(_ connection: LayerConnection) -> String {
        // Registry IDs change after reconnect; use stable USB identity for labels.
        let device = connection.device
        let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String ?? ""
        return "\(vendor?.uint32Value ?? 0):\(product?.uint32Value ?? 0):\(serial):\(connection.name)"
    }
    func rename(_ connection: LayerConnection, layer: UInt8, name: String) {
        let key = profileKey(connection)
        profileNames[key, default: [:]][String(layer)] = String(name.prefix(60))
        guard let context else { return }
        do {
            try FileManager.default.createDirectory(at: context.dataDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(profileNames).write(to: context.dataDirectory.appendingPathComponent("profile-names.json"), options: .atomic)
        } catch { self.error = "Could not save profile labels: \(error.localizedDescription)" }
    }
}
