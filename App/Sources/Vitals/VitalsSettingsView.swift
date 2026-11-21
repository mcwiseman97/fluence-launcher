import AppKit
import ServiceManagement
import SwiftUI

extension SettingsPane {
    @MainActor static let vitals = SettingsPane(
        id: "vitals", title: "Menu Bar Vitals", symbol: "circle.circle", tint: .green,
        subtitle: "A ring, icon and bar for battery, Wi-Fi and Bluetooth, with a popover of live system readings.",
        content: { AnyView(VitalsSettingsView()) }
    )
}

private enum VitalsTab: String, CaseIterable, Identifiable {
    case indicator, popover, general
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct VitalsSettingsView: View {
    @State private var settings = VitalsSettings.shared
    @State private var model = VitalsModel.shared
    @AppStorage("vitalsSettingsTab") private var tab = VitalsTab.indicator.rawValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Picker("Section", selection: $tab) {
                    ForEach(VitalsTab.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("vitals-settings-tab")
                Toggle("Show Menu Bar Vitals", isOn: $settings.enabled)
                    .accessibilityIdentifier("vitals-enabled")
            }
            switch VitalsTab(rawValue: tab) ?? .indicator {
            case .indicator: indicator
            case .popover: popover
            case .general: general
            }
        }
        .formStyle(.settingsPage)
        .onAppear { model.refresh(); model.refreshDisk() }
    }

    // MARK: Indicator

