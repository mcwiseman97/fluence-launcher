import AppKit
import CoreAudio
import SwiftUI

extension LauncherTool {
    @MainActor static let volumeMixer = LauncherTool(
        id: "volume-mixer", title: "Volume Mixer",
        summary: "Set the volume of each app on its own, mute apps, and send an app's sound to a different output",
        symbol: "slider.vertical.3", tint: .indigo,
        keywords: ["volume", "mixer", "per app volume", "app volume", "audio", "sound", "mute app", "audio matrix", "output", "speakers", "headphones", "airpods", "microphone"],
        screen: { dismiss in AnyView(VolumeMixerView(embedded: true, dismiss: dismiss)) },
        options: { AnyView(VolumeMixerOptions()) }
    )
}

/// The mixer in its own window, with output routing and microphones. The launcher view is the glanceable version.
@MainActor
enum VolumeMixerWindow {
    private static let window: ToolWindow = ToolWindow(
        title: "Volume Mixer", size: NSSize(width: 620, height: 700), minSize: NSSize(width: 480, height: 420),
        autosaveName: "FluenceVolumeMixerWindow"
    ) { close in AnyView(VolumeMixerView(embedded: false, dismiss: close)) }

    static func show() { window.show() }
}

struct VolumeMixerOptions: View {
    @AppStorage(AudioMatrixModel.mixingDefaultsKey) private var mixing = false

    var body: some View {
        Section {
            Toggle("Keep per-app control on", isOn: $mixing).accessibilityIdentifier("vm-setting-mixing")
        } header: { Text("Per-app control") } footer: {
            Text("When on, apps whose volume you changed stay adjusted after Fluence restarts. Turning it off hands every app back to its normal sound.")
        }
        Section("How it works") {
            Label("Each app's sound is captured by a private tap, scaled by its slider, and played to the output you choose. The app itself is untouched.", systemImage: "slider.horizontal.3")
            Label("Apps you haven't changed are never tapped, so they play exactly as before.", systemImage: "checkmark.circle")
            Label("Sliders go from silent to the app's own full volume. They can't boost past it.", systemImage: "speaker.wave.2")
        }
        Section("Safety") {
            Label("Audio is processed live in memory and never recorded or saved. macOS asks once for permission to capture app audio.", systemImage: "lock.shield")
            Label("If Fluence quits or crashes, macOS removes the taps and every app returns to normal sound.", systemImage: "arrow.uturn.backward.circle")
        }
    }
}

@MainActor
private enum MixerIcons {
    private static var cache: [String: NSImage] = [:]
    static func icon(bundleID: String) -> NSImage {
        if let hit = cache[bundleID] { return hit }
        let image: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        }
        cache[bundleID] = image
        return image
    }
}

