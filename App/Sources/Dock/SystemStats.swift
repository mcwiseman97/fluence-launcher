import Darwin
import Foundation
import IOKit
import Observation

/// Live CPU, memory, network and disk figures, sampled once a second while a widget is looking at them.
@MainActor
@Observable
final class SystemStats {
    static let shared = SystemStats()
    static let historyLength = 60

    struct Drive: Identifiable {
        let id: String
        let name: String
        var readRate: Double = 0
        var writeRate: Double = 0
        var totalRead: UInt64 = 0
        var totalWritten: UInt64 = 0
    }

    private(set) var cpu: Double = 0
    private(set) var memoryUsed: Double = 0
    private(set) var memoryTotal: Double = Double(ProcessInfo.processInfo.physicalMemory)
    private(set) var downloadRate: Double = 0
    private(set) var uploadRate: Double = 0
    private(set) var drives: [Drive] = []
    private(set) var cpuHistory: [Double] = []
    private(set) var downloadHistory: [Double] = []
    private(set) var uploadHistory: [Double] = []

    @ObservationIgnored private var timer: Timer?
    var isSampling: Bool { timer != nil }
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var lastTicks: (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)?
    @ObservationIgnored private var lastNetwork: (received: UInt64, sent: UInt64, time: Date)?
    @ObservationIgnored private var lastDisks: [String: (read: UInt64, written: UInt64, time: Date)] = [:]

    /// Starts sampling while at least one view needs it.
    func acquire() {
        users += 1
        guard timer == nil else { return }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            FeatureMeter.shared.time(.systemStats) { MainActor.assumeIsolated { self?.sample() } }
        }
        timer?.tolerance = 0.2
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 {
            timer?.invalidate()
            timer = nil
            lastTicks = nil
            lastNetwork = nil
        }
    }

    private func sample() {
        sampleCPU()
        sampleMemory()
        sampleNetwork()
        sampleDisks()
    }

    private func push(_ history: inout [Double], _ value: Double) {
        history.append(value)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    // MARK: CPU

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let ticks = (user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
        defer { lastTicks = ticks }
        guard let last = lastTicks else { return }
        let user = Double(ticks.user &- last.user), system = Double(ticks.system &- last.system)
        let idle = Double(ticks.idle &- last.idle), nice = Double(ticks.nice &- last.nice)
        let total = user + system + idle + nice
        guard total > 0 else { return }
        cpu = (user + system + nice) / total
        push(&cpuHistory, cpu)
    }

    // MARK: Memory

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let page = Double(sysconf(_SC_PAGESIZE))
        // The same idea as Activity Monitor's "Memory Used": app memory, wired and compressed.
        memoryUsed = (Double(stats.internal_page_count) - Double(stats.purgeable_count) + Double(stats.wire_count)
                      + Double(stats.compressor_page_count)) * page
    }

    // MARK: Network

    private func sampleNetwork() {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return }
        defer { freeifaddrs(pointer) }
        var received: UInt64 = 0, sent: UInt64 = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let flags = Int32(entry.pointee.ifa_flags)
            if let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
               flags & IFF_LOOPBACK == 0, flags & IFF_UP != 0, let data = entry.pointee.ifa_data {
                let counters = data.assumingMemoryBound(to: if_data.self).pointee
                received += UInt64(counters.ifi_ibytes)
                sent += UInt64(counters.ifi_obytes)
            }
            cursor = entry.pointee.ifa_next
        }
        let now = Date()
        defer { lastNetwork = (received, sent, now) }
        guard let last = lastNetwork else { return }
        let seconds = now.timeIntervalSince(last.time)
        guard seconds > 0 else { return }
        downloadRate = DockFormat.counterRate(new: received, old: last.received, seconds: seconds)
        uploadRate = DockFormat.counterRate(new: sent, old: last.sent, seconds: seconds)
        push(&downloadHistory, downloadRate)
        push(&uploadHistory, uploadRate)
    }

    // MARK: Disks

    @ObservationIgnored private var diskNames: [String: String] = [:]

    private func sampleDisks() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var found: [Drive] = []
        let now = Date()
        var seen: Set<String> = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any] else { continue }
            let read = (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            let written = (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            // The product name sits on a parent in the registry (for example "APPLE SSD AP2048Z").
            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &entryID)
            let id = String(entryID)
            // Product names never change while a drive is attached, so the recursive registry search runs once per drive.
            let product: String?
            if let cached = diskNames[id] {
                product = cached
            } else {
                product = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "Product Name" as CFString,
                                                          kCFAllocatorDefault, IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)) as? String
                if let product { diskNames[id] = product }
            }
            seen.insert(id)
            var drive = Drive(id: id, name: (product ?? "Disk \(found.count + 1)").trimmingCharacters(in: .whitespaces), totalRead: read, totalWritten: written)
            if let last = lastDisks[id] {
                let seconds = now.timeIntervalSince(last.time)
                if seconds > 0 {
                    drive.readRate = DockFormat.counterRate(new: read, old: last.read, seconds: seconds)
                    drive.writeRate = DockFormat.counterRate(new: written, old: last.written, seconds: seconds)
                }
            }
            lastDisks[id] = (read, written, now)
            found.append(drive)
        }
        lastDisks = lastDisks.filter { seen.contains($0.key) }
        diskNames = diskNames.filter { seen.contains($0.key) }
        drives = found.sorted { $0.name < $1.name }
    }
}
