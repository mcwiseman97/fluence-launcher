import AppKit
import Darwin
import Foundation
import IOKit.ps
import Observation

/// An app (or a standalone process) as the person thinks of it: every helper process rolled up under its app.
struct AppUsage: Identifiable {
    enum Concern: Int, Comparable {
        case none, watch, trouble
        static func < (a: Concern, b: Concern) -> Bool { a.rawValue < b.rawValue }
    }

    /// One kind of process inside the app ("Web Content", "Dia Helper (Renderer)"), with all of that kind added up.
    struct Part: Identifiable {
        let name: String
        var count: Int
        var cpu: Double
        var footprint: UInt64
        var id: String { name }
    }

    let id: String
    let name: String
    let bundlePath: String?
    var pids: [pid_t]
    /// What the totals are made of, for the breakdown shown when the row is opened.
    var parts: [Part] = []
    var uid: uid_t
    var cpu: Double
    var footprint: UInt64
    var concern: Concern = .none
    var reason: String?
    /// False for processes owned by the system or another user, which can be watched but not quit from here.
    var canQuit: Bool
    /// The one process worth showing when the group has several (the busiest).
    var leadPID: pid_t
    var processCount: Int { pids.count }
}

struct HealthCheck: Identifiable {
    enum Level: Int, Comparable {
        case good, watch, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    let id: String
    let title: String
    let detail: String
    let level: Level
    let symbol: String
}

@MainActor
@Observable
final class SystemHealthModel {
    static let shared = SystemHealthModel()

    enum Sort: String, CaseIterable, Identifiable {
        case cpu = "CPU", memory = "Memory"
        var id: String { rawValue }
    }

    private(set) var apps: [AppUsage] = []
    private(set) var checks: [HealthCheck] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var swapUsed: UInt64 = 0
    private(set) var diskFree: UInt64 = 0
    private(set) var diskTotal: UInt64 = 0
    private(set) var pressure = 1
    private(set) var thermal = ProcessInfo.ThermalState.nominal
    private(set) var uptime: TimeInterval = 0
    private(set) var loaded = false
    private(set) var notice: String?

    let stats = SystemStats.shared
    let cores = ProcessInfo.processInfo.activeProcessorCount

    @ObservationIgnored private let sampler = ProcessSampler()
    @ObservationIgnored private var holders = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Seconds each app has been continuously busy or heavy, for telling a spike from a problem.
    @ObservationIgnored private var hotSeconds: [String: Double] = [:]
    @ObservationIgnored private var heavySeconds: [String: Double] = [:]
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var cpuWindow: [Double] = []

    private static let interval: Double = 2

    // MARK: Lifecycle

