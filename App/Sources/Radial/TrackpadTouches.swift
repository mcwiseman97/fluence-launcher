import Foundation

/// How many fingers are on the trackpad right now.
///
/// macOS tells apps about clicks but not about how many fingers made them. The trackpad's touch feed does, through
/// the private MultitouchSupport framework, which is loaded by name at run time so a missing or changed framework
/// just means “unknown” rather than a failure to launch.
final class TrackpadTouches: @unchecked Sendable {
    static let shared = TrackpadTouches()

    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias StartStop = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void

    private let lock = NSLock()
    private var count = 0
    private var handle: UnsafeMutableRawPointer?
    private var devices: [UnsafeMutableRawPointer] = []

    /// Contacts currently on the surface of the most recently active device.
    var fingers: Int {
        if let forced = Self.forcedFingers { return forced }
        lock.lock(); defer { lock.unlock() }
        return count
    }

    /// `--fake-fingers N` pins the count, so the menu can be exercised without a trackpad (testing only).
    private static let forcedFingers: Int? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--fake-fingers"), arguments.indices.contains(index + 1) else { return nil }
        return Int(arguments[index + 1])
    }()

    private(set) var deviceCount = 0

    fileprivate func update(_ value: Int) {
        lock.lock(); count = value; lock.unlock()
    }

    @discardableResult
    func start() -> Bool {
        guard devices.isEmpty else { return true }
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let library = dlopen(path, RTLD_LAZY),
              let list = dlsym(library, "MTDeviceCreateList"),
              let register = dlsym(library, "MTRegisterContactFrameCallback"),
              let begin = dlsym(library, "MTDeviceStart") else { return false }
        handle = library
        let createList = unsafeBitCast(list, to: CreateList.self)
        let registerCallback = unsafeBitCast(register, to: Register.self)
        let startDevice = unsafeBitCast(begin, to: StartStop.self)
        guard let array = createList()?.takeRetainedValue() else { return false }
        let callback: Callback = { _, _, touches, _, _ in
            TrackpadTouches.shared.update(Int(touches))
            return 0
        }
        for index in 0..<CFArrayGetCount(array) {
            guard let device = CFArrayGetValueAtIndex(array, index) else { continue }
            let pointer = UnsafeMutableRawPointer(mutating: device)
            registerCallback(pointer, callback)
            startDevice(pointer, 0)
            devices.append(pointer)
        }
        deviceCount = devices.count
        return !devices.isEmpty
    }

    func stop() {
        guard let handle, !devices.isEmpty else { return }
        if let unregister = dlsym(handle, "MTUnregisterContactFrameCallback"), let end = dlsym(handle, "MTDeviceStop") {
            typealias Unregister = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
            let off = unsafeBitCast(unregister, to: Unregister.self)
            let halt = unsafeBitCast(end, to: Stop.self)
            let callback: Callback = { _, _, _, _, _ in 0 }
            for device in devices { off(device, callback); halt(device) }
        }
        devices = []
        deviceCount = 0
        update(0)
    }
}
