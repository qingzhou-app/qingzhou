import XCTest
import SwiftUI
import QingzhouCore
@testable import QingzhouApp

final class JinghaiThemeAndPipelineTests: XCTestCase {

    func testJinghaiPaletteLightAndDarkTokens() {
        let dark = JinghaiPalette(colorScheme: .dark)
        let light = JinghaiPalette(colorScheme: .light)

        XCTAssertEqual(JinghaiPalette.cardCornerRadius, 18)
        XCTAssertEqual(JinghaiPalette.innerCornerRadius, 12)
        XCTAssertEqual(JinghaiPalette.heroCornerRadius, 20)
        XCTAssertNotEqual(dark.canvasBase, light.canvasBase)
        XCTAssertNotEqual(dark.accent, light.accent)
        XCTAssertEqual(dark.heroGradientStart, light.heroGradientStart)
        XCTAssertEqual(dark.latencyColor(for: 80), dark.connected)
        XCTAssertEqual(dark.latencyColor(for: 250), dark.warning)
        XCTAssertEqual(dark.latencyColor(for: 650), dark.danger)
    }

    func testPipelineModelSplitExitActiveWhenRunningAndStopped() {
        let hop = Node(
            name: "JP-hy01",
            protocolType: .hysteria2,
            host: "jp.example.com",
            port: 8443,
            lastLatencyMs: 42
        )
        let exit = Node(
            name: "US-Res-Exit",
            protocolType: .socks5,
            host: "198.138.83.90",
            port: 1080,
            lastLatencyMs: 118
        )
        let directIP = PublicIPInfo(
            ip: "113.87.142.18",
            country: "China",
            city: "Shenzhen",
            countryCode: "CN"
        )
        let proxyIP = PublicIPInfo(
            ip: "198.138.83.90",
            country: "United States",
            city: "Los Angeles",
            countryCode: "US"
        )

        let running = RoutePipelineModel.build(
            isVPNRunning: true,
            isSplitExitLocked: true,
            splitExitPair: (exit: exit, hop: hop),
            splitExitBlockedReason: nil,
            guardRelayEnabled: true,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: proxyIP,
            proxyIPFailed: false,
            isRefreshingIP: false
        )

        XCTAssertEqual(running.kind, .splitExitActive)
        XCTAssertEqual(running.routeBadgeText, "HYSTERIA2 → SOCKS5")
        XCTAssertTrue(running.usesGuardRelay)
        XCTAssertEqual(running.stages.count, 3)
        XCTAssertEqual(running.stages[0].primaryValue, "113.87.142.18")
        XCTAssertEqual(running.stages[0].tag, "CN")
        XCTAssertEqual(running.stages[1].primaryValue, "JP-hy01")
        XCTAssertEqual(running.stages[1].latencyMs, 42)
        XCTAssertTrue(running.stages[1].isActiveHighlight)
        XCTAssertEqual(running.stages[2].primaryValue, "198.138.83.90")
        XCTAssertEqual(running.stages[2].tag, "US")
        XCTAssertTrue(running.stages[2].isActiveHighlight)

        // When disconnected, stale proxyIP MUST NOT be surfaced as active exit IP.
        let stopped = RoutePipelineModel.build(
            isVPNRunning: false,
            isSplitExitLocked: true,
            splitExitPair: (exit: exit, hop: hop),
            splitExitBlockedReason: nil,
            guardRelayEnabled: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: proxyIP,
            proxyIPFailed: false,
            isRefreshingIP: false
        )

        XCTAssertEqual(stopped.kind, .splitExitActive)
        XCTAssertFalse(stopped.usesGuardRelay)
        XCTAssertEqual(stopped.stages[2].primaryValue, "US-Res-Exit")
        XCTAssertEqual(stopped.stages[2].secondaryValue, L("未连接（启动后验证）"))
        XCTAssertFalse(stopped.stages[1].isActiveHighlight)
        XCTAssertFalse(stopped.stages[2].isActiveHighlight)
    }

