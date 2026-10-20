import SwiftUI

struct AudioMatrixView: View {
    let surface: DockWidgetSurface
    @ObservedObject var model: AudioMatrixModel
    @Environment(\.dockContentScheme) private var dockScheme
    /// The dock's own pick for the wallpaper wins over the widget's theme, so the tile reads on any wallpaper.
    private var tileColor: Color { dockScheme != nil ? .primary : Color(nsColor: model.theme?.tileTextColor ?? .labelColor) }
    var body: some View {
        Group {
            switch surface {
            case .compact:
                DockTileLabel(symbol: model.microphoneMuted ? "mic.slash.fill" : "slider.horizontal.3", caption: model.outputName)
                    .foregroundStyle(tileColor)
            case .inline:
                HStack(spacing: 9) {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 20, weight: .medium))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.outputName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text("Output").font(.system(size: 11)).opacity(0.75)
                    }
                    Spacer(minLength: 0)
                    Button(action: model.toggleMicrophone) {
                        Image(systemName: model.microphoneMuted ? "mic.slash.fill" : "mic.fill").font(.system(size: 16, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canMuteAll).help("Toggle mute on every hardware input")
                }.foregroundStyle(tileColor).padding(.horizontal, 12)
            case .popup: popup
            @unknown default: EmptyView()
            }
        }
        .tint(Color(nsColor: model.theme?.primaryTextColor ?? .labelColor))
        .environment(\.colorScheme, dockScheme ?? (model.theme?.isDark == true ? .dark : .light))
    }
    private var popup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Audio Matrix", systemImage: "slider.horizontal.3").font(.title2.bold())
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh).labelStyle(.iconOnly)
                }
                GroupBox("System output") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Output", selection: Binding(get: { model.defaultOutput }, set: model.selectOutput)) {
                            if model.outputs.isEmpty { Text("No output available").tag(UInt32(0)) }
                            ForEach(model.outputs) { Text($0.name).tag($0.id) }
                        }
                        HStack {
                            Image(systemName: "speaker.fill")
                            Slider(value: Binding(get: { Double(model.outputVolume) }, set: { model.setOutputVolume(Float($0)) }), in: 0...1)
                                .disabled(model.volumeElements.isEmpty).accessibilityLabel("System output volume")
                            Text("\(Int(model.outputVolume * 100))%").monospacedDigit().frame(width: 42)
                        }
                        if model.volumeElements.isEmpty { Text("This output has fixed hardware volume.").font(.caption).foregroundStyle(.secondary) }
                    }.padding(6)
                }
                GroupBox("Microphones") {
                    VStack(alignment: .leading, spacing: 8) {
                        Button(model.microphoneMuted ? "Unmute all inputs" : "Mute all inputs", systemImage: model.microphoneMuted ? "mic.slash.fill" : "mic.fill", action: model.toggleMicrophone)
                            .disabled(!model.canMuteAll)
                        Text(model.inputs.map(\.name).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        if !model.canMuteAll { Text("Global mute requires a writable hardware mute control on every connected input.").font(.caption).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                Toggle("Enable application mixing", isOn: Binding(get: { model.mixingEnabled }, set: model.enableMixing))
                Text("Application mixing requires Fluence Launcher’s system audio recording permission. Routes stay active while the popup is closed; disabling mixing restores native playback.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = model.error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                if model.applications.isEmpty {
                    ContentUnavailableView("No audio applications", systemImage: "waveform", description: Text("Start playback in an application to see its audio session here."))
                }
                ForEach(model.applications) { app in appRow(app) }
            }.padding(20)
        }
        .foregroundStyle(Color(nsColor: model.theme?.primaryTextColor ?? .labelColor))
    }
    private func appRow(_ app: AudioApplication) -> some View {
        let setting = model.settings[app.id] ?? ApplicationSetting()
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Circle().fill(app.active ? Color.green : Color.gray).frame(width: 7, height: 7)
                    Text(app.name).font(.headline)
                    Spacer()
                    Text(app.active ? "Streaming" : "Idle").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Slider(value: Binding(get: { Double(model.settings[app.id]?.gain ?? 1) }, set: { model.update(app, gain: Float($0)) }), in: 0...1)
                        .accessibilityLabel("\(app.name) volume")
                    Text("\(Int(setting.gain * 100))%").monospacedDigit().frame(width: 42)
                }
                Picker("Route", selection: Binding(get: { model.settings[app.id]?.outputUID ?? "" }, set: { model.update(app, output: .some($0.isEmpty ? nil : $0)) })) {
                    Text("Follow native output").tag("")
                    ForEach(model.outputs) { Text($0.name).tag($0.uid) }
                    if let uid = setting.outputUID, !model.outputs.contains(where: { $0.uid == uid }) { Text("Disconnected output").tag(uid) }
                }
                if model.peaks[app.id] != nil {
                    ProgressView(value: Double(model.peaks[app.id] ?? 0)).accessibilityLabel("\(app.name) signal peak")
                }
                Button("Reset to native playback") { model.update(app, gain: 1, output: .some(nil)) }.font(.caption)
            }.padding(5)
        }.disabled(!model.mixingEnabled)
    }
}
