import AppKit
import Darwin
import Observation
import SwiftUI

/// Answers “is it me, my router, or the Internet?”: checks your router, the Internet and DNS every few seconds,
/// keeps a short history of each, and says in a sentence where the problem is.
extension BuiltInDockWidgets {
    static let networkDoctor = DockWidget(
        id: "network-doctor", title: "Network Doctor", symbol: "stethoscope",
        tile: { AnyView(DoctorTile()) },
        detail: { AnyView(DoctorPopup()) },
        detailSize: CGSize(width: 400, height: 470),
        inline: { AnyView(DoctorInline()) },
        inlineWidth: 200
    )
}

enum DoctorHealth: Equatable {
    case checking, good, slow, bad

    var color: Color {
        switch self {
        case .checking: .secondary
        case .good: .green
        case .slow: .orange
        case .bad: .red
        }
    }
}

struct DoctorDiagnosis: Equatable {
    var health: DoctorHealth
    var headline: String
    var detail: String
}

@MainActor
@Observable
final class NetworkDoctor {
    static let shared = NetworkDoctor()
    static let historyLength = 40
    nonisolated static let internetHost = "1.1.1.1"

    /// Milliseconds per check, newest last. `nil` means the check failed.
    private(set) var router: [Double?] = []
    private(set) var internet: [Double?] = []
    private(set) var dns: [Double?] = []
    private(set) var gateway: String?
    @ObservationIgnored private var holders = 0
    @ObservationIgnored private var fast = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func acquire(fast isFast: Bool = false) {
        holders += 1
        if isFast { fast += 1 }
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runChecks()
                let seconds = (self?.fast ?? 0) > 0 ? 3.0 : 12.0
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func release(fast isFast: Bool = false) {
        holders = max(0, holders - 1)
        if isFast { fast = max(0, fast - 1) }
        guard holders == 0 else { return }
        task?.cancel()
        task = nil
    }

    private func runChecks() async {
        let gateway = await Task.detached(priority: .utility) { Self.defaultGateway() }.value
        self.gateway = gateway
        async let routerTime: Double? = Task.detached(priority: .utility) {
            gateway.flatMap { Self.ping($0) }
        }.value
        let internetHost = Self.internetHost
        async let internetTime = Task.detached(priority: .utility) { Self.ping(internetHost) }.value
        async let dnsTime = Task.detached(priority: .utility) { Self.lookup() }.value
        let (r, i, d) = await (routerTime, internetTime, dnsTime)
        guard !Task.isCancelled else { return }
        router = Self.append(r, to: router)
        internet = Self.append(i, to: internet)
        dns = Self.append(d, to: dns)
    }

    private static func append(_ value: Double?, to list: [Double?]) -> [Double?] {
        var list = list
        list.append(value)
        if list.count > historyLength { list.removeFirst(list.count - historyLength) }
        return list
    }

    // MARK: Checks

    nonisolated static func defaultGateway() -> String? {
        let output = run("/sbin/route", ["-n", "get", "default"], timeout: 2)
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("gateway:") {
                let value = trimmed.dropFirst("gateway:".count).trimmingCharacters(in: .whitespaces)
                // Only a plain IPv4 address is pinged; anything else is passed over rather than handed to ping.
                if value.split(separator: ".").count == 4, value.allSatisfy({ $0.isNumber || $0 == "." }) { return value }
            }
        }
        return nil
    }

    nonisolated static func ping(_ host: String) -> Double? {
        let output = run("/sbin/ping", ["-n", "-c", "1", "-W", "1500", host], timeout: 3)
        guard let range = output.range(of: "time=") else { return nil }
        let tail = output[range.upperBound...]
        let number = tail.prefix { $0.isNumber || $0 == "." }
        return Double(number)
    }

