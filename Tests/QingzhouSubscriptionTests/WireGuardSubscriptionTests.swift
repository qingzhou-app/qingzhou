import XCTest
import QingzhouCore
@testable import QingzhouSubscription

final class WireGuardSubscriptionTests: XCTestCase {
    private let privKey = Data(repeating: 0x11, count: 32).base64EncodedString()
    private let pubKey = Data(repeating: 0x22, count: 32).base64EncodedString()

    func testParsesRawWireGuardConfSubscription() {
        let conf = """
        # Name = WARP-Sub
        [Interface]
        PrivateKey = \(privKey)
        Address = 172.16.0.2/32

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = 162.159.192.1:2408
        """
        let payload = SubscriptionParser.parse(body: conf)
        XCTAssertTrue(payload.formatRecognized)
        XCTAssertTrue(payload.failedLines.isEmpty)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.nodes[0].protocolType, .wireguard)
        XCTAssertEqual(payload.nodes[0].name, "WARP-Sub")
    }

    func testParsesBase64WireGuardShareLinkSubscription() {
        let encPriv = privKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? privKey
        let encPub = pubKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pubKey
        let inner = "wireguard://\(encPriv)@162.159.192.1:2408?publickey=\(encPub)&address=172.16.0.2/32#WG-B64"
        let b64 = Data(inner.utf8).base64EncodedString()
        let payload = SubscriptionParser.parse(body: b64)
        XCTAssertTrue(payload.formatRecognized)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.nodes[0].protocolType, .wireguard)
        XCTAssertEqual(payload.nodes[0].name, "WG-B64")
    }
}
