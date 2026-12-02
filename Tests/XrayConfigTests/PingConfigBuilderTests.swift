import XCTest
import QingzhouCore
@testable import XrayConfig

final class PingConfigBuilderTests: XCTestCase {
    func testSimpleNodePingConfig() throws {
        let node = Node(name: "N1", protocolType: .trojan, host: "n1.example.com", port: 443, password: "pw")
        let json = try PingConfigBuilder.makeConfigJSON(node: node, socksPort: 19001)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let outbounds = try XCTUnwrap(root["outbounds"] as? [[String: Any]])
        XCTAssertEqual(outbounds.count, 1)
        XCTAssertEqual(outbounds[0]["tag"] as? String, "proxy")
        let sockopt = (outbounds[0]["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertNil(sockopt?["dialerProxy"])
    }

    func testSplitExitAndGuardRelayChainingAndUDPHopStripping() throws {
        let exit = Node(name: "Exit", protocolType: .socks5, host: "203.0.113.9", port: 1080, password: "ep", parameters: ["username": "eu"])
        let hop = Node(
            name: "HopHY2", protocolType: .hysteria2, host: "hop.example.com", port: 443,
            password: "hp", parameters: ["ports": "443,5000-5010", "hop-interval": "30"]
        )
        let relay = SplitExitPlan.RelayEndpoint(host: "127.0.0.1", port: 10808, username: "fwd", password: "fp")

        let dict = try PingConfigBuilder.makeConfigDict(node: exit, socksPort: 19002, hopNode: hop, guardRelay: relay)
        let outbounds = try XCTUnwrap(dict["outbounds"] as? [[String: Any]])
        XCTAssertEqual(outbounds.map { $0["tag"] as? String }, ["proxy", "hop", "relay"])

        let exitSockopt = (outbounds[0]["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertEqual(exitSockopt?["dialerProxy"] as? String, "hop")

        let hopStream = try XCTUnwrap(outbounds[1]["streamSettings"] as? [String: Any])
        XCTAssertEqual((hopStream["sockopt"] as? [String: Any])?["dialerProxy"] as? String, "relay")
        let hopQuicParams = (hopStream["finalmask"] as? [String: Any])?["quicParams"] as? [String: Any]
        XCTAssertNil(hopQuicParams?["udpHop"], "relay dialerProxy 时必须移除 hop 上的 udpHop")
    }

    func testSingleNodeWithGuardRelayChainsDirectlyToRelay() throws {
        let hop = Node(name: "Hop", protocolType: .trojan, host: "hop.example.com", port: 443, password: "hp")
        let relay = SplitExitPlan.RelayEndpoint(host: "127.0.0.1", port: 10808, username: "fwd", password: "fp")

        let dict = try PingConfigBuilder.makeConfigDict(node: hop, socksPort: 19003, hopNode: nil, guardRelay: relay)
        let outbounds = try XCTUnwrap(dict["outbounds"] as? [[String: Any]])
        XCTAssertEqual(outbounds.map { $0["tag"] as? String }, ["proxy", "relay"])
        let sockopt = (outbounds[0]["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertEqual(sockopt?["dialerProxy"] as? String, "relay")
    }
}
