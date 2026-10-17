import AppKit
import Darwin
import Foundation

/// The process the system holds responsible for another one: the app a system helper is working for. This is how
/// Activity Monitor knows that a "Safari Web Content" process, which runs from inside WebKit, belongs to Safari.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsiblePID(for pid: pid_t) -> pid_t

/// One running process at one moment.
struct ProcessSample: Sendable {
    let pid: pid_t
    let uid: uid_t
    let name: String
    let path: String
    /// The process this one works for, or its own pid when it stands alone.
    let responsible: pid_t
    /// Percent of one core (so 250 means two and a half cores busy), from the change in CPU time.
    let cpu: Double
    /// What Activity Monitor calls "Memory": the process's physical footprint, in bytes.
    let footprint: UInt64
    /// False for processes this user can't read in detail or can't signal (other users, the system).
    let readable: Bool
}

/// Reads every process's CPU and memory with libproc. CPU is measured from the change in accumulated CPU time
/// between two looks, so it is a true recent figure, not a lifetime average. Processes that belong to other users
/// can't be inspected, so those come from `ps`, which is coarser but covers everything.
final class ProcessSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fluence.process-sampler", qos: .utility)
    private var lastCPU: [pid_t: (nanoseconds: UInt64, wall: UInt64)] = [:]
    private var timebase = mach_timebase_info_data_t()

    init() { mach_timebase_info(&timebase) }

    func sample() async -> [ProcessSample] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.collect()) }
        }
    }

    // MARK: Collecting

    private func nanoseconds(_ ticks: UInt64) -> UInt64 {
        timebase.denom == 0 ? ticks : ticks &* UInt64(timebase.numer) / UInt64(timebase.denom)
    }

    private func collect() -> [ProcessSample] {
        let wall = mach_absolute_time()
        var samples: [pid_t: ProcessSample] = [:]
        var seenCPU: [pid_t: (nanoseconds: UInt64, wall: UInt64)] = [:]

        for pid in allPIDs() where pid > 0 {
            var task = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size else { continue }

            let cpuNanos = nanoseconds(task.pti_total_user &+ task.pti_total_system)
            seenCPU[pid] = (cpuNanos, wall)
            var cpuPercent = 0.0
            if let last = lastCPU[pid], wall > last.wall, cpuNanos >= last.nanoseconds {
                let wallNanos = Double(nanoseconds(wall - last.wall))
                if wallNanos > 0 { cpuPercent = Double(cpuNanos - last.nanoseconds) / wallNanos * 100 }
            }

            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let uid: uid_t = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize ? bsd.pbi_uid : 0

            var footprint = UInt64(task.pti_resident_size)
            var usage = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            if status == 0, usage.ri_phys_footprint > 0 { footprint = usage.ri_phys_footprint }

            var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            let path = pathLength > 0 ? String(cString: pathBuffer) : ""
            var nameBuffer = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            var name = String(cString: nameBuffer)
            if name.isEmpty { name = (path as NSString).lastPathComponent }
            if name.isEmpty { name = "pid \(pid)" }

            let owner = responsiblePID(for: pid)
            samples[pid] = ProcessSample(pid: pid, uid: uid, name: name, path: path, responsible: owner > 0 ? owner : pid, cpu: cpuPercent,
                                         footprint: footprint, readable: true)
        }
        lastCPU = seenCPU

        // Everything libproc could not read comes from ps, so the totals aren't missing the system's own work.
        for extra in psSnapshot() where samples[extra.pid] == nil {
            samples[extra.pid] = extra
        }
        return Array(samples.values)
    }

    private func allPIDs() -> [pid_t] {
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard bytes > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(bytes) / MemoryLayout<pid_t>.size + 32)
        let written = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard written > 0 else { return [] }
        return Array(pids.prefix(Int(written) / MemoryLayout<pid_t>.size))
    }

    private func psSnapshot() -> [ProcessSample] {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/ps")
        process.arguments = ["-axo", "pid=,uid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var result: [ProcessSample] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count == 5, let pid = pid_t(parts[0]), let uid = uid_t(parts[1]),
                  let cpu = Double(parts[2]), let rss = UInt64(parts[3]) else { continue }
            let path = String(parts[4])
            result.append(ProcessSample(pid: pid, uid: uid, name: (path as NSString).lastPathComponent, path: path,
                                        responsible: pid, cpu: cpu, footprint: rss * 1024, readable: false))
        }
        return result
    }
}
