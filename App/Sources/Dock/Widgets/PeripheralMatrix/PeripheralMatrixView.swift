import SwiftUI

struct PeripheralMatrixView: View {
    let surface: DockWidgetSurface
    @ObservedObject var model: PeripheralMatrixModel
    @Environment(\.dockContentScheme) private var dockScheme
    /// The dock's own pick for the wallpaper wins over the widget's theme, so the tile reads on any wallpaper.
    private var tileColor: Color { dockScheme != nil ? .primary : Color(nsColor: model.theme?.tileTextColor ?? .labelColor) }
    var body: some View {
        Group {
            switch surface {
            case .compact:
                DockTileLabel(symbol: model.dockIcon, caption: model.lowestBattery.map { "\($0)%" } ?? "Devices")
                    .foregroundStyle(tileColor)
                    .accessibilityLabel(model.lowestPeripheral.map { "\($0.name), lowest battery" } ?? "Peripherals")
            case .inline:
                HStack(spacing: 9) {
                    Image(systemName: model.dockIcon).font(.system(size: 20, weight: .medium))
                        .accessibilityLabel(model.lowestPeripheral.map { "\($0.name), lowest battery" } ?? "Peripherals")
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(model.devices.count) device\(model.devices.count == 1 ? "" : "s")")
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(model.lowestBattery.map { "Lowest \($0)%" } ?? "No battery data")
                            .font(.system(size: 11)).opacity(0.75).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.foregroundStyle(tileColor).padding(.horizontal, 12)
            case .popup: popup
            @unknown default: EmptyView()
            }
        }.tint(Color(nsColor: model.theme?.primaryTextColor ?? .labelColor))
        .environment(\.colorScheme, dockScheme ?? (model.theme?.isDark == true ? .dark : .light))
    }
    private var popup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Peripheral Matrix", systemImage: "keyboard").font(.title2.bold())
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh).labelStyle(.iconOnly)
                }
                if let error = model.bluetoothError { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                if let error = model.error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                GroupBox("Battery overview") {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.devices.isEmpty { Text("No wireless input devices publish battery data on this Mac.").foregroundStyle(.secondary) }
                        ForEach(model.devices) { device in
                            HStack(spacing: 12) {
                                Image(systemName: device.icon).font(.title3).frame(width: 26)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name).font(.headline)
                                    Text(device.transport).font(.caption).foregroundStyle(.secondary)
                                    if let battery = device.battery { ProgressView(value: Double(battery), total: 100).tint(battery <= 20 ? .orange : .green) }
                                }
                                Spacer()
                                Text(device.batteryText).monospacedDigit().foregroundStyle(device.battery.map { $0 <= 20 } == true ? Color.orange : Color.primary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                Toggle("Discover Bluetooth LE batteries", isOn: Binding(get: { model.bluetoothEnabled }, set: model.setBluetooth))
                Text("Connects to devices exposing the standard Battery Service. Matching device status and battery readings are combined into one row. Connected headphones show battery readings when macOS reports them.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Button(action: model.openProgramming) {
                    HStack(spacing: 10) {
                        Image(systemName: "keyboard.badge.ellipsis")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("QMK Keyboard Programming").font(.headline)
                            Text("Layers, shortcuts, and key assignments").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.forward").font(.caption)
                    }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityIdentifier("peripheral.qmk.open")
                .accessibilityHint("Opens keyboard programming in a larger window.")
                Divider()
                HStack {
                    Text("Keymap layers").font(.headline)
                    Spacer()
                    Button(model.editingProfiles ? "Done" : "Rename profiles") { model.editingProfiles.toggle() }
                }
                Toggle("Connect QMK firmware bridge", isOn: Binding(get: { model.bridgeEnabled }, set: model.setBridge))
                    .accessibilityIdentifier("peripheral.bridge.enabled")
                Button("Test bridge", action: model.testBridge)
                    .disabled(!model.bridgeEnabled)
                    .accessibilityIdentifier("peripheral.bridge.test")
                    .accessibilityHint("Reconnect and check the keyboard’s live layer reply without changing its keymap.")
                if let result = model.bridgeTestResult {
                    Text(result).font(.caption).textSelection(.enabled)
                        .accessibilityIdentifier("peripheral.bridge.test-result")
                }
                Text("Requires the included VHLA Raw HID firmware bridge. Labels describe existing firmware layers; switching does not create keymaps or macros.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.bridgeEnabled && model.layers.isEmpty { Text("No QMK Raw HID interfaces found.").font(.caption).foregroundStyle(.secondary) }
                ForEach(model.layers) { connection in layerCard(connection) }
            }.padding(20)
        }.foregroundStyle(Color(nsColor: model.theme?.primaryTextColor ?? .labelColor))
    }
    private func layerCard(_ connection: LayerConnection) -> some View {
        GroupBox(connection.name) {
            VStack(alignment: .leading, spacing: 10) {
                if let state = connection.state {
                    Label("Active: \(model.name(connection, layer: state.active))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityIdentifier("peripheral.bridge.active.\(connection.id)")
                    if connection.pendingLayer != nil { ProgressView("Waiting for keyboard confirmation…").controlSize(.small) }
                    ForEach(0..<Int(state.count), id: \.self) { number in
                        let layer = UInt8(number)
                        HStack {
                            Text("\(number)").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 20)
                            if model.editingProfiles {
                                TextField("Profile name", text: Binding(get: { model.name(connection, layer: layer) }, set: { model.rename(connection, layer: layer, name: $0) }))
                            } else { Text(model.name(connection, layer: layer)) }
                            Spacer()
                            Button(state.active == layer ? "Active" : "Switch") { connection.select(layer) }
                                .disabled(state.active == layer || connection.pendingLayer != nil)
                                .accessibilityLabel("Switch \(connection.name) to \(model.name(connection, layer: layer))")
                        }
                    }
                } else {
                    Text("Firmware bridge not confirmed. Use Test bridge to retry. USB and supported bridge firmware are required.").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}