    func acquire() {
        holders += 1
        stats.acquire()
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    func release() {
        holders = max(0, holders - 1)
        stats.release()
        guard holders == 0 else { return }
        task?.cancel()
        task = nil
        hotSeconds = [:]
        heavySeconds = [:]
        cpuWindow = []
    }

    func sorted(by sort: Sort) -> [AppUsage] {
        switch sort {
        case .cpu: apps.sorted { $0.cpu > $1.cpu }
        case .memory: apps.sorted { $0.footprint > $1.footprint }
        }
    }

    // MARK: Refresh

    private func refresh() async {
        let samples = await sampler.sample()
        guard !Task.isCancelled else { return }
        let now = Date()
        let elapsed = max(now.timeIntervalSince(lastTick), 0.5)
        lastTick = now

        var groups: [String: AppUsage] = [:]
        var lead: [String: (pid: pid_t, cpu: Double)] = [:]
        var parts: [String: [String: AppUsage.Part]] = [:]
        let me = ProcessInfo.processInfo.processIdentifier
        let myUID = getuid()
        let byPID = Dictionary(samples.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        for sample in samples {
            let (key, name, bundle) = Self.group(sample, among: byPID)
            var usage = groups[key] ?? AppUsage(id: key, name: name, bundlePath: bundle, pids: [], uid: sample.uid,
                                                cpu: 0, footprint: 0, canQuit: sample.uid == myUID && sample.readable,
                                                leadPID: sample.pid)
            usage.pids.append(sample.pid)
            usage.cpu += sample.cpu
            usage.footprint += sample.footprint
            if sample.pid == me { usage.canQuit = false }
            let currentLead = lead[key]?.cpu ?? -1
            if sample.cpu > currentLead || (currentLead < 0) { lead[key] = (sample.pid, sample.cpu); usage.leadPID = sample.pid }
            groups[key] = usage
            let partName = Self.partName(sample)
            var part = parts[key]?[partName] ?? AppUsage.Part(name: partName, count: 0, cpu: 0, footprint: 0)
            part.count += 1
            part.cpu += sample.cpu
            part.footprint += sample.footprint
            parts[key, default: [:]][partName] = part
        }

        let totalMemory = Double(ProcessInfo.processInfo.physicalMemory)
        var result: [AppUsage] = []
        for (key, var usage) in groups {
            // Keep only what could matter: anything using CPU or a meaningful amount of memory.
            guard usage.cpu >= 0.5 || usage.footprint >= 30 << 20 else {
                hotSeconds[key] = nil
                heavySeconds[key] = nil
                continue
            }
            if usage.cpu >= 80 { hotSeconds[key, default: 0] += elapsed } else { hotSeconds[key] = nil }
            let share = Double(usage.footprint) / totalMemory
            if share >= 0.25 || usage.footprint >= 4 << 30 { heavySeconds[key, default: 0] += elapsed } else { heavySeconds[key] = nil }

            let hot = hotSeconds[key] ?? 0
            if hot >= 120 || (usage.cpu >= 250 && hot >= 30) {
                usage.concern = .trouble
                usage.reason = "Has used \(Int(usage.cpu))% of a core for \(Self.duration(hot)). It may be stuck."
            } else if hot >= 20 {
                usage.concern = .watch
                usage.reason = "Busy for \(Self.duration(hot)) at \(Int(usage.cpu))% of a core."
            }
            if share >= 0.5 || usage.footprint >= 10 << 30 {
                usage.concern = max(usage.concern, .trouble)
                usage.reason = usage.reason ?? "Using \(Self.bytes(usage.footprint)), over half of your memory."
            } else if share >= 0.25 || usage.footprint >= 4 << 30 {
                usage.concern = max(usage.concern, .watch)
                usage.reason = usage.reason ?? "Using \(Self.bytes(usage.footprint)) of memory."
            }
            usage.parts = parts[key].map { Array($0.values) } ?? []
            result.append(usage)
        }
        // Forget timers for apps that are gone.
        let live = Set(groups.keys)
        hotSeconds = hotSeconds.filter { live.contains($0.key) }
        heavySeconds = heavySeconds.filter { live.contains($0.key) }
        apps = result

        readSystem()
        cpuWindow.append(stats.cpu * 100)
        if cpuWindow.count > 8 { cpuWindow.removeFirst(cpuWindow.count - 8) }
        memoryHistory.append(stats.memoryUsed / max(stats.memoryTotal, 1))
        if memoryHistory.count > 60 { memoryHistory.removeFirst(memoryHistory.count - 60) }
        checks = Self.makeChecks(model: self)
        loaded = true
    }

    // MARK: System readings

    private func readSystem() {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { pressure = Int(level) }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 { swapUsed = swap.xsu_used }

        if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
        ]) {
            diskFree = UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? 0))
            diskTotal = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        }
        thermal = ProcessInfo.processInfo.thermalState
        uptime = ProcessInfo.processInfo.systemUptime
    }

    private static func makeChecks(model: SystemHealthModel) -> [HealthCheck] {
        var checks: [HealthCheck] = []
        let window = model.cpuWindow
        let average = window.isEmpty ? 0 : window.reduce(0, +) / Double(window.count)
        let busiest = model.apps.max { $0.cpu < $1.cpu }

        // Processor
        if average >= 90 {
            checks.append(HealthCheck(id: "cpu", title: "Processor is maxed out",
                                      detail: "Averaging \(Int(average))% for the last few seconds." + (busiest.map { " \($0.name) is the busiest." } ?? ""),
                                      level: .critical, symbol: "cpu"))
        } else if average >= 70 {
            checks.append(HealthCheck(id: "cpu", title: "Processor is working hard",
                                      detail: "Averaging \(Int(average))%." + (busiest.map { " Mostly \($0.name)." } ?? ""),
                                      level: .watch, symbol: "cpu"))
        } else {
            checks.append(HealthCheck(id: "cpu", title: "Processor has headroom",
                                      detail: "Averaging \(Int(average))%.", level: .good, symbol: "cpu"))
        }

        // Memory
        let used = model.stats.memoryUsed
        let percent = Int(used / max(model.stats.memoryTotal, 1) * 100)
        switch model.pressure {
        case 4:
            checks.append(HealthCheck(id: "memory", title: "Memory is under heavy pressure",
                                      detail: "macOS is compressing and swapping hard. Quit something large.",
                                      level: .critical, symbol: "memorychip"))
        case 2:
            checks.append(HealthCheck(id: "memory", title: "Memory pressure is rising",
                                      detail: "\(percent)% in use. macOS is starting to compress memory.",
                                      level: .watch, symbol: "memorychip"))
        default:
            checks.append(HealthCheck(id: "memory", title: "Memory is comfortable",
                                      detail: "\(percent)% in use, no pressure.", level: .good, symbol: "memorychip"))
        }

        // Swap
        if model.swapUsed >= 6 << 30 {
            checks.append(HealthCheck(id: "swap", title: "Heavy swap use",
                                      detail: "\(bytes(model.swapUsed)) has spilled to disk, which slows everything.",
                                      level: .critical, symbol: "arrow.left.arrow.right"))
        } else if model.swapUsed >= 2 << 30 {
            checks.append(HealthCheck(id: "swap", title: "Some swap in use",
                                      detail: "\(bytes(model.swapUsed)) is on disk. Closing big apps will clear it.",
                                      level: .watch, symbol: "arrow.left.arrow.right"))
        }

        // Disk
        if model.diskTotal > 0 {
            let freeShare = Double(model.diskFree) / Double(model.diskTotal)
            if model.diskFree < 10 << 30 {
                checks.append(HealthCheck(id: "disk", title: "Disk is almost full",
                                          detail: "Only \(bytes(model.diskFree)) free. Updates and apps may fail.",
                                          level: .critical, symbol: "internaldrive"))
            } else if freeShare < 0.12 || model.diskFree < 25 << 30 {
                checks.append(HealthCheck(id: "disk", title: "Disk space is getting low",
                                          detail: "\(bytes(model.diskFree)) free of \(bytes(model.diskTotal)).",
                                          level: .watch, symbol: "internaldrive"))
            } else {
                checks.append(HealthCheck(id: "disk", title: "Plenty of disk space",
                                          detail: "\(bytes(model.diskFree)) free.", level: .good, symbol: "internaldrive"))
            }
        }

        // Heat
        switch model.thermal {
        case .critical:
            checks.append(HealthCheck(id: "thermal", title: "Running critically hot",
                                      detail: "The Mac is throttling to cool down.", level: .critical, symbol: "thermometer.high"))
        case .serious:
            checks.append(HealthCheck(id: "thermal", title: "Running hot",
                                      detail: "Performance may be reduced to keep temperatures down.",
                                      level: .watch, symbol: "thermometer.medium"))
        default:
            checks.append(HealthCheck(id: "thermal", title: "Temperature is fine",
                                      detail: "No thermal throttling.", level: .good, symbol: "thermometer.low"))
        }

        // Processes
        let trouble = model.apps.filter { $0.concern == .trouble }
        let watch = model.apps.filter { $0.concern == .watch }
        if let worst = trouble.first {
            let more = trouble.count > 1 ? " and \(trouble.count - 1) more" : ""
            checks.append(HealthCheck(id: "processes", title: "\(worst.name)\(more) may be misbehaving",
                                      detail: worst.reason ?? "Using a lot of resources.", level: .critical, symbol: "exclamationmark.triangle"))
        } else if let first = watch.first {
            let more = watch.count > 1 ? " and \(watch.count - 1) more" : ""
            checks.append(HealthCheck(id: "processes", title: "Keep an eye on \(first.name)\(more)",
                                      detail: first.reason ?? "Using a lot of resources.", level: .watch, symbol: "eye"))
        } else {
            checks.append(HealthCheck(id: "processes", title: "No runaway apps",
                                      detail: "Nothing has been busy or heavy for long.", level: .good, symbol: "checkmark.seal"))
        }

        // Uptime
        let days = Int(model.uptime / 86_400)
        if days >= 30 {
            checks.append(HealthCheck(id: "uptime", title: "Up for \(days) days",
                                      detail: "A restart now and then clears out accumulated slowdowns.",
                                      level: .watch, symbol: "clock.arrow.circlepath"))
        }
        return checks
    }

    var overall: HealthCheck.Level { checks.map(\.level).max() ?? .good }

    var headline: String {
        switch overall {
        case .good: "Everything looks healthy"
        case .watch: "Worth keeping an eye on"
        case .critical: "Something needs attention"
        }
    }

    /// The most important thing to say about the Mac right now.
    var summary: String {
        if let worst = checks.filter({ $0.level == overall }).first, overall != .good { return worst.title + ". " + worst.detail }
        return "CPU, memory, disk and heat are all in good shape, and no app has been misbehaving."
    }

    // MARK: Quitting

    /// Asks an app to quit, or force quits it. Returns a message when it was refused or failed.
    func quit(_ usage: AppUsage, force: Bool) -> String? {
        guard usage.canQuit else { return "\(usage.name) belongs to the system or another user and can't be quit from here." }
        let protected = ProcessActions.protectedNames
        if protected.contains(usage.name) { return "\(usage.name) is part of macOS and is left alone." }
        let me = ProcessInfo.processInfo.processIdentifier
        if usage.pids.contains(me) { return "Fluence Launcher can't quit itself from here." }

        // A GUI app is quit the normal way, which lets it save.
        if let bundle = usage.bundlePath {
            let target = URL(fileURLWithPath: bundle).resolvingSymlinksInPath().path
            if let app = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleURL?.resolvingSymlinksInPath().path == target
            }) {
                let ok = force ? app.forceTerminate() : app.terminate()
                return ok ? nil : "\(usage.name) did not accept the request."
            }
        }
        var failed = 0
        for pid in usage.pids where pid > 1 {
            if kill(pid, force ? SIGKILL : SIGTERM) != 0 { failed += 1 }
        }
        return failed == usage.pids.count ? "Not allowed to end \(usage.name)." : nil
    }

    // MARK: Helpers

    /// Which app a process belongs to: its outermost `.app` bundle, or the process itself. A system helper that runs
    /// from outside any app (Safari's Web Content processes live inside WebKit) goes with the app it is working for.
    private static func group(_ sample: ProcessSample, among all: [pid_t: ProcessSample]) -> (key: String, name: String, bundle: String?) {
        var bundle = bundlePath(of: sample.path)
        if bundle == nil, sample.path.contains(".xpc/"), sample.responsible != sample.pid,
           let owner = all[sample.responsible], owner.uid == sample.uid {
            bundle = bundlePath(of: owner.path)
        }
        if let bundle {
            let name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            return (bundle, name, bundle)
        }
        return ("\(sample.uid):\(sample.name)", sample.name, nil)
    }

    private static func bundlePath(of path: String) -> String? {
        if let range = path.range(of: ".app/") { return String(path[..<range.lowerBound]) + ".app" }
        return path.hasSuffix(".app") ? path : nil
    }

    /// A process's name as a line in the breakdown. WebKit's helpers get the names Activity Monitor uses.
    private static func partName(_ sample: ProcessSample) -> String {
        switch (sample.path as NSString).lastPathComponent {
        case "com.apple.WebKit.WebContent": "Web Content"
        case "com.apple.WebKit.Networking": "Networking"
        case "com.apple.WebKit.GPU": "Graphics and Media"
        default: sample.name
        }
    }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(value, UInt64(Int64.max / 2))), countStyle: .memory)
    }

    static func duration(_ seconds: Double) -> String {
        seconds < 90 ? "\(Int(seconds)) seconds" : "\(Int(seconds / 60)) minutes"
    }
}
