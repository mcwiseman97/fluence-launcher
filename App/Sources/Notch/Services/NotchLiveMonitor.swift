import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps
import Observation

/// Watches the Mac for moments worth a live activity in the notch: volume and brightness changes, the output device
/// switching (AirPods connecting), the charger going in or out, a low battery, and Focus turning on or off.
/// Calls, notifications, music, timers and the rest come from their own services through `NotchActivityCenter`.
@MainActor
final class NotchLiveMonitor {
    static let shared = NotchLiveMonitor()

    private var running = false
    private var volumeDevice: AudioObjectID = 0
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var muteListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var lastVolume: Double?
    private var lastMuted: Bool?
    private var lastDevice: AudioObjectID = 0
    private var brightnessTimer: Timer?
    private var lastBrightness: Double?
    private var powerSource: CFRunLoopSource?
    private var lastOnAC: Bool?
    private var lastBatteryWarning = 100
    private var lastFocus: String??
    private var focusTimer: Timer?
    private var focusWatcher: DispatchSourceFileSystemObject?
    private var brightnessRegistered = false
    /// Changes in the first moments after starting are the current state, not news.
    private var quietUntil = Date()

    private let listenerQueue = DispatchQueue.main

    func start() {
        guard !running else { return }
        running = true
        quietUntil = Date().addingTimeInterval(1.5)
        lastVolume = SystemLevels.volume
        lastBrightness = SystemLevels.brightness
        lastDevice = HAL.defaultOutputDevice() ?? 0
        watchOutputDevice()
        watchVolume(on: lastDevice)
        startBrightness()
        startPower()
        lastFocus = .some(FocusBridge.shared.systemFocusName)
        startFocusWatch()
    }

