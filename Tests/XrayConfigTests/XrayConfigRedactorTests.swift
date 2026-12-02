import XCTest
import QingzhouCore
@testable import XrayConfig

final class XrayConfigRedactorTests: XCTestCase {
    func testRedactsCredentialsWhilePreservingRelayStructureForEnableSh() throws {
        let exit = Node(
            name: "Exit", protocolType: .socks5, host: "203.0.113.9", port: 1080,
            password: "exit-secret-password", parameters: ["username": "exit-secret-user"]
        )
        let hop = Node(
            name: "HopVLESS", protocolType: .vless, host: "hop.example.com", port: 443,
            uuid: "11111111-2222-3333-4444-555555555555",
            parameters: [
                "security": "reality",
                "pbk": "reality-pubkey-secret",
                "sid": "deadbeef1234",
                "sni": "www.cloudflare.com",
            ]
        )
        let relay = SplitExitPlan.RelayEndpoint(
            host: "127.0.0.1", port: 10808, username: "fwd-secret-user", password: "fwd-secret-password"
        )
        let plan = SplitExitPlan(exitNode: exit, hopNode: hop, relay: relay)
        let raw = try plan.composeJSON(tunInterfaceName: "utun9")
        let redacted = XrayConfigRedactor.redact(raw)

        XCTAssertFalse(redacted.contains("exit-secret-password"))
        XCTAssertFalse(redacted.contains("exit-secret-user"))
        XCTAssertFalse(redacted.contains("11111111-2222-3333-4444-555555555555"))
        XCTAssertFalse(redacted.contains("reality-pubkey-secret"))
        XCTAssertFalse(redacted.contains("deadbeef1234"))
        XCTAssertFalse(redacted.contains("fwd-secret-user"))
        XCTAssertFalse(redacted.contains("fwd-secret-password"))

        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(redacted.utf8)) as? [String: Any])
        let outbounds = try XCTUnwrap(parsed["outbounds"] as? [[String: Any]])
        let byTag = Dictionary(uniqueKeysWithValues: outbounds.compactMap { ob in
            (ob["tag"] as? String).map { ($0, ob) }
        })
        let relayOb = try XCTUnwrap(byTag["relay"])
        XCTAssertEqual(relayOb["protocol"] as? String, "socks")
        let servers = try XCTUnwrap((relayOb["settings"] as? [String: Any])?["servers"] as? [[String: Any]])
        XCTAssertEqual(servers.first?["address"] as? String, "127.0.0.1")
        XCTAssertEqual(servers.first?["port"] as? Int, 10808)
        for tag in ["hop", "direct"] {
            let ob = try XCTUnwrap(byTag[tag])
            let dialer = ((ob["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any])?["dialerProxy"] as? String
            XCTAssertEqual(dialer, "relay")
        }
    }
}