struct VolumeMixerView: View {
    let embedded: Bool
    let dismiss: () -> Void
    @ObservedObject private var model = AudioMatrixModel.shared

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollView {
                VStack(spacing: 10) {
                    outputCard
                    mixingCard
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            .accessibilityIdentifier("vm-error")
                    }
                    appsSection
                    if !embedded { microphoneCard }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
        }
        .toolbar(.hidden)
        .onAppear { model.toolAppeared() }
        .onDisappear { model.toolDisappeared() }
        .background {
            Button("Refresh") { model.refresh() }.keyboardShortcut("r", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            if embedded { BackButton() }
            VStack(alignment: .leading, spacing: 1) {
                Text("Volume Mixer").font(.title3.weight(.semibold))
                Text(model.outputName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("vm-output-name")
            }
            Spacer(minLength: 6)
            if embedded {
                OpenInWindowButton(title: "Open Mixer", identifier: "vm-open-window") { VolumeMixerWindow.show() }
            }
            Button { model.refresh() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).themedControl(.circle)
            .help("Look for audio apps again").accessibilityLabel("Refresh")
        }
    }

    // MARK: System output

    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 16, weight: .medium)).frame(width: 28)
                Text("System output").font(.headline)
                Spacer()
                Picker("Output", selection: Binding(get: { model.defaultOutput }, set: { model.selectOutput($0) })) {
                    if model.outputs.isEmpty { Text("No output available").tag(AudioDeviceID(0)) }
                    ForEach(model.outputs) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
                .accessibilityIdentifier("vm-output-picker")
            }
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary).frame(width: 28)
                Slider(value: Binding(get: { Double(model.outputVolume) }, set: { model.setOutputVolume(Float($0)) }), in: 0...1)
                    .disabled(model.volumeElements.isEmpty)
                    .accessibilityLabel("System output volume").accessibilityIdentifier("vm-output-volume")
                Text("\(Int((model.outputVolume * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            if model.volumeElements.isEmpty {
                Text("This output has a fixed hardware volume, so macOS can't change it from here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .mixerCard(radius: 18)
    }

    // MARK: Per-app control switch

    private var mixingCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { model.mixingEnabled }, set: { model.enableMixing($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Per-app control").font(.headline)
                    Text(model.mixingEnabled
                         ? "On. Apps you adjust are played through Fluence; the rest are untouched."
                         : "Off. Turn on to use the sliders. macOS asks once to allow capturing app audio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .accessibilityIdentifier("vm-mixing-toggle")
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .mixerCard(radius: 18)
    }

    // MARK: Apps

    private var sortedApps: [AudioApplication] {
        model.applications.sorted {
            if $0.active != $1.active { return $0.active }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @ViewBuilder private var appsSection: some View {
        if model.applications.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "waveform").font(.system(size: 28)).foregroundStyle(.secondary)
                Text("No apps are using audio").font(.headline)
                Text("Start playback in an app and it appears here.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 28)
            .accessibilityIdentifier("vm-empty")
        } else {
            VStack(spacing: 8) {
                ForEach(sortedApps) { app in AppRow(app: app, model: model, embedded: embedded) }
            }
        }
    }

    // MARK: Microphones (window only)

    private var microphoneCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: model.microphoneMuted ? "mic.slash.fill" : "mic.fill").frame(width: 28)
                Text("Microphones").font(.headline)
                Spacer()
                Button(model.microphoneMuted ? "Unmute all inputs" : "Mute all inputs") { model.toggleMicrophone() }
                    .disabled(!model.canMuteAll).themedButton()
                    .accessibilityIdentifier("vm-mic-toggle")
            }
            Text(model.inputs.isEmpty ? "No microphones connected." : model.inputs.map(\.name).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            if !model.canMuteAll && !model.inputs.isEmpty {
                Text("Muting needs a hardware mute control on every connected microphone.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .mixerCard(radius: 18)
    }
}

private struct AppRow: View {
    let app: AudioApplication
    @ObservedObject var model: AudioMatrixModel
    let embedded: Bool

    private var setting: ApplicationSetting { model.settings[app.id] ?? ApplicationSetting() }
    private var routed: AudioEndpoint? { setting.outputUID.flatMap { uid in model.outputs.first { $0.uid == uid } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: MixerIcons.icon(bundleID: app.id)).resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.headline).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(app.active ? Color.green : Color.gray.opacity(0.6)).frame(width: 6, height: 6)
                        Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if !embedded { routeMenu }
                Button { model.update(app, muted: !setting.muted) } label: {
                    Image(systemName: setting.muted || setting.gain == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(setting.muted ? Color.red : Color.primary)
                        .frame(width: 30, height: 30).contentShape(Circle())
                }
                .buttonStyle(.plain).themedControl(.circle)
                .disabled(!model.mixingEnabled)
                .help(setting.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                .accessibilityLabel(setting.muted ? "Unmute \(app.name)" : "Mute \(app.name)")
                .accessibilityIdentifier("vm-mute-" + app.id)
            }
            HStack(spacing: 10) {
                Slider(value: Binding(get: { Double(setting.muted ? 0 : setting.gain) }, set: { model.update(app, gain: Float($0)) }), in: 0...1)
                    .disabled(!model.mixingEnabled)
                    .accessibilityLabel("\(app.name) volume").accessibilityIdentifier("vm-slider-" + app.id)
                Text(setting.muted ? "Muted" : "\(Int((setting.gain * 100).rounded()))%")
                    .monospacedDigit().frame(width: 48, alignment: .trailing)
                    .foregroundStyle(setting.muted ? Color.red : Color.primary)
            }
            if let peak = model.peaks[app.id] {
                ProgressView(value: Double(peak)).progressViewStyle(.linear).tint(.green)
                    .accessibilityLabel("\(app.name) signal level")
            }
            if !embedded, !setting.isNeutral || setting.muted {
                Button("Reset to normal") { model.update(app, gain: 1, output: .some(nil), muted: false) }
                    .font(.caption).buttonStyle(.link)
                    .accessibilityIdentifier("vm-reset-" + app.id)
            }
        }
        .padding(12)
        .mixerCard(radius: 16)
        .opacity(app.active || !setting.isNeutral ? 1 : 0.72)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vm-app-" + app.id)
    }

    private var statusText: String {
        var parts = [app.active ? "Playing" : "Idle"]
        if let routed { parts.append("to \(routed.name)") }
        else if setting.outputUID != nil { parts.append("output disconnected") }
        return parts.joined(separator: " · ")
    }

    private var routeMenu: some View {
        Picker("Route", selection: Binding(get: { setting.outputUID ?? "" }, set: { model.update(app, output: .some($0.isEmpty ? nil : $0)) })) {
            Text("Follow system output").tag("")
            ForEach(model.outputs) { Text($0.name).tag($0.uid) }
            if let uid = setting.outputUID, !model.outputs.contains(where: { $0.uid == uid }) { Text("Disconnected output").tag(uid) }
        }
        .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!model.mixingEnabled)
        .accessibilityLabel("\(app.name) output").accessibilityIdentifier("vm-route-" + app.id)
    }
}


/// A section that stands out with a light glass fill and a hairline edge, and no drop shadow or dark halo.
private extension View {
    func mixerCard(radius: CGFloat) -> some View { modifier(MixerCardModifier(radius: radius)) }
}

private struct MixerCardModifier: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Color.white.opacity(scheme == .dark ? 0.09 : 0.42)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.26 : 0.7), .white.opacity(scheme == .dark ? 0.06 : 0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
    }
}
