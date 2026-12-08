import Foundation

/// 单来源 IP 鉴权失败滑窗限流器（默认 60 秒内 5 次失败封禁 300 秒）。
public struct RemoteAuthRateLimiter: Sendable {
    private struct Entry: Sendable {
        var failures: [Date] = []
        var blockedUntil: Date?
    }

    public let maxFailures: Int
    public let windowSeconds: TimeInterval
    public let blockSeconds: TimeInterval

    private var entries: [String: Entry] = [:]

    public init(
        maxFailures: Int = 5,
        windowSeconds: TimeInterval = 60,
        blockSeconds: TimeInterval = 300
    ) {
        self.maxFailures = max(1, maxFailures)
        self.windowSeconds = max(0, windowSeconds)
        self.blockSeconds = max(0, blockSeconds)
    }

    public mutating func isBlocked(key: String, now: Date) -> Bool {
        guard var entry = entries[key] else { return false }
        if let blockedUntil = entry.blockedUntil {
            if now < blockedUntil {
                return true
            }
            entry.blockedUntil = nil
        }
        pruneFailures(&entry, now: now)
        if entry.failures.isEmpty {
            entries.removeValue(forKey: key)
        } else {
            entries[key] = entry
        }
        return false
    }

    @discardableResult
    public mutating func recordFailure(key: String, now: Date) -> Bool {
        var entry = entries[key] ?? Entry()
        if let blockedUntil = entry.blockedUntil {
            if now < blockedUntil {
                return true
            }
            entry.blockedUntil = nil
        }
        pruneFailures(&entry, now: now)
        entry.failures.append(now)
        if entry.failures.count >= maxFailures {
            entry.blockedUntil = now.addingTimeInterval(blockSeconds)
            entry.failures.removeAll()
            entries[key] = entry
            return true
        }
        entries[key] = entry
        return false
    }

    public mutating func recordSuccess(key: String) {
        entries.removeValue(forKey: key)
    }

    private func pruneFailures(_ entry: inout Entry, now: Date) {
        entry.failures.removeAll { now.timeIntervalSince($0) > windowSeconds }
    }
}
