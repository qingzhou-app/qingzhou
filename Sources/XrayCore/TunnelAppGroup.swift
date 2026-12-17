// 主 App 和 PacketTunnel Extension 之间共享的最小存储。
//
// 设计：只共享 Extension **启动时必需**的东西 —— 当前节点对应的 xray JSON 配置。
// 主 App 在调用 NETunnelProviderManager.startVPNTunnel() 之前先把配置写进来；
// Extension 的 startTunnel(options:) 里读出来。
//
// 不依赖 QingzhouApp / QingzhouCore 任何业务类型，纯 String/Data 跨进程。XrayCore 是
// Extension target 唯一需要的 SPM 依赖，把这个 helper 也塞进来正合适。

import Foundation

public enum TunnelAppGroup {
    /// App Group 标识符。和 entitlements 里的 `com.apple.security.application-groups` 必须一致。
    /// 如果你 fork 项目改了 group id，这里和 entitlements 都要改。
    public static let groupIdentifier: String = "group.com.sbraveyoung.qingzhou"

    /// AppGroup 容器根目录。entitlement 未配置或 sandbox 拒绝时为 nil。
    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    /// 标记指定文件或目录排除出 iCloud / iTunes 整机备份。
    public static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    /// 统一写保护辅助：iOS 使用 `.completeFileProtectionUntilFirstUserAuthentication`（锁屏后扩展仍可读写），
    /// macOS 设为 `0o600` 仅当前用户可读写；写入后统一设置 `isExcludedFromBackup = true`。
    @discardableResult
    public static func writeProtectedUTF8(_ text: String, to url: URL) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        return writeProtectedData(data, to: url)
    }

    @discardableResult
    public static func writeProtectedData(_ data: Data, to url: URL) -> Bool {
        do {
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            #endif
            excludeFromBackup(url)
            return true
        } catch {
            return false
        }
    }

    // MARK: - xray JSON 配置

    private static var configURL: URL? {
        containerURL?.appendingPathComponent("xray-config.json")
    }

    /// 主 App 调：把当前生效的 xray JSON 写到共享容器。
    /// - Returns: true 表示写入成功；entitlement 不全或写入失败返回 false。
    @discardableResult
    public static func writeXrayConfig(_ json: String) -> Bool {
        guard let url = configURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    /// Extension 调：读出当前应启动的 xray JSON 配置。
    public static func readXrayConfig() -> String? {
        guard let url = configURL else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// 隧道停止或启动失败时移除持久化配置文件，避免凭据/拓扑残留在磁盘。
    public static func clearXrayConfig() {
        guard let url = configURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - xray 工作目录（geo 文件、mph cache 等）

    /// xray 内部用的工作目录。geosite.dat / geoip.dat / mph.cache 都放在这。
    /// Extension 启动时调，目录不存在时自动创建，并标记容器与工作目录不进备份。
    public static func ensureWorkingDirectory() -> URL? {
        guard let base = containerURL else { return nil }
        excludeFromBackup(base)
        let dir = base.appendingPathComponent("xray-data", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(dir)
        return dir
    }

    /// 隧道滚动日志目录（`logs/`），供扩展与主 App 诊断包共享。
    public static func ensureLogsDirectory() -> URL? {
        guard let base = containerURL else { return nil }
        excludeFromBackup(base)
        let dir = base.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(dir)
        return dir
    }

    // （mphCachePath 已删：新版 libXray 移除了 mph 缓存机制，我们本来也没启用。）

    // MARK: - 流量统计上报（Extension 写、主 App 轮询读）

    /// 共享文件名。主 App 侧用 AppGroupStorage.read(from: "traffic-stats") 同名读取。
    public static let trafficStatsName = "traffic-stats"

    private static var trafficStatsURL: URL? {
        containerURL?.appendingPathComponent(trafficStatsName).appendingPathExtension("json")
    }

    /// Extension 调：把当前流量统计快照（已 encode 成 JSON 串）写进共享容器。
    /// 主 App 每秒读一次画波形 / 显示实时速率。entitlement 不全时静默失败返回 false。
    @discardableResult
    public static func writeTrafficStats(_ json: String) -> Bool {
        guard let url = trafficStatsURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    // MARK: - xray 内置流量统计（Extension 写、主 App 轮询读）—— per-outbound 拆分

    /// 主 App 侧用 AppGroupStorage.read(XrayOutboundStats.self, from: "xray-stats") 同名读取。
    public static let xrayStatsName = "xray-stats"

    private static var xrayStatsURL: URL? {
        containerURL?.appendingPathComponent(xrayStatsName).appendingPathExtension("json")
    }

    /// Extension 调：把 xray QueryStats 解析出的 per-outbound 计数（已 encode 成 JSON 串）
    /// 写进共享容器。主 App 用它显示「代理 / 直连」流量占比。失败静默 —— 观测缺席不影响 VPN。
    @discardableResult
    public static func writeXrayStats(_ json: String) -> Bool {
        guard let url = xrayStatsURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    // MARK: - access log（xray 写、主 App 增量读解析成真实连接）

    public static let accessLogName = "access.log"

    private static var accessLogURL: URL? {
        containerURL?.appendingPathComponent(accessLogName)
    }

    /// xray 的 `log.access` 要指向这个路径。返回前 createFile 覆盖式建一个空文件 ——
    /// 既清掉上次会话的旧日志，又**验证容器可写**：成功才返回路径（并给 xray 留好空文件去 append）；
    /// 失败（容器 nil / 不可写）返回 nil，compose 就不写 access 段，xray 照常启动 ——
    /// **绝不让 access log 拖垮 VPN**。
    public static func accessLogPath() -> String? {
        guard let url = accessLogURL else { return nil }
        #if os(iOS)
        let attrs: [FileAttributeKey: Any] = [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]
        #else
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #endif
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attrs) else {
            return nil
        }
        excludeFromBackup(url)
        return url.path
    }

    // MARK: - 隧道会话标记（Extension 写、主 App 读）—— 定时自动关闭的倒计时/自停标记

    /// 主 App 侧用 AppGroupStorage.read(TunnelSessionInfo.self, from: "tunnel-session") 同名读取。
    public static let tunnelSessionName = "tunnel-session"

    private static var tunnelSessionURL: URL? {
        containerURL?.appendingPathComponent(tunnelSessionName).appendingPathExtension("json")
    }

    /// Extension 调：把本次会话信息（TunnelSessionInfo 已 encode 成 JSON 串，ISO8601 日期）
    /// 写进共享容器。主 App 用它推算「定时关闭」剩余时间、识别「已按定时自停」。
    @discardableResult
    public static func writeTunnelSession(_ json: String) -> Bool {
        guard let url = tunnelSessionURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    // MARK: - 扩展内存统计（Extension 写、主 App 读；Extension 启动时也读 —— 接续历史峰值）

    /// 主 App 侧用 AppGroupStorage.read(TunnelMemoryStats.self, from: "memory-stats") 同名读取。
    public static let memoryStatsName = "memory-stats"

    private static var memoryStatsURL: URL? {
        containerURL?.appendingPathComponent(memoryStatsName).appendingPathExtension("json")
    }

    /// Extension 调：把内存快照（TunnelMemoryStats 已 encode 成 JSON 串）写进共享容器。
    /// 随流量统计每秒一次。entitlement 不全时静默失败 —— 观测缺席不影响 VPN。
    @discardableResult
    public static func writeMemoryStats(_ json: String) -> Bool {
        guard let url = memoryStatsURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    /// Extension 启动时调：读上次落盘的内存统计（取 allTimePeakBytes 接着累计）。
    public static func readMemoryStatsJSON() -> String? {
        guard let url = memoryStatsURL else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - 节点健康信号（Extension 写、主 App 读）—— 故障切换的告警触发源

    /// 主 App 侧用 AppGroupStorage.read(NodeHealthSignal.self, from: "node-health") 同名读取。
    public static let nodeHealthName = "node-health"

    private static var nodeHealthURL: URL? {
        containerURL?.appendingPathComponent(nodeHealthName).appendingPathExtension("json")
    }

    /// Extension 调：把节点健康信号（NodeHealthSignal 已 encode 成 JSON 串，ISO8601 日期）
    /// 写进共享容器。主 App 特性开时读它显示「疑似故障」横幅 + 一键切。失败静默 ——
    /// 观测缺席绝不影响 VPN 本体。
    @discardableResult
    public static func writeNodeHealth(_ json: String) -> Bool {
        guard let url = nodeHealthURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }

    // MARK: - FakeDNS 映射（Extension 写、主 App 读）

    /// 主 App 侧用 AppGroupStorage.read(from: "fakedns-map") 同名读取。
    public static let fakeDNSMapName = "fakedns-map"

    private static var fakeDNSMapURL: URL? {
        containerURL?.appendingPathComponent(fakeDNSMapName).appendingPathExtension("json")
    }

    /// Extension 调：把「假 IP → 域名」映射（已 encode 成 JSON 串）写进共享容器。
    /// 主 App 用它把 access log 里的 198.18.x.x 假 IP 翻译回真域名。
    @discardableResult
    public static func writeFakeDNSMap(_ json: String) -> Bool {
        guard let url = fakeDNSMapURL else { return false }
        return writeProtectedUTF8(json, to: url)
    }
}
