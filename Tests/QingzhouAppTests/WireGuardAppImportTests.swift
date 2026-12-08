import XCTest
import QingzhouCore
import QingzhouLogging
@testable import QingzhouApp

@MainActor
final class WireGuardAppImportTests: XCTestCase {
    private let privKey = Data(repeating: 0x11, count: 32).base64EncodedString()
    private let pubKey = Data(repeating: 0x22, count: 32).base64EncodedString()

    private func makeIsolatedState() -> (AppState, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(
            logger: Logger(capacity: 50, minimumLevel: .error),
            persistence: Persistence(directory: dir)
        )
        state.settings.iCloudSyncEnabled = false
        return (state, dir)
    }

    func testAddNodesFromTextImportsWireGuardConfAndDeduplicates() throws {
        let (state, dir) = makeIsolatedState()
        defer { try? FileManager.default.removeItem(at: dir) }
        let conf = """
        # Name = 轻舟 WG 测试
        [Interface]
        PrivateKey = \(privKey)
        Address = 172.16.0.2/32
        MTU = 1280

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = 162.159.192.1:2408
        """
        let r1 = state.addNodes(fromText: conf)
        XCTAssertEqual(r1.added, 1)
        XCTAssertTrue(r1.errors.isEmpty)
        XCTAssertEqual(state.nodes.count, 1)
        XCTAssertEqual(state.nodes[0].protocolType, .wireguard)
        XCTAssertEqual(state.nodes[0].name, "轻舟 WG 测试")
        XCTAssertFalse(state.nodes[0].protocolType.supportsTCPProbe)

        // Importing same conf again updates in place without duplicating.
        let r2 = state.addNodes(fromText: conf)
        XCTAssertEqual(r2.added, 1)
        XCTAssertEqual(state.nodes.count, 1)
    }

    func testAddNodeFromURLAcceptsRawWireGuardConfFromQRScanner() throws {
        let (state, dir) = makeIsolatedState()
        defer { try? FileManager.default.removeItem(at: dir) }
        let conf = """
        [Interface]
        PrivateKey = \(privKey)
        Address = 10.0.0.2/32

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = wg.example.com:51820
        """
        try state.addNode(fromURL: conf)
        XCTAssertEqual(state.nodes.count, 1)
        XCTAssertEqual(state.nodes[0].protocolType, .wireguard)
        XCTAssertEqual(state.nodes[0].host, "wg.example.com")
    }
}