    func testPipelineModelSplitExitIncomplete() {
        let directIP = PublicIPInfo(ip: "113.87.142.18", countryCode: "CN")
        let model = RoutePipelineModel.build(
            isVPNRunning: false,
            isSplitExitLocked: true,
            splitExitPair: nil,
            splitExitBlockedReason: "未选择「海外出口」节点",
            guardRelayEnabled: false,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: nil,
            proxyIPFailed: false,
            isRefreshingIP: false
        )

        XCTAssertEqual(model.kind, .splitExitIncomplete(reason: "未选择「海外出口」节点"))
        XCTAssertEqual(model.stages.count, 1)
        XCTAssertEqual(model.stages[0].primaryValue, "113.87.142.18")
    }

    func testPipelineModelStandardProxyAndDirectOnly() {
        let node = Node(
            name: "SG-Reality-02",
            protocolType: .vless,
            host: "sg.example.com",
            port: 443,
            lastLatencyMs: 58
        )
        let appliedRule = AppliedTunnelConfiguration(node: node, mode: .rule, blockQUIC: true)
        let directIP = PublicIPInfo(ip: "113.87.142.18", countryCode: "CN")
        let proxyIP = PublicIPInfo(ip: "45.77.12.34", country: "Singapore", countryCode: "SG")

        let standardProxy = RoutePipelineModel.build(
            isVPNRunning: true,
            isSplitExitLocked: false,
            splitExitPair: nil,
            splitExitBlockedReason: nil,
            guardRelayEnabled: false,
            appliedConfig: appliedRule,
            currentNode: node,
            runningNode: node,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: proxyIP,
            proxyIPFailed: false,
            isRefreshingIP: false
        )

        XCTAssertEqual(standardProxy.kind, .standardProxy)
        XCTAssertEqual(standardProxy.stages.count, 3)
        XCTAssertEqual(standardProxy.stages[1].primaryValue, "SG-Reality-02")
        XCTAssertEqual(standardProxy.stages[1].tag, "VLESS")
        XCTAssertEqual(standardProxy.stages[2].primaryValue, "45.77.12.34")
        XCTAssertEqual(standardProxy.stages[2].tag, "SG")

        let directMode = AppliedTunnelConfiguration(directRequestID: nil)
        let directOnly = RoutePipelineModel.build(
            isVPNRunning: true,
            isSplitExitLocked: false,
            splitExitPair: nil,
            splitExitBlockedReason: nil,
            guardRelayEnabled: false,
            appliedConfig: directMode,
            currentNode: node,
            runningNode: nil,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: proxyIP,
            proxyIPFailed: false,
            isRefreshingIP: false
        )

        XCTAssertEqual(directOnly.kind, .directOnly)
        XCTAssertEqual(directOnly.stages.count, 1)
        XCTAssertEqual(directOnly.stages[0].primaryValue, "113.87.142.18")

        let globalConfig = AppliedTunnelConfiguration(node: node, mode: .global, blockQUIC: true)
        let globalProxy = RoutePipelineModel.build(
            isVPNRunning: true,
            isSplitExitLocked: false,
            splitExitPair: nil,
            splitExitBlockedReason: nil,
            guardRelayEnabled: false,
            appliedConfig: globalConfig,
            currentNode: node,
            runningNode: node,
            directIP: directIP,
            directIPFailed: false,
            proxyIP: proxyIP,
            proxyIPFailed: false,
            isRefreshingIP: false
        )
        XCTAssertEqual(globalProxy.kind, .standardProxy)
        XCTAssertEqual(globalProxy.stages.map(\.id), ["proxy-hop", "proxy-exit"])
        XCTAssertEqual(globalProxy.stages[0].stepIndex, "1")
        XCTAssertEqual(globalProxy.stages[1].stepIndex, "2")

        let suppressed = RoutePipelineModel.build(
            isVPNRunning: true,
            isSplitExitLocked: true,
            splitExitPair: nil,
            splitExitBlockedReason: "未选择",
            guardRelayEnabled: true,
            appliedConfig: nil,
            currentNode: nil,
            runningNode: nil,
            directIP: nil,
            directIPFailed: false,
            proxyIP: nil,
            proxyIPFailed: false,
            isRefreshingIP: false,
            isDirectLookupSuppressed: true
        )
        XCTAssertEqual(suppressed.stages[0].primaryValue, L("物理直连"))
        XCTAssertFalse(suppressed.stages[0].isWarning)
    }

