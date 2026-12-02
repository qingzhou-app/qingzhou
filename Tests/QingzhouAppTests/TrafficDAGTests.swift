import XCTest
import CoreGraphics
import QingzhouCore
@testable import QingzhouApp

final class TrafficDAGTests: XCTestCase {

    private func makeSplitExitPair() -> (exit: Node, hop: Node) {
        let hop = Node(
            name: "JP-hy01",
            protocolType: .hysteria2,
            host: "jp.example.com",
            port: 8443,
            lastLatencyMs: 38
        )
        let exit = Node(
            name: "US-Res-Exit",
            protocolType: .socks5,
            host: "198.138.83.90",
            port: 1080,
            lastLatencyMs: 120
        )
        return (exit, hop)
    }

    func testSplitExitWithGuardRelayDAGIsAcyclicAndConvergesAtRelay() throws {
        let pair = makeSplitExitPair()
        let directIP = PublicIPInfo(ip: "113.87.142.18", country: "China", city: "Shenzhen", countryCode: "CN")
        let proxyIP = PublicIPInfo(ip: "198.138.83.90", country: "United States", city: "Los Angeles", countryCode: "US")
        let outboundStats = XrayOutboundStats(outbounds: [
            "exit": .init(uplinkBytes: 200, downlinkBytes: 600),
            "hop": .init(uplinkBytes: 20, downlinkBytes: 80),
            "direct": .init(uplinkBytes: 25, downlinkBytes: 75),
            "reject": .init(uplinkBytes: 0, downlinkBytes: 0),
        ])
        let connections = [
            Connection(targetHost: "google.com", sourceAddress: "127.0.0.1:1000", targetAddress: "google.com:443", type: .https, route: "exit", matchedRule: "GEOSITE,geolocation-!cn"),
            Connection(targetHost: "baidu.com", sourceAddress: "127.0.0.1:1001", targetAddress: "baidu.com:443", type: .https, route: "DIRECT", matchedRule: "GEOSITE,cn"),
            Connection(targetHost: "youtube.com", sourceAddress: "127.0.0.1:1002", targetAddress: "youtube.com:443", type: .udp, route: "REJECT", matchedRule: "UDP-443"),
        ]

        let running = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: true,
            splitExitPair: pair,
            guardRelayEnabled: true,
            hasHopPolicyGroup: true,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: directIP,
            proxyIP: proxyIP,
            trafficLatest: TrafficStats(uploadBytes: 300, downloadBytes: 900, uploadSpeedBps: 1024, downloadSpeedBps: 4096),
            outboundStats: outboundStats,
            connections: connections
        )

        XCTAssertEqual(running.columnCount, 5)
        let byID = Dictionary(uniqueKeysWithValues: running.nodes.map { ($0.id, $0) })

        // Acyclic topological invariant: every edge strictly moves left-to-right across columns.
        for edge in running.edges {
            let from = try XCTUnwrap(byID[edge.fromID], "Missing from node \(edge.fromID)")
            let to = try XCTUnwrap(byID[edge.toID], "Missing to node \(edge.toID)")
            XCTAssertLessThan(from.column, to.column, "Edge \(edge.id) must stay acyclic left-to-right")
        }

        XCTAssertNotNil(byID["relay"])
        XCTAssertNotNil(byID["hopDirect"])
        XCTAssertEqual(byID["relay"]?.bytes, 1000)
        XCTAssertEqual(byID["exit"]?.subtitle, "198.138.83.90")
        XCTAssertEqual(byID["exit"]?.badge, "US")

        let edgeMap = Dictionary(uniqueKeysWithValues: running.edges.map { ($0.id, $0) })
        XCTAssertEqual(edgeMap["relay->hop"]?.label, "90%")
        XCTAssertEqual(edgeMap["relay->direct"]?.label, "10%")
        XCTAssertEqual(edgeMap["relay->hop"]?.isFlowing, true)
        XCTAssertEqual(edgeMap["router->reject"]?.isFlowing, true)

        // Connected component tracing from hop includes hop, relay, router, local, exit, hopDirect.
        let component = running.connectedComponent(for: "hop")
        XCTAssertTrue(component.nodes.contains("local"))
        XCTAssertTrue(component.nodes.contains("relay"))
        XCTAssertTrue(component.nodes.contains("exit"))
        XCTAssertFalse(component.nodes.contains("direct"))

