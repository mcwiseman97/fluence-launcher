import Foundation
@preconcurrency import CoreBluetooth

@MainActor final class BluetoothBattery: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var lastRead: [UUID: Date] = [:]
    private(set) var snapshots: [UUID: PeripheralSnapshot] = [:]
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    private let batteryService = CBUUID(string: "180F")
    private let batteryLevel = CBUUID(string: "2A19")
    private(set) var enabled = false
    func start() {
        guard !enabled else { refresh(); return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil else {
            onError?("Fluence Launcher must declare NSBluetoothAlwaysUsageDescription in its app Info.plist before Bluetooth battery discovery can run.")
            return
        }
        enabled = true
        central = CBCentralManager(delegate: self, queue: .main)
    }
    func stop() {
        enabled = false
        central?.stopScan()
        for peripheral in peripherals.values { peripheral.delegate = nil; central?.cancelPeripheralConnection(peripheral) }
        peripherals.removeAll(); snapshots.removeAll(); lastRead.removeAll()
        central?.delegate = nil; central = nil; onChange?()
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard enabled else { return }
        switch central.state {
        case .poweredOn:
            for peripheral in central.retrieveConnectedPeripherals(withServices: [batteryService]) { connect(peripheral) }
            // Filter to peripherals advertising the standard Battery Service.
            central.scanForPeripherals(withServices: [batteryService], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized: onError?("Bluetooth access is denied. Allow Fluence Launcher in System Settings → Privacy & Security → Bluetooth."); clearDisconnected()
        case .poweredOff: onError?("Bluetooth is turned off."); clearDisconnected()
        case .unsupported: onError?("Bluetooth LE is unavailable on this Mac."); clearDisconnected()
        default: break
        }
    }
    private func clearDisconnected() {
        snapshots.removeAll(); peripherals.removeAll(); lastRead.removeAll(); onChange?()
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) { connect(peripheral) }
    private func connect(_ peripheral: CBPeripheral) {
        guard enabled, peripherals[peripheral.identifier] == nil else { return }
        peripherals[peripheral.identifier] = peripheral; peripheral.delegate = self
        central?.connect(peripheral, options: nil)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([batteryService])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        peripherals.removeValue(forKey: peripheral.identifier)
        onError?("Could not connect to \(peripheral.name ?? "Bluetooth peripheral"): \(error?.localizedDescription ?? "connection failed")")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        peripherals.removeValue(forKey: peripheral.identifier); snapshots.removeValue(forKey: peripheral.identifier)
        lastRead.removeValue(forKey: peripheral.identifier); peripheral.delegate = nil; onChange?()
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard error == nil else { onError?(error!.localizedDescription); return }
        for service in peripheral.services ?? [] where service.uuid == batteryService { peripheral.discoverCharacteristics([batteryLevel], for: service) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard error == nil else { onError?(error!.localizedDescription); return }
        for characteristic in service.characteristics ?? [] where characteristic.uuid == batteryLevel {
            if characteristic.properties.contains(.read) { peripheral.readValue(for: characteristic) }
            if characteristic.properties.contains(.notify) { peripheral.setNotifyValue(true, for: characteristic) }
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard characteristic.uuid == batteryLevel else { return }
        guard error == nil, let data = characteristic.value, data.count == 1,
              let battery = PeripheralSnapshot.batteryPercent(Int(data[0])) else {
            snapshots.removeValue(forKey: peripheral.identifier); onChange?(); return
        }
        snapshots[peripheral.identifier] = PeripheralSnapshot(id: "ble.\(peripheral.identifier.uuidString)",
            name: peripheral.name ?? "Bluetooth LE peripheral", transport: "Bluetooth LE", kind: "Peripheral", battery: battery)
        lastRead[peripheral.identifier] = Date(); onChange?()
    }
    func refresh() {
        guard enabled, central?.state == .poweredOn else { return }
        for peripheral in peripherals.values where peripheral.state == .connected {
            guard Date().timeIntervalSince(lastRead[peripheral.identifier] ?? .distantPast) >= 60 else { continue }
            for service in peripheral.services ?? [] {
                for characteristic in service.characteristics ?? [] where characteristic.uuid == batteryLevel && characteristic.properties.contains(.read) {
                    peripheral.readValue(for: characteristic); lastRead[peripheral.identifier] = Date()
                }
            }
        }
    }
}
