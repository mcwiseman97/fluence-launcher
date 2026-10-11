import AppKit
import CoreAudio

struct AudioFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else { throw AudioFailure(message: "\(action) failed (Core Audio \(status)). Check Fluence Launcher’s audio recording permission and device availability.") }
    }
}

// HAL properties are read through typed storage; CF-valued properties transfer ownership.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
    static func uint(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: UInt32 = 0) -> UInt32? {
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size), a = address(selector, scope, element)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), a = address(selector)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var size: UInt32 = 0, a = address(selector, scope)
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = result.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size)) : []
    }
    static func writable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: UInt32 = 0) -> Bool {
        var a = address(selector, scope, element), yes: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &a, &yes) == noErr && yes.boolValue
    }
    static func setUInt(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: UInt32,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, element: UInt32 = 0) throws {
        var value = value, a = address(selector, scope, element)
        try AudioFailure.check(AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value), "Changing device state")
    }
    static func volume(_ object: AudioObjectID, element: UInt32) -> Float? {
        var value: Float = 0, size = UInt32(MemoryLayout<Float>.size), a = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, element)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    static func setVolume(_ object: AudioObjectID, element: UInt32, value: Float) throws {
        var value = min(1, max(0, value)), a = address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, element)
        try AudioFailure.check(AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<Float>.size), &value), "Changing output volume")
    }
    static func buffers(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> [UInt32] {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size >= MemoryLayout<AudioBufferList>.size else { return [] }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, memory) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).map(\.mNumberChannels)
    }
    static func validateFloatStreams(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) throws {
        for stream in ids(device, kAudioDevicePropertyStreams, scope: scope) {
            var format = AudioStreamBasicDescription(), a = address(kAudioStreamPropertyVirtualFormat)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try AudioFailure.check(AudioObjectGetPropertyData(stream, &a, 0, nil, &size, &format), "Reading stream format")
            guard format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else {
                throw AudioFailure(message: "This device does not expose native Float32 audio. Application routing is unavailable for this device.")
            }
        }
    }
}

struct AudioEndpoint: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputs: UInt32
    let outputs: UInt32
    static func discover() -> [Self] {
        HAL.ids(HAL.system, kAudioHardwarePropertyDevices).compactMap { id in
            guard let uid = HAL.string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix("fluence.audio-matrix.") else { return nil }
            let inputs = HAL.buffers(id, scope: kAudioObjectPropertyScopeInput).reduce(0, +)
            let outputs = HAL.buffers(id, scope: kAudioObjectPropertyScopeOutput).reduce(0, +)
            guard inputs + outputs > 0 else { return nil }
            return Self(id: id, uid: uid, name: HAL.string(id, kAudioObjectPropertyName) ?? uid, inputs: inputs, outputs: outputs)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
struct AudioApplication: Identifiable, Equatable {
    let id: String
    let name: String
    let processes: [AudioObjectID]
    let active: Bool
    @MainActor static func discover() -> [Self] {
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid()
        }.compactMap { app -> AudioAppIdentity? in
            guard let bundleID = app.bundleIdentifier, let bundleURL = app.bundleURL else { return nil }
            return AudioAppIdentity(pid: app.processIdentifier, bundleID: bundleID,
                                    name: app.localizedName ?? bundleID, bundleURL: bundleURL)
        }
        let processes = HAL.ids(HAL.system, kAudioHardwarePropertyProcessObjectList).compactMap { process -> AudioProcessIdentity? in
            guard let pid = HAL.uint(process, kAudioProcessPropertyPID), pid != UInt32(getpid()) else { return nil }
            let app = NSRunningApplication(processIdentifier: pid_t(pid))
            return AudioProcessIdentity(id: process, pid: pid_t(pid), bundleURL: app?.bundleURL,
                                        active: HAL.uint(process, kAudioProcessPropertyIsRunningOutput) == 1)
        }
        return group(processes, under: regularApps)
    }

    static func group(_ processes: [AudioProcessIdentity], under apps: [AudioAppIdentity]) -> [Self] {
        var groups: [String: (String, [AudioObjectID], Bool)] = [:]
        for process in processes {
            // Keep audio helpers inside their owning app's row, but exclude standalone
            // agents, daemons, menu-bar utilities, and unknown Core Audio processes.
            guard let app = apps.first(where: { $0.pid == process.pid }) ?? apps.first(where: { app in
                guard let url = process.bundleURL else { return false }
                let root = app.bundleURL.standardizedFileURL.path
                let path = url.standardizedFileURL.path
                return path == root || path.hasPrefix(root + "/")
            }) else { continue }
            var group = groups[app.bundleID] ?? (app.name, [], false)
            group.1.append(process.id); group.2 = group.2 || process.active
            groups[app.bundleID] = group
        }
        return groups.map { Self(id: $0.key, name: $0.value.0, processes: $0.value.1.sorted(), active: $0.value.2) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct AudioAppIdentity {
    let pid: pid_t
    let bundleID: String
    let name: String
    let bundleURL: URL
}

struct AudioProcessIdentity {
    let id: AudioObjectID
    let pid: pid_t
    let bundleURL: URL?
    let active: Bool
}
