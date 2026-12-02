import XCTest
import QingzhouCore
import QingzhouLogging
@testable import QingzhouApp

/// 裸 IP 连接的域名回翻：fakedns-map（appex 每秒才落盘一次）晚于连接 ingest 到达时，
/// 已摄入的连接不能永远顶着裸 IP —— 否则按域名搜不到、开「忽略 IP」时整行被藏。
@MainActor
final class DomainBackfillTests: XCTestCase {
    var tmpDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("backfill-test-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tmpDir)
        try await super.tearDown()
    }

    private func makeState() -> AppState {
        AppState(
            logger: Logger(capacity: 100, minimumLevel: .debug),
            persistence: Persistence(directory: tmpDir)
        )
    }

    private func bareIPConn(_ ip: String, route: String = "DIRECT") -> Connection {
        Connection(
            targetHost: ip,
            sourceAddress: "10.0.10.1:50000",
            targetAddress: "\(ip):443",
            type: .https,
            route: route,
            matchedRule: ""
        )
    }

    func testLateMapTranslatesIngestedBareIP() {
        let state = makeState()
        state.connectionTracker.ingest(bareIPConn("123.125.244.81"))
        XCTAssertEqual(state.connections.first?.targetHost, "123.125.244.81")

        // map 晚到（appex 下一秒才写盘）→ 回翻
        state.fakeDNSMap = ["123.125.244.81": "mqtt-web.zhihu.com"]
        state.backfillDomainNames()
        XCTAssertEqual(state.connections.first?.targetHost, "mqtt-web.zhihu.com")
        // targetAddress 保留 ip:port 原样 —— 那一行显示的就是真实地址
        XCTAssertEqual(state.connections.first?.targetAddress, "123.125.244.81:443")
    }

    func testBackfillRecomputesMatchedRule() {
        let state = makeState()
        state.addCustomRule(Rule(type: .domainSuffix, value: "zhihu.com", target: .direct))
        state.connectionTracker.ingest(bareIPConn("123.125.244.81"))
        state.fakeDNSMap = ["123.125.244.81": "www.zhihu.com"]
        state.backfillDomainNames()
        // host 变成域名后，规则命中要重算，不能留着裸 IP 时代的空值
        XCTAssertEqual(state.connections.first?.matchedRule, "DOMAIN-SUFFIX,zhihu.com,DIRECT")
    }

    func testDomainHostsAndUnmappedIPsUntouched() {
        let state = makeState()
        var domainConn = bareIPConn("198.18.0.5")
        domainConn.targetHost = "example.com"          // 已是域名
        state.connectionTracker.ingest(domainConn)
        state.connectionTracker.ingest(bareIPConn("9.9.9.9"))  // map 里没有
        state.fakeDNSMap = ["1.1.1.1": "one.one.one.one"]
        state.backfillDomainNames()
        let hosts = state.connections.map(\.targetHost).sorted()
        XCTAssertEqual(hosts, ["9.9.9.9", "example.com"])
    }

    func testEmptyMapIsNoop() {
        let state = makeState()
        state.connectionTracker.ingest(bareIPConn("5.6.7.8"))
        state.backfillDomainNames()
        XCTAssertEqual(state.connections.first?.targetHost, "5.6.7.8")
    }

    func testReadAccessLogChunkPreservesPartialTrailingLineAndBoundsOversizedBacklog() throws {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let logURL = tmpDir.appendingPathComponent("access.log")
        let l1 = "2026/12/01 10:00:00 from 10.0.10.1:50001 accepted tcp:one.example.com:443 [tun-in -> proxy]\n"
        let partialPrefix = "2026/12/01 10:00:01 from 10.0.10.1:50002 accepted tcp:two.example"
        try Data((l1 + partialPrefix).utf8).write(to: logURL)

        let first = try XCTUnwrap(AppState.readAccessLogChunk(url: logURL, fromOffset: 0))
        XCTAssertEqual(first.entries.map(\.targetHost), ["one.example.com"])
        XCTAssertEqual(first.nextOffset, UInt64(l1.utf8.count))

        let rest = ".com:443 [tun-in -> direct]\n"
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(rest.utf8))
        try handle.close()

        let second = try XCTUnwrap(AppState.readAccessLogChunk(url: logURL, fromOffset: first.nextOffset))
        XCTAssertEqual(second.entries.map(\.targetHost), ["two.example.com"])

        // Bounded tail read: write >4096 bytes of lines and read with maxBytes: 4096
        let filler = String(
            repeating: "2026/12/01 10:00:02 from 10.0.10.1:50003 accepted tcp:bulk.example.com:443 [tun-in -> proxy]\n",
            count: 60
        )
        let finalLine = "2026/12/01 10:00:03 from 10.0.10.1:50004 accepted tcp:tail.example.com:443 [tun-in -> proxy]\n"
        try Data((filler + finalLine).utf8).write(to: logURL)
        let bounded = try XCTUnwrap(AppState.readAccessLogChunk(url: logURL, fromOffset: 0, maxBytes: 4096))
        XCTAssertEqual(bounded.entries.last?.targetHost, "tail.example.com")
        XCTAssertLessThan(bounded.entries.count, 61)
        XCTAssertTrue(bounded.entries.allSatisfy { $0.targetHost.hasSuffix(".example.com") })

        // File truncation resets offset back to 0 cleanly
        try Data(l1.utf8).write(to: logURL)
        let truncated = try XCTUnwrap(AppState.readAccessLogChunk(url: logURL, fromOffset: 999_999))
        XCTAssertEqual(truncated.entries.map(\.targetHost), ["one.example.com"])
    }
}
