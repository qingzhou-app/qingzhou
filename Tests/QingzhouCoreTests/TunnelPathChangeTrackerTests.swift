import XCTest
@testable import QingzhouCore

final class TunnelPathChangeTrackerTests: XCTestCase {

    func testInitialObservationEstablishesBaselineWithoutReset() {
        var tracker = TunnelPathChangeTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)

        let decision = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["wifi:en0"],
            at: t0
        )
        XCTAssertFalse(decision.reset)
    }

    func testUnchangedPhysicalInterfacesDoNotReset() {
        var tracker = TunnelPathChangeTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)

        _ = tracker.shouldResetOnPathUpdate(isSatisfied: true, physicalInterfaces: ["wifi:en0"], at: t0)
        let second = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["wifi:en0"],
            at: t0.addingTimeInterval(10)
        )
        XCTAssertFalse(second.reset)
    }

    func testPhysicalInterfaceSwitchTriggersReset() {
        var tracker = TunnelPathChangeTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)

        _ = tracker.shouldResetOnPathUpdate(isSatisfied: true, physicalInterfaces: ["wifi:en0"], at: t0)
        let switched = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["cellular:pdp_ip0"],
            at: t0.addingTimeInterval(10)
        )
        XCTAssertTrue(switched.reset)
        XCTAssertEqual(switched.previousSummary, "wifi:en0")
        XCTAssertEqual(switched.currentSummary, "cellular:pdp_ip0")
    }

    func testRecoveryFromUnsatisfiedPathTriggersReset() {
        var tracker = TunnelPathChangeTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)

        _ = tracker.shouldResetOnPathUpdate(isSatisfied: true, physicalInterfaces: ["wifi:en0"], at: t0)
        let down = tracker.shouldResetOnPathUpdate(
            isSatisfied: false,
            physicalInterfaces: [],
            at: t0.addingTimeInterval(5)
        )
        XCTAssertFalse(down.reset)

        let recovered = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["wifi:en0"],
            at: t0.addingTimeInterval(12)
        )
        XCTAssertTrue(recovered.reset)
        XCTAssertEqual(recovered.previousSummary, "unsatisfied")
        XCTAssertEqual(recovered.currentSummary, "wifi:en0")
    }

    func testCooldownDebouncesRapidPathFlaps() {
        var tracker = TunnelPathChangeTracker(cooldownSeconds: 2.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        _ = tracker.shouldResetOnPathUpdate(isSatisfied: true, physicalInterfaces: ["wifi:en0"], at: t0)
        let first = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["wired:en7"],
            at: t0.addingTimeInterval(10)
        )
        XCTAssertTrue(first.reset)

        let flap = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["wifi:en0"],
            at: t0.addingTimeInterval(11)
        )
        XCTAssertFalse(flap.reset, "冷却窗口内的连续切网抖动应防抖跳过")

        let afterCooldown = tracker.shouldResetOnPathUpdate(
            isSatisfied: true,
            physicalInterfaces: ["cellular:pdp_ip0"],
            at: t0.addingTimeInterval(13)
        )
        XCTAssertTrue(afterCooldown.reset)
    }

    func testSleepAndWakeResetRespectsMinimumSleepDurationAndCooldown() {
        var tracker = TunnelPathChangeTracker(cooldownSeconds: 2.0, minimumSleepResetSeconds: 5.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 短暂暗唤醒 (< 5s) 不触发重置
        tracker.recordSleep(at: t0)
        XCTAssertFalse(tracker.shouldResetOnWake(at: t0.addingTimeInterval(2)))

        // 真正休眠 >= 5s 唤醒后触发重置
        tracker.recordSleep(at: t0.addingTimeInterval(20))
        XCTAssertTrue(tracker.shouldResetOnWake(at: t0.addingTimeInterval(30)))

        // 重复 wake（无新 sleep 记录）不触发
        XCTAssertFalse(tracker.shouldResetOnWake(at: t0.addingTimeInterval(40)))
    }
}
