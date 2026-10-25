import Foundation

struct NetEndpoint: Hashable, Sendable {
    var address: String      // "*" for a wildcard
    var port: Int?

    var isWildcard: Bool { address == "*" || address.isEmpty }
    var text: String {
        if isWildcard { return port.map { "*:\($0)" } ?? "*" }
        let host = address.contains(":") ? "[\(address)]" : address
        return port.map { "\(host):\($0)" } ?? address
    }
}

/// Where an address sits, which decides whether a hostname lookup makes sense.
enum NetAddressKind: Sendable {
    case wildcard, loopback, local, multicast, internet

    static func of(_ address: String) -> NetAddressKind {
        let a = address.split(separator: "%").first.map(String.init) ?? address
        if a == "*" || a.isEmpty || a == "0.0.0.0" || a == "::" { return .wildcard }
        if a == "::1" || a.hasPrefix("127.") { return .loopback }
        if a.contains(":") {
            let lower = a.lowercased()
            if lower.hasPrefix("fe8") || lower.hasPrefix("fe9") || lower.hasPrefix("fea") || lower.hasPrefix("feb") { return .local }   // fe80::/10
            if lower.hasPrefix("fc") || lower.hasPrefix("fd") { return .local }                                                         // unique local
            if lower.hasPrefix("ff") { return .multicast }
            if lower.hasPrefix("::ffff:"), let tail = lower.split(separator: ":").last, tail.contains(".") { return of(String(tail)) }
            return .internet
        }
        let parts = a.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return .internet }
        if parts[0] == 10 { return .local }
        if parts[0] == 172, (16...31).contains(parts[1]) { return .local }
        if parts[0] == 192, parts[1] == 168 { return .local }
        if parts[0] == 169, parts[1] == 254 { return .local }
        if parts[0] == 100, (64...127).contains(parts[1]) { return .local }     // carrier-grade NAT / Tailscale
        if (224...239).contains(parts[0]) || a == "255.255.255.255" { return .multicast }
        return .internet
    }
}

struct NetConnection: Identifiable, Hashable, Sendable {
    var id: String
    var pid: Int32
    var proto: String            // tcp4, tcp6, udp4, udp6
    var local: NetEndpoint
    var remote: NetEndpoint
    var state: String            // Established, Listen, … (empty for UDP)
    var interface: String
    var bytesIn: UInt64
    var bytesOut: UInt64
    var rttMs: Double?

    var isTCP: Bool { proto.hasPrefix("tcp") }
    var isListening: Bool { state == "Listen" }
    var remoteKind: NetAddressKind { NetAddressKind.of(remote.address) }
    /// A real conversation with another machine (not a listener, not a wildcard placeholder).
    var hasRemotePeer: Bool { !isListening && !remote.isWildcard }
}

struct NetProcess: Sendable {
    var name: String
    var pid: Int32
    var bytesIn: UInt64
    var bytesOut: UInt64
    var connections: [NetConnection]
}

/// Reads one `nettop -n -x -L 1` sample (CSV). Columns are located from the header, so a column added by a future macOS
/// does not shift the rest.
enum NettopParser {
    static func parse(_ csv: String) -> [NetProcess] {
        var processes: [NetProcess] = []
        var columns: [String: Int] = [:]
        for line in csv.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 5 else { continue }
            if fields[0] == "time" {
                columns = [:]
                for (i, name) in fields.enumerated() where !name.isEmpty { columns[name] = i }
                continue
            }
            let label = fields[1]
            func number(_ name: String) -> UInt64 { columns[name].flatMap { $0 < fields.count ? UInt64(fields[$0]) : nil } ?? 0 }
            func text(_ name: String) -> String { columns[name].flatMap { $0 < fields.count ? fields[$0] : nil } ?? "" }
            if label.contains("<->") {
                guard let current = processes.indices.last, let connection = connection(label, pid: processes[current].pid,
                        state: text("state"), interface: text("interface"), bytesIn: number("bytes_in"), bytesOut: number("bytes_out"), rtt: text("rtt_avg")) else { continue }
                processes[current].connections.append(connection)
            } else if let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]) {
                processes.append(NetProcess(name: String(label[..<dot]), pid: pid, bytesIn: number("bytes_in"), bytesOut: number("bytes_out"), connections: []))
            }
        }
        return processes
    }

    static func connection(_ label: String, pid: Int32, state: String, interface: String, bytesIn: UInt64, bytesOut: UInt64, rtt: String) -> NetConnection? {
        guard let space = label.firstIndex(of: " ") else { return nil }
        let proto = String(label[..<space])
        let rest = label[label.index(after: space)...]
        guard let arrow = rest.range(of: "<->") else { return nil }
        let v6 = proto.hasSuffix("6")
        let local = endpoint(String(rest[..<arrow.lowerBound]), v6: v6)
        let remote = endpoint(String(rest[arrow.upperBound...]), v6: v6)
        let ms = Double(rtt.split(separator: " ").first.map(String.init) ?? "")
        return NetConnection(id: "\(pid)|\(label)", pid: pid, proto: proto, local: local, remote: remote, state: state,
                             interface: interface, bytesIn: bytesIn, bytesOut: bytesOut, rttMs: ms)
    }

    /// `1.2.3.4:443`, `*:*`, `2607:f8b0::6c.993` or `fe80::1%utun5.1024`.
    static func endpoint(_ raw: String, v6: Bool) -> NetEndpoint {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let separator: Character = v6 ? "." : ":"
        guard let cut = text.lastIndex(of: separator) else { return NetEndpoint(address: text, port: nil) }
        let address = String(text[..<cut])
        let port = Int(text[text.index(after: cut)...])
        return NetEndpoint(address: address == "*" ? "*" : address, port: port)
    }
}
