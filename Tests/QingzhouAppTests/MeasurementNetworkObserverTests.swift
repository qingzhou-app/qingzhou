import Network
import XCTest
@testable import QingzhouApp

@MainActor
final class MeasurementNetworkObserverTests: XCTestCase {
    func testFingerprintIgnoresVirtualAndVPNInterfaces() {
        let withVirtual = MeasurementNetworkObserver.fingerprint(
            status: .satisfied,
            isExpensive: false,
            isConstrained: false,
            interfaceNames: ["en0", "utun0", "utun9", "awdl0", "anpi0", "llw0", "bridge0", "feth0", "lo0", "ipsec0", "ppp0", "ap1", "vmenet0"]
        )
        let physicalOnly = MeasurementNetworkObserver.fingerprint(
            status: .satisfied,
            isExpensive: false,
            isConstrained: false,
            interfaceNames: ["en0"]
        )
        XCTAssertEqual(withVirtual, physicalOnly)
        XCTAssertEqual(withVirtual.interfaceNames, ["en0"])
    }

    func testObserverIgnoresInitialBaselineAndTriggersOnPhysicalChange() {
        let observer = MeasurementNetworkObserver()
        var changeCount = 0

        let en0 = MeasurementNetworkObserver.fingerprint(
            status: .satisfied, isExpensive: false, isConstrained: false, interfaceNames: ["en0", "utun0"]
        )
        observer.handlePathFingerprint(en0) { changeCount += 1 }
        XCTAssertEqual(changeCount, 0, "首次建立物理基线不应触发重置回调")

        let en0PlusTunnel = MeasurementNetworkObserver.fingerprint(
            status: .satisfied, isExpensive: false, isConstrained: false, interfaceNames: ["en0", "utun0", "utun4", "awdl0"]
        )
        observer.handlePathFingerprint(en0PlusTunnel) { changeCount += 1 }
        XCTAssertEqual(changeCount, 0, "utun/awdl 等虚拟接口增减不应触发网络切换")

        let en1 = MeasurementNetworkObserver.fingerprint(
            status: .satisfied, isExpensive: false, isConstrained: false, interfaceNames: ["en1", "utun4"]
        )
        observer.handlePathFingerprint(en1) { changeCount += 1 }
        XCTAssertEqual(changeCount, 1, "物理接口变更必须触发回调")

        let expensive = MeasurementNetworkObserver.fingerprint(
            status: .satisfied, isExpensive: true, isConstrained: false, interfaceNames: ["en1"]
        )
        observer.handlePathFingerprint(expensive) { changeCount += 1 }
        XCTAssertEqual(changeCount, 2, "物理路径代价变化必须触发回调")
    }
}
