import Accelerate
import AppKit
import CoreAudio
import Observation
import os

/// Samples copied from the audio thread, read by the main thread for the visualizer. Fixed size, so the audio side
/// never allocates.
private final class SampleRing: @unchecked Sendable {
    static let size = 2048
    private var samples = [Float](repeating: 0, count: SampleRing.size)
    private var write = 0
    private let lock = OSAllocatedUnfairLock()

    func append(_ pointer: UnsafePointer<Float>, frames: Int, channels: Int) {
        lock.withLockUnchecked {
            for frame in 0..<frames {
                var mixed: Float = 0
                for channel in 0..<channels { mixed += pointer[frame * channels + channel] }
                samples[write] = mixed / Float(max(channels, 1))
                write = (write + 1) % Self.size
            }
        }
    }

    func latest(_ count: Int) -> [Float] {
        lock.withLockUnchecked {
            (0..<count).map { samples[(write - count + $0 + Self.size * 2) % Self.size] }
        }
    }
}

/// The visualizer's levels: real frequency bands from the playing app's audio when Fluence may listen to it,
/// otherwise a gentle animation that follows play and pause.
@MainActor
@Observable
final class AudioSpectrum {
    static let shared = AudioSpectrum()
    static let bandCount = 24

    /// 0…1 per band, low frequencies first.
    private(set) var bands = [Float](repeating: 0, count: AudioSpectrum.bandCount)
    /// True while the levels come from real audio.
    private(set) var isLive = false
    private(set) var problem: String?

