import XCTest
import QingzhouCore
import QingzhouLogging
@testable import QingzhouApp

final class DiagnosticBundleTests: XCTestCase {

    func testDiagnosticBundleIncludesAllSectionsAndRedactsSecrets() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let appLogs = [
            LogEntry(timestamp: now, level: .info, category: "app", message: "imported trojan://supersecret@example.com:443#node"),
            LogEntry(timestamp: now, level: .error, category: "tunnel", message: "fetch https://user:pass@sub.example.com/api?token=abc123 failed"),
        ]
        let memory = TunnelMemoryStats(
            footprintBytes: 24 * 1024 * 1024,
            availableBytes: 26 * 1024 * 1024,
            sessionPeakBytes: 30 * 1024 * 1024,
            allTimePeakBytes: 35 * 1024 * 1024,
            limitBytes: 50 * 1024 * 1024,
            warningCount: 0,
            error: nil,
            sampledAt: now
        )
        let rawConfig = #"{"outbounds":[{"protocol":"trojan","settings":{"servers":[{"address":"edge.example.com","password":"top-secret-password","port":443}]},"tag":"proxy"}]}"#

        let output = DiagnosticBundleBuilder.render(
            appLogs: appLogs,
            tunnelLogText: "2026-12-16T00:00:00Z [INFO] [tunnel] startTunnel begin",
            lastDisconnectError: "NEVPNConnectionErrorDomain #14",
            memoryStats: memory,
            redactedXrayConfig: rawConfig,
            metricKitSummaries: ["--- metrickit-20261216.json ---\n{\"crashDiagnostics\":[]}"],
            appVersion: "1.0 (40)",
            generatedAt: now
        )

        XCTAssertTrue(output.contains("=== Qingzhou Diagnostic Bundle ==="))
        XCTAssertTrue(output.contains("NEVPNConnectionErrorDomain #14"))
        XCTAssertTrue(output.contains("=== Tunnel Memory Stats ==="))
        XCTAssertTrue(output.contains("=== Redacted Active Xray Config ==="))
        XCTAssertTrue(output.contains("=== MetricKit Diagnostics (Recent 1) ==="))
        XCTAssertTrue(output.contains("=== Tunnel Extension Logs ==="))
        XCTAssertTrue(output.contains("startTunnel begin"))
        XCTAssertTrue(output.contains("=== Main App Logs (2 in-memory entries) ==="))
        XCTAssertFalse(output.contains("top-secret-password"), "xray 配置密码必须脱敏")
        XCTAssertFalse(output.contains("supersecret"), "分享链接凭据必须脱敏")
        XCTAssertFalse(output.contains("abc123"), "URL token 必须脱敏")
        XCTAssertTrue(output.contains("edge.example.com"), "非敏感拓扑地址应保留以供排障")
    }

    func testMetricKitDiagnosticsStoresRedactedPayloadsAndPrunesToMax5() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("metrickit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date(timeIntervalSince1970: 1_750_000_000)
        for i in 0..<7 {
            let json = #"{"seq":\#(i),"token":"secret-\#(i)","crash":"jetsam"}"#
            let saved = MetricKitDiagnostics.storeDiagnosticJSON(
                json,
                in: dir,
                now: base.addingTimeInterval(Double(i))
            )
            XCTAssertNotNil(saved)
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("metrickit-") && $0.hasSuffix(".json") }
        XCTAssertEqual(files.count, 5, "MetricKit 诊断文件应自动裁剪至最近 5 份")

        let summaries = MetricKitDiagnostics.loadRecentSummaries(limit: 3, from: dir)
        XCTAssertEqual(summaries.count, 3)
        for s in summaries {
            XCTAssertFalse(s.contains("secret-"), "MetricKit 落盘 JSON 必须脱敏")
            XCTAssertTrue(s.contains("<redacted>"))
        }
    }

    func testConnectionTrackerActiveConnectionCountStaysInSync() {
        var tracker = ConnectionTracker(maxCount: 10)
        let t0 = Date(timeIntervalSince1970: 1000)
        let c1 = Connection(targetHost: "a.example", sourceAddress: "10.0.0.1:1001", targetAddress: "a.example:443", type: .tcp, route: "proxy", matchedRule: "PROXY", openedAt: t0)
        let c2 = Connection(targetHost: "b.example", sourceAddress: "10.0.0.1:1002", targetAddress: "b.example:443", type: .tcp, route: "direct", matchedRule: "DIRECT", openedAt: t0)
        tracker.ingest(c1, at: t0)
        tracker.ingest(c2, at: t0)
        XCTAssertEqual(tracker.activeConnectionCount, 2)

        tracker.ageOut(at: t0.addingTimeInterval(ConnectionTracker.idleTimeout + 1))
        XCTAssertEqual(tracker.activeConnectionCount, 0)
    }

    func testHomeQuickStartVisibilityRules() {
        XCTAssertTrue(HomeView.shouldShowQuickStart(nodeCount: 0, subscriptionCount: 0, proxyMode: .rule))
        XCTAssertTrue(HomeView.shouldShowQuickStart(nodeCount: 0, subscriptionCount: 0, proxyMode: .global))
        XCTAssertFalse(HomeView.shouldShowQuickStart(nodeCount: 0, subscriptionCount: 0, proxyMode: .direct))
        XCTAssertFalse(HomeView.shouldShowQuickStart(nodeCount: 1, subscriptionCount: 0, proxyMode: .rule))
        XCTAssertFalse(HomeView.shouldShowQuickStart(nodeCount: 0, subscriptionCount: 1, proxyMode: .rule))
    }
}
