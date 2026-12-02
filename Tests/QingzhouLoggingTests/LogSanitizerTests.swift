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
}
