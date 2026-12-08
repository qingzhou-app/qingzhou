import XCTest
import NetworkExtension
import QingzhouCore
@testable import QingzhouApp

@MainActor
final class VPNStatusSyncTests: XCTestCase {
    private func makeState() -> AppState {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpn-status-sync-\(UUID().uuidString)")
        let state = AppState(persistence: Persistence(directory: directory))
        state.settings.iCloudSyncEnabled = false
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return state
    }

    func testPreferredManagerIndexPicksConnectedOverDisconnectedFirst() {
        let candidates: [VPNTunnelManager.ManagerSelectionCandidate] = [
            .init(index: 0, status: .disconnected, isEnabled: true),
            .init(index: 1, status: .connected, isEnabled: true),
        ]
        XCTAssertEqual(VPNTunnelManager.preferredManagerIndex(from: candidates), 1)
    }

    func testPreferredManagerIndexRanksActiveThenEnabledThenValid() {
        XCTAssertEqual(
            VPNTunnelManager.preferredManagerIndex(from: [
                .init(index: 0, status: .invalid, isEnabled: false),
                .init(index: 1, status: .connecting, isEnabled: true),
                .init(index: 2, status: .reasserting, isEnabled: true),
            ]),
            2
        )
        XCTAssertEqual(
            VPNTunnelManager.preferredManagerIndex(from: [
                .init(index: 0, status: .disconnected, isEnabled: false),
                .init(index: 1, status: .disconnected, isEnabled: true),
            ]),
            1
        )
        XCTAssertEqual(
            VPNTunnelManager.preferredManagerIndex(from: [
                .init(index: 0, status: .invalid, isEnabled: true),
                .init(index: 1, status: .disconnected, isEnabled: true),
            ]),
            1
        )
        XCTAssertNil(VPNTunnelManager.preferredManagerIndex(from: []))
    }

    func testPollingReconcileTurnsOnWhenSystemIsConnected() {
        let state = makeState()
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertFalse(state.isVPNRunning)

        let needsReload = state.reconcilePollingVPNStatus(
            systemStatus: .connected,
            hasFreshTraffic: false,
            hasActiveSession: false,
            now: now
        )

        XCTAssertTrue(state.isVPNRunning, "轮询观察到系统已连接时，必须把遗漏的开关状态对齐为开启")
        XCTAssertFalse(needsReload)
    }

    func testPollingReconcileProtectsStartSubmissionGraceWindow() {
        let state = makeState()
        let startAt = Date(timeIntervalSince1970: 10_000)
        state.tunnelSession.startSubmitted(at: startAt, requestID: UUID())
        state.isVPNRunning = true

        // 启动刚提交 0.5 秒内系统状态可能尚未跃迁到 .connecting，轮询不得误把开关翻回关闭
        _ = state.reconcilePollingVPNStatus(
            systemStatus: .disconnected,
            hasFreshTraffic: false,
            hasActiveSession: false,
            now: startAt.addingTimeInterval(0.5)
        )
        XCTAssertTrue(state.isVPNRunning)

        // 超过启动宽限窗口后仍为 disconnected，才对齐回关闭
        _ = state.reconcilePollingVPNStatus(
            systemStatus: .disconnected,
            hasFreshTraffic: false,
            hasActiveSession: false,
            now: startAt.addingTimeInterval(3.0)
        )
        XCTAssertFalse(state.isVPNRunning)
    }

