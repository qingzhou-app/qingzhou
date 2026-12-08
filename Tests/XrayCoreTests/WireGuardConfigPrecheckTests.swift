import XCTest
import QingzhouCore
import QingzhouProtocols
import XrayConfig
@testable import XrayCore

/// WireGuard 原生转换的真实内核预检：经 `XrayCore.testConfig` 让打包的 xray-core (v26.6.27)
/// 亲口确认 WireGuard outbound（含 noKernelTun / reserved / preSharedKey / keepAlive / dialerProxy）
/// 能通过真实 Build() 校验。无网络依赖。
final class WireGuardConfigPrecheckTests: XCTestCase {
    private let privKey = Data(repeating: 0x11, count: 32).base64EncodedString()
    private let pubKey = Data(repeating: 0x22, count: 32).base64EncodedString()
    private let pskKey = Data(repeating: 0x33, count: 32).base64EncodedString()

    func testWireGuardLinkPassesRealXrayTestConfig() throws {
        let encodedPriv = privKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? privKey
        let encodedPub = pubKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pubKey
        let link = "wireguard://\(encodedPriv)@engage.cloudflareclient.com:2408"
            + "?address=172.16.0.2/32&publickey=\(encodedPub)&mtu=1280#WARP"
        let node = try ProxyURLParser.parse(link)
        let outbounds = try NodeConverter.toOutboundsJSON(node)
        let config = try XrayConfigComposer.compose(outboundsJSON: outbounds, mode: .global, tunInterfaceName: "utun9")
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: config, datDir: ""))
    }

    func testFullWireGuardConfWithReservedPskKeepAliveAndIPv6PassesRealXrayTestConfig() throws {
        let conf = """
        [Interface]
        PrivateKey = \(privKey)
        Address = 172.16.0.2/32, 2606:4700:110:8a36::2/128
        MTU = 1280

        [Peer]
        PublicKey = \(pubKey)
        PresharedKey = \(pskKey)
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = [2606:4700:d0::a29f:c001]:2408
        PersistentKeepalive = 25
        """
        var node = try WireGuardConfigParser.parse(conf, defaultName: "WARP-Full")
        node.parameters["reserved"] = "1,2,3"
        let outbounds = try NodeConverter.toOutboundsJSON(node)
        let config = try XrayConfigComposer.compose(outboundsJSON: outbounds, mode: .global, tunInterfaceName: "utun9")
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: config, datDir: ""))
    }

    func testWireGuardExitChainedOverHopInSplitExitPlanPassesRealXrayTestConfig() throws {
        let wgExit = Node(
            name: "WG-Exit",
            protocolType: .wireguard,
            host: "162.159.192.1",
            port: 2408,
            password: privKey,
            parameters: ["publickey": pubKey, "address": "172.16.0.2/32", "reserved": "1,2,3"]
        )
        let hop = Node(
            name: "Hop-Trojan",
            protocolType: .trojan,
            host: "hop.example.com",
            port: 443,
            password: "hop-password",
            parameters: ["sni": "hop.example.com"]
        )
        let plan = SplitExitPlan(exitNode: wgExit, hopNode: hop)
        let config = try plan.composeJSON(tunInterfaceName: "utun9")
        let datDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Apps/Tunnel-Shared/Resources").path
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: config, datDir: datDir))
    }

    func testPingConfigBuilderWithWireGuardPassesRealXrayTestConfig() throws {
        let wg = Node(
            name: "WG-Ping",
            protocolType: .wireguard,
            host: "162.159.192.1",
            port: 2408,
            password: privKey,
            parameters: ["publickey": pubKey, "address": "172.16.0.2/32"]
        )
        let config = try PingConfigBuilder.makeConfigJSON(node: wg, socksPort: 61995)
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: config, datDir: ""))
    }

    func testCounterProofInvalidReservedRejectedByRealXrayTestConfig() {
        let config = """
        {
          "inbounds": [{"tag": "in", "protocol": "socks", "listen": "127.0.0.1", "port": 61994, "settings": {"udp": false}}],
          "outbounds": [{
            "tag": "out",
            "protocol": "wireguard",
            "settings": {
              "secretKey": "\(privKey)",
              "address": ["172.16.0.2/32"],
              "noKernelTun": true,
              "reserved": [1, 2, 3, 4],
              "peers": [{"publicKey": "\(pubKey)", "endpoint": "162.159.192.1:2408"}]
            }
          }]
        }
        """
        XCTAssertThrowsError(try XrayCore.testConfig(configJSON: config, datDir: ""))
    }
}
