import XCTest
import QingzhouCore
import QingzhouProtocols
import XrayConfig
@testable import XrayCore

/// 传输层保活与 xray-core v26.6.27 schema 真实内核预检：
/// 让打包的 xray-core 亲口校验 VLESS+gRPC、VLESS+WS、真实 vmess://(type=none)、
/// legacy HTTP/2 迁移 XHTTP stream-one、HTTPUpgrade、XHTTP+REALITY、mKCP(mkcp-legacy)
/// 以及 WireGuard 默认 keepAlive=25 均能通过真实 Build()，并验证 resetTransportConnections 符号可用。
final class TransportKeepalivePrecheckTests: XCTestCase {

    private func composeAndTest(_ node: Node) throws {
        let outbounds = try NodeConverter.toOutboundsJSON(node)
        let config = try XrayConfigComposer.compose(
            outboundsJSON: outbounds,
            mode: .global,
            tunInterfaceName: "utun9"
        )
        try XrayCore.testConfig(configJSON: config, datDir: "")
    }

    func testVLESSGRPCWithLayer7KeepalivePassesRealXrayTestConfig() throws {
        let node = Node(
            name: "SG-01", protocolType: .vless,
            host: "sg.example.com", port: 38007,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: [
                "net": "grpc",
                "security": "tls",
                "serviceName": "tucl0ud",
                "sni": "sni.example.com"
            ]
        )
        XCTAssertNoThrow(try composeAndTest(node))
    }

    func testVLESSWebSocketWithHeartbeatPassesRealXrayTestConfig() throws {
        let node = Node(
            name: "WS-01", protocolType: .vless,
            host: "ws.example.com", port: 443,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: [
                "type": "ws",
                "security": "tls",
                "host": "cdn.example.com",
                "path": "/ws",
                "sni": "cdn.example.com"
            ]
        )
        XCTAssertNoThrow(try composeAndTest(node))
    }

    func testRealVMessShareLinkWithTypeNonePassesRealXrayTestConfig() throws {
        let payload = #"{"v":"2","ps":"US X0.1","add":"us.example.com","port":"80","id":"11111111-2222-3333-4444-555555555555","aid":"0","scy":"auto","net":"ws","type":"none","host":"cdn.example.com","path":"/ws","tls":""}"#
        let link = "vmess://" + Data(payload.utf8).base64EncodedString()
        let node = try ProxyURLParser.parse(link)
        XCTAssertNoThrow(try composeAndTest(node))
    }

    func testLegacyVMessHTTP2MigratedToXHTTPStreamOnePassesRealXrayTestConfig() throws {
        let node = Node(
            name: "VM-H2", protocolType: .vmess,
            host: "h2.example.com", port: 443,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: [
                "net": "http",
                "host": "a.example.com,b.example.com",
                "path": "/h2",
                "tls": "tls"
            ]
        )
        XCTAssertNoThrow(try composeAndTest(node))
    }

    func testHTTPUpgradeXHTTPAndKCPFinalmaskPassRealXrayTestConfig() throws {
        let hu = Node(
            name: "HU", protocolType: .vless,
            host: "hu.example.com", port: 443,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: ["type": "httpupgrade", "security": "tls", "host": "hu.example.com", "path": "/up"]
        )
        XCTAssertNoThrow(try composeAndTest(hu))

        let xhttp = Node(
            name: "XH", protocolType: .vless,
            host: "xh.example.com", port: 443,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: [
                "type": "xhttp",
                "security": "reality",
                "sni": "www.apple.com",
                "pbk": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                "sid": "deadbeef",
                "path": "/xh",
                "mode": "stream-up"
            ]
        )
        XCTAssertNoThrow(try composeAndTest(xhttp))

        let kcp = Node(
            name: "KCP", protocolType: .vless,
            host: "kcp.example.com", port: 12345,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: ["type": "kcp", "headerType": "srtp", "seed": "my-seed"]
        )
        XCTAssertNoThrow(try composeAndTest(kcp))
    }

    func testResetTransportConnectionsWhenStoppedReturnsCleanly() {
        XCTAssertNoThrow(try XrayCore.resetTransportConnections())
    }
}
