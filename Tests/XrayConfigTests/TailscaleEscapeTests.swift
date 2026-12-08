import XCTest
import QingzhouCore
@testable import XrayConfig

final class TailscaleEscapeTests: XCTestCase {

    private let fakeTrojanOutbounds = #"""
    {
      "outbounds": [
        {
          "protocol": "trojan",
          "settings": {
            "servers": [
              {"address": "example.com", "port": 443, "password": "pw"}
            ]
          },
          "streamSettings": {
            "network": "tcp",
            "security": "tls",
            "tlsSettings": {"serverName": "example.com"}
          }
        }
      ]
    }
    """#

    private func makeSplitExitPlan(
        relay: SplitExitPlan.RelayEndpoint? = nil,
        bypassTailscaleControl: Bool = false
    ) -> SplitExitPlan {
        let exit = Node(
            name: "住宅",
            protocolType: .socks5,
            host: "203.0.113.9",
            port: 1080,
            password: "p@ss",
            parameters: ["username": "u"]
        )
        let hop = Node(
            name: "HK-01",
            protocolType: .trojan,
            host: "hk.example.com",
            port: 443,
            password: "pw"
        )
        return SplitExitPlan(
            exitNode: exit,
            hopNode: hop,
            relay: relay,
            bypassTailscaleControl: bypassTailscaleControl
        )
    }

    private func parse(_ s: String) throws -> [String: Any] {
        let data = try XCTUnwrap(s.data(using: .utf8))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testTailscalePrivateCIDRsDirectInAllModes() throws {
        XCTAssertEqual(XrayConfigComposer.tailscalePrivateCIDRs, ["100.64.0.0/10", "fd7a:115c:a1e0::/48"])
        XCTAssertEqual(XrayConfigComposer.tailscaleControlDomains, ["domain:tailscale.com", "domain:tailscale.io"])
        XCTAssertEqual(XrayConfigComposer.tailscaleControlDNSIPs, ["223.5.5.5", "119.29.29.29"])

        for mode in [ProxyMode.global, .rule] {
            let json = try parse(try XrayConfigComposer.compose(
                outboundsJSON: fakeTrojanOutbounds,
                mode: mode,
                bypassTailscaleControl: false
            ))
            let rules = try XCTUnwrap((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
            XCTAssertTrue(rules.contains { r in
                (r["outboundTag"] as? String) == "direct"
                    && (r["ip"] as? [String])?.contains("100.64.0.0/10") == true
                    && (r["ip"] as? [String])?.contains("fd7a:115c:a1e0::/48") == true
            }, "\(mode) 必须始终直连 Tailscale 私网 IPv4 与 IPv6 CIDR")
        }

        XCTAssertTrue(SplitExitPlan.reservedCIDRs.contains("100.64.0.0/10"))
        XCTAssertTrue(SplitExitPlan.reservedCIDRs.contains("fd7a:115c:a1e0::/48"))

        let splitRules = try XCTUnwrap(makeSplitExitPlan(bypassTailscaleControl: false).routing()["rules"] as? [[String: Any]])
        XCTAssertTrue(splitRules.contains { r in
            (r["outboundTag"] as? String) == SplitExitPlan.Tag.direct
                && (r["ip"] as? [String])?.contains("100.64.0.0/10") == true
                && (r["ip"] as? [String])?.contains("fd7a:115c:a1e0::/48") == true
        })
    }

    func testGlobalModeBypassTailscaleControlAvoidsDNSDeadlockAndNeverLeaksOtherDomains() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds,
            mode: .global,
            blockQUIC: true,
            bypassTailscaleControl: true
        ))

        let dns = try XCTUnwrap(json["dns"] as? [String: Any])
        XCTAssertEqual(dns["tag"] as? String, "dns-module")
        let servers = try XCTUnwrap(dns["servers"] as? [Any])
        XCTAssertEqual(servers.first as? String, "fakedns")
        XCTAssertTrue(servers.contains { ($0 as? String) == "8.8.8.8" })
        XCTAssertTrue(servers.contains { ($0 as? String) == "1.1.1.1" })

        let serverDicts = servers.compactMap { $0 as? [String: Any] }
        let dohEntry = try XCTUnwrap(serverDicts.first {
            ($0["address"] as? String) == "https+local://dns.alidns.com/dns-query"
        })
        XCTAssertNil(dohEntry["port"], "https+local:// DoH server object must omit port")
        XCTAssertEqual(dohEntry["domains"] as? [String], XrayConfigComposer.tailscaleControlDomains)

        for dnsIP in ["223.5.5.5", "119.29.29.29"] {
            let entry = try XCTUnwrap(serverDicts.first { ($0["address"] as? String) == dnsIP })
            XCTAssertEqual(entry["port"] as? Int, 53)
            XCTAssertEqual(entry["domains"] as? [String], XrayConfigComposer.tailscaleControlDomains)
        }

        let rules = try XCTUnwrap((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(rules[0]["outboundTag"] as? String, "dns-out")
        XCTAssertEqual(rules[1]["network"] as? String, "udp")
        XCTAssertEqual(rules[1]["port"] as? Int, 443)
        XCTAssertEqual(rules[1]["outboundTag"] as? String, "reject")

        XCTAssertFalse(rules.contains { r in
            (r["inboundTag"] as? [String]) == ["dns-module"]
                && (r["outboundTag"] as? String) == "direct"
                && r["ip"] == nil
        }, "global 模式绝不能放开无 IP 限定的 dns-module -> direct（否则会泄露 8.8.8.8/1.1.1.1 查询）")

        let dnsBypassIdx = try XCTUnwrap(rules.firstIndex { r in
            (r["inboundTag"] as? [String]) == ["dns-module"]
                && (r["ip"] as? [String]) == XrayConfigComposer.tailscaleControlDNSIPs
                && (r["outboundTag"] as? String) == "direct"
        })
        let domainBypassIdx = try XCTUnwrap(rules.firstIndex { r in
            (r["domain"] as? [String]) == XrayConfigComposer.tailscaleControlDomains
                && (r["outboundTag"] as? String) == "direct"
        })
        let proxyCatchAllIdx = try XCTUnwrap(rules.lastIndex { r in
            (r["network"] as? String) == "tcp,udp"
                && (r["outboundTag"] as? String) == "proxy"
        })

        XCTAssertGreaterThan(dnsBypassIdx, 1)
        XCTAssertGreaterThan(domainBypassIdx, dnsBypassIdx)
        XCTAssertLessThan(domainBypassIdx, proxyCatchAllIdx)
    }

    func testRuleModeBypassTailscaleControlAddsScopedDirectDNSAndRouting() throws {
        let userRules = [
            Rule(type: .geoSite, value: "geolocation-!cn", target: .proxy)
        ]
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds,
            mode: .rule,
            userRules: userRules,
            blockQUIC: true,
            bypassTailscaleControl: true
        ))

        let dns = try XCTUnwrap(json["dns"] as? [String: Any])
        XCTAssertEqual(dns["tag"] as? String, "dns-module")
        let servers = try XCTUnwrap(dns["servers"] as? [Any])
        let cnIdx = try XCTUnwrap(servers.firstIndex { (entry: Any) -> Bool in
            (entry as? [String: Any])?["domains"] as? [String] == ["geosite:cn"]
        })
        let googleIdx = try XCTUnwrap(servers.firstIndex { (entry: Any) -> Bool in
            (entry as? String) == "https+local://dns.google/dns-query"
        })
        let dohIdx = try XCTUnwrap(servers.firstIndex { (entry: Any) -> Bool in
            (entry as? [String: Any])?["address"] as? String == "https+local://dns.alidns.com/dns-query"
        })
        let aliIdx = try XCTUnwrap(servers.firstIndex { (entry: Any) -> Bool in
            let dict = entry as? [String: Any]
            return dict?["address"] as? String == "223.5.5.5"
                && dict?["domains"] as? [String] == XrayConfigComposer.tailscaleControlDomains
        })
        let dnspodIdx = try XCTUnwrap(servers.firstIndex { (entry: Any) -> Bool in
            let dict = entry as? [String: Any]
            return dict?["address"] as? String == "119.29.29.29"
                && dict?["domains"] as? [String] == XrayConfigComposer.tailscaleControlDomains
        })
        XCTAssertNil((servers[dohIdx] as? [String: Any])?["port"])
        XCTAssertEqual((servers[aliIdx] as? [String: Any])?["port"] as? Int, 53)
        XCTAssertEqual((servers[dnspodIdx] as? [String: Any])?["port"] as? Int, 53)
        XCTAssertGreaterThan(dohIdx, cnIdx)
        XCTAssertGreaterThan(aliIdx, dohIdx)
        XCTAssertGreaterThan(dnspodIdx, aliIdx)
        XCTAssertLessThan(dnspodIdx, googleIdx)

        let rules = try XCTUnwrap((json["routing"] as? [String: Any])?["rules"] as? [[String: Any]])
        XCTAssertEqual(rules[0]["inboundTag"] as? [String], ["dns-module"])
        XCTAssertEqual(rules[0]["outboundTag"] as? String, "direct")
        XCTAssertEqual(rules[1]["outboundTag"] as? String, "dns-out")
        XCTAssertEqual(rules[2]["network"] as? String, "udp")
        XCTAssertEqual(rules[2]["port"] as? Int, 443)
        XCTAssertEqual(rules[2]["outboundTag"] as? String, "reject")

        let publicDNSIdx = try XCTUnwrap(rules.firstIndex { r in
            (r["outboundTag"] as? String) == "direct"
                && (r["ip"] as? [String])?.contains("119.29.29.29") == true
                && (r["ip"] as? [String])?.contains("8.8.8.8") == true
        })
        let tailscaleDomainIdx = try XCTUnwrap(rules.firstIndex { r in
            (r["domain"] as? [String]) == XrayConfigComposer.tailscaleControlDomains
                && (r["outboundTag"] as? String) == "direct"
        })
        let userRuleIdx = try XCTUnwrap(rules.firstIndex { r in
            (r["domain"] as? [String]) == ["geosite:geolocation-!cn"]
        })
        XCTAssertEqual(tailscaleDomainIdx, publicDNSIdx + 1)
        XCTAssertLessThan(tailscaleDomainIdx, userRuleIdx)
    }

    func testSplitExitPlanBypassTailscaleControlRequiresNoRelay() throws {
        // 1. relay == nil + bypassTailscaleControl == true -> escape active & strictly before geolocation-!cn
        let directPlan = makeSplitExitPlan(relay: nil, bypassTailscaleControl: true)
        let directServers = try XCTUnwrap(directPlan.dns()["servers"] as? [Any])
        let domesticEntries = directServers.compactMap { $0 as? [String: Any] }
        XCTAssertEqual(domesticEntries.count, 2)
        for entry in domesticEntries {
            let domains = try XCTUnwrap(entry["domains"] as? [String])
            XCTAssertTrue(domains.contains("domain:tailscale.com"))
            XCTAssertTrue(domains.contains("domain:tailscale.io"))
        }

        let directRules = try XCTUnwrap(directPlan.routing()["rules"] as? [[String: Any]])
        let reservedIdx = try XCTUnwrap(directRules.firstIndex {
            ($0["ip"] as? [String])?.contains("100.64.0.0/10") == true
        })
        let tailscaleIdx = try XCTUnwrap(directRules.firstIndex {
            ($0["domain"] as? [String]) == XrayConfigComposer.tailscaleControlDomains
                && ($0["outboundTag"] as? String) == SplitExitPlan.Tag.direct
        })
        let overseasIdx = try XCTUnwrap(directRules.firstIndex {
            ($0["domain"] as? [String]) == ["geosite:geolocation-!cn"]
        })
        XCTAssertGreaterThan(tailscaleIdx, reservedIdx)
        XCTAssertLessThan(tailscaleIdx, overseasIdx)

        // 2. relay != nil + bypassTailscaleControl == true -> suppressed completely (kill switch preserved)
        let relay = SplitExitPlan.RelayEndpoint(host: "127.0.0.1", port: 10808, username: "u", password: "p")
        let relayPlan = makeSplitExitPlan(relay: relay, bypassTailscaleControl: true)
        let relayServers = try XCTUnwrap(relayPlan.dns()["servers"] as? [Any])
        for entry in relayServers.compactMap({ $0 as? [String: Any] }) {
            let domains = (entry["domains"] as? [String]) ?? []
            XCTAssertFalse(domains.contains("domain:tailscale.com"))
            XCTAssertFalse(domains.contains("domain:tailscale.io"))
        }
        let relayRules = try XCTUnwrap(relayPlan.routing()["rules"] as? [[String: Any]])
        for rule in relayRules {
            let domains = (rule["domain"] as? [String]) ?? []
            XCTAssertFalse(domains.contains("domain:tailscale.com"))
            XCTAssertFalse(domains.contains("domain:tailscale.io"))
        }

        // 3. fromPayload propagates bypassTailscaleControl and defaults to false
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let exitJSON = String(data: try encoder.encode(directPlan.exitNode), encoding: .utf8)!
        let hopJSON = String(data: try encoder.encode(directPlan.hopNode), encoding: .utf8)!
        let defaultFromPayload = try SplitExitPlan.fromPayload(exitNodeJSON: exitJSON, hopNodeJSON: hopJSON)
        XCTAssertFalse(defaultFromPayload.bypassTailscaleControl)
        let enabledFromPayload = try SplitExitPlan.fromPayload(
            exitNodeJSON: exitJSON,
            hopNodeJSON: hopJSON,
            bypassTailscaleControl: true
        )
        XCTAssertTrue(enabledFromPayload.bypassTailscaleControl)
    }

    func testAppliedTunnelConfigurationDecodesLegacyJSONWithoutBypassField() throws {
        let node = Node(name: "A", protocolType: .trojan, host: "a.example", port: 443, password: "pw")
        let current = AppliedTunnelConfiguration(
            node: node,
            mode: .rule,
            blockQUIC: true,
            bypassTailscaleControl: true
        )
        XCTAssertEqual(current.bypassTailscaleControl, true)
        let decodedCurrent = try JSONDecoder().decode(
            AppliedTunnelConfiguration.self,
            from: JSONEncoder().encode(current)
        )
        XCTAssertEqual(decodedCurrent.bypassTailscaleControl, true)

        var legacyDict = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any]
        )
        legacyDict.removeValue(forKey: "bypassTailscaleControl")
        let legacyDecoded = try JSONDecoder().decode(
            AppliedTunnelConfiguration.self,
            from: JSONSerialization.data(withJSONObject: legacyDict)
        )
        XCTAssertNil(legacyDecoded.bypassTailscaleControl)

        let direct = AppliedTunnelConfiguration(directRequestID: UUID(), bypassTailscaleControl: false)
        XCTAssertEqual(direct.bypassTailscaleControl, false)
    }
}