    /// Time for the resolver to answer a name it has never seen, so a cached answer can't hide a slow server.
    nonisolated static func lookup() -> Double? {
        let name = "fluence-\(UInt32.random(in: 0...UInt32.max)).example.com"
        let start = DispatchTime.now()
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(name, nil, &hints, &result)
        if let result { freeaddrinfo(result) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        // “Name not found” is still an answer: the resolver replied. Only a timeout or no server counts as failure.
        switch status {
        case 0, EAI_NONAME: return elapsed
        default: return nil
        }
    }

    nonisolated private static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> String {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Reading the results

    static func latest(_ list: [Double?], count: Int = 3) -> [Double?] { Array(list.suffix(count)) }

    /// Average of the recent answers that arrived, or nil when none did.
    static func recentAverage(_ list: [Double?]) -> Double? {
        let values = latest(list).compactMap { $0 }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func lossPercent(_ list: [Double?]) -> Int {
        let window = list.suffix(20)
        guard !window.isEmpty else { return 0 }
        return Int((Double(window.filter { $0 == nil }.count) / Double(window.count) * 100).rounded())
    }

    var diagnosis: DoctorDiagnosis {
        guard !internet.isEmpty else { return DoctorDiagnosis(health: .checking, headline: "Checking…", detail: "Testing your connection.") }
        let routerAvg = Self.recentAverage(router)
        let internetAvg = Self.recentAverage(internet)
        let dnsAvg = Self.recentAverage(dns)

        if gateway == nil && internetAvg == nil {
            return DoctorDiagnosis(health: .bad, headline: "Not connected",
                                   detail: "This Mac has no network route. Check Wi-Fi or the cable.")
        }
        if gateway != nil, routerAvg == nil, Self.latest(router).allSatisfy({ $0 == nil }) {
            return DoctorDiagnosis(health: .bad, headline: "Can't reach your router",
                                   detail: "The problem is between this Mac and the router. Check Wi-Fi signal or the cable, or restart the router.")
        }
        if internetAvg == nil {
            return DoctorDiagnosis(health: .bad, headline: "Router is fine, Internet is not",
                                   detail: "Your router answers but nothing beyond it does. The outage is likely your provider's.")
        }
        if dnsAvg == nil || (dnsAvg ?? 0) > 800 {
            return DoctorDiagnosis(health: .slow, headline: "Internet works, DNS is struggling",
                                   detail: "Pages may fail to load by name. Try different DNS servers in Network settings.")
        }
        if let routerAvg, routerAvg > 80 {
            return DoctorDiagnosis(health: .slow, headline: "Slow link to your router",
                                   detail: "Weak Wi-Fi signal or a congested network. Moving closer or using 5 GHz usually helps.")
        }
        if let internetAvg, internetAvg > 150 {
            return DoctorDiagnosis(health: .slow, headline: "Internet is slow to respond",
                                   detail: "Your router is quick but traffic beyond it is slow. Often provider congestion.")
        }
        if Self.lossPercent(internet) >= 10 {
            return DoctorDiagnosis(health: .slow, headline: "Dropping packets",
                                   detail: "\(Self.lossPercent(internet))% of recent checks got no answer. Video calls and games will stutter.")
        }
        return DoctorDiagnosis(health: .good, headline: "Connection is healthy",
                               detail: "Router, Internet and DNS are all answering quickly.")
    }
}

private struct DoctorInline: View {
    @State private var doctor = NetworkDoctor.shared
    var body: some View {
        let diagnosis = doctor.diagnosis
        let latency = NetworkDoctor.recentAverage(doctor.internet)
        let title: String = {
            switch diagnosis.health {
            case .checking: "Checking…"
            case .good: "Network healthy"
            case .slow: "Network slow"
            case .bad: "Network problem"
            }
        }()
        DockInlineLabel(symbol: "stethoscope", title: title,
                        detail: latency.map { "\(Int($0)) ms to the Internet" } ?? "No answer",
                        tint: diagnosis.health.color)
            .onAppear { doctor.acquire() }
            .onDisappear { doctor.release() }
    }
}

private struct DoctorTile: View {
    @State private var doctor = NetworkDoctor.shared
    var body: some View {
        let diagnosis = doctor.diagnosis
        let latency = NetworkDoctor.recentAverage(doctor.internet)
        VStack(spacing: 1) {
            Image(systemName: "stethoscope").font(.system(size: 15, weight: .medium)).foregroundStyle(diagnosis.health.color)
            Text(diagnosis.health == .checking ? "…" : (latency.map(Self.shortLatency) ?? "Offline"))
                .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            Text("ping").font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(4)
        .onAppear { doctor.acquire() }
        .onDisappear { doctor.release() }
    }

    /// "42ms", or "1.3s" past a second, so it always fits the tile.
    private static func shortLatency(_ milliseconds: Double) -> String {
        milliseconds < 1000 ? "\(Int(milliseconds))ms" : String(format: "%.1fs", milliseconds / 1000)
    }
}

private struct DoctorPopup: View {
    @State private var doctor = NetworkDoctor.shared

    var body: some View {
        let diagnosis = doctor.diagnosis
        VStack(alignment: .leading, spacing: 14) {
            Label("Network Doctor", systemImage: "stethoscope").font(.headline)

            HStack(alignment: .top, spacing: 12) {
                Circle().fill(diagnosis.health.color).frame(width: 12, height: 12).padding(.top, 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(diagnosis.headline).font(.title3.weight(.semibold))
                        .accessibilityIdentifier("doctor-headline")
                    Text(diagnosis.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("doctor-detail")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(diagnosis.health.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            check("Your router", subtitle: doctor.gateway, samples: doctor.router, id: "doctor-router")
            check("The Internet", subtitle: NetworkDoctor.internetHost, samples: doctor.internet, id: "doctor-internet")
            check("DNS lookups", subtitle: "Name resolution", samples: doctor.dns, id: "doctor-dns")
            Spacer(minLength: 0)
            Text("Checked every few seconds while open, every 12 seconds otherwise.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { doctor.acquire(fast: true) }
        .onDisappear { doctor.release(fast: true) }
    }

    private func check(_ title: String, subtitle: String?, samples: [Double?], id: String) -> some View {
        let average = NetworkDoctor.recentAverage(samples)
        let loss = NetworkDoctor.lossPercent(samples)
        let values = samples.map { $0 ?? 0 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.medium))
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(samples.isEmpty ? "…" : (average.map { "\(Int($0)) ms" } ?? "No answer"))
                        .monospacedDigit().foregroundStyle(average == nil && !samples.isEmpty ? Color.red : Color.primary)
                    if loss > 0 { Text("\(loss)% lost").font(.caption).foregroundStyle(.orange) }
                }
            }
            DockSparkline(values: values, maximum: max(values.max() ?? 1, 50), tint: average == nil ? .red : .green)
        }
        .padding(10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}
