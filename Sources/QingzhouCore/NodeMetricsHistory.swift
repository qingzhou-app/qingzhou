import CryptoKit
import Foundation

/// 一条测量样本（一轮自动择优 / 手动测速产生一条）。
///
/// `latencyMs == nil` 表示**该轮直连测速失败** —— 失败必须留痕：稳定性维度的成功率
/// 就靠失败样本算，只记成功会把「时好时坏」的烂节点洗白成满分。
/// `proxiedMs` 是同轮经代理精选实测的全链路延迟（没轮到 / 失败为 nil）。
public struct NodeMetricSample: Codable, Sendable, Equatable {
    /// 本地随机路径会话标识；nil 为旧格式，仅保留供历史回放。
    public var networkID: UUID?
    public var at: Date
    public var latencyMs: Int?
    public var proxiedMs: Int?
    /// 本轮 burst 探测的丢包率（失败次数/探测次数，0–1）。nil = 单次探测时代的老样本
    /// （或非 burst 来源）—— 打分时按「成功 = 0 / 整轮失败 = 1」折算，老文件 JSON
    /// 无此字段照常解码（Codable 可选）。
    public var lossFraction: Double?

    public init(at: Date, latencyMs: Int? = nil, proxiedMs: Int? = nil, lossFraction: Double? = nil, networkID: UUID? = nil) {
        self.networkID = networkID
        self.at = at
        self.latencyMs = latencyMs
        self.proxiedMs = proxiedMs
        self.lossFraction = lossFraction
    }
}

/// 每节点环形测量历史 —— 打分引擎（`NodeScorer`）稳定性维度的数据源。
///
/// 为什么需要它：`Node` 上只存**最近一次**测量（lastLatencyMs），没有序列就没法算
/// 成功率 / 延迟抖动，纯延迟择优最常见的翻车点（延迟低但抖动大）就避不开。
///
/// 设计取舍：
/// - key 用 `Node.identityFingerprint` 而不是 UUID —— 订阅刷新后 UUID 可能变，指纹稳定，
///   历史才能跨刷新延续；
/// - 环形上限 `capacity` 条：足够算成功率/变异系数，体量可控
///   （500 节点 × 100 条 × ~48B ≈ 2.4MB，全在主 App，不碰扩展 50MB 红线）；
///   20→100 是为「回放对比实验」攒足够长的测量序列（同一序列回放两套择优策略、
///   统计提速/省流量/切换次数，见 docs/NODE-SCORING.md §4）；
/// - 落盘为单个 JSON（`node-metrics.json`），本地瞬态：**不进 Persistence.Snapshot、
///   不上 iCloud** —— 测量结果跨设备/网络没有可比性，待遇同 domain-history。
public struct NodeMetricsHistory: Codable, Sendable, Equatable {

    /// 每节点最多保留的样本数。20→100：为回放对比实验（离线用同一测量序列回放
    /// 两套择优策略）攒足够长的历史；老文件（≤20 条）解码后照常加载，累积到 100 才开始挤。
    public static let capacity = 100

    /// 「同轮回填」窗口：经代理精选紧跟在全量直连测速之后（同一轮内串行实测，最多几分钟），
    /// 距最近直连样本 ≤ 该窗口的经代理结果并入**同一条**样本；更久远的（用户在详情页
    /// 手动测的）另起独立样本 —— 直接改老样本等于篡改历史轮次的记录。
    public static let sameRoundWindow: TimeInterval = 10 * 60