    @ObservationIgnored private var tap: AudioObjectID = 0
    @ObservationIgnored private var aggregate: AudioDeviceID = 0
    @ObservationIgnored private var procID: AudioDeviceIOProcID?
    @ObservationIgnored private let ring = SampleRing()
    @ObservationIgnored private var tappedBundle: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var fft: vDSP.FFT<DSPSplitComplex>?
    @ObservationIgnored private var window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 1024, isHalfWindow: false)
    @ObservationIgnored private var consumers = 0
    @ObservationIgnored private var phase: Double = 0
    /// Ticks per second: full rate only for the live analysis, half for the made-up animation, and a crawl when silent.
    @ObservationIgnored private var rate: Double = 30
    @ObservationIgnored private var failedBundles: Set<String> = []
    /// Audio processes the open tap listens to, and how long the live analysis has been silent while media plays.
    @ObservationIgnored private var tappedProcesses: [AudioObjectID] = []
    @ObservationIgnored private var silentFor: Double = 0
    @ObservationIgnored private var ticks = 0

    /// Views that draw the visualizer register while they are on screen, so nothing runs when nobody is looking.
    func attach() {
        consumers += 1
        if consumers == 1 { startTimer() }
    }

    func detach() {
        consumers = max(consumers - 1, 0)
        if consumers == 0 {
            timer?.invalidate()
            timer = nil
            stopTap()
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / rate, repeats: true) { _ in
            FeatureMeter.shared.time(.notchMedia) { MainActor.assumeIsolated { AudioSpectrum.shared.tick() } }
        }
        timer.tolerance = 0.2 / rate
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let media = NowPlayingService.shared
        let prefs = NotchPreferences.shared.data
        let playing = media.isPlaying
        let bundle = media.track?.source == .system ? media.track?.bundleID : nil
        ticks += 1
        if prefs.liveAudioVisualizer, playing, let bundle {
            if tappedBundle != bundle, !failedBundles.contains(bundle) {
                startTap(for: bundle)
            } else if tappedBundle == bundle, ticks % max(Int(rate), 1) == 0, Self.audioProcesses(for: bundle) != tappedProcesses {
                // Browsers play from helper processes that come and go with tabs; follow them.
                startTap(for: bundle)
            }
        } else if tap != 0 {
            stopTap()
        }
        var target = [Float](repeating: 0, count: Self.bandCount)
        if playing {
            if isLive, let live = analyze() {
                // A tap that hears nothing while the system says audio is playing (a browser tab in a process the tap
                // doesn't cover) falls back to the gentle animation rather than sitting flat.
                silentFor = (live.max() ?? 0) < 0.05 ? silentFor + 1.0 / rate : 0
                target = silentFor > 1.5 ? synthetic() : live
            } else {
                silentFor = 0
                target = synthetic()
            }
        } else {
            silentFor = 0
        }
        // Rise fast, fall slowly, like a level meter.
        var updated = bands
        for index in updated.indices {
            let current = updated[index], next = target[index]
            let value = next > current ? current + (next - current) * 0.6 : current + (next - current) * 0.18
            updated[index] = value < 0.001 ? 0 : value
        }
        // Silent and settled: leave `bands` alone so nothing that draws it is invalidated.
        if playing || updated != bands { bands = updated }
        let desired: Double = !playing && !(bands.contains { $0 > 0.01 }) ? 1.5 : (isLive ? 30 : 15)
        if desired != rate {
            // The synthetic motion keeps its pace when the tick rate changes.
            rate = desired
            startTimer()
        }
    }

    private func synthetic() -> [Float] {
        phase += 1.0 / rate
        return (0..<Self.bandCount).map { index in
            let base = 0.35 + 0.25 * sin(phase * 2.1 + Double(index) * 0.55) + 0.2 * sin(phase * 3.7 + Double(index) * 1.3)
            let tilt = 1 - Double(index) / Double(Self.bandCount) * 0.45
            return Float(max(0.08, min(base * tilt + Double.random(in: -0.06...0.06), 1)))
        }
    }

    private func analyze() -> [Float]? {
        let count = 1024
        if fft == nil { fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self) }
        guard let fft else { return nil }
        let samples = vDSP.multiply(ring.latest(count), window)
        var real = [Float](repeating: 0, count: count / 2), imaginary = [Float](repeating: 0, count: count / 2)
        var magnitudes = [Float](repeating: 0, count: count / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                samples.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: count / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(count / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.absolute(split, result: &magnitudes)
            }
        }
        // Log-spaced bands from ~40 Hz to ~16 kHz at 48 kHz (bins are ~47 Hz wide).
        var result = [Float](repeating: 0, count: Self.bandCount)
        let low = log10(1.0), high = log10(Double(count / 2 - 1))
        for band in 0..<Self.bandCount {
            let start = Int(pow(10, low + (high - low) * Double(band) / Double(Self.bandCount)))
            let end = max(start + 1, Int(pow(10, low + (high - low) * Double(band + 1) / Double(Self.bandCount))))
            let slice = magnitudes[min(start, magnitudes.count - 1)..<min(end, magnitudes.count)]
            let peak = slice.max() ?? 0
            // Decibels mapped to 0…1, with a little extra for the quieter top end.
            let db = 20 * log10(max(peak, 1e-6) / Float(count / 4))
            let lift = Float(band) / Float(Self.bandCount) * 9
            result[band] = max(0, min((db + 62 + lift) / 58, 1))
        }
        return result
    }

    // MARK: Process tap

    private func startTap(for bundleID: String) {
        stopTap()
        tappedBundle = bundleID
        let processes = Self.audioProcesses(for: bundleID)
        guard !processes.isEmpty else {
            // The player isn't producing audio through Core Audio yet; try again on its next change.
            tappedBundle = nil
            return
        }
        tappedProcesses = processes
        do {
            let description = CATapDescription(stereoMixdownOfProcesses: processes)
            description.name = "Fluence Notch Visualizer"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try AudioFailure.check(AudioHardwareCreateProcessTap(description, &tap), "Creating the visualizer's audio tap")
            guard let output = HAL.defaultOutputUID() else { throw AudioFailure(message: "No output device.") }
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Fluence Notch Visualizer",
                kAudioAggregateDeviceUIDKey: "fluence.notch-visualizer.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: output,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
                kAudioAggregateDeviceTapAutoStartKey: true,
            ]
            try AudioFailure.check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate), "Creating the visualizer's device")
            var proc: AudioDeviceIOProcID?
            let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, DispatchQueue(label: "fluence.notch.visualizer", qos: .userInteractive),
                                                            Self.ioBlock(writingTo: ring))
            try AudioFailure.check(status, "Starting the visualizer")
            procID = proc
            try AudioFailure.check(AudioDeviceStart(aggregate, proc), "Starting the visualizer")
            isLive = true
            problem = nil
        } catch {
            failedBundles.insert(bundleID)
            problem = error.localizedDescription
            stopTap()
        }
    }

    /// The app's audio processes, only the ones outputting sound when any are (a browser has many idle helpers).
    private static func audioProcesses(for bundleID: String) -> [AudioObjectID] {
        guard let group = AudioApplication.discover().first(where: { $0.id == bundleID }) else { return [] }
        guard group.active else { return group.processes }
        return group.processes.filter { HAL.uint($0, kAudioProcessPropertyIsRunningOutput) == 1 }
    }

    /// Built outside the main actor: Core Audio calls it on its own queue.
    nonisolated private static func ioBlock(writingTo ring: SampleRing) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            // The tap's stereo mixdown is the last input buffer; the output device's own inputs (if any) come first.
            guard let buffer = buffers.last, let data = buffer.mData, buffer.mNumberChannels > 0 else { return }
            let channels = Int(buffer.mNumberChannels)
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            ring.append(data.assumingMemoryBound(to: Float.self), frames: frames, channels: channels)
        }
    }

    private func stopTap() {
        if aggregate != 0, let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
        }
        procID = nil
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        isLive = false
        tappedBundle = nil
    }

    /// Forgets tap failures, so a permission granted later is used.
    func retry() {
        failedBundles.removeAll()
        problem = nil
    }
}

extension HAL {
    static func defaultOutputUID() -> String? {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    static func defaultOutputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    /// Whether the default output is muted, or nil when it can't be muted.
    static func isOutputMuted() -> Bool? {
        guard let device = defaultOutputDevice() else { return nil }
        return uint(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput).map { $0 != 0 }
    }

    static func setOutputMuted(_ muted: Bool) -> Bool {
        guard let device = defaultOutputDevice(), writable(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput) else { return false }
        return (try? setUInt(device, kAudioDevicePropertyMute, muted ? 1 : 0, scope: kAudioObjectPropertyScopeOutput)) != nil
    }
}
