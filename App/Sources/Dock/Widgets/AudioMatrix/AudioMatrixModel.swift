import AppKit
import Combine
import CoreAudio

struct ApplicationSetting: Codable, Equatable {
    var gain: Float = 1
    var outputUID: String? = nil
    /// Silences the app without losing its volume setting.
    var muted = false
    /// What the relay is told: a muted app plays at zero.
    var effectiveGain: Float { muted ? 0 : gain }
    var isNeutral: Bool { effectiveGain == 1 && outputUID == nil }
    init(gain: Float = 1, outputUID: String? = nil, muted: Bool = false) { self.gain = gain; self.outputUID = outputUID; self.muted = muted }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gain = try c.decodeIfPresent(Float.self, forKey: .gain) ?? 1
        outputUID = try c.decodeIfPresent(String.self, forKey: .outputUID)
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
    }
}
@MainActor final class AudioMatrixModel: ObservableObject {
    /// One model serves the Dock widget and the Volume Mixer tool, so two sets of taps never fight over one app.
    static let shared: AudioMatrixModel = {
        let model = AudioMatrixModel()
        model.configure(DockWidgetContext.make(widgetID: "audio-matrix"))
        return model
    }()
    static let mixingDefaultsKey = "audioMixerEnabled"
    /// How many Volume Mixer views are showing; they need the fast meter updates the Dock popup gets.
    private var toolViewers = 0
    @Published var endpoints: [AudioEndpoint] = []
    @Published var applications: [AudioApplication] = []
    @Published var settings: [String: ApplicationSetting] = [:]
    @Published var peaks: [String: Float] = [:]
    @Published var theme: DockWidgetTheme?
    @Published var error: String?
    @Published var mixingEnabled = false
    @Published var defaultOutput: AudioDeviceID = 0
    @Published var outputVolume: Float = 1
    @Published var microphoneMuted = false
    private var context: DockWidgetContext?
    private var routes: [String: ApplicationRoute] = [:]
    private var failedRoutes: Set<String> = []
    private var poll: Task<Void, Never>?
    private var visible = false
    private var lastDiscovery = Date.distantPast
    private var ownedMutes: [AudioDeviceID: UInt32] = [:]
    var outputs: [AudioEndpoint] { endpoints.filter { $0.outputs > 0 } }
    var inputs: [AudioEndpoint] { endpoints.filter { $0.inputs > 0 } }
    @Published private(set) var canMuteAll = false
    @Published private(set) var volumeElements: [UInt32] = []
    private func refreshHardwareControls() {
        let canMute = !inputs.isEmpty && inputs.allSatisfy { HAL.writable($0.id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput) }
        if canMuteAll != canMute { canMuteAll = canMute }
        if HAL.writable(defaultOutput, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput) { if volumeElements != [0] { volumeElements = [0] }; return }
        let count = outputs.first(where: { $0.id == defaultOutput })?.outputs ?? 0
        guard count > 0 else { if !volumeElements.isEmpty { volumeElements = [] }; return }
        let channels = Array(1...count)
        let elements = channels.allSatisfy { HAL.writable(defaultOutput, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: $0) } ? channels : []
        if volumeElements != elements { volumeElements = elements }
    }
    var outputName: String { outputs.first { $0.id == defaultOutput }?.name ?? "No output" }
    func configure(_ context: DockWidgetContext) {
        theme = context.theme
        guard self.context == nil else { return }
        self.context = context
        if let data = try? Data(contentsOf: context.dataDirectory.appendingPathComponent("applications.json")),
           let saved = try? JSONDecoder().decode([String: ApplicationSetting].self, from: data) {
            settings = saved.mapValues { ApplicationSetting(gain: $0.gain.isFinite ? min(1, max(0, $0.gain)) : 1, outputUID: $0.outputUID, muted: $0.muted) }
        }
        refresh()
    }
    func start() { guard !visible else { return }; visible = true; schedule(); refresh() }
    func hide() { visible = false; schedule() }
    /// The Volume Mixer view appeared or went away.
    func toolAppeared() { toolViewers += 1; schedule(); refresh() }
    func toolDisappeared() { toolViewers = max(0, toolViewers - 1); schedule() }
    /// Called at launch: routes only come back if mixing was left on (the permission was granted when it was first enabled).
    func resumeIfEnabled() {
        guard UserDefaults.standard.bool(forKey: Self.mixingDefaultsKey), !mixingEnabled,
              settings.values.contains(where: { !$0.isNeutral }) else { return }
        enableMixing(true)
    }
    private func schedule() {
        poll?.cancel(); poll = nil
        guard visible || mixingEnabled || toolViewers > 0 else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                // Level meters need half-second updates only while the popup shows them; otherwise the apps list
                // is re-read every few seconds so mixing still follows new audio apps.
                let mixing = await MainActor.run { [weak self] in self?.mixingEnabled ?? false }
                let watched = await MainActor.run { [weak self] in (self?.toolViewers ?? 0) > 0 }
                if watched { try? await Task.sleep(for: .milliseconds(500)) }
                else { await WidgetPolling.sleep(widget: "audio-matrix", fast: 0.5, slow: mixing ? 2 : 6) }
                guard !Task.isCancelled, let self else { return }
                let open = watched || WidgetPolling.isOpen("audio-matrix")
                self.refresh(discover: !open || Date().timeIntervalSince(self.lastDiscovery) >= 2)
            }
        }
    }
    func refresh() { refresh(discover: true) }
    private func refresh(discover: Bool) {
        if discover {
            lastDiscovery = Date()
            let newEndpoints = AudioEndpoint.discover()
            if endpoints != newEndpoints { endpoints = newEndpoints }
            let output = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultOutputDevice) ?? 0
            if defaultOutput != output { defaultOutput = output }
            refreshHardwareControls()
            let volume = HAL.volume(defaultOutput, element: volumeElements.first ?? 0) ?? 1
            if outputVolume != volume { outputVolume = volume }
            let muted = !inputs.isEmpty && inputs.allSatisfy { HAL.uint($0.id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput) == 1 }
            if microphoneMuted != muted { microphoneMuted = muted }
            let apps = AudioApplication.discover()
            if applications != apps { applications = apps }
            if mixingEnabled { reconcile() }
        }
        let newPeaks = routes.mapValues { min(1, $0.peak) }
        if peaks != newPeaks { peaks = newPeaks }
    }
    func enableMixing(_ enabled: Bool) {
        mixingEnabled = enabled; error = nil; failedRoutes.removeAll()
        UserDefaults.standard.set(enabled, forKey: Self.mixingDefaultsKey)
        if !enabled { releaseRoutes() }
        schedule(); refresh()
    }
    private func releaseRoutes() { for route in routes.values { route.close() }; routes.removeAll(); peaks.removeAll() }
    private func reconcile() {
        let existing = Set(applications.map(\.id))
        for id in Array(routes.keys) where !existing.contains(id) { routes.removeValue(forKey: id)?.close() }
        for app in applications {
            let setting = settings[app.id] ?? ApplicationSetting()
            // A neutral application follows its native output, without an unnecessary tap.
            guard !setting.isNeutral else { routes.removeValue(forKey: app.id)?.close(); continue }
            let output = setting.outputUID.flatMap { uid in outputs.first { $0.uid == uid } } ?? (setting.outputUID == nil ? outputs.first { $0.id == defaultOutput } : nil)
            guard let output else {
                routes.removeValue(forKey: app.id)?.close()
                error = "\(app.name)’s output is disconnected. Native playback has been restored."
                continue
            }
            if let route = routes[app.id], route.processes == app.processes,
               route.outputUID == output.uid, route.outputID == output.id {
                route.setGain(setting.effectiveGain); continue
            }
            routes.removeValue(forKey: app.id)?.close()
            guard !failedRoutes.contains(app.id) else { continue }
            do { routes[app.id] = try ApplicationRoute(processes: app.processes, output: output, gain: setting.effectiveGain) }
            catch { failedRoutes.insert(app.id); self.error = error.localizedDescription }
        }
    }
    func update(_ app: AudioApplication, gain: Float? = nil, output: String?? = nil, muted: Bool? = nil) {
        var value = settings[app.id] ?? ApplicationSetting()
        if let gain { value.gain = min(1, max(0, gain)); if gain > 0 { value.muted = false } }
        if let muted { value.muted = muted }
        if let output { value.outputUID = output }
        settings[app.id] = value; failedRoutes.remove(app.id)
        save(); if mixingEnabled { reconcile() }
    }
    private func save() {
        guard let context else { return }
        do {
            try FileManager.default.createDirectory(at: context.dataDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(settings).write(to: context.dataDirectory.appendingPathComponent("applications.json"), options: .atomic)
        } catch { self.error = "Could not save application settings: \(error.localizedDescription)" }
    }
    func selectOutput(_ id: AudioDeviceID) {
        do { try HAL.setUInt(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, id); error = nil; refresh() }
        catch { self.error = error.localizedDescription }
    }
    func setOutputVolume(_ value: Float) {
        do { for element in volumeElements { try HAL.setVolume(defaultOutput, element: element, value: value) }; outputVolume = value }
        catch { self.error = error.localizedDescription; refresh() }
    }
    func toggleMicrophone() {
        guard canMuteAll else { return }
        let target: UInt32 = microphoneMuted ? 0 : 1
        var changed: [AudioDeviceID: UInt32] = [:]
        do {
            for input in inputs {
                guard let old = HAL.uint(input.id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput) else {
                    throw AudioFailure(message: "Could not read \(input.name)’s microphone mute state.")
                }
                changed[input.id] = old
                try HAL.setUInt(input.id, kAudioDevicePropertyMute, target, scope: kAudioObjectPropertyScopeInput)
            }
            for (id, original) in changed where target == 1 && ownedMutes[id] == nil { ownedMutes[id] = original }
            if target == 0 { ownedMutes.removeAll() }
            error = nil
        } catch {
            for (id, old) in changed { try? HAL.setUInt(id, kAudioDevicePropertyMute, old, scope: kAudioObjectPropertyScopeInput) }
            self.error = error.localizedDescription
        }
        refresh()
    }
    func close() {
        poll?.cancel(); poll = nil; mixingEnabled = false; visible = false; releaseRoutes()
        for (id, old) in ownedMutes where HAL.uint(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput) == 1 {
            try? HAL.setUInt(id, kAudioDevicePropertyMute, old, scope: kAudioObjectPropertyScopeInput)
        }
        ownedMutes.removeAll()
    }
}
