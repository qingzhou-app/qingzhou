import Foundation

/// 跟踪物理网络路径变更与系统休眠/唤醒事件，判断是否应重置 xray-core 的全局复用传输连接池。
///
/// 设计要点：
/// - 纯值类型、无外部依赖，由 `PacketTunnelProvider` 在 `statsQueue` 上串行持有；
/// - 首次路径回调仅建立基线，不触发无谓重置；
/// - 断网（`!isSatisfied` 或无物理网卡）时只记录 `"unsatisfied"`，待物理链路恢复时触发一次重置；
/// - 共享冷却窗口防止切网抖动与唤醒后连续重复重置。
public struct TunnelPathChangeTracker: Sendable {
    public let cooldownSeconds: TimeInterval
    public let minimumSleepResetSeconds: TimeInterval

    private var lastSummary: String?
    private var lastResetAt: Date?
    private var lastSleepAt: Date?

    public init(cooldownSeconds: TimeInterval = 2.0, minimumSleepResetSeconds: TimeInterval = 5.0) {
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.minimumSleepResetSeconds = max(0, minimumSleepResetSeconds)
    }

    /// 记录系统进入休眠时刻（供 `NEPacketTunnelProvider.sleep` 调用）。
    public mutating func recordSleep(at now: Date) {
        lastSleepAt = now
    }

    /// 系统唤醒时（`NEPacketTunnelProvider.wake`）判断是否应重置复用传输连接池。
    /// 仅当存在前置休眠记录、休眠时长达到阈值且不在冷却窗口内时返回 `true`。
    public mutating func shouldResetOnWake(at now: Date) -> Bool {
        guard let sleptAt = lastSleepAt else { return false }
        lastSleepAt = nil
        guard now.timeIntervalSince(sleptAt) >= minimumSleepResetSeconds else { return false }
        if let lastResetAt, now.timeIntervalSince(lastResetAt) < cooldownSeconds {
            return false
        }
        lastResetAt = now
        return true
    }

    /// 处理一次物理网络路径更新（已过滤掉 `utun` / `loopback` 等虚拟接口）。
    public mutating func shouldResetOnPathUpdate(
        isSatisfied: Bool,
        physicalInterfaces: [String],
        at now: Date
    ) -> (reset: Bool, previousSummary: String, currentSummary: String) {
        let currentSummary = (!isSatisfied || physicalInterfaces.isEmpty)
            ? "unsatisfied"
            : physicalInterfaces.joined(separator: ",")

        guard let previousSummary = lastSummary else {
            lastSummary = currentSummary
            return (false, "", currentSummary)
        }

        lastSummary = currentSummary

        guard isSatisfied, !physicalInterfaces.isEmpty, currentSummary != previousSummary else {
            return (false, previousSummary, currentSummary)
        }

        if let lastResetAt, now.timeIntervalSince(lastResetAt) < cooldownSeconds {
            return (false, previousSummary, currentSummary)
        }

        lastResetAt = now
        return (true, previousSummary, currentSummary)
    }
}