    func testPollingRequestsThrottledReloadWhenLiveTrafficContradictsInactiveManager() {
        let state = makeState()
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertFalse(state.isVPNRunning)

        // 隧道确实在转发流量且会话活跃，但本地 manager 停在 .invalid/.disconnected → 触发重读偏好
        XCTAssertTrue(state.reconcilePollingVPNStatus(
            systemStatus: .invalid,
            hasFreshTraffic: true,
            hasActiveSession: true,
            now: now
        ))
        // 不会在没有系统状态确认前盲目翻 isVPNRunning
        XCTAssertFalse(state.isVPNRunning)

        // 5 秒节流窗口内不重复触发
        XCTAssertFalse(state.reconcilePollingVPNStatus(
            systemStatus: .invalid,
            hasFreshTraffic: true,
            hasActiveSession: true,
            now: now.addingTimeInterval(2.0)
        ))

        // 超过节流窗口可再次触发自愈重读
        XCTAssertTrue(state.reconcilePollingVPNStatus(
            systemStatus: .disconnected,
            hasFreshTraffic: true,
            hasActiveSession: true,
            now: now.addingTimeInterval(6.0)
        ))

        // 无活流量或无活跃会话时不浪费重读
        XCTAssertFalse(state.reconcilePollingVPNStatus(
            systemStatus: .disconnected,
            hasFreshTraffic: false,
            hasActiveSession: true,
            now: now.addingTimeInterval(20.0)
        ))
        XCTAssertFalse(state.reconcilePollingVPNStatus(
            systemStatus: .disconnected,
            hasFreshTraffic: true,
            hasActiveSession: false,
            now: now.addingTimeInterval(20.0)
        ))
    }

    func testReconcileAfterPriorSessionAdoptsExternalReconnect() {
        let state = makeState()
        let node = Node(name: "Tokyo", protocolType: .vless, host: "tokyo.example", port: 443, password: "uuid")
        state.nodes = [node]
        let priorStart = Date(timeIntervalSince1970: 10_000)
        state.tunnelSession.startSubmitted(at: priorStart, requestID: UUID())
        state.isVPNRunning = true
        state.reconcileVPNStatus(with: .disconnected)
        XCTAssertFalse(state.isVPNRunning)

        // 外部（系统设置 / 小组件 / On-Demand）拉起会话后回到 App，reconcile 应重置 startedAtFloor 以采认会话
        state.reconcileVPNStatus(with: .connected)
        XCTAssertTrue(state.isVPNRunning)
        let applied = AppliedTunnelConfiguration(node: node, mode: .rule, blockQUIC: true)
        let session = TunnelSessionInfo(
            startedAt: priorStart.addingTimeInterval(-30),
            autoStopSeconds: 0,
            appliedConfiguration: applied
        )
        state.syncAppliedConfiguration(session: session, status: .connected)
        XCTAssertEqual(state.appliedTunnelConfiguration?.id, applied.id)
    }

    func testInPlaceSwitchToastMessageFormatted() {
        XCTAssertEqual(AppState.inPlaceSwitchToast(nodeName: "🇸🇬 Singapore 02"), "已无感切换到 🇸🇬 Singapore 02")
    }

    func testReconcileRespectsStartSubmissionGraceWindowEvenFromDirectCall() {
        let state = makeState()
        let startAt = Date(timeIntervalSince1970: 20_000)
        state.tunnelSession.startSubmitted(at: startAt, requestID: UUID())
        state.isVPNRunning = true

        // 刚提交 startTunnel() 后自身 saveToPreferences 触发的状态/配置通知可能短暂读到 .disconnected，
        // 2 秒启动宽限内绝不能把开关误翻回关闭。
        state.reconcileVPNStatus(with: .disconnected, now: startAt.addingTimeInterval(0.3))
        XCTAssertTrue(state.isVPNRunning)

        state.reconcileVPNStatus(with: .disconnected, now: startAt.addingTimeInterval(2.5))
        XCTAssertFalse(state.isVPNRunning)
    }

    func testRefreshSkippedWhileApplyingTunnelChange() async {
        let state = makeState()
        state.isVPNRunning = true
        state.isApplyingTunnelChange = true

        await state.refreshVPNStatusFromSystem(reloadPreferences: false)
        XCTAssertTrue(state.isVPNRunning, "启停隧道配置落盘期间不得被并发的刷新回调覆写开关")
    }
}
