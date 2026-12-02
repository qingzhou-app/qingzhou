import Foundation
import Network

/// 只观察底层物理网络路径是否变化，不采集 SSID / BSSID，不保存路径地址。
/// 排除 VPN 自身建立/关闭的 `utun*` 与本地虚拟接口，且首次基线不触发 `onChange()`，
/// 避免每次开关 VPN、切换节点或冷启动清空测速与评分历史。
@MainActor
final class MeasurementNetworkObserver {
    struct PhysicalPathFingerprint: Sendable, Equatable {
        var isSatisfied: Bool
        var isExpensive: Bool
        var isConstrained: Bool
        var interfaceNames: [String]
    }

    private nonisolated static let ignoredInterfacePrefixes: [String] = [
        "utun", "ipsec", "ppp", "tun", "tap", "lo", "awdl", "llw", "anpi", "ap", "feth", "vmenet", "bridge",
    ]

    private var monitor: NWPathMonitor?
    private var previousFingerprint: PhysicalPathFingerprint?
    private var generation = UUID()

    nonisolated static func fingerprint(
        status: NWPath.Status,
        isExpensive: Bool,
        isConstrained: Bool,
        interfaceNames: [String]
    ) -> PhysicalPathFingerprint {
        let physical = interfaceNames
            .map { $0.lowercased() }
            .filter { name in !ignoredInterfacePrefixes.contains { name.hasPrefix($0) } }
            .sorted()
        return PhysicalPathFingerprint(
            isSatisfied: status == .satisfied,
            isExpensive: isExpensive,
            isConstrained: isConstrained,
            interfaceNames: physical
        )
    }

    nonisolated static func fingerprint(for path: NWPath) -> PhysicalPathFingerprint {
        fingerprint(
            status: path.status,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained,
            interfaceNames: path.availableInterfaces.map(\.name)
        )
    }

    func handlePathFingerprint(_ fp: PhysicalPathFingerprint, onChange: () -> Void) {
        guard let previous = previousFingerprint else {
            // 首次回调仅建立物理路径基线，不清空启动时恢复的测速历史。
            previousFingerprint = fp
            return
        }
        guard previous != fp else { return }
        previousFingerprint = fp
        onChange()
    }

    func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        stop()
        let token = generation
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let fp = Self.fingerprint(for: path)
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.monitor != nil else { return }
                self.handlePathFingerprint(fp, onChange: onChange)
            }
        }
        monitor.start(queue: DispatchQueue(label: "qingzhou.measurement-network"))
    }

    func stop() {
        generation = UUID()
        monitor?.cancel()
        monitor = nil
        previousFingerprint = nil
    }
}
