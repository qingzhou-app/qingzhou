import Network
import XCTest
@testable import QingzhouGuardRelayCore

final class RelayTCPParametersTests: XCTestCase {
    func testMakeEnablesTCPKeepaliveAndNoDelay() throws {
        let params = RelayTCPParameters.make()
        let tcp = try XCTUnwrap(params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
        XCTAssertTrue(tcp.enableKeepalive)
        XCTAssertEqual(tcp.keepaliveIdle, RelayTCPParameters.keepaliveIdle)
        XCTAssertEqual(tcp.keepaliveIdle, 15)
        XCTAssertEqual(tcp.keepaliveInterval, RelayTCPParameters.keepaliveInterval)
        XCTAssertEqual(tcp.keepaliveInterval, 15)
        XCTAssertEqual(tcp.keepaliveCount, RelayTCPParameters.keepaliveCount)
        XCTAssertEqual(tcp.keepaliveCount, 4)
        XCTAssertTrue(tcp.noDelay)
    }
}
