import Foundation

public enum AppearanceTheme: String, Codable, Sendable, CaseIterable {
    case system
    case light
    case dark
}

public enum AppLanguage: String, Codable, Sendable, CaseIterable {
    case system
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en
    case ja
}

/// 自动择优触发时机。
public enum AutoSelectTrigger: String, Codable, Sendable, CaseIterable {
    case onAppLaunch         // 每次 app 启动
    case interval            // 定时
    case onAppLaunchAndInterval
    case off
}

/// 打分预设档位 —— 三组权重的用户可见抽象（不暴露裸权重滑杆）。
/// 具体权重映射见 `NodeScorer.weights(for:)`；改选即生效下一轮自动择优。
/// - speed（速度优先）：延迟权重升、成本压低，只要快
/// - balanced（均衡，默认）：= P1 现状权重 0.45/0.30/0.15/0.10
/// - saver（省流量）：成本权重提到 0.30，优先低倍率
public enum ScoringProfile: String, Codable, Sendable, CaseIterable {
    case speed
    case balanced
    case saver
}

/// 全局设置 —— 持久化到 UserDefaults / 文件。
public struct Settings: Codable, Sendable {
    public var proxyMode: ProxyMode
    public var autoSelectTrigger: AutoSelectTrigger
    public var autoSelectIntervalSeconds: TimeInterval   // 仅在 .interval / 组合时有效
    /// 自动择优时用「经代理延迟」精选（VPN 运行中才生效）：直连延迟先排序取前几名，
    /// 再逐个真实走节点测全链路延迟选最优 —— 避开「直连快但出口绕路 / 已失效」的假好节点。
    public var autoSelectUsesProxiedLatency: Bool
    /// 经代理测速 + 连通性哨兵的探测目标 URL。空 = 用内置默认（Cloudflare，见 ConnectivityProbe）。
    /// 有些节点出口对 Google 会 reset，可在此改成其他站点或自己的可靠域名。
    public var proxiedTestTarget: String
    /// 自动择优时「延迟接近就优先低倍率节点」（省流量）。倍率见 NodeRateParser。
    public var preferLowerRate: Bool
    /// 打分预设档位（速度优先 / 均衡 / 省流量），映射三组打分权重（见 NodeScorer.weights(for:)）。
    /// 默认 .balanced（= P1 现状权重）。改选即生效下一轮自动择优。
    public var scoringProfile: ScoringProfile
    /// 后台周期性"只测速、不换节点"间隔，秒。0 = 关闭。
    /// 这跟 autoSelect 是两回事：autoSelect 会偷偷把 currentNodeId 改成最快的那个；
    /// 这个只刷新延迟列，currentNodeId 不动，让 UI 的延迟数据保持新鲜。
    public var autoMeasureIntervalSeconds: TimeInterval
    public var subscriptionRefreshIntervalSeconds: TimeInterval  // 订阅自动刷新间隔；0 表示关闭
    public var nodeSortOrder: NodeSortOrder
    /// 被排除的地区（如 ["香港"]）。这些地区的所有节点不参与自动择优、不会被自动选中。
    /// 解决 Anthropic / OpenAI 等对某些地区 IP 不开放的问题。
    public var excludedRegions: Set<String>
    /// 优先地区（如 "日本"）。自动择优时若该地区有可用节点，优先从中选最快的；
    /// 没有则回退到全局最快。nil = 无偏好。
    public var preferredRegion: String?
    public var ruleSourceURL: URL?                       // 远程规则集，可被覆盖
    public var launchAtLogin: Bool                       // macOS：开机自启
    public var logLevel: String                          // 用字符串以解耦 QingzhouLogging
    public var theme: AppearanceTheme
    public var language: AppLanguage
    /// macOS：开启「打开指定 App 自动连 VPN」。配合 autoConnectApps 用（见 AppLaunchWatcher）。
    public var autoConnectOnAppLaunch: Bool
    /// 触发自动连的 App bundle id 集合（如 ["com.tinyspeck.slackmacgap"]）。
    public var autoConnectApps: Set<String>
    /// 把配置镜像到 iCloud Drive 文档容器（vault）—— 卸载不丢数据、换设备可恢复。
    /// 默认开：数据只进用户自己的 iCloud，重装即有「自动恢复」的体验。
    public var iCloudSyncEnabled: Bool
    /// VPN 定时自动关闭（防忘关），秒。0 = 关闭（默认）。
    /// 语义是「本次连接」的定时：到点断开后不自动重开，手动重开重新计时。
    /// 倒计时在隧道扩展进程里生效 —— 主 App 被系统回收也照样到点关。
    public var autoStopSeconds: TimeInterval
    /// 用户「忽略此版本」选中的版本号（App 内更新提醒用）。
    /// 同一版本不再提示；出了更新的版本（语义化比较更大）才会再提示。"" = 没忽略过任何版本。
    public var ignoredUpdateVersion: String
    /// 启动时自动检查 GitHub Releases 是否有新版本并在 App 内提醒。默认开启。
    public var autoCheckUpdates: Bool
    /// 显示灵动岛 / 锁屏实时活动（Live Activity）。默认开（仅 iOS 有效，macOS 忽略）。
    /// 关掉后连接期间不再起 Live Activity，已在显示的会立即结束。
    public var showLiveActivity: Bool
    /// 节点故障提醒（健康触发的故障切换，保守 MVP）。**默认关（opt-in）**：开启后才
    /// 请求通知权限，扩展检测到「当前节点疑似故障」时发通知 + 连接页显示红色横幅一键切。
    /// 首版只检测 + 告警，不自动切数据面。受 FeatureFlags.autoFailoverAlert 编译期总开关约束。
    public var autoFailoverAlert: Bool
    /// QUIC（UDP 443 / HTTP/3）阻断策略：**智能三档**，取代 build 10 的 `blockQUIC` 单开关。
    /// - auto（默认）：hysteria2 节点先放行并连接后实测 h3，走不通再挡；其余协议直接挡 QUIC 走 TCP。
    /// - alwaysBlock：所有节点恒挡 UDP 443 → 强制回退 TCP。
    /// - neverBlock：所有节点恒放行 QUIC。
    /// 有效阻断值由 `QUICPolicyResolver.shouldBlock` 按当前节点协议 + 实测坏标记算出，
    /// 再经 providerConfiguration 的 `blockQUIC` bool 传给扩展。见 docs/QUIC.md。
    public var quicPolicy: QUICPolicy
    /// 分流方案开关：「国内直连、其余全走海外出口」。
    ///
    /// 打开后 VPN 不再用「当前节点」当出口，而是走 `splitExitExitNodeID` 那个节点
    /// （通常是静态住宅 SOCKS5），它自己经 `splitExitHopNodeID` 跳板连出去。
    /// 出口是手选的，没有自动择优、没有故障切换、没有 DIRECT 兜底 —— 出口挂了就是
    /// 海外断网。所以打开期间自动择与被禁用（见 AppState）。
    public var splitExitEnabled: Bool
    /// 海外出口节点 id（住宅 SOCKS5）。
    public var splitExitExitNodeID: UUID?
    /// 跳板节点 id（出口自己的流量经它出去）。
    public var splitExitHopNodeID: UUID?
    /// 跟随出口地区：联动 App 界面语言与时间显示时区。
    ///
    /// **只影响本 App**。系统时区/系统语言需要 root，浏览器语言/时区是各自浏览器的设置 ——
    /// 这些在设置页会给出可复制的命令，但不会自动改（改了会影响整台机器）。
    public var followExitRegion: Bool
    /// 经 root 中继出网（断网开关的前提）。只有装在 Tools/qingzhou-guard 之后才有意义。
    ///
    /// 打开后 xray 的所有出站都先连 127.0.0.1 的中继，由 root 完成拨号 ——
    /// 这样 pf 才能「只放行 root」，而普通程序（含 xray 本身）的出站被拒时不会误伤代理。
    /// ⚠️ 只在分流模式下生效；普通模式没有串接，开了也没用（界面会提示）。
    public var guardRelayEnabled: Bool
    /// 分流方案自定义策略组（按数组顺序 first-match 生效；默认空）。
    public var splitExitPolicyGroups: [SplitExitPolicyGroup]
    /// 后台查询新访问域名的真实 A/AAAA 记录以标注「仅 IPv6」站点（会额外触发 DoH 查询，默认关闭）。
    public var probeIPv6OnlyDomains: Bool

