import Foundation
import CoreAudio
import AudioRelay

@MainActor final class ApplicationRoute {
    let processes: [AudioObjectID]
    let outputUID: String
    let outputID: AudioDeviceID
    private var tap: AudioObjectID = 0
    private var aggregate: AudioDeviceID = 0
    private var relay: OpaquePointer?
    var peak: Float { relay.map(AMRelayPeak) ?? 0 }
    func setGain(_ value: Float) { if let relay { AMRelaySetGain(relay, value) } }

    init(processes: [AudioObjectID], output: AudioEndpoint, gain: Float) throws {
        self.processes = processes; outputUID = output.uid; outputID = output.id
        do {
            guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil else {
                throw AudioFailure(message: "Fluence Launcher must declare NSAudioCaptureUsageDescription in its app Info.plist before application mixing can run.")
            }
            let description = CATapDescription(stereoMixdownOfProcesses: processes)
            description.name = "Fluence Audio Matrix"
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            try AudioFailure.check(AudioHardwareCreateProcessTap(description, &tap), "Creating application audio tap")
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Fluence Application Route",
                kAudioAggregateDeviceUIDKey: "fluence.audio-matrix.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: output.uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
                kAudioAggregateDeviceTapAutoStartKey: true
            ]
            try AudioFailure.check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate), "Creating application output route")
            let input = HAL.buffers(aggregate, scope: kAudioObjectPropertyScopeInput)
            let physical = HAL.buffers(output.id, scope: kAudioObjectPropertyScopeInput)
            guard input == physical + [2], HAL.buffers(aggregate, scope: kAudioObjectPropertyScopeOutput).reduce(0, +) >= 2 else {
                throw AudioFailure(message: "The selected device’s channel layout is unsupported. Choose a stereo output device.")
            }
            try HAL.validateFloatStreams(aggregate, scope: kAudioObjectPropertyScopeInput)
            try HAL.validateFloatStreams(aggregate, scope: kAudioObjectPropertyScopeOutput)
            guard let allocated = AMRelayCreate(gain) else { throw AudioFailure(message: "Could not allocate the audio relay.") }
            relay = allocated
            try AudioFailure.check(AMRelayStart(allocated, aggregate), "Starting application audio route")
        } catch { close(); throw error }
    }
    func close() {
        // Stop callbacks before freeing their state, then destroy the aggregate and tap.
        if let relay { AMRelayFree(relay); self.relay = nil }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    // Lifecycle owner must close synchronously on the main actor.
}
