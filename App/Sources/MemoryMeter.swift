import Darwin
import Foundation
import Observation
import SwiftUI

/// How much memory Fluence Launcher takes as a whole: this app plus its helper process, measured the way
/// Activity Monitor's "Memory" column does (physical footprint).
@MainActor
@Observable
final class FluenceMemory {
    static let shared = FluenceMemory()

    /// Bytes now, and the app's own part of it.
    private(set) var total: UInt64 = 0
    private(set) var app: UInt64 = 0
    /// The most recent readings, oldest first, for the small trend line.
    private(set) var history: [UInt64] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    private static let keep = 40

    /// Starts reading every two seconds while something is showing it.
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                let reading = await Task.detached(priority: .utility) { Self.read() }.value
                self?.apply(reading)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func apply(_ reading: (total: UInt64, app: UInt64)) {
        total = reading.total
        app = reading.app
        history.append(reading.total)
        if history.count > Self.keep { history.removeFirst(history.count - Self.keep) }
    }

    nonisolated private static func footprint(of pid: pid_t) -> UInt64 {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? usage.ri_phys_footprint : 0
    }

    /// The memory footprint and cumulative CPU time of the helper processes (the clipboard watcher), summed.
    nonisolated static func helperUsage() -> (footprint: UInt64, cpuNanos: UInt64) {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        var footprint: UInt64 = 0, ticks: UInt64 = 0
        for pid in helperPIDs() {
            var usage = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { continue }
            footprint += usage.ri_phys_footprint
            ticks &+= usage.ri_user_time &+ usage.ri_system_time
        }
        return (footprint, ticks &* UInt64(base.numer) / UInt64(max(base.denom, 1)))
    }

    /// This process, plus every process that runs from inside this app's bundle (its XPC helpers).
    nonisolated private static func read() -> (total: UInt64, app: UInt64) {
        let own = footprint(of: getpid())
        var total = own
        for pid in helperPIDs() { total += footprint(of: pid) }
        return (total, own)
    }

    /// The helper pids found by the last full walk of the process table. The walk (a path lookup per process on the
    /// Mac) repeats only every half minute; in between, the known pids are read directly.
    nonisolated(unsafe) private static var knownHelpers: [pid_t] = []
    nonisolated(unsafe) private static var walkedAt = Date.distantPast
    nonisolated(unsafe) private static let walkLock = NSLock()

    nonisolated private static func helperPIDs() -> [pid_t] {
        walkLock.lock(); defer { walkLock.unlock() }
        if Date().timeIntervalSince(walkedAt) < 30 {
            // Keep only pids that still run from this bundle's helpers (a vanished one reads as 0 anyway).
            return knownHelpers.filter { kill($0, 0) == 0 }
        }
        walkedAt = Date()
        let bundle = Bundle.main.bundlePath
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { knownHelpers = []; return [] }
        var pids = [pid_t](repeating: 0, count: capacity + 16)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var found: [pid_t] = []
        for pid in pids.prefix(max(count, 0)) where pid > 0 && pid != getpid() {
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0, String(cString: path).hasPrefix(bundle + "/") else { continue }
            found.append(pid)
        }
        knownHelpers = found
        return found
    }
}

/// A quick-glance memory readout for the menu bar panel: the amount and a bar that fills as the app grows.
struct MemoryMeter: View {
    @State private var memory = FluenceMemory.shared

    /// The bar is full at this size; an app that stays well under it is running lean.
    private static let scale: Double = 300 * 1_048_576
    private static let warn: Double = 240 * 1_048_576

    private var megabytes: Int { Int((Double(memory.total) / 1_048_576).rounded()) }
    private var fraction: Double { min(1, Double(memory.total) / Self.scale) }
    private var heavy: Bool { Double(memory.total) > Self.warn }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text(memory.total == 0 ? "…" : "\(megabytes) MB")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText())
            }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                GeometryReader { proxy in
                    Capsule()
                        .fill(heavy ? Color.orange : Color.white.opacity(0.85))
                        .frame(width: max(4, proxy.size.width * fraction))
                }
            }
            .frame(width: 84, height: 5)
            Text(heavy ? "Using more than usual" : "Running lean")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .animation(.easeOut(duration: 0.3), value: megabytes)
        .onAppear { memory.start() }
        .onDisappear { memory.stop() }
        .help("Memory used by Fluence Launcher and its helper")
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("menubar-memory")
        .accessibilityLabel("Memory used by Fluence Launcher")
        .accessibilityValue("\(megabytes) megabytes, \(heavy ? "more than usual" : "running lean")")
    }
}
