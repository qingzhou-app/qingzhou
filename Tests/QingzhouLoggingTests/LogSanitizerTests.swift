import XCTest
@testable import QingzhouLogging

final class LogSanitizerTests: XCTestCase {
    func testRedactsProxyShareLinksAndURLSecretsWhilePreservingNormalText() {
        let input = """
        Refreshing sub https://user:superpass@sub.example.com/api?token=secret123&mode=1
        Failed parse trojan://mysecretpw@hk.example.com:443#HongKong
        Bad vless://11111111-2222-3333-4444-555555555555@v.example.com:443?security=reality
        Normal line: tunnel started cleanly
        """
        let clean = LogSanitizer.redact(input)
        XCTAssertFalse(clean.contains("superpass"))
        XCTAssertFalse(clean.contains("secret123"))
        XCTAssertFalse(clean.contains("mysecretpw"))
        XCTAssertFalse(clean.contains("11111111-2222-3333-4444-555555555555"))
        XCTAssertTrue(clean.contains("https://<redacted>@sub.example.com/api?token=<redacted>&mode=1"))
        XCTAssertTrue(clean.contains("trojan://<redacted>"))
        XCTAssertTrue(clean.contains("vless://<redacted>"))
        XCTAssertTrue(clean.contains("Normal line: tunnel started cleanly"))
    }

    func testRedactsWireGuardLinksAndConfKeys() {
        let privKey = "ERERERERERERERERERERERERERERERERERERERERERE="
        let psk = "MzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzMzM="
        let input = """
        Failed wireguard://\(privKey)@engage.cloudflareclient.com:2408?publickey=IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=#WARP
        Retry wg://\(privKey)@1.2.3.4:51820#HomeWG
        [Interface]
        PrivateKey = \(privKey)
        [Peer]
        PresharedKey = \(psk)
        Endpoint = 1.2.3.4:51820
        """
        let clean = LogSanitizer.redact(input)
        XCTAssertFalse(clean.contains(privKey))
        XCTAssertFalse(clean.contains(psk))
        XCTAssertTrue(clean.contains("wireguard://<redacted>"))
        XCTAssertTrue(clean.contains("wg://<redacted>"))
        XCTAssertTrue(clean.contains("PrivateKey = <redacted>"))
        XCTAssertTrue(clean.contains("PresharedKey = <redacted>"))
        XCTAssertTrue(clean.contains("Endpoint = 1.2.3.4:51820"))
    }

    func testRedactsRemoteControlPairingURI() {
        let input = """
        Pairing QR scanned: qingzhou-remote://pair?v=1&id=11111111-2222-3333-4444-555555555555&name=MacBook&port=19527&secret=TOPSECRET123&ts=100.1.2.3
        Done pairing
        """
        let clean = LogSanitizer.redact(input)
        XCTAssertFalse(clean.contains("TOPSECRET123"))
        XCTAssertFalse(clean.contains("100.1.2.3"))
        XCTAssertTrue(clean.contains("qingzhou-remote://<redacted>"))
        XCTAssertTrue(clean.contains("Done pairing"))
    }
}