    /// Watches the Do Not Disturb database folder; macOS rewrites Assertions.json there when a Focus changes.
    /// When the folder can't be opened (no Full Disk Access) a slow poll stands in.
    private func startFocusWatch() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB").path
        let fd = open(dir, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: .main)
            source.setEventHandler { FeatureMeter.shared.time(.notchLive) { MainActor.assumeIsolated { NotchLiveMonitor.shared.checkFocus() } } }
            source.setCancelHandler { close(fd) }
            source.resume()
            focusWatcher = source
        } else {
            let timer = Timer(timeInterval: 30, repeats: true) { _ in
                MainActor.assumeIsolated { NotchLiveMonitor.shared.checkFocus() }
            }
            timer.tolerance = 10
            RunLoop.main.add(timer, forMode: .common)
            focusTimer = timer
        }
    }

    func stop() {
        guard running else { return }
        running = false
        unwatchVolume()
        if let deviceListener {
            var address = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(HAL.system, &address, listenerQueue, deviceListener)
        }
        deviceListener = nil
        brightnessTimer?.invalidate()
        brightnessTimer = nil
        focusTimer?.invalidate()
        focusTimer = nil
        focusWatcher?.cancel()
        focusWatcher = nil
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
        powerSource = nil
    }

    private var enabled: Bool { NotchPreferences.shared.data.showActivitiesInStrip }
    private var settled: Bool { Date() >= quietUntil }

    // MARK: Volume and output device

    private func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    private func muteAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func watchVolume(on device: AudioObjectID) {
        unwatchVolume()
        guard device != 0 else { return }
        volumeDevice = device
        let volume: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { NotchLiveMonitor.shared.volumeChanged() }
        }
        var address = volumeAddress()
        if AudioObjectAddPropertyListenerBlock(device, &address, listenerQueue, volume) == noErr { volumeListener = volume }
        let mute: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { NotchLiveMonitor.shared.volumeChanged() }
        }
        var muteAddress = muteAddress()
        if AudioObjectAddPropertyListenerBlock(device, &muteAddress, listenerQueue, mute) == noErr { muteListener = mute }
        lastMuted = HAL.isOutputMuted()
    }

    private func unwatchVolume() {
        guard volumeDevice != 0 else { return }
        if let volumeListener {
            var address = volumeAddress()
            AudioObjectRemovePropertyListenerBlock(volumeDevice, &address, listenerQueue, volumeListener)
        }
        if let muteListener {
            var address = muteAddress()
            AudioObjectRemovePropertyListenerBlock(volumeDevice, &address, listenerQueue, muteListener)
        }
        volumeListener = nil
        muteListener = nil
        volumeDevice = 0
    }

    private func volumeChanged() {
        // The trackpad slider shows its own level bar; reading the volume back for every step would hold it up.
        if EdgeSliderService.shared.isAdjusting { return }
        let volume = SystemLevels.volume ?? 0
        let muted = HAL.isOutputMuted() ?? false
        defer { lastVolume = volume; lastMuted = muted }
        guard enabled, settled, abs(volume - (lastVolume ?? volume)) > 0.001 || muted != lastMuted else { return }
        let symbol = muted || volume < 0.01 ? "speaker.slash.fill"
            : volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        NotchActivityCenter.shared.level("volume", symbol: symbol, value: muted ? 0 : volume, tint: .white, label: String(localized: "Volume"))
    }

    private func watchOutputDevice() {
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { NotchLiveMonitor.shared.outputDeviceChanged() }
        }
        var address = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        if AudioObjectAddPropertyListenerBlock(HAL.system, &address, listenerQueue, listener) == noErr { deviceListener = listener }
    }

    private func outputDeviceChanged() {
        let device = HAL.defaultOutputDevice() ?? 0
        guard device != lastDevice else { return }
        lastDevice = device
        watchVolume(on: device)
        lastVolume = SystemLevels.volume
        guard enabled, settled, device != 0 else { return }
        let name = HAL.string(device, kAudioObjectPropertyName) ?? String(localized: "Output")
        let lowered = name.lowercased()
        let symbol = lowered.contains("airpods max") ? "airpodsmax"
            : lowered.contains("airpods pro") ? "airpodspro"
            : lowered.contains("airpods") ? "airpods"
            : lowered.contains("beats") ? "beats.headphones"
            : (lowered.contains("headphone") || lowered.contains("buds")) ? "headphones"
            : lowered.contains("display") || lowered.contains("tv") ? "tv" : "hifispeaker.fill"
        NotchActivityCenter.shared.flash(symbol: symbol, text: name, tint: .blue, duration: 3)
    }

    // MARK: Brightness

    private typealias RegisterBrightness = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback?) -> Int32

    /// Brightness changes arrive as a DisplayServices callback; the timer is only the fallback if that private call is missing.
    private func startBrightness() {
        guard SystemLevels.brightness != nil else { return }
        if brightnessRegistered { return }
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
           let symbol = dlsym(handle, "DisplayServicesRegisterForBrightnessChangeNotifications") {
            let callback: CFNotificationCallback = { _, _, _, _, _ in
                DispatchQueue.main.async { FeatureMeter.shared.time(.notchLive) { MainActor.assumeIsolated { NotchLiveMonitor.shared.checkBrightness() } } }
            }
            let register = unsafeBitCast(symbol, to: RegisterBrightness.self)
            if register(CGMainDisplayID(), UnsafeRawPointer(bitPattern: 1), callback) == 0 {
                brightnessRegistered = true
                return
            }
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { NotchLiveMonitor.shared.checkBrightness() }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        brightnessTimer = timer
    }

    private func checkBrightness() {
        guard let value = SystemLevels.brightness else { return }
        defer { lastBrightness = value }
        guard running, enabled, settled, let last = lastBrightness, abs(value - last) > 0.004 else { return }
        NotchActivityCenter.shared.level("brightness", symbol: value < 0.5 ? "sun.min.fill" : "sun.max.fill", value: value,
                                         tint: .yellow, label: String(localized: "Brightness"))
    }

    // MARK: Power

    private func startPower() {
        lastOnAC = Self.powerState().onAC
        guard let source = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { NotchLiveMonitor.shared.powerChanged() } }
        }, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSource = source
    }

    nonisolated private static func powerState() -> (onAC: Bool?, percent: Int?, charging: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, nil, false) }
        let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(description[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            return (source == kIOPSACPowerValue, current * 100 / maximum, description[kIOPSIsChargingKey] as? Bool ?? false)
        }
        return (nil, nil, false)
    }

    private func powerChanged() {
        let state = Self.powerState()
        guard let onAC = state.onAC, let percent = state.percent else { return }
        defer { lastOnAC = onAC }
        guard enabled else { return }
        if onAC != lastOnAC {
            if onAC {
                NotchActivityCenter.shared.show(NotchActivity(id: "power", leading: .symbol("battery.100percent.bolt"), trailing: .level(Double(percent) / 100),
                                                              tint: .green, module: nil, accessibilityText: String(localized: "Charging, \(percent)%")), for: 3)
            } else {
                NotchActivityCenter.shared.show(NotchActivity(id: "power", leading: .symbol("powerplug"), trailing: .text("\(percent)%"),
                                                              tint: .white, module: nil, accessibilityText: String(localized: "On battery, \(percent)%")), for: 2.5)
            }
            lastBatteryWarning = 100
            return
        }
        // Low battery: once at 20%, once at 10%.
        guard !onAC else { return }
        for threshold in [10, 20] where percent <= threshold && lastBatteryWarning > threshold {
            lastBatteryWarning = threshold
            NotchActivityCenter.shared.show(NotchActivity(id: "battery-low", leading: .symbol(threshold == 10 ? "battery.0percent" : "battery.25percent"),
                                                          trailing: .text("\(percent)%"), tint: .red, module: nil,
                                                          accessibilityText: String(localized: "Low battery, \(percent)%")), for: 5)
            break
        }
    }

    // MARK: Focus

    private func checkFocus() {
        let focus = FocusBridge.shared.systemFocusName
        defer { lastFocus = .some(focus) }
        guard enabled, let last = lastFocus, last != focus else { return }
        if let focus {
            NotchActivityCenter.shared.flash(symbol: "moon.fill", text: focus, tint: .indigo, duration: 2.6)
        } else {
            NotchActivityCenter.shared.flash(symbol: "moon", text: String(localized: "Focus off"), tint: .white, duration: 2)
        }
    }
}
