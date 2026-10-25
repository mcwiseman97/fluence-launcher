import Foundation

/// `--connections-selftest` checks the parser and rule engine, then takes two live readings to prove the rates work.
@MainActor
enum ConnectionSelfTest {
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print((ok ? "PASS " : "FAIL ") + name + (ok || detail.isEmpty ? "" : "  → " + detail))
            if !ok { failures += 1 }
            fflush(stdout)
        }
        let sample = """
        time,,interface,state,bytes_in,bytes_out,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch,
        16:38:16.566067,apsd.374,,,1379039,932564,24,0,120486,,,,,,,,,,,,
        16:38:16.561499,tcp4 192.168.1.176:53850<->17.57.144.93:5223,en7,Established,1379039,932564,24,0,120486,4.31 ms,131072,437760,RD,-,cubic,-,-,-,-,ch,
        16:38:16.566108,Claude Helper.82785,,,174335,231860,31,0,0,,,,,,,,,,,,
        16:38:16.563571,tcp6 2600:1700:1bea:e400:b503:a11e:f3f:f8ef.49682<->2607:6bc0::10.443,en7,Established,148651,83232,31,0,0,4.22 ms,131072,131072,BE,-,cubic,-,-,-,-,so,
        16:38:16.562230,tcp4 127.0.0.1:631<->*:*,lo0,Listen,,,,,,,,,,-,cubic,-,-,-,-,so,
        16:38:16.562298,tcp6 fe80::ea4a:2bc8:fe8e:ab0f%utun5.1024<->fe80::93aa:5874:78cd:3dc8%utun5.1024,utun5,Established,1556,1545,533,0,531,163.44 ms,131264,131264,CTL,-,cubic,-,-,-,-,so,
        16:38:16.571,udp4 *:5353<->*:*,,,,,,,,,,,,,,,,,,so,
        """
        let procs = NettopParser.parse(sample)
        check("parses processes", procs.count == 2 && procs[0].name == "apsd" && procs[0].pid == 374 && procs[1].name == "Claude Helper" && procs[1].pid == 82785, "\(procs.map(\.name))")
        check("process bytes", procs[0].bytesIn == 1379039 && procs[0].bytesOut == 932564)
        let first = procs[0].connections[0]
        check("v4 connection", first.proto == "tcp4" && first.remote == NetEndpoint(address: "17.57.144.93", port: 5223) && first.local.port == 53850 && first.state == "Established" && first.rttMs == 4.31, "\(first)")
        let v6 = procs[1].connections[0]
        check("v6 connection", v6.remote == NetEndpoint(address: "2607:6bc0::10", port: 443) && v6.local.address.hasPrefix("2600:1700"), "\(v6.remote)")
        let listen = procs[1].connections[1]
        check("listener", listen.isListening && listen.remote.isWildcard && listen.local.port == 631 && !listen.hasRemotePeer)
        let linkLocal = procs[1].connections[2]
        check("link-local v6 with scope", linkLocal.remote.port == 1024 && linkLocal.remote.address.hasPrefix("fe80::93aa") && linkLocal.remoteKind == .local, "\(linkLocal.remote)")
        check("udp wildcard", procs[1].connections.count == 4 && procs[1].connections[3].proto == "udp4" && procs[1].connections[3].remote.isWildcard)
        check("address kinds", NetAddressKind.of("10.1.2.3") == .local && NetAddressKind.of("8.8.8.8") == .internet && NetAddressKind.of("127.0.0.1") == .loopback
              && NetAddressKind.of("::1") == .loopback && NetAddressKind.of("2607:f8b0::6c") == .internet && NetAddressKind.of("172.20.0.1") == .local && NetAddressKind.of("172.40.0.1") == .internet
              && NetAddressKind.of("224.0.0.251") == .multicast && NetAddressKind.of("fe80::1%en0") == .local && NetAddressKind.of("100.64.1.1") == .local)
        check("endpoint text", NetEndpoint(address: "2607::1", port: 443).text == "[2607::1]:443" && NetEndpoint(address: "1.2.3.4", port: 80).text == "1.2.3.4:80")

        let block = ConnRule(verdict: .block, app: "chrome", host: "*.doubleclick.net", port: nil)
        let allow = ConnRule(verdict: .allow, app: "", host: "example.com", port: 443)
        check("glob host", block.matches(app: "Google Chrome", host: "ad.doubleclick.net", ip: "1.1.1.1", port: 443))
        check("glob misses other host", !block.matches(app: "Google Chrome", host: "example.com", ip: "1.1.1.1", port: 443))
        check("app filter", !block.matches(app: "Safari", host: "ad.doubleclick.net", ip: "1.1.1.1", port: 443))
        check("bare domain covers subdomains", allow.matches(app: "x", host: "api.example.com", ip: "9.9.9.9", port: 443) && !allow.matches(app: "x", host: "api.example.com", ip: "9.9.9.9", port: 80))
        check("ip glob", ConnRule(verdict: .block, host: "142.250.*").matches(app: "a", host: nil, ip: "142.250.64.1", port: 443))
        check("empty rule matches nothing in engine",
              ConnRuleEngine.evaluate([ConnRule(verdict: .block)], mode: .blockList, app: "a", host: "h", ip: "1.1.1.1", port: 1, internet: true) == .none)
        check("block rule flags", { if case .violation = ConnRuleEngine.evaluate([block], mode: .blockList, app: "Chrome", host: "x.doubleclick.net", ip: "1.1.1.1", port: 443, internet: true) { return true } else { return false } }())
        check("allow list flags unknown", { if case .violation = ConnRuleEngine.evaluate([allow], mode: .allowList, app: "Chrome", host: "other.org", ip: "1.1.1.1", port: 443, internet: true) { return true } else { return false } }())
        check("allow list passes allowed", { if case .allowed = ConnRuleEngine.evaluate([allow], mode: .allowList, app: "Chrome", host: "example.com", ip: "1.1.1.1", port: 443, internet: true) { return true } else { return false } }())
        check("allow list ignores local network", ConnRuleEngine.evaluate([allow], mode: .allowList, app: "a", host: nil, ip: "192.168.1.5", port: 80, internet: false) == .none)

        check("reverse lookup rejects junk", HostResolver.reverse("not-an-ip") == nil)

        Task { @MainActor in
            let monitor = ConnectionMonitor.shared
            await monitor.sample()
            try? await Task.sleep(for: .seconds(2))
            await monitor.sample()
            check("live: apps listed", !monitor.apps.isEmpty, monitor.error ?? "none")
            check("live: connections exist", monitor.apps.contains { !$0.connections.isEmpty })
            check("live: rates are finite", monitor.totalIn.isFinite && monitor.totalOut.isFinite && monitor.totalIn >= 0)
            check("live: history recorded", monitor.history.count == 2)
            let csv = monitor.csv()
            check("csv has header and rows", csv.hasPrefix("app,pid,protocol") && csv.split(separator: "\n").count > 2)
            print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
    }
}
