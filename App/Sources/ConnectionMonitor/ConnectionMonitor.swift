import AppKit
import Darwin
import Observation

// MARK: - Hostnames

/// Reverse-DNS for remote addresses, cached. It names the machine behind an address (often a cloud or CDN host), not
/// the site an app asked for. Lookups go to the Mac's normal DNS resolver and can be switched off.
final class HostResolver: @unchecked Sendable {
    private struct Entry { var name: String?; var date: Date }
    private let lock = NSLock()
    private var cache: [String: Entry] = [:]
    private var pending: Set<String> = []
    private let gate = DispatchSemaphore(value: 4)
    var onResolved: (@Sendable () -> Void)?

    static let hitLifetime: TimeInterval = 15 * 60
    static let missLifetime: TimeInterval = 3 * 60

    func name(for ip: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return cache[ip]?.name
    }

    /// Starts a lookup unless one is cached or running.
    func request(_ ip: String) {
        lock.lock()
        if let entry = cache[ip], Date().timeIntervalSince(entry.date) < (entry.name == nil ? Self.missLifetime : Self.hitLifetime) { lock.unlock(); return }
        guard pending.insert(ip).inserted else { lock.unlock(); return }
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            gate.wait()
            let resolved = Self.reverse(ip)
            gate.signal()
            lock.lock()
            if cache.count > 4000 { cache.removeAll() }   // bounded: a long-running monitor sees many one-off addresses
            cache[ip] = Entry(name: resolved, date: Date())
            pending.remove(ip)
            lock.unlock()
            onResolved?()
        }
    }

    func clear() { lock.lock(); cache.removeAll(); lock.unlock() }

    static func reverse(_ ip: String) -> String? {
        let address = ip.split(separator: "%").first.map(String.init) ?? ip
        var storage = sockaddr_storage()
        var length: socklen_t = 0
        if address.contains(":") {
            var v6 = sockaddr_in6()
            v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            v6.sin6_family = sa_family_t(AF_INET6)
            guard inet_pton(AF_INET6, address, &v6.sin6_addr) == 1 else { return nil }
            memcpy(&storage, &v6, MemoryLayout<sockaddr_in6>.size)
            length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        } else {
            var v4 = sockaddr_in()
            v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            v4.sin_family = sa_family_t(AF_INET)
            guard inet_pton(AF_INET, address, &v4.sin_addr) == 1 else { return nil }
            memcpy(&storage, &v4, MemoryLayout<sockaddr_in>.size)
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
        }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NAMEREQD) }
        }
        guard status == 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty || name == address ? nil : name
    }
}

// MARK: - Model

struct ConnRow: Identifiable, Sendable {
    var connection: NetConnection
    var rateIn: Double
    var rateOut: Double
    var host: String?
    var verdict: ConnVerdict
    var id: String { connection.id }
    var violates: Bool { if case .violation = verdict { return true } else { return false } }
}

struct AppTraffic: Identifiable, Sendable {
    var id: String
    var name: String
    var bundlePath: String?
    var pids: [Int32]
    var rateIn: Double
    var rateOut: Double
    var totalIn: UInt64
    var totalOut: UInt64
    var connections: [ConnRow]      // conversations with another machine
    var listening: [ConnRow]        // open ports waiting for a connection
    var violations: Int { connections.filter(\.violates).count }
    var internetCount: Int { connections.filter { $0.connection.remoteKind == .internet }.count }
}

struct RatePoint: Sendable {
    var time: Date
    var rateIn: Double
    var rateOut: Double
}

@MainActor
@Observable
final class ConnectionMonitor {
    static let shared = ConnectionMonitor()
    static let resolveKey = "connMonitorResolveHosts"
    static let alertKey = "connMonitorAlerts"
    static let intervalKey = "connMonitorInterval"

    private(set) var apps: [AppTraffic] = []
    private(set) var history: [RatePoint] = []
    private(set) var totalIn = 0.0
    private(set) var totalOut = 0.0
    private(set) var lastUpdate: Date?
    private(set) var error: String?
    private(set) var violationCount = 0
    var paused = false

    @ObservationIgnored private let resolver = HostResolver()
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var previousConn: [String: (UInt64, UInt64)] = [:]
    @ObservationIgnored private var previousProc: [Int32: (UInt64, UInt64)] = [:]
    @ObservationIgnored private var totals: [String: (UInt64, UInt64)] = [:]
    @ObservationIgnored private var previousTime: Date?
    @ObservationIgnored private var identities: [Int32: Identity] = [:]
    @ObservationIgnored private var alerted: Set<String> = []
    @ObservationIgnored private var lastProcesses: [NetProcess] = []

