import AppKit
import Darwin

/// Which app a process belongs to: helpers and XPC services fold into the outermost `.app` that contains them.
struct ProcessIdentity: Sendable {
    var key: String
    var name: String
    var bundlePath: String?
}

enum ProcessList {
    nonisolated(unsafe) private static var cache: [Int32: ProcessIdentity] = [:]
    private static let lock = NSLock()

    static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return filled > 0 ? Array(pids.prefix(Int(filled)).filter { $0 > 0 }) : []
    }

    static func name(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : "pid \(pid)"
    }

    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    static func identity(of pid: Int32) -> ProcessIdentity {
        lock.lock(); let known = cache[pid]; lock.unlock()
        if let known { return known }
        let fallback = name(of: pid)
        var result = ProcessIdentity(key: fallback, name: fallback, bundlePath: nil)
        if let path = path(of: pid), let range = path.range(of: ".app/") {
            let bundlePath = "/" + String(path[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let display = FileManager.default.displayName(atPath: bundlePath).replacingOccurrences(of: ".app", with: "")
            result = ProcessIdentity(key: bundlePath, name: display, bundlePath: bundlePath)
        }
        lock.lock(); cache[pid] = result; if cache.count > 4000 { cache.removeAll() }; lock.unlock()
        return result
    }

    /// The memory macOS charges the process for (what Activity Monitor calls Memory), or nil when it won't say.
    static func footprint(of pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }
}