    /// 存储键（`sha256:...` 或待迁移旧键）→ 时间正序的样本环。
    public private(set) var samples: [String: [NodeMetricSample]] = [:]
    /// 仅进程内存保留的「存储键 → 原始指纹」映射（不参与 Codable 持久化与 Equatable），
    /// 供同进程内的 `SelectionReplay.rounds(from:)` 按原始 ID 对齐观测，而不把明文凭据写入磁盘。
    private var inMemoryRawKeys: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case samples
    }

    public static func == (lhs: NodeMetricsHistory, rhs: NodeMetricsHistory) -> Bool {
        lhs.samples == rhs.samples
    }

    public init() {}

    func replayKey(for storedKey: String) -> String {
        inMemoryRawKeys[storedKey] ?? storedKey
    }

    public var isEmpty: Bool { samples.isEmpty }

    /// 使用 SHA-256 单向摘要作为落盘键，避免节点明文密码 / 密钥 / 服务器地址直接写入历史文件。
    public static func storageKey(for fingerprint: String) -> String {
        if fingerprint.hasPrefix("sha256:") { return fingerprint }
        let digest = SHA256.hash(data: Data(fingerprint.utf8))
        return "sha256:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 某节点的样本（时间正序）；支持已哈希键与旧版明文键兼容读取。
    public func samples(for fingerprint: String) -> [NodeMetricSample] {
        samples[Self.storageKey(for: fingerprint)] ?? samples[fingerprint] ?? []
    }

    /// 当前网络的严格子集；旧格式及其他网络不会混入实时评分。
    public func samples(for fingerprint: String, networkID: UUID) -> [NodeMetricSample] {
        samples(for: fingerprint).filter { $0.networkID == networkID }
    }

    /// 记一条直连测量（成功失败都记，见 `NodeMetricSample.latencyMs` 注释）。
    /// `lossFraction` 是本轮 burst 的丢包率（失败/总次数），非 burst 来源传 nil。
    public mutating func recordDirect(
        fingerprint: String, latencyMs: Int?, lossFraction: Double? = nil, at: Date = Date(), networkID: UUID? = nil
    ) {
        let key = Self.storageKey(for: fingerprint)
        if !fingerprint.hasPrefix("sha256:") {
            inMemoryRawKeys[key] = fingerprint
        }
        append(NodeMetricSample(at: at, latencyMs: latencyMs, lossFraction: lossFraction, networkID: networkID), for: key)
    }

    /// 记一次经代理实测：同轮窗口内并入最近一条样本，否则作为独立样本追加。
    public mutating func recordProxied(fingerprint: String, proxiedMs: Int, at: Date = Date(), networkID: UUID? = nil) {
        let key = Self.storageKey(for: fingerprint)
        if !fingerprint.hasPrefix("sha256:") {
            inMemoryRawKeys[key] = fingerprint
        }
        if samples[key] == nil, let legacy = samples.removeValue(forKey: fingerprint) {
            samples[key] = legacy
        }
        if var ring = samples[key], let last = ring.last,
           last.networkID == networkID, at.timeIntervalSince(last.at) >= 0,
           at.timeIntervalSince(last.at) <= Self.sameRoundWindow {
            ring[ring.count - 1].proxiedMs = proxiedMs
            samples[key] = ring
        } else {
            append(NodeMetricSample(at: at, proxiedMs: proxiedMs, networkID: networkID), for: key)
        }
    }

    /// 只保留给定指纹的历史 —— 节点被订阅刷新删掉后，历史别永远躺在文件里。
    public mutating func prune(keeping fingerprints: Set<String>) {
        let allowed = Set(fingerprints.flatMap { [$0, Self.storageKey(for: $0)] })
        samples = samples.filter { allowed.contains($0.key) }
        inMemoryRawKeys = inMemoryRawKeys.filter { allowed.contains($0.key) }
    }

    /// 旧身份没有传输配置，只在唯一归属时迁移；同时将历史明文 identityFingerprint 升级为哈希键。
    public mutating func migrateLegacyIdentities(for nodes: [Node]) {
        for (legacy, group) in Dictionary(grouping: nodes, by: \.legacyIdentityFingerprint) {
            let legacyHashed = Self.storageKey(for: legacy)
            let old = samples[legacyHashed] ?? samples[legacy]
            if let old {
                let identities = Set(group.map { Self.storageKey(for: $0.identityFingerprint) })
                if identities.count == 1, let identityKey = identities.first, samples[identityKey] == nil {
                    samples[identityKey] = old
                    if let matchedNode = group.first {
                        inMemoryRawKeys[identityKey] = matchedNode.identityFingerprint
                    }
                }
                samples[legacy] = nil
                samples[legacyHashed] = nil
                inMemoryRawKeys.removeValue(forKey: legacyHashed)
            }
        }
        for node in nodes {
            let raw = node.identityFingerprint
            let hashed = Self.storageKey(for: raw)
            inMemoryRawKeys[hashed] = raw
            if let legacy = samples.removeValue(forKey: raw), samples[hashed] == nil {
                samples[hashed] = legacy
            }
        }
    }

    /// 合并另一份增量测量历史（按时间顺序合并并保留最新 `capacity` 条）。
    public mutating func merge(from other: NodeMetricsHistory) {
        for (key, raw) in other.inMemoryRawKeys where inMemoryRawKeys[key] == nil {
            inMemoryRawKeys[key] = raw
        }
        for (key, incoming) in other.samples {
            guard !incoming.isEmpty else { continue }
            var combined = (samples[key] ?? []) + incoming
            combined.sort { $0.at < $1.at }
            if combined.count > Self.capacity {
                combined.removeFirst(combined.count - Self.capacity)
            }
            samples[key] = combined
        }
    }

    private mutating func append(_ sample: NodeMetricSample, for key: String) {
        var ring = samples[key] ?? []
        ring.append(sample)
        if ring.count > Self.capacity {
            ring.removeFirst(ring.count - Self.capacity)
        }
        samples[key] = ring
    }
}