    struct Identity { var key: String; var name: String; var bundlePath: String? }

    init() {
        resolver.onResolved = { [weak self] in
            Task { @MainActor in self?.rebuildFromLast() }
        }
    }

    var resolvesHosts: Bool {
        get { UserDefaults.standard.object(forKey: Self.resolveKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.resolveKey); if !newValue { resolver.clear() }; rebuildFromLast() }
    }
    var interval: Double {
        let v = UserDefaults.standard.double(forKey: Self.intervalKey)
        return v >= 1 ? v : 2
    }

    // MARK: Lifecycle

    func viewerAppeared() {
        viewers += 1
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.paused { await self.sample() }
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    func viewerDisappeared() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        loop?.cancel(); loop = nil
        // Rates need two samples; forget the baseline so the next opening does not average over the gap.
        previousTime = nil; previousConn = [:]; previousProc = [:]
    }

    func togglePause() { paused.toggle(); if !paused { previousTime = nil } }

    // MARK: Sampling

    func sample() async {
        let output = await ToolProcess.run("/usr/bin/nettop", ["-n", "-x", "-L", "1"], timeout: 12)
        guard !output.out.isEmpty else {
            error = output.timedOut ? "macOS took too long to report connections." : "Could not read connections (\(output.err.trimmingCharacters(in: .whitespacesAndNewlines)))."
            return
        }
        error = nil
        let processes = await Task.detached { NettopParser.parse(output.out) }.value
        ingest(processes, at: Date())
    }

    private func ingest(_ processes: [NetProcess], at now: Date) {
        lastProcesses = processes
        let dt = previousTime.map { max(0.25, now.timeIntervalSince($0)) }
        var procRates: [Int32: (Double, Double)] = [:]
        var connRates: [String: (Double, Double)] = [:]
        var newConn: [String: (UInt64, UInt64)] = [:]
        var newProc: [Int32: (UInt64, UInt64)] = [:]
        for process in processes {
            newProc[process.pid] = (process.bytesIn, process.bytesOut)
            if let dt, let before = previousProc[process.pid] {
                let din = process.bytesIn >= before.0 ? process.bytesIn - before.0 : 0
                let dout = process.bytesOut >= before.1 ? process.bytesOut - before.1 : 0
                procRates[process.pid] = (Double(din) / dt, Double(dout) / dt)
                let key = identity(process).key
                let t = totals[key] ?? (0, 0)
                totals[key] = (t.0 + din, t.1 + dout)
            }
            for c in process.connections {
                newConn[c.id] = (c.bytesIn, c.bytesOut)
                if let dt, let b = previousConn[c.id] {
                    connRates[c.id] = (Double(c.bytesIn >= b.0 ? c.bytesIn - b.0 : 0) / dt, Double(c.bytesOut >= b.1 ? c.bytesOut - b.1 : 0) / dt)
                }
            }
        }
        previousProc = newProc; previousConn = newConn; previousTime = now
        build(processes: processes, procRates: procRates, connRates: connRates)
        lastUpdate = now
        history.append(RatePoint(time: now, rateIn: totalIn, rateOut: totalOut))
        if history.count > 120 { history.removeFirst(history.count - 120) }
    }

    /// Rebuilds the list when only hostnames or rules changed, keeping the last measured rates.
    private func rebuildFromLast() {
        let previous = Dictionary(uniqueKeysWithValues: apps.flatMap { $0.connections + $0.listening }.map { ($0.id, ($0.rateIn, $0.rateOut)) })
        let procRates = Dictionary(uniqueKeysWithValues: lastProcesses.map { p in
            (p.pid, p.connections.reduce((0.0, 0.0)) { acc, c in (acc.0 + (previous[c.id]?.0 ?? 0), acc.1 + (previous[c.id]?.1 ?? 0)) })
        })
        build(processes: lastProcesses, procRates: procRates, connRates: previous.mapValues { ($0.0, $0.1) })
    }