    func testTrafficWaveBoatPoseIdleAndActiveClamping() throws {
        let canvas = CGSize(width: 300, height: 96)
        let topPad: CGFloat = 22
        let bottomPad: CGFloat = 5

        // 1. Idle state floats calmly with level pitch inside canvas bounds
        let idle = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: [],
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: false,
            reduceMotion: false
        ))
        XCTAssertTrue(idle.isIdle)
        XCTAssertEqual(idle.angleRadians, 0)
        XCTAssertGreaterThan(idle.position.x, 0)
        XCTAssertLessThan(idle.position.x, canvas.width)
        XCTAssertGreaterThanOrEqual(idle.position.y, topPad + TrafficWaveBoatPose.boatHeight * 0.95)
        XCTAssertLessThanOrEqual(idle.position.y, canvas.height - bottomPad - 2)

        // 2. Gently rising wave tilts bow upward (negative angle in top-left coords)
        let risingPoints = [
            CGPoint(x: 220, y: 74),
            CGPoint(x: 245, y: 68),
            CGPoint(x: 270, y: 62),
            CGPoint(x: 280, y: 58),
            CGPoint(x: 295, y: 52)
        ]
        let rising = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: risingPoints,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: false
        ))
        XCTAssertFalse(rising.isIdle)
        XCTAssertLessThan(rising.angleRadians, 0)
        XCTAssertLessThanOrEqual(abs(rising.angleRadians), TrafficWaveBoatPose.maxTiltRadians)

        // 3. Extreme spike clamps vertical headroom and max tilt angle
        let spikePoints = [
            CGPoint(x: 240, y: 86),
            CGPoint(x: 260, y: 80),
            CGPoint(x: 280, y: 22),
            CGPoint(x: 295, y: 24),
            CGPoint(x: 300, y: 26)
        ]
        let spike = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: spikePoints,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: false
        ))
        XCTAssertGreaterThanOrEqual(spike.position.y, topPad + TrafficWaveBoatPose.boatHeight * 0.95)
        XCTAssertLessThan(spike.angleRadians, -TrafficWaveBoatPose.maxTiltRadians * 0.90)
        XCTAssertGreaterThanOrEqual(spike.angleRadians, -TrafficWaveBoatPose.maxTiltRadians)

        // 4. Reduce motion keeps boat upright
        let reduced = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: spikePoints,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: true
        ))
        XCTAssertEqual(reduced.angleRadians, 0)
    }

    func testUpperEnvelopePointsSelectsHigherOfDownloadAndUpload() {
        let down = [
            CGPoint(x: 100, y: 30),
            CGPoint(x: 150, y: 70),
            CGPoint(x: 200, y: 40)
        ]
        let up = [
            CGPoint(x: 100, y: 65),
            CGPoint(x: 150, y: 25),
            CGPoint(x: 200, y: 55)
        ]

        let env = TrafficWaveBoatPose.upperEnvelopePoints(down: down, up: up)
        XCTAssertEqual(env.count, 3)
        // Smaller screen y means higher visual wave amplitude
        XCTAssertEqual(env[0], CGPoint(x: 100, y: 30))
        XCTAssertEqual(env[1], CGPoint(x: 150, y: 25))
        XCTAssertEqual(env[2], CGPoint(x: 200, y: 40))
    }

    func testBoatPoseSmoothlyInterpolatesAcrossScrollingSegment() throws {
        let canvas = CGSize(width: 300, height: 96)
        let basePts = [
            CGPoint(x: 240, y: 80),
            CGPoint(x: 265, y: 72),
            CGPoint(x: 290, y: 44),
            CGPoint(x: 315, y: 48)
        ]

        var ys: [CGFloat] = []
        for shift in stride(from: 0.0, through: 16.0, by: 4.0) {
            let shifted = basePts.map { CGPoint(x: $0.x - shift, y: $0.y) }
            let pose = try XCTUnwrap(TrafficWaveBoatPose.compute(
                points: shifted,
                canvasSize: canvas,
                topPad: 22,
                bottomPad: 5,
                hasActiveTraffic: true,
                reduceMotion: false
            ))
            ys.append(pose.position.y)
        }
        // Shifting a rising slope leftward moves higher wave crest onto targetX -> monotonic smoothly decreasing y
        XCTAssertGreaterThan(ys[0], ys[2])
        XCTAssertGreaterThan(ys[2], ys[4])
    }

    func testCatmullRomInterpolateClampsOvershoot() throws {
        let stepPoints = [
            CGPoint(x: 0, y: 90),
            CGPoint(x: 40, y: 90),
            CGPoint(x: 60, y: 22),
            CGPoint(x: 100, y: 22)
        ]
        for x in stride(from: CGFloat(0), through: 100, by: 2.5) {
            let sample = try XCTUnwrap(TrafficWaveMath.interpolateWave(
                points: stepPoints,
                atX: x,
                minY: 22,
                maxY: 90
            ))
            XCTAssertGreaterThanOrEqual(sample.y, 22)
            XCTAssertLessThanOrEqual(sample.y, 90)
        }
    }

    func testSoftenWavePointsRoundsSharpBurstSpikes() {
        XCTAssertEqual(TrafficWaveBoatPose.maxTiltRadians, 0.22, accuracy: 0.0001)

        let spike: [CGPoint] = [
            CGPoint(x: 0, y: 90),
            CGPoint(x: 20, y: 90),
            CGPoint(x: 40, y: 22),
            CGPoint(x: 60, y: 90),
            CGPoint(x: 80, y: 90)
        ]
        let smoothed = TrafficWaveMath.softenWavePoints(spike, minY: 22, maxY: 90, passes: 2)
        XCTAssertEqual(smoothed.count, spike.count)
        // Narrow spike crest is calmed down and neighboring shoulders rise gently into a rolling swell.
        XCTAssertGreaterThan(smoothed[2].y, 22)
        XCTAssertLessThan(smoothed[2].y, 75)
        XCTAssertLessThan(smoothed[1].y, 85)
        XCTAssertLessThan(smoothed[3].y, 85)
        for pt in smoothed {
            XCTAssertGreaterThanOrEqual(pt.y, 22)
            XCTAssertLessThanOrEqual(pt.y, 90)
        }

        // Steady flat line stays flat without drift.
        let flat: [CGPoint] = (0..<5).map { CGPoint(x: CGFloat($0 * 20), y: 50) }
        let flatOut = TrafficWaveMath.softenWavePoints(flat, minY: 22, maxY: 90, passes: 2)
        for pt in flatOut {
            XCTAssertEqual(pt.y, 50, accuracy: 0.0001)
        }
    }

    func testJinghaiPaletteExtendedSemanticTokensAndLatencyThresholds() {
        let dark = JinghaiPalette(colorScheme: .dark)
        let light = JinghaiPalette(colorScheme: .light)

        XCTAssertEqual(JinghaiPalette.stripCornerRadius, 14)
        XCTAssertEqual(JinghaiPalette.iconBadgeCornerRadius, 7)
        XCTAssertEqual(JinghaiPalette.badgeCornerRadius, 6)
        XCTAssertEqual(JinghaiPalette.microCornerRadius, 4)

        XCTAssertNotEqual(dark.dangerSoft, light.dangerSoft)
        XCTAssertNotEqual(dark.trackerAccent, light.trackerAccent)
        XCTAssertNotEqual(dark.trackerSoft, light.trackerSoft)
        XCTAssertEqual(dark.heroStatusConnected, Color(hex: 0x4ADE80))
        XCTAssertEqual(dark.heroStatusSwitching, Color(hex: 0xFBBF24))
        XCTAssertEqual(dark.heroStatusOffline, Color(hex: 0xCBD5E1))
        XCTAssertEqual(dark.toggleTrackOn, Color(hex: 0x22C55E))

        // Direct latency thresholds match AppState.directGreenThresholdMs (200) and 500
        XCTAssertEqual(light.directLatencyColor(for: 199), light.connected)
        XCTAssertEqual(light.directLatencyColor(for: 200), light.warning)
        XCTAssertEqual(light.directLatencyColor(for: 499), light.warning)
        XCTAssertEqual(light.directLatencyColor(for: 500), light.danger)

        // Proxied latency thresholds (< 900, < 2200)
        XCTAssertEqual(dark.proxiedLatencyColor(for: 899), dark.connected)
        XCTAssertEqual(dark.proxiedLatencyColor(for: 900), dark.warning)
        XCTAssertEqual(dark.proxiedLatencyColor(for: 2199), dark.warning)
        XCTAssertEqual(dark.proxiedLatencyColor(for: 2200), dark.danger)

        // Route colors for RuleTarget & DomainRoute
        XCTAssertEqual(light.routeColor(for: RuleTarget.proxy), light.accent)
        XCTAssertEqual(light.routeColor(for: RuleTarget.direct), light.connected)
        XCTAssertEqual(light.routeColor(for: RuleTarget.reject), light.danger)

        XCTAssertEqual(dark.routeColor(for: DomainRoute.proxy), dark.accent)
        XCTAssertEqual(dark.routeColor(for: DomainRoute.direct), dark.connected)
        XCTAssertEqual(dark.routeColor(for: DomainRoute.reject), dark.danger)
        XCTAssertEqual(dark.routeColor(for: DomainRoute.mixed), dark.warning)
    }

    func testSubscriptionURLFormatterRedactsSensitiveQueryTokens() throws {
        let withToken = try XCTUnwrap(URL(string: "https://sub.example.com/api/v1/client/subscribe?token=secret123456&flag=clash"))
        let redacted = SubscriptionURLFormatter.redactedDisplay(withToken)
        XCTAssertFalse(redacted.contains("secret123456"), "Must hide token credential in display string")
        XCTAssertTrue(redacted.contains("sub.example.com"))
        XCTAssertTrue(redacted.contains("/api/v1/client/subscribe"))

        let withPathSecret = try XCTUnwrap(URL(string: "https://sub.example.com/link/AbCdEfGh12345678?mu=1"))
        let redacted2 = SubscriptionURLFormatter.redactedDisplay(withPathSecret)
        XCTAssertFalse(redacted2.contains("mu=1"))
        XCTAssertTrue(redacted2.contains("sub.example.com"))

        let plain = try XCTUnwrap(URL(string: "https://sub.example.com/nodes.txt"))
        XCTAssertEqual(SubscriptionURLFormatter.redactedDisplay(plain), "sub.example.com/nodes.txt")
    }

    func testHomeViewHeroStatusPillVisibilityAvoidsDuplicateDisconnectedBadge() {
        XCTAssertFalse(HomeView.shouldShowHeroStatusPill(isVPNRunning: false, isSwitchingTunnel: false))
        XCTAssertTrue(HomeView.shouldShowHeroStatusPill(isVPNRunning: true, isSwitchingTunnel: false))
        XCTAssertTrue(HomeView.shouldShowHeroStatusPill(isVPNRunning: false, isSwitchingTunnel: true))
        XCTAssertTrue(HomeView.shouldShowHeroStatusPill(isVPNRunning: true, isSwitchingTunnel: true))
    }

    func testBoatPoseTiltsUpOnClimbAndDownOnDescent() throws {
        let canvas = CGSize(width: 300, height: 96)
        let topPad: CGFloat = 22
        let bottomPad: CGFloat = 5

        let climb = [
            CGPoint(x: 240, y: 78),
            CGPoint(x: 260, y: 70),
            CGPoint(x: 280, y: 54),
            CGPoint(x: 300, y: 46)
        ]
        let climbPose = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: climb,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: false
        ))
        XCTAssertLessThan(climbPose.angleRadians, -0.05)
        XCTAssertGreaterThanOrEqual(climbPose.angleRadians, -TrafficWaveBoatPose.maxTiltRadians)

        let descent = [
            CGPoint(x: 240, y: 46),
            CGPoint(x: 260, y: 54),
            CGPoint(x: 280, y: 70),
            CGPoint(x: 300, y: 78)
        ]
        let descentPose = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: descent,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: false
        ))
        XCTAssertGreaterThan(descentPose.angleRadians, 0.05)
        XCTAssertLessThanOrEqual(descentPose.angleRadians, TrafficWaveBoatPose.maxTiltRadians)

        let flat = [
            CGPoint(x: 240, y: 60),
            CGPoint(x: 260, y: 60),
            CGPoint(x: 280, y: 60),
            CGPoint(x: 300, y: 60)
        ]
        let flatPose = try XCTUnwrap(TrafficWaveBoatPose.compute(
            points: flat,
            canvasSize: canvas,
            topPad: topPad,
            bottomPad: bottomPad,
            hasActiveTraffic: true,
            reduceMotion: false
        ))
        XCTAssertEqual(flatPose.angleRadians, 0, accuracy: 0.001)
    }

    func testBoatSmootherConvergesSmoothlyAndHonorsReduceMotion() {
        var smoother = TrafficWaveBoatSmoother()
        let start = TrafficWaveBoatPose(position: CGPoint(x: 270, y: 80), angleRadians: 0.08, isIdle: false)
        let target = TrafficWaveBoatPose(position: CGPoint(x: 270, y: 44), angleRadians: -0.18, isIdle: false)

        // First frame snaps to initial pose without artifact from origin
        let first = smoother.step(towards: start, dt: 1.0 / 60.0, reduceMotion: false)
        XCTAssertEqual(first, start)

        // Subsequent 60fps steps monotonically converge toward target without overshoot
        var prevY = first.position.y
        var prevAngle = first.angleRadians
        for _ in 0..<45 {
            let next = smoother.step(towards: target, dt: 1.0 / 60.0, reduceMotion: false)
            XCTAssertLessThanOrEqual(next.position.y, prevY)
            XCTAssertGreaterThanOrEqual(next.position.y, target.position.y)
            XCTAssertGreaterThanOrEqual(next.angleRadians, target.angleRadians)
            XCTAssertLessThanOrEqual(next.angleRadians, prevAngle)
            prevY = next.position.y
            prevAngle = next.angleRadians
        }
        XCTAssertEqual(prevY, target.position.y, accuracy: 1.5)
        XCTAssertEqual(prevAngle, target.angleRadians, accuracy: 0.015)

        // Reduce motion snaps immediately
        let snapped = smoother.step(towards: start, dt: 1.0 / 60.0, reduceMotion: true)
        XCTAssertEqual(snapped, start)
    }

    @MainActor
    func testSettingsCategoryMetadataAndSummaries() {
        XCTAssertEqual(SettingsCategory.allCases, [.general, .routing, .advanced, .diagnostics])

        XCTAssertEqual(
            SettingsView.routingSummary(trigger: .off, profile: .balanced, excludedCount: 0),
            L("已关闭")
        )
        XCTAssertEqual(
            SettingsView.routingSummary(trigger: .onAppLaunch, profile: .speed, excludedCount: 2),
            "\(L("速度优先")) · \(L("排除 2 地区"))"
        )
        XCTAssertEqual(
            SettingsView.advancedSummary(quicPolicy: .auto, hasFullGeoIP: true, isSplitExitActive: false),
            L("完整 Geo")
        )
        XCTAssertEqual(
            SettingsView.advancedSummary(quicPolicy: .alwaysBlock, hasFullGeoIP: false, isSplitExitActive: true),
            L("双出口分流已启用")
        )
    }
}
