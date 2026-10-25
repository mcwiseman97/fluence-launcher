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

    // MARK: What "usual" means
    //
    // "Usual" is not a moving average of the current run (a leak would drag it along and look normal). It is the median of
    // the settled size of the previous launches, so it only changes when a whole run has finished; a run that grows
    // against that is flagged. Two more guards: an absolute ceiling, and a check for growth inside this run.

    enum Verdict { case lean, heavy, growing }

    private static let floorsKey = "fluenceMemoryLaunchFloors"
    private static let currentKey = "fluenceMemoryCurrentFloor"
    /// Above this the app is always "heavy", whatever it used before.
    static let ceilingMB = 400.0
    /// Used until two launches have been recorded.
    static let defaultWarnMB = 240.0

    /// Background readings of this run (MB, one every two minutes), oldest first.
    @ObservationIgnored private var readings: [Double] = []
    @ObservationIgnored private let launched = Date()
    /// Settled sizes of earlier launches, oldest first (at most eight).
    private(set) var previousFloors: [Double] = {
        var list = (UserDefaults.standard.array(forKey: "fluenceMemoryLaunchFloors") as? [Double]) ?? []
        // The last run recorded its floor under its own key; it is complete now, so it joins the list.
        let last = UserDefaults.standard.double(forKey: "fluenceMemoryCurrentFloor")
        if last > 0 { list.append(last); list = Array(list.suffix(8)) }
        UserDefaults.standard.set(list, forKey: "fluenceMemoryLaunchFloors")
        UserDefaults.standard.removeObject(forKey: "fluenceMemoryCurrentFloor")
        return list
    }()

    /// The lower fifth of a set of readings: what the app sits at when it isn't busy.
    nonisolated static func floor(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.2))]
    }

    /// The size this install normally settles at, or nil until two launches have been recorded.
    var usualMB: Double? {
        guard previousFloors.count >= 2 else { return nil }
        let sorted = previousFloors.sorted()
        return sorted[sorted.count / 2]
    }

    /// Where "more than usual" starts.
    var warnMB: Double {
        guard let usual = usualMB else { return Self.defaultWarnMB }
        return min(Self.ceilingMB, max(150, usual * 1.4))
    }

    @ObservationIgnored private var recorder: Timer?

    /// Starts the slow background reading (every two minutes, loosely timed) that the baseline is built from, so the
    /// picture doesn't depend on the menu being open. Called once at launch.
    func startRecording() {
        guard recorder == nil else { return }
        let timer = Timer(timeInterval: 120, repeats: true) { _ in
            Task.detached(priority: .utility) {
                let total = Self.read().total
                await MainActor.run { FluenceMemory.shared.record(Double(total) / 1_048_576) }
            }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        recorder = timer
    }

    func record(_ mb: Double) {
        guard mb > 0 else { return }
        readings.append(mb)
        // A slow safety net: whatever was freed since the last trim goes back to the system (a no-op when nothing was).
        MemoryRelief.schedule(after: 0.5)
        if readings.count > 1200 { readings.removeFirst(readings.count - 1200) }
        // Skip the first twenty minutes (launch work) when judging where this run settles.
        let settled = Array(readings.dropFirst(10))
        if let floor = Self.floor(settled), readings.count % 5 == 0 {
            UserDefaults.standard.set(floor, forKey: Self.currentKey)
        }
    }

    /// Growth inside this run: the recent floor is clearly above the floor from earlier, whatever the baseline says.
    var isGrowing: Bool {
        guard readings.count >= 80 else { return false }        // at least two and a half hours of readings
        let early = Self.floor(Array(readings[10..<40])), recent = Self.floor(Array(readings.suffix(30)))
        guard let early, let recent else { return false }
        return recent > early * 1.3 && recent - early > 40
    }

    func verdict(for mb: Double) -> Verdict {
        if mb > Self.ceilingMB || mb > warnMB { return .heavy }
        return isGrowing ? .growing : .lean
    }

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
    nonisolated static func read() -> (total: UInt64, app: UInt64) {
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

    private var totalMB: Double { Double(memory.total) / 1_048_576 }
    private var megabytes: Int { Int(totalMB.rounded()) }
    private var verdict: FluenceMemory.Verdict { memory.verdict(for: totalMB) }
    /// The bar reaches about 80% at the warning line, so it fills as the app nears what is normal for this Mac.
    private var fraction: Double { min(1, totalMB / (memory.warnMB / 0.8)) }
    private var heavy: Bool { verdict != .lean }
    private var caption: String {
        switch verdict {
        case .lean: "Running lean"
        case .heavy: "Using more than usual"
        case .growing: "Growing over time"
        }
    }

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
            Text(caption)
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
        .accessibilityValue("\(megabytes) megabytes, \(caption.lowercased())")
    }
}
