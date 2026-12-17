import XCTest
import QingzhouCore
@testable import XrayConfig

final class WireGuardConverterTests: XCTestCase {
    private let privKey = Data(repeating: 0x11, count: 32).base64EncodedString()
    private let pubKey = Data(repeating: 0x22, count: 32).base64EncodedString()
    private let pskKey = Data(repeating: 0x33, count: 32).base64EncodedString()

    func testConvertsFullWireGuardNodeToXrayOutbound() throws {
        let node = Node(
            name: "WARP",
            protocolType: .wireguard,
            host: "engage.cloudflareclient.com",
            port: 2408,
            password: privKey,
            parameters: [
                "publickey": pubKey,
                "presharedkey": pskKey,
                "address": "172.16.0.2/32, 2606:4700:110:8a36::2/128",
                "mtu": "1360",
                "reserved": "1,2,3",
                "keepalive": "25",
                "allowedips": "0.0.0.0/0,::/0"
            ]
        )
        let ob = try NodeConverter.toOutboundDict(node)
        XCTAssertEqual(ob["protocol"] as? String, "wireguard")
        let settings = try XCTUnwrap(ob["settings"] as? [String: Any])
        XCTAssertEqual(settings["secretKey"] as? String, privKey)
        XCTAssertEqual(settings["noKernelTun"] as? Bool, true)
        XCTAssertEqual(settings["mtu"] as? Int, 1360)
        XCTAssertEqual(settings["address"] as? [String], ["172.16.0.2/32", "2606:4700:110:8a36::2/128"])
        XCTAssertEqual(settings["reserved"] as? [Int], [1, 2, 3])
        let peers = try XCTUnwrap(settings["peers"] as? [[String: Any]])
        XCTAssertEqual(peers.count, 1)
        XCTAssertEqual(peers[0]["publicKey"] as? String, pubKey)
        XCTAssertEqual(peers[0]["preSharedKey"] as? String, pskKey)
        XCTAssertEqual(peers[0]["endpoint"] as? String, "engage.cloudflareclient.com:2408")
        XCTAssertEqual(peers[0]["keepAlive"] as? Int, 25)
        XCTAssertEqual(peers[0]["allowedIPs"] as? [String], ["0.0.0.0/0", "::/0"])
    }

    func testDefaultsNoKernelTunMTUAndAddressAndBracketsIPv6Endpoint() throws {
        let unpaddedPriv = privKey.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let node = Node(
            name: "IPv6-WG",
            protocolType: .wireguard,
            host: "2606:4700:d0::a29f:c001",
            port: 2408,
            password: unpaddedPriv,
            parameters: ["publickey": pubKey]
        )
        let ob = try NodeConverter.toOutboundDict(node)
        let settings = try XCTUnwrap(ob["settings"] as? [String: Any])
        XCTAssertEqual(settings["secretKey"] as? String, privKey, "无 padding 32 字节密钥应归一化为标准 44 字符 base64")
        XCTAssertEqual(settings["noKernelTun"] as? Bool, true)
        XCTAssertEqual(settings["mtu"] as? Int, 1280)
        XCTAssertEqual(settings["address"] as? [String], ["10.0.0.1/32"])
        let peers = try XCTUnwrap(settings["peers"] as? [[String: Any]])
        XCTAssertEqual(peers[0]["endpoint"] as? String, "[2606:4700:d0::a29f:c001]:2408")
        XCTAssertEqual(peers[0]["keepAlive"] as? Int, 25, "未显式指定 keepalive 时默认 25s 防 NAT UDP 超时断流")
    }

    func testExplicitZeroKeepAliveDisablesDefaultAndCustomKeepAliveIsRespected() throws {
        let disabled = Node(
            name: "WG-NoKA", protocolType: .wireguard, host: "1.2.3.4", port: 51820,
            password: privKey, parameters: ["publickey": pubKey, "keepalive": "0"]
        )
        let disabledPeers = try XCTUnwrap((try NodeConverter.toOutboundDict(disabled)["settings"] as? [String: Any])?["peers"] as? [[String: Any]])
        XCTAssertNil(disabledPeers[0]["keepAlive"], "显式 keepalive=0 应关闭保活")

        let custom = Node(
            name: "WG-40", protocolType: .wireguard, host: "1.2.3.4", port: 51820,
            password: privKey, parameters: ["publickey": pubKey, "persistent-keepalive": "40"]
        )
        let customPeers = try XCTUnwrap((try NodeConverter.toOutboundDict(custom)["settings"] as? [String: Any])?["peers"] as? [[String: Any]])
        XCTAssertEqual(customPeers[0]["keepAlive"] as? Int, 40)
    }

    func testRejectsMissingOrMalformedKeysAndReserved() {
        let missingPriv = Node(name: "A", protocolType: .wireguard, host: "1.2.3.4", port: 51820, parameters: ["publickey": pubKey])
        XCTAssertThrowsError(try NodeConverter.toOutboundDict(missingPriv))

        let missingPub = Node(name: "B", protocolType: .wireguard, host: "1.2.3.4", port: 51820, password: privKey)
        XCTAssertThrowsError(try NodeConverter.toOutboundDict(missingPub))

        let badKey = Node(name: "C", protocolType: .wireguard, host: "1.2.3.4", port: 51820, password: "not-a-32-byte-key", parameters: ["publickey": pubKey])
        XCTAssertThrowsError(try NodeConverter.toOutboundDict(badKey))

        let badReserved = Node(name: "D", protocolType: .wireguard, host: "1.2.3.4", port: 51820, password: privKey, parameters: ["publickey": pubKey, "reserved": "1,2"])
        XCTAssertThrowsError(try NodeConverter.toOutboundDict(badReserved))
    }

    func testTCPKeepaliveSkipsWireGuardOutbound() throws {
        let node = Node(name: "WG", protocolType: .wireguard, host: "1.2.3.4", port: 51820, password: privKey, parameters: ["publickey": pubKey])
        let ob = try NodeConverter.toOutboundDict(node)
        let after = XrayLongConnectionOptions.attachTCPKeepalive(to: ob)
        let sockopt = (after["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        XCTAssertNil(sockopt?["tcpKeepAliveIdle"])
        XCTAssertNil(sockopt?["tcpKeepAliveInterval"])
    }

    func testRedactorStripsWireGuardSecretsWhileKeepingStructure() throws {
        let node = Node(
            name: "WG", protocolType: .wireguard, host: "1.2.3.4", port: 51820,
            password: privKey,
            parameters: ["publickey": pubKey, "presharedkey": pskKey, "reserved": "1,2,3"]
        )
        let outbounds = try NodeConverter.toOutboundsJSON(node)
        let raw = try XrayConfigComposer.compose(outboundsJSON: outbounds, mode: .global, tunInterfaceName: "utun9")
        let redacted = XrayConfigRedactor.redact(raw)

        XCTAssertFalse(redacted.contains(privKey))
        XCTAssertFalse(redacted.contains(pubKey))
        XCTAssertFalse(redacted.contains(pskKey))
        XCTAssertTrue(redacted.contains("\"protocol\":\"wireguard\""))
        XCTAssertTrue(redacted.contains("\"noKernelTun\":true"))
        XCTAssertTrue(redacted.contains("1.2.3.4:51820"))
    }
}