        // When VPN stops, stale proxyIP must not surface on exit node and no edge flows.
        let stopped = TrafficDAGModel.build(
            isVPNRunning: false,
            proxyMode: .rule,
            isSplitExitLocked: true,
            splitExitPair: pair,
            guardRelayEnabled: true,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: directIP,
            proxyIP: proxyIP,
            trafficLatest: nil,
            outboundStats: nil,
            connections: []
        )
        let stoppedByID = Dictionary(uniqueKeysWithValues: stopped.nodes.map { ($0.id, $0) })
        XCTAssertEqual(stoppedByID["exit"]?.subtitle, "US-Res-Exit")
        XCTAssertTrue(stopped.edges.allSatisfy { !$0.isFlowing })
    }

    func testSplitExitWithoutGuardRelayDAGOmitsRelayNode() throws {
        let pair = makeSplitExitPair()
        let model = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: true,
            splitExitPair: pair,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: PublicIPInfo(ip: "113.87.142.18", countryCode: "CN"),
            proxyIP: PublicIPInfo(ip: "198.138.83.90", countryCode: "US"),
            trafficLatest: nil,
            outboundStats: nil,
            connections: []
        )

        XCTAssertEqual(model.columnCount, 4)
        XCTAssertFalse(model.nodes.contains { $0.role == .guardRelay })
        let byID = Dictionary(uniqueKeysWithValues: model.nodes.map { ($0.id, $0) })
        XCTAssertEqual(byID["hop"]?.column, 2)
        XCTAssertEqual(byID["exit"]?.column, 3)

        let edgeIDs = Set(model.edges.map(\.id))
        XCTAssertTrue(edgeIDs.contains("router->hop"))
        XCTAssertTrue(edgeIDs.contains("router->direct"))
        XCTAssertTrue(edgeIDs.contains("router->reject"))
        XCTAssertTrue(edgeIDs.contains("hop->exit"))

        for edge in model.edges {
            let from = try XCTUnwrap(byID[edge.fromID])
            let to = try XCTUnwrap(byID[edge.toID])
            XCTAssertLessThan(from.column, to.column)
        }
    }

    func testStandardProxyRuleAndDirectOnlyDAG() throws {
        let node = Node(name: "SG-Reality-02", protocolType: .vless, host: "sg.example.com", port: 443, lastLatencyMs: 52)
        let ruleConfig = AppliedTunnelConfiguration(node: node, mode: .rule, blockQUIC: true)
        let directIP = PublicIPInfo(ip: "113.87.142.18", countryCode: "CN")
        let proxyIP = PublicIPInfo(ip: "45.77.12.34", country: "Singapore", countryCode: "SG")

        let standard = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: ruleConfig,
            currentNode: node,
            runningNode: node,
            directIP: directIP,
            proxyIP: proxyIP,
            trafficLatest: nil,
            outboundStats: XrayOutboundStats(outbounds: [
                "proxy": .init(uplinkBytes: 100, downlinkBytes: 500),
                "direct": .init(uplinkBytes: 100, downlinkBytes: 300),
            ]),
            connections: []
        )

        XCTAssertEqual(standard.columnCount, 3)
        let byID = Dictionary(uniqueKeysWithValues: standard.nodes.map { ($0.id, $0) })
        XCTAssertEqual(byID["proxy"]?.subtitle, "SG-Reality-02")
        XCTAssertEqual(byID["proxy"]?.exitIP, "45.77.12.34")
        XCTAssertEqual(byID["proxy"]?.badge, "SG")
        XCTAssertNil(byID["exit"], "Single-hop proxy should merge node and exit IP into one node")
        XCTAssertNotNil(byID["direct"])
        XCTAssertNotNil(byID["reject"])

        let edgeIDs = Set(standard.edges.map(\.id))
        XCTAssertEqual(edgeIDs, Set(["local->router", "router->proxy", "router->direct", "router->reject"]))

        // Disconnected or direct mode collapses to 2-node local -> direct DAG without proxyIP
        let directOnly = TrafficDAGModel.build(
            isVPNRunning: false,
            proxyMode: .direct,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: node,
            runningNode: nil,
            directIP: directIP,
            proxyIP: proxyIP,
            trafficLatest: nil,
            outboundStats: nil,
            connections: []
        )

        XCTAssertEqual(directOnly.columnCount, 2)
        XCTAssertEqual(directOnly.nodes.count, 2)
        XCTAssertEqual(directOnly.edges.count, 1)
        XCTAssertFalse(directOnly.nodes.contains { $0.subtitle == "45.77.12.34" })
    }

    func testLayoutProducesNonOverlappingRectsInsideBounds() {
        let pair = makeSplitExitPair()
        let model = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: true,
            splitExitPair: pair,
            guardRelayEnabled: true,
            hasHopPolicyGroup: true,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: PublicIPInfo(ip: "113.87.142.18", countryCode: "CN"),
            proxyIP: PublicIPInfo(ip: "198.138.83.90", countryCode: "US"),
            trafficLatest: nil,
            outboundStats: nil,
            connections: []
        )

        for canvasSize in [CGSize(width: 720, height: 230), CGSize(width: 560, height: 210)] {
            let bounds = CGRect(origin: .zero, size: canvasSize)
            let frames = TrafficDAGModel.layout(model: model, size: canvasSize)
            XCTAssertEqual(frames.count, model.nodes.count)

            let rects = Array(frames.values)
            for rect in rects {
                XCTAssertGreaterThan(rect.width, 0)
                XCTAssertGreaterThan(rect.height, 0)
                XCTAssertTrue(bounds.contains(rect), "Rect \(rect) exceeds canvas \(bounds)")
            }

            for i in 0..<rects.count {
                for j in (i + 1)..<rects.count {
                    XCTAssertFalse(rects[i].intersects(rects[j]), "Rects \(rects[i]) and \(rects[j]) overlap")
                }
            }
        }
    }

    func testGlobalModeDAGOmitsDirectNodeEvenWithResidualDirectTraffic() throws {
        let node = Node(name: "US-VLESS-01", protocolType: .vless, host: "us.example.com", port: 443, lastLatencyMs: 65)
        let globalConfig = AppliedTunnelConfiguration(node: node, mode: .global, blockQUIC: true)
        let connections = [
            Connection(targetHost: "google.com", sourceAddress: "127.0.0.1:1000", targetAddress: "google.com:443", type: .https, route: "PROXY", matchedRule: "FINAL"),
            // Residual direct entry from earlier rule-mode session must never surface direct egress in global mode.
            Connection(targetHost: "192.168.1.1", sourceAddress: "127.0.0.1:1001", targetAddress: "192.168.1.1:80", type: .http, route: "DIRECT", matchedRule: "PRIVATE")
        ]

        let model = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .global,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: globalConfig,
            currentNode: node,
            runningNode: node,
            directIP: PublicIPInfo(ip: "113.87.142.18", countryCode: "CN"),
            proxyIP: PublicIPInfo(ip: "45.77.12.34", countryCode: "US"),
            trafficLatest: nil,
            outboundStats: XrayOutboundStats(outbounds: [
                "proxy": .init(uplinkBytes: 400, downlinkBytes: 1200),
                "direct": .init(uplinkBytes: 50, downlinkBytes: 150)
            ]),
            connections: connections
        )

        XCTAssertEqual(model.columnCount, 3)
        let byID = Dictionary(uniqueKeysWithValues: model.nodes.map { ($0.id, $0) })
        XCTAssertNil(byID["direct"], "Global mode DAG must never render 国内直连 node")
        XCTAssertNotNil(byID["proxy"])
        XCTAssertFalse(model.edges.contains { $0.id == "router->direct" })
    }

    func testDirectNodeReflectsSuppressedAndFailedStates() throws {
        let pair = makeSplitExitPair()

        let suppressed = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: true,
            splitExitPair: pair,
            guardRelayEnabled: true,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: nil,
            proxyIP: PublicIPInfo(ip: "198.138.83.90", countryCode: "US"),
            trafficLatest: nil,
            outboundStats: nil,
            connections: [],
            isDirectLookupSuppressed: true
        )
        let suppressedByID = Dictionary(uniqueKeysWithValues: suppressed.nodes.map { ($0.id, $0) })
        XCTAssertEqual(suppressedByID["direct"]?.subtitle, L("物理直连"))
        XCTAssertEqual(suppressedByID["direct"]?.detailText, L("防泄露保护已跳过直连 IP 探测"))

        let failed = TrafficDAGModel.build(
            isVPNRunning: true,
            proxyMode: .rule,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: AppliedTunnelConfiguration(node: pair.hop, mode: .rule, blockQUIC: true),
            currentNode: pair.hop,
            runningNode: pair.hop,
            directIP: nil,
            proxyIP: nil,
            trafficLatest: nil,
            outboundStats: nil,
            connections: [],
            isDirectLookupSuppressed: false,
            directIPFailed: true
        )
        let failedByID = Dictionary(uniqueKeysWithValues: failed.nodes.map { ($0.id, $0) })
        XCTAssertEqual(failedByID["direct"]?.subtitle, L("探测受限"))
        XCTAssertTrue(failedByID["direct"]?.isWarning == true)

        let disconnectedFailed = TrafficDAGModel.build(
            isVPNRunning: false,
            proxyMode: .rule,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: nil,
            proxyIP: nil,
            trafficLatest: nil,
            outboundStats: nil,
            connections: [],
            isDirectLookupSuppressed: false,
            directIPFailed: true
        )
        let disconnectedByID = Dictionary(uniqueKeysWithValues: disconnectedFailed.nodes.map { ($0.id, $0) })
        XCTAssertEqual(disconnectedByID["direct"]?.subtitle, L("探测受限"))
        XCTAssertTrue(disconnectedByID["direct"]?.isWarning == true)

        let refreshing = TrafficDAGModel.build(
            isVPNRunning: false,
            proxyMode: .direct,
            isSplitExitLocked: false,
            splitExitPair: nil,
            guardRelayEnabled: false,
            hasHopPolicyGroup: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: nil,
            proxyIP: nil,
            trafficLatest: nil,
            outboundStats: nil,
            connections: [],
            isDirectLookupSuppressed: false,
            directIPFailed: false,
            isRefreshingIP: true
        )
        let refreshingByID = Dictionary(uniqueKeysWithValues: refreshing.nodes.map { ($0.id, $0) })
        XCTAssertEqual(refreshingByID["direct"]?.subtitle, L("查询中…"))
    }
}