    public init(
        proxyMode: ProxyMode = .rule,
        autoSelectTrigger: AutoSelectTrigger = .onAppLaunch,
        autoSelectIntervalSeconds: TimeInterval = 30 * 60,
        autoSelectUsesProxiedLatency: Bool = true,
        proxiedTestTarget: String = "",
        preferLowerRate: Bool = true,
        scoringProfile: ScoringProfile = .balanced,
        autoMeasureIntervalSeconds: TimeInterval = 30 * 60,
        subscriptionRefreshIntervalSeconds: TimeInterval = 3600,
        nodeSortOrder: NodeSortOrder = .latency,
        excludedRegions: Set<String> = [],
        preferredRegion: String? = nil,
        ruleSourceURL: URL? = URL(string: "https://raw.githubusercontent.com/pexcn/daily/gh-pages/shadowrocket/whitelist.conf"),
        launchAtLogin: Bool = false,
        logLevel: String = "INFO",
        theme: AppearanceTheme = .system,
        language: AppLanguage = .zhHans,
        autoConnectOnAppLaunch: Bool = false,
        autoConnectApps: Set<String> = [],
        iCloudSyncEnabled: Bool = true,
        autoStopSeconds: TimeInterval = 0,
        ignoredUpdateVersion: String = "",
        autoCheckUpdates: Bool = true,
        showLiveActivity: Bool = true,
        autoFailoverAlert: Bool = false,
        quicPolicy: QUICPolicy = .auto,
        splitExitEnabled: Bool = false,
        splitExitExitNodeID: UUID? = nil,
        splitExitHopNodeID: UUID? = nil,
        followExitRegion: Bool = false,
        guardRelayEnabled: Bool = false,
        splitExitPolicyGroups: [SplitExitPolicyGroup] = [],
        probeIPv6OnlyDomains: Bool = false
    ) {
        self.proxyMode = proxyMode
        self.autoSelectTrigger = autoSelectTrigger
        self.autoSelectIntervalSeconds = autoSelectIntervalSeconds
        self.autoSelectUsesProxiedLatency = autoSelectUsesProxiedLatency
        self.proxiedTestTarget = proxiedTestTarget
        self.preferLowerRate = preferLowerRate
        self.scoringProfile = scoringProfile
        self.autoMeasureIntervalSeconds = autoMeasureIntervalSeconds
        self.subscriptionRefreshIntervalSeconds = subscriptionRefreshIntervalSeconds
        self.nodeSortOrder = nodeSortOrder
        self.excludedRegions = excludedRegions
        self.preferredRegion = preferredRegion
        self.ruleSourceURL = ruleSourceURL
        self.launchAtLogin = launchAtLogin
        self.logLevel = logLevel
        self.theme = theme
        self.language = language
        self.autoConnectOnAppLaunch = autoConnectOnAppLaunch
        self.autoConnectApps = autoConnectApps
        self.iCloudSyncEnabled = iCloudSyncEnabled
        self.autoStopSeconds = autoStopSeconds
        self.ignoredUpdateVersion = ignoredUpdateVersion
        self.autoCheckUpdates = autoCheckUpdates
        self.showLiveActivity = showLiveActivity
        self.autoFailoverAlert = autoFailoverAlert
        self.quicPolicy = quicPolicy
        self.splitExitEnabled = splitExitEnabled
        self.splitExitExitNodeID = splitExitExitNodeID
        self.splitExitHopNodeID = splitExitHopNodeID
        self.followExitRegion = followExitRegion
        self.guardRelayEnabled = guardRelayEnabled
        self.splitExitPolicyGroups = splitExitPolicyGroups
        self.probeIPv6OnlyDomains = probeIPv6OnlyDomains
    }

