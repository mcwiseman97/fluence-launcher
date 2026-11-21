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
    /// How many features are using the feed. It runs while there is at least one.
    private var users = 0
    /// Called for every frame, on the trackpad's own thread: how many fingers, and where the first one is
    /// (0…1 across from the left, 0…1 up from the bottom).
    var onFrame: (@Sendable (_ fingers: Int, _ x: Float, _ y: Float) -> Void)?

    /// Further listeners for the same frames (the Swipe Pad), alongside `onFrame`. Keyed so each can remove itself.
    private var observers: [Int: @Sendable (_ fingers: Int, _ x: Float, _ y: Float) -> Void] = [:]
    private var nextObserver = 0

    func addObserver(_ handler: @escaping @Sendable (_ fingers: Int, _ x: Float, _ y: Float) -> Void) -> Int {
        lock.lock(); defer { lock.unlock() }
        nextObserver += 1
        observers[nextObserver] = handler
        return nextObserver
    }

    func removeObserver(_ token: Int) { lock.lock(); observers[token] = nil; lock.unlock() }

    fileprivate func dispatchObservers(_ fingers: Int, _ x: Float, _ y: Float) {
        lock.lock(); let all = Array(observers.values); lock.unlock()
        for handler in all { handler(fingers, x, y) }
    }

    fileprivate func update(_ value: Int) {
        lock.lock(); count = value; lock.unlock()
    }

    @discardableResult
    func start() -> Bool {
        lock.lock(); users += 1; lock.unlock()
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
        let callback: Callback = { _, contacts, touches, _, _ in
            TrackpadTouches.shared.update(Int(touches))
            // Each contact is a fixed record; its position, as a fraction of the surface, sits 32 bytes in.
            var x: Float = 0, y: Float = 0
            if touches > 0, let contacts {
                x = contacts.load(fromByteOffset: 32, as: Float.self)
                y = contacts.load(fromByteOffset: 36, as: Float.self)
            }
            TrackpadTouches.shared.onFrame?(Int(touches), x, y)
            TrackpadTouches.shared.dispatchObservers(Int(touches), x, y)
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

    /// A tap felt through the trackpad itself. Unlike NSHapticFeedbackManager this works while another app is
    /// frontmost and is strong enough to feel without pressing. Does nothing when the private calls are missing.
    private var actuators: [UnsafeMutableRawPointer] = []
    private var actuate: (@convention(c) (UnsafeMutableRawPointer, Int32, UInt32, Float, Float) -> Int32)?
    private var actuatorsReady = false

    func tap(strong: Bool) {
        lock.lock(); defer { lock.unlock() }
        if !actuatorsReady {
            actuatorsReady = true
            if let handle,
               let fromID = dlsym(handle, "MTActuatorCreateFromDeviceID"), let open = dlsym(handle, "MTActuatorOpen"),
               let act = dlsym(handle, "MTActuatorActuate"), let idSym = dlsym(handle, "MTDeviceGetDeviceID") {
                typealias FromID = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
                typealias Open = @convention(c) (UnsafeMutableRawPointer) -> Int32
                typealias GetID = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
                actuate = unsafeBitCast(act, to: (@convention(c) (UnsafeMutableRawPointer, Int32, UInt32, Float, Float) -> Int32).self)
                for device in devices {
                    var id: UInt64 = 0
                    guard unsafeBitCast(idSym, to: GetID.self)(device, &id) == 0,
                          let actuator = unsafeBitCast(fromID, to: FromID.self)(id)?.toOpaque() else { continue }
                    if unsafeBitCast(open, to: Open.self)(actuator) == 0 { actuators.append(actuator) }
                }
            }
        }
        guard let actuate else { return }
        for actuator in actuators { _ = actuate(actuator, strong ? 6 : 5, 0, 0, 0) }
    }

    func stop() {
        lock.lock(); users = max(0, users - 1); let remaining = users; lock.unlock()
        guard remaining == 0 else { return }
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
