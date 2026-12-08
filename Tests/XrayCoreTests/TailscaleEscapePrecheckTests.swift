import XCTest
import QingzhouCore
import QingzhouProtocols
import XrayConfig
@testable import XrayCore

final class TailscaleEscapePrecheckTests: XCTestCase {

    private var datDir: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Apps/Tunnel-Shared/Resources")
            .path
    }

    func testGlobalRuleAndSplitExitEscapeConfigsPassRealXrayCoreTestConfig() throws {
        let trojanNode = try ProxyURLParser.parse("trojan://secret-pw@trojan.example.com:443?sni=trojan.example.com#Trojan")
        let outboundsJSON = try NodeConverter.toOutboundsJSON(trojanNode)

        // 1. .global + bypassTailscaleControl: true
        let globalJSON = try XrayConfigComposer.compose(
            outboundsJSON: outboundsJSON,
            mode: .global,
            tunInterfaceName: "utun9",
            bypassTailscaleControl: true
        )
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: globalJSON, datDir: datDir))

        // 2. .rule + bypassTailscaleControl: true
        let ruleJSON = try XrayConfigComposer.compose(
            outboundsJSON: outboundsJSON,
            mode: .rule,
            tunInterfaceName: "utun9",
            bypassTailscaleControl: true
        )
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: ruleJSON, datDir: datDir))

        // 3. SplitExitPlan (relay == nil) + bypassTailscaleControl: true
        let exitNode = Node(
            name: "住宅",
            protocolType: .socks5,
            host: "203.0.113.9",
            port: 1080,
            password: "p@ss",
            parameters: ["username": "u"]
        )
        let directSplitJSON = try SplitExitPlan(
            exitNode: exitNode,
            hopNode: trojanNode,
            relay: nil,
            bypassTailscaleControl: true
        ).composeJSON(tunInterfaceName: "utun9")
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: directSplitJSON, datDir: datDir))

        // 4. SplitExitPlan (relay != nil) + bypassTailscaleControl: true (suppressed under kill switch)
        let sampleRelay = SplitExitPlan.RelayEndpoint(
            host: "127.0.0.1",
            port: 10808,
            username: "fwd_u",
            password: "fwd_p"
        )
        let relaySplitJSON = try SplitExitPlan(
            exitNode: exitNode,
            hopNode: trojanNode,
            relay: sampleRelay,
            bypassTailscaleControl: true
        ).composeJSON(tunInterfaceName: "utun9")
        XCTAssertNoThrow(try XrayCore.testConfig(configJSON: relaySplitJSON, datDir: datDir))
    }
}