    private var indicator: some View {
        Group {
            Section {
                preview
            } header: { Text("Preview") }

            Section {
                Picker("Shape", selection: $settings.shape) { ForEach(VitalsShape.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("vitals-shape")
                Picker("Ring", selection: $settings.ring) { ForEach(VitalsMetric.allCases) { Text($0.title).tag($0) } }
                    .accessibilityIdentifier("vitals-ring")
                Picker("Style", selection: $settings.ringStyle) { ForEach(VitalsRingStyle.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .disabled(settings.ring == .none)
                    .accessibilityIdentifier("vitals-ring-style")
                Toggle("Show percentage", isOn: $settings.showPercentage)
                    .disabled(settings.ring == .none)
            } header: { Text("Ring slot") } footer: {
                Text(settings.shape == .arc ? "An open ring with the percentage in the top gap; the bar is the short curve in the gap at the bottom." : "The ring fills clockwise from the top; the bar is the pill beside it.")
            }

            Section {
                Picker("Icon", selection: $settings.center) { ForEach(VitalsCenter.allCases) { Text($0.title).tag($0) } }
                    .accessibilityIdentifier("vitals-center")
            } header: { Text("Center slot") }

            Section {
                Picker("Bar", selection: $settings.bar) { ForEach(VitalsMetric.allCases) { Text($0.title).tag($0) } }
                    .accessibilityIdentifier("vitals-bar")
                Picker("Fill", selection: $settings.barFill) { ForEach(VitalsBarFill.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .disabled(settings.bar == .none)
                    .accessibilityIdentifier("vitals-bar-fill")
            } header: { Text("Bar slot") } footer: {
                Text("Fade changes the bar's brightness, Grow fills it up, Snap lights it in four steps.")
            }

            Section {
                LabeledContent("Icon size") {
                    HStack { Slider(value: $settings.iconSize, in: 14...22, step: 1).frame(width: 160); Text("\(Int(settings.iconSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing) }
                }
                LabeledContent("Thickness") {
                    HStack { Slider(value: $settings.thickness, in: 1...3.5, step: 0.5).frame(width: 160); Text(String(format: "%.1f pt", settings.thickness)).monospacedDigit().frame(width: 44, alignment: .trailing) }
                }
                LabeledContent("Roundness") {
                    HStack { Slider(value: $settings.roundness, in: 0...1).frame(width: 160); Text("\(Int(settings.roundness * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing) }
                }
                Toggle("Show tracks", isOn: $settings.showTracks)
            } header: { Text("Shape") }

            Section {
                Picker("Colors", selection: $settings.colorMode) { ForEach(VitalsColorMode.allCases) { Text($0.title).tag($0) } }
                    .accessibilityIdentifier("vitals-colors")
                if settings.colorMode == .custom {
                    ColorPicker("Ring color", selection: $settings.ringColor, supportsOpacity: false)
                    ColorPicker("Bar color", selection: $settings.barColor, supportsOpacity: false)
                }
            } header: { Text("Color") } footer: {
                Text(settings.colorMode == .status
                     ? "Green, orange and red for battery, CPU, memory and disk; blue for Wi-Fi."
                     : settings.colorMode == .menuBar ? "The icon follows the menu bar's light or dark look, like the system icons." : "")
            }

            if settings.wantsSampler || settings.wantsFastPoll {
                Section {
                    Label(settings.wantsSampler ? "CPU and memory refresh every two seconds while chosen." : "Volume and brightness refresh every two seconds while chosen.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var preview: some View {
        HStack(spacing: 14) {
            ForEach([true, false], id: \.self) { dark in
                let spec = VitalsRenderer.spec(settings: settings, model: model, foreground: dark ? .white : .black, moment: nil)
                let image = VitalsRenderer.image(spec)
                Image(nsImage: image)
                    .renderingMode(image.isTemplate ? .template : .original)
                    .foregroundStyle(dark ? Color.white : Color.black)
                    .scaleEffect(1.6)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(dark ? Color(white: 0.14) : Color(white: 0.94), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .id("\(spec)")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Indicator preview on a dark and a light menu bar")
    }

    // MARK: Popover

    private var popover: some View {
        Group {
            Section {
                ForEach(Array(settings.rowOrder.enumerated()), id: \.element) { index, row in
                    HStack(spacing: 10) {
                        Image(systemName: row.symbol).foregroundStyle(.white).frame(width: 24, height: 24)
                            .background(row.tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Toggle(row.title, isOn: Binding(
                            get: { !settings.hiddenRows.contains(row) },
                            set: { if $0 { settings.hiddenRows.remove(row) } else { settings.hiddenRows.insert(row) } }))
                            .accessibilityIdentifier("vitals-row-toggle-\(row.rawValue)")
                        Spacer()
                        Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(index == 0)
                            .accessibilityLabel("Move \(row.title) up")
                            .accessibilityIdentifier("vitals-row-up-\(row.rawValue)")
                        Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(index == settings.rowOrder.count - 1)
                            .accessibilityLabel("Move \(row.title) down")
                            .accessibilityIdentifier("vitals-row-down-\(row.rawValue)")
                    }
                }
            } header: { Text("Rows") } footer: {
                Text("Turn rows on or off and move them to set the order in the popover.")
            }
            Section {
                Toggle("Show details", isOn: $settings.showDetails)
                Toggle("Quick action on hover", isOn: $settings.hoverActions)
            } footer: {
                Text("Details add a second line under each row. Hovering a row swaps its value for a button, such as opening that setting or turning Wi-Fi off.")
            }
        }
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard settings.rowOrder.indices.contains(target) else { return }
        settings.rowOrder.swapAt(index, target)
    }

    // MARK: General

    private var general: some View {
        Group {
            Section {
                Toggle("Open at login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
            } footer: { Text("This is the same switch as Launcher › General. Vitals starts with Fluence.") }

            Section {
                Toggle("Plugging in", isOn: $settings.momentPlugIn)
                Toggle("AirPods or headphones connecting", isOn: $settings.momentAirPods)
            } header: { Text("Moments") } footer: {
                Text("A short label slides out beside the icon, such as “Charging 54%”, then goes away.")
            }

            Section {
                Toggle("Show the Wi-Fi network name", isOn: Binding(
                    get: { settings.showNetworkName },
                    set: { settings.showNetworkName = $0; if $0 { model.requestNetworkNameAccess() } }))
                if settings.showNetworkName, !model.networkNameAuthorized {
                    Text("macOS gives apps a network's name only with Location access. Allow it in the prompt, or in System Settings › Privacy & Security › Location Services.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } header: { Text("Wi-Fi") }

            Section {
                Label("Open Control Center settings.", systemImage: "1.circle")
                Label("Set Wi-Fi, Bluetooth and Battery to “Don't Show in Menu Bar”.", systemImage: "2.circle")
                Label("Vitals now stands in for all three.", systemImage: "3.circle")
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") { NSWorkspace.shared.open(url) }
                } label: { Label("Open Control Center Settings", systemImage: "arrow.up.forward.app") }
                    .accessibilityIdentifier("vitals-open-control-center")
            } header: { Text("Replace the system icons") } footer: {
                Text("macOS doesn't let an app remove its built-in menu bar icons, so Vitals sits beside them until you hide those yourself. Hiding them leaves the features on; only the icons go.")
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {}
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