    private func build(processes: [NetProcess], procRates: [Int32: (Double, Double)], connRates: [String: (Double, Double)]) {
        let rules = ConnRuleStore.shared.rules, mode = ConnRuleStore.shared.mode
        let resolve = resolvesHosts
        var grouped: [String: AppTraffic] = [:]
        var rateInSum = 0.0, rateOutSum = 0.0
        for process in processes {
            let identity = identity(process)
            var app = grouped[identity.key] ?? AppTraffic(id: identity.key, name: identity.name, bundlePath: identity.bundlePath, pids: [], rateIn: 0, rateOut: 0,
                                                            totalIn: totals[identity.key]?.0 ?? 0, totalOut: totals[identity.key]?.1 ?? 0, connections: [], listening: [])
            app.pids.append(process.pid)
            let pr = procRates[process.pid] ?? (0, 0)
            app.rateIn += pr.0; app.rateOut += pr.1
            rateInSum += pr.0; rateOutSum += pr.1
            for c in process.connections {
                let rate = connRates[c.id] ?? (0, 0)
                if c.isListening {
                    app.listening.append(ConnRow(connection: c, rateIn: 0, rateOut: 0, host: nil, verdict: .none))
                    continue
                }
                guard c.hasRemotePeer || c.bytesIn + c.bytesOut > 0 else { continue }
                var host: String?
                if c.remoteKind == .internet, resolve {
                    host = resolver.name(for: c.remote.address)
                    if host == nil { resolver.request(c.remote.address) }
                }
                let verdict = c.remoteKind == .wildcard ? ConnVerdict.none :
                    ConnRuleEngine.evaluate(rules, mode: mode, app: identity.name, host: host, ip: c.remote.address, port: c.remote.port, internet: c.remoteKind == .internet)
                app.connections.append(ConnRow(connection: c, rateIn: rate.0, rateOut: rate.1, host: host, verdict: verdict))
            }
            grouped[identity.key] = app
        }
        var list = grouped.values.filter { !$0.connections.isEmpty || !$0.listening.isEmpty }
        for i in list.indices {
            list[i].connections.sort { ($0.rateIn + $0.rateOut, $0.connection.bytesIn + $0.connection.bytesOut) > ($1.rateIn + $1.rateOut, $1.connection.bytesIn + $1.connection.bytesOut) }
        }
        list.sort { a, b in
            let ra = a.rateIn + a.rateOut, rb = b.rateIn + b.rateOut
            if ra != rb { return ra > rb }
            if a.connections.count != b.connections.count { return a.connections.count > b.connections.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        apps = list
        totalIn = rateInSum; totalOut = rateOutSum
        violationCount = list.reduce(0) { $0 + $1.violations }
        alertAboutNewViolations(list)
    }

    private func alertAboutNewViolations(_ list: [AppTraffic]) {
        guard UserDefaults.standard.object(forKey: Self.alertKey) as? Bool ?? true, alerted.count < 25 else { return }
        for app in list {
            for row in app.connections {
                guard case .violation(let why) = row.verdict else { continue }
                let key = "\(app.id)|\(row.host ?? row.connection.remote.address)|\(row.connection.remote.port ?? 0)"
                guard alerted.insert(key).inserted else { continue }
                NotificationHub.shared.post(app: "Connection Monitor", title: "\(app.name) → \(row.host ?? row.connection.remote.address)",
                                            body: "Your rule flagged this connection (\(why)). Fluence can't block it; use your firewall for that.",
                                            symbol: "exclamationmark.shield")
            }
        }
    }

    // MARK: Identity

    private func identity(_ process: NetProcess) -> Identity {
        if let known = identities[process.pid] { return known }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(process.pid, &buffer, UInt32(buffer.count))
        var result = Identity(key: process.name, name: process.name, bundlePath: nil)
        if length > 0 {
            let path = String(cString: buffer)
            // The outermost .app is the app a helper belongs to.
            if let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) {
                let bundle = String(path[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let bundlePath = "/" + bundle
                let name = FileManager.default.displayName(atPath: bundlePath).replacingOccurrences(of: ".app", with: "")
                result = Identity(key: bundlePath, name: name, bundlePath: bundlePath)
            }
        }
        identities[process.pid] = result
        return result
    }

    // MARK: Export

    func csv() -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var lines = ["app,pid,protocol,local,remote,hostname,state,interface,rate_in_bps,rate_out_bps,bytes_in,bytes_out,rtt_ms,rule"]
        for app in apps {
            for row in app.connections + app.listening {
                let c = row.connection
                let rule: String
                switch row.verdict { case .allowed(let r): rule = "allowed: " + r; case .violation(let r): rule = "flagged: " + r; case .none: rule = "" }
                lines.append([q(app.name), String(c.pid), c.proto, q(c.local.text), q(c.remote.text), q(row.host ?? ""), c.state, c.interface,
                              String(Int(row.rateIn)), String(Int(row.rateOut)), String(c.bytesIn), String(c.bytesOut), c.rttMs.map { String($0) } ?? "", q(rule)].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