    /// 旧版没有这些 interval 字段；解码时给个默认值。
    enum CodingKeys: String, CodingKey {
        case proxyMode, autoSelectTrigger, autoSelectIntervalSeconds
        case autoSelectUsesProxiedLatency
        case proxiedTestTarget
        case preferLowerRate
        case scoringProfile
        case autoMeasureIntervalSeconds
        case subscriptionRefreshIntervalSeconds
        case nodeSortOrder, excludedRegions, preferredRegion
        case ruleSourceURL, launchAtLogin
        case logLevel, theme, language
        case autoConnectOnAppLaunch, autoConnectApps
        case iCloudSyncEnabled
        case autoStopSeconds
        case ignoredUpdateVersion
        case autoCheckUpdates
        case showLiveActivity
        case autoFailoverAlert
        case quicPolicy
        case splitExitEnabled, splitExitExitNodeID, splitExitHopNodeID
        case followExitRegion
        case guardRelayEnabled
        case splitExitPolicyGroups
        case probeIPv6OnlyDomains
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.proxyMode = try c.decodeIfPresent(ProxyMode.self, forKey: .proxyMode) ?? .rule
        self.autoSelectTrigger = try c.decodeIfPresent(AutoSelectTrigger.self, forKey: .autoSelectTrigger) ?? .onAppLaunch
        self.autoSelectIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .autoSelectIntervalSeconds) ?? 30 * 60
        self.autoSelectUsesProxiedLatency = try c.decodeIfPresent(Bool.self, forKey: .autoSelectUsesProxiedLatency) ?? true
        self.proxiedTestTarget = try c.decodeIfPresent(String.self, forKey: .proxiedTestTarget) ?? ""
        self.preferLowerRate = try c.decodeIfPresent(Bool.self, forKey: .preferLowerRate) ?? true
        // 缺失 or 未知档位值（未来新增档 / 手改文件）统一回落 .balanced：
        // c.decode 缺 key 或值无法解码都抛错，try? 一并吞掉。
        self.scoringProfile = (try? c.decode(ScoringProfile.self, forKey: .scoringProfile)) ?? .balanced
        self.autoMeasureIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .autoMeasureIntervalSeconds) ?? 30 * 60
        self.subscriptionRefreshIntervalSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .subscriptionRefreshIntervalSeconds) ?? 3600
        self.nodeSortOrder = try c.decodeIfPresent(NodeSortOrder.self, forKey: .nodeSortOrder) ?? .latency
        self.excludedRegions = try c.decodeIfPresent(Set<String>.self, forKey: .excludedRegions) ?? []
        self.preferredRegion = try c.decodeIfPresent(String.self, forKey: .preferredRegion)
        self.ruleSourceURL = try c.decodeIfPresent(URL.self, forKey: .ruleSourceURL)
            ?? URL(string: "https://raw.githubusercontent.com/pexcn/daily/gh-pages/shadowrocket/whitelist.conf")
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.logLevel = try c.decodeIfPresent(String.self, forKey: .logLevel) ?? "INFO"
        self.theme = try c.decodeIfPresent(AppearanceTheme.self, forKey: .theme) ?? .system
        // 语言选项：zhHans / zhHant / en / ja 均已放出（E.18 补齐繁中 + 日语翻译）。
        // 缺 key（旧持久化数据）或未知值统一回落 zhHans；enum case 全保留，向后兼容。
        self.language = (try? c.decode(AppLanguage.self, forKey: .language)) ?? .zhHans
        self.autoConnectOnAppLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoConnectOnAppLaunch) ?? false
        self.autoConnectApps = try c.decodeIfPresent(Set<String>.self, forKey: .autoConnectApps) ?? []
        self.iCloudSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .iCloudSyncEnabled) ?? true
        self.autoStopSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .autoStopSeconds) ?? 0
        self.ignoredUpdateVersion = try c.decodeIfPresent(String.self, forKey: .ignoredUpdateVersion) ?? ""
        self.autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        self.showLiveActivity = try c.decodeIfPresent(Bool.self, forKey: .showLiveActivity) ?? true
        // 旧持久化数据没有此 key → 默认关（opt-in）
        self.autoFailoverAlert = try c.decodeIfPresent(Bool.self, forKey: .autoFailoverAlert) ?? false
        // 缺 key（旧持久化数据 / build 10 的 blockQUIC bool 字段被忽略）或未知档位值 →
        // 回落 .auto（智能默认：hysteria2 放行实测、其余挡）。try? 一并吞掉缺 key + 解码失败。
        self.quicPolicy = (try? c.decode(QUICPolicy.self, forKey: .quicPolicy)) ?? .auto
        // 旧持久化数据没有分流字段 → 全部回落关闭/空（不影响既有用户行为）
        self.splitExitEnabled = try c.decodeIfPresent(Bool.self, forKey: .splitExitEnabled) ?? false
        self.splitExitExitNodeID = try c.decodeIfPresent(UUID.self, forKey: .splitExitExitNodeID)
        self.splitExitHopNodeID = try c.decodeIfPresent(UUID.self, forKey: .splitExitHopNodeID)
        self.followExitRegion = try c.decodeIfPresent(Bool.self, forKey: .followExitRegion) ?? false
        self.guardRelayEnabled = try c.decodeIfPresent(Bool.self, forKey: .guardRelayEnabled) ?? false
        self.splitExitPolicyGroups = (try? c.decodeIfPresent([SplitExitPolicyGroup].self, forKey: .splitExitPolicyGroups)) ?? []
        self.probeIPv6OnlyDomains = try c.decodeIfPresent(Bool.self, forKey: .probeIPv6OnlyDomains) ?? false
    }

    /// 确定性编码：把 Set 类型字段（`excludedRegions` / `autoConnectApps`）先排序，
    /// 保证同内容的 `Settings` 每次 JSON 编码输出一致（如 iCloud payload 哈希/变更比较）。
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(proxyMode, forKey: .proxyMode)
        try c.encode(autoSelectTrigger, forKey: .autoSelectTrigger)
        try c.encode(autoSelectIntervalSeconds, forKey: .autoSelectIntervalSeconds)
        try c.encode(autoSelectUsesProxiedLatency, forKey: .autoSelectUsesProxiedLatency)
        try c.encode(proxiedTestTarget, forKey: .proxiedTestTarget)
        try c.encode(preferLowerRate, forKey: .preferLowerRate)
        try c.encode(scoringProfile, forKey: .scoringProfile)
        try c.encode(autoMeasureIntervalSeconds, forKey: .autoMeasureIntervalSeconds)
        try c.encode(subscriptionRefreshIntervalSeconds, forKey: .subscriptionRefreshIntervalSeconds)
        try c.encode(nodeSortOrder, forKey: .nodeSortOrder)
        try c.encode(excludedRegions.sorted(), forKey: .excludedRegions)
        try c.encodeIfPresent(preferredRegion, forKey: .preferredRegion)
        try c.encodeIfPresent(ruleSourceURL, forKey: .ruleSourceURL)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(logLevel, forKey: .logLevel)
        try c.encode(theme, forKey: .theme)
        try c.encode(language, forKey: .language)
        try c.encode(autoConnectOnAppLaunch, forKey: .autoConnectOnAppLaunch)
        try c.encode(autoConnectApps.sorted(), forKey: .autoConnectApps)
        try c.encode(iCloudSyncEnabled, forKey: .iCloudSyncEnabled)
        try c.encode(autoStopSeconds, forKey: .autoStopSeconds)
        try c.encode(ignoredUpdateVersion, forKey: .ignoredUpdateVersion)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.encode(showLiveActivity, forKey: .showLiveActivity)
        try c.encode(autoFailoverAlert, forKey: .autoFailoverAlert)
        try c.encode(quicPolicy, forKey: .quicPolicy)
        try c.encode(splitExitEnabled, forKey: .splitExitEnabled)
        try c.encodeIfPresent(splitExitExitNodeID, forKey: .splitExitExitNodeID)
        try c.encodeIfPresent(splitExitHopNodeID, forKey: .splitExitHopNodeID)
        try c.encode(followExitRegion, forKey: .followExitRegion)
        try c.encode(guardRelayEnabled, forKey: .guardRelayEnabled)
        try c.encode(splitExitPolicyGroups, forKey: .splitExitPolicyGroups)
        try c.encode(probeIPv6OnlyDomains, forKey: .probeIPv6OnlyDomains)
    }
}
