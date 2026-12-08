// SplitExitPlan —— 「国内直连、其余全走海外出口、断了也不漏」的完整 xray 配置。
//
// 这个文件实现的是**一个特定分流策略**，不是通用配置器：
//   出口 = 一台静态住宅 SOCKS5；它自己经「跳板」节点连出去（dialerProxy）。
//   海外出口组里只有住宅代理一个成员，没有 DIRECT、没有自动择优、没有故障切换 ——
//   住宅挂了就是海外断网，绝不会偷偷退回直连。
//
// 为什么不用 ProxyMode / 通用 compose：
//   通用 compose 的 rule/global 模式里，兜底是 "proxy"，而 "proxy" 是用户当前手选的
//   普通节点，且 App 层有自动择优与 failover（AppState）会换节点。本需求要的是
//   「手选、挂了就断」。语义不同就得是独立的配置构造路径，不能靠关开关去近似。
//
// 规则顺序（first-match，从上到下即优先级）：
//   1. 用户启用的分流策略组（`policyGroups`，按配置顺序：`.exit` / `.hop` / `.direct` / `.reject`）
//   2. 局域网与保留地址（含 100.64.0.0/10）→ 直连
//   3. GEOSITE geolocation-!cn（海外域名分类）→ 海外出口
//      ⚠️ 必须排在国内名单之前：国内名单里混着 googletagmanager / doubleclick 这类
//      海外公司域名，先被国内名单吃掉就会「用国内 IP 访问海外服务」。
//   4. 国内域名名单 / 国内 IP 名单 → 直连
//   5. 其余全部 → 海外出口（UDP 无出口可用 → 拒绝，不回退直连）
//
// DNS：
//   - 所有查询进代理（fake-ip），不返回 IPv6 地址（queryStrategy UseIPv4 + 只有 IPv4 假 IP 池）
//   - 国内域名、跳板/住宅自己的域名 → 国内 DNS（223.5.5.5 / 119.29.29.29），且这些查询
//     本身走直连（否则「用出口查节点域名」会绕成环）
//   - 其余（海外域名）→ 海外 DoH，查询流量走海外出口；出口挂了海外解析就失败，
//     不会退回国内 DNS 拿到国内 IP
//
// 不做的事（此处刻意留白，避免被误读成已实现）：
//   - 不生成 TUN 路由 / 不开关 TUN（由 PacketTunnelProvider 负责）
//   - 不下载规则名单（由 RuleListFetcher 负责，本文件只接收已解析的名单）
//   - 不做断网开关（pf 侧独立组件）

import Foundation
import QingzhouCore

public struct SplitExitPlan {

    public enum PlanError: Swift.Error, LocalizedError, Equatable {
        case missingExitNode
        case hopEqualsExit
        case hopNotProxy(NodeIdentityErrorReason)

        public enum NodeIdentityErrorReason: String, Sendable {
            case sameHostPort
        }

        public var errorDescription: String? {
            switch self {
            case .missingExitNode:
                return "没有配置海外出口（住宅 SOCKS5）节点"
            case .hopEqualsExit:
                return "跳板和海外出口是同一个节点，会绕成死循环"
            case .hopNotProxy:
                return "跳板节点与海外出口重复"
            }
        }
    }

    /// 外部注入的名单（Loyalsoldier/clash-rules 的 direct.txt / cncidr.txt 解析结果）。
    /// 空数组是合法的：此时只用内置 geosite:cn / geoip:cn，行为仍然正确，只是粒度粗一些。
    public struct Lists: Sendable, Equatable {
        /// 国内域名（DOMAIN-SUFFIX 的值，如 `qq.com`）。空 = 不追加。
        public var cnDomains: [String]
        /// 国内域名关键字（`DOMAIN-KEYWORD,wechat` 这种不含点的条目）。xray 里裸串即子串匹配。
        public var cnDomainKeywords: [String]
        /// 国内 IP 段（如 `1.0.1.0/24`）。
        public var cnCIDRs: [String]

        public init(cnDomains: [String] = [], cnDomainKeywords: [String] = [], cnCIDRs: [String] = []) {
            self.cnDomains = cnDomains
            self.cnDomainKeywords = cnDomainKeywords
            self.cnCIDRs = cnCIDRs
        }

        public var isEmpty: Bool { cnDomains.isEmpty && cnDomainKeywords.isEmpty && cnCIDRs.isEmpty }
    }

    /// 断网开关的 root 中继（`Tools/qingzhou-guard`）。
    ///
    /// 为什么代理要经它出网：轻舟的 xray 以 uid 501 运行，pf 只能按 uid 匹配 ——
    /// 「拦掉除 root 外的一切」如果不给代理留一条 root 的出网路径，就会连代理一起拦死。
    /// 串上中继之后，uid 501 的出站只到 127.0.0.1，真正拨号由 root 中继完成。
    public struct RelayEndpoint: Sendable, Equatable {
        public var host: String
        public var port: UInt16
        public var username: String
        public var password: String

        public init(host: String = "127.0.0.1", port: UInt16 = 10808,
                    username: String, password: String) {
            self.host = host
            self.port = port
            self.username = username
            self.password = password
        }
    }

    /// outbound tag。固定字符串，日志与验收脚本按这些 tag 归因，改名会破坏验收。
    public enum Tag {
        public static let exit   = "exit"
        public static let hop    = "hop"
        public static let relay  = "relay"
        public static let direct = "direct"
        public static let reject = "reject"
        public static let dnsOut = "dns-out"
    }

    public var exitNode: Node
    public var hopNode: Node
    public var lists: Lists
    /// 关掉 QUIC（UDP 443）强制浏览器回退 TCP —— 经 SOCKS5 出口的 QUIC 基本不通。
    public var blockQUIC: Bool
    /// 指向海外出口的 UDP 一律拒绝，而不是回退直连。
    public var rejectOverseasUDP: Bool
    /// 断网开关的 root 中继。nil = 代理直接出网（没有断网开关时的行为）。
    public var relay: RelayEndpoint?
    /// 用户自定义分流策略组（按配置顺序 first-match，优先于保留网段、geolocation-!cn 与国内名单）。
    public var policyGroups: [SplitExitPolicyGroup]
    /// 海外 DoH 解析器。必须能通过 TCP 443 走到（出口不支持 UDP）。
    public var overseasResolvers: [String]
    /// 国内解析器（明文 UDP，走直连）。
    public var domesticResolvers: [String]
    /// 允许 Tailscale 控制面（tailscale.com / tailscale.io）直连逃生（仅当 relay == nil 时生效）。
    public var bypassTailscaleControl: Bool

    private var effectiveBypassTailscaleControl: Bool {
        bypassTailscaleControl && relay == nil
    }

    public init(
        exitNode: Node,
        hopNode: Node,
        lists: Lists = Lists(),
        blockQUIC: Bool = true,
        rejectOverseasUDP: Bool = true,
        relay: RelayEndpoint? = nil,
        policyGroups: [SplitExitPolicyGroup] = [],
        overseasResolvers: [String] = ["https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"],
        domesticResolvers: [String] = ["223.5.5.5", "119.29.29.29"],
        bypassTailscaleControl: Bool = false
    ) {
        self.exitNode = exitNode
        self.hopNode = hopNode
        self.lists = lists
        self.blockQUIC = blockQUIC
        self.rejectOverseasUDP = rejectOverseasUDP
        self.relay = relay
        self.policyGroups = policyGroups
        self.overseasResolvers = overseasResolvers
        self.domesticResolvers = domesticResolvers
        self.bypassTailscaleControl = bypassTailscaleControl
    }

    /// 局域网 / 保留地址。100.64.0.0/10 是运营商级 NAT 段（Tailscale 等也用它），
    /// fd7a:115c:a1e0::/48 是 Tailscale IPv6 ULA；geoip:private 不一定覆盖它们，所以显式写死。
    static let reservedCIDRs: [String] = [
        "127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
        "169.254.0.0/16", "100.64.0.0/10",
        "::1/128", "fc00::/7", "fe80::/10", "fd7a:115c:a1e0::/48"
    ]

    /// 校验、归一并按稳定顺序去重策略组条目，避免非法域名/CIDR/未知 geosite 导致 xray 启动失败。
    static func resolvedEntries(for group: SplitExitPolicyGroup) -> (domains: [String], cidrs: [String]) {
        guard group.isEnabled else { return ([], []) }

        var domains: [String] = []
        var seenDomains = Set<String>()
        func appendDomain(_ entry: String) {
            if seenDomains.insert(entry).inserted {
                domains.append(entry)
            }
        }

        func sanitizedToken(_ raw: String, stripWildcardPrefix: Bool) -> String? {
            var v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if stripWildcardPrefix {
                if v.hasPrefix("+.") || v.hasPrefix("*.") {
                    v.removeFirst(2)
                }
            }
            while v.hasSuffix(".") {
                v.removeLast()
            }
            guard !v.isEmpty else { return nil }
            let forbidden = CharacterSet(charactersIn: " ,/\\:@\"'*").union(.whitespacesAndNewlines)
            guard v.rangeOfCharacter(from: forbidden) == nil else { return nil }
            let labels = v.split(separator: ".", omittingEmptySubsequences: false)
            guard !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty }) else { return nil }
            return v
        }

        for raw in group.fullDomains {
            if let v = sanitizedToken(raw, stripWildcardPrefix: false) {
                appendDomain("full:\(v)")
            }
        }
        for raw in group.domains {
            if let v = sanitizedToken(raw, stripWildcardPrefix: true) {
                appendDomain("domain:\(v)")
            }
        }
        for raw in group.keywords {
            if let v = sanitizedToken(raw, stripWildcardPrefix: false), !v.contains(".") {
                appendDomain(v)
            }
        }
        for raw in group.geoSites {
            var v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if v.hasPrefix("geosite:") {
                v = String(v.dropFirst("geosite:".count))
            }
            guard !v.isEmpty, GeoDataBundle.supportsGeoSite(v) else { continue }
            appendDomain("geosite:\(v)")
        }

        var cidrs: [String] = []
        var seenCIDRs = Set<String>()
        for raw in group.cidrs {
            if let c = SplitExitListParser.normalizeCIDR(raw), seenCIDRs.insert(c).inserted {
                cidrs.append(c)
            }
        }

        return (domains, cidrs)
    }

    // MARK: - Outbounds

    /// 出口组只有住宅代理一个成员；内置规则里 `hop` 只作为 dialerProxy 的跳板存在，
    /// 不作为内置路由规则的 outboundTag（仅当用户显式启用 `.hop` 策略组时才直接命中 `hop`）
    /// —— 所以「海外出口里没有 DIRECT」是结构性的，不依赖某条规则写对。
    ///
    /// 带 root 中继时链路是：
    ///   exit(住宅 SOCKS5) ──dialerProxy──▶ hop(跳板) ──dialerProxy──▶ relay(root) ──▶ 外网
    ///   direct(freedom)    ──────────────dialerProxy──────────────▶ relay(root) ──▶ 外网
    /// 也就是 uid 501 的出站只到 127.0.0.1，真正拨号全在 root 进程里完成。
    public func outbounds() throws -> [[String: Any]] {
        var exit = try NodeConverter.toOutboundDict(exitNode)
        exit["tag"] = Tag.exit
        // 住宅代理的连接本身经跳板出去。写在 streamSettings.sockopt.dialerProxy：
        // xray 会用指定 tag 的出站去拨号，而不是从本机直接连住宅 IP（国内连不上，
        // 而且直连会把真实 IP 暴露给住宅服务商）。
        exit = Self.attachDialerProxy(Tag.hop, to: exit)
        exit = XrayLongConnectionOptions.attachTCPKeepalive(to: exit)

        var hop = try NodeConverter.toOutboundDict(hopNode)
        hop["tag"] = Tag.hop
        if relay != nil {
            hop = Self.attachDialerProxy(Tag.relay, to: hop)
            hop = Self.stripUDPHop(from: hop)
        }
        hop = XrayLongConnectionOptions.attachTCPKeepalive(to: hop)

        var outbounds: [[String: Any]] = [exit, hop]

        // 中继放在 hop 之后：hop 的拨号也要走它，否则 uid 501 的出站仍会直连外网，
        // 断网开关一旦启用就会把这条链路拦掉。
        if let relay {
            outbounds.append(Self.relayOutbound(for: relay))
        }

        // 国内直连也是「从本机发出去的包」。不串中继的话，断网开关会把国内直连一起拦掉。
        //
        // ⚠️ 经中继时**必须去掉 ForceIP**：ForceIP 让 xray 在拨号前把域名解析成 IP，
        // 而解析走我们自己的 DNS（fakedns）→ 返回的是假 IP → SOCKS5 CONNECT 带着
        // 假 IP 交给 relay → root 从物理网卡拨一个只存在于 TUN 里的假 IP → 包绕回
        // TUN 再进 xray → 死循环（线上实测：30 个 CONNECT 全部挂起，整机断网）。
        // 不解析、把域名原样交给 relay，由 root 用系统 DNS 解析 —— 国内域名这正是对的。
        var directSockopt: [String: Any] = [:]
        if relay != nil {
            directSockopt["dialerProxy"] = Tag.relay
        } else {
            directSockopt["domainStrategy"] = "ForceIP"
            directSockopt["happyEyeballs"] = ["prioritizeIPv6": true, "tryDelayMs": 250,
                                              "interleave": 1, "maxConcurrentTry": 4]
        }
        let direct = XrayLongConnectionOptions.attachTCPKeepalive(to: [
            "tag": Tag.direct,
            "protocol": "freedom",
            "settings": ["domainStrategy": "AsIs"] as [String: Any],
            "streamSettings": ["sockopt": directSockopt] as [String: Any]
        ])
        outbounds.append(direct)

        outbounds.append(["tag": Tag.reject, "protocol": "blackhole", "settings": [:] as [String: Any]])
        outbounds.append(["tag": Tag.dnsOut, "protocol": "dns"])
        return outbounds
    }

    static func relayOutbound(for relay: RelayEndpoint) -> [String: Any] {
        XrayLongConnectionOptions.attachTCPKeepalive(to: [
            "tag": Tag.relay,
            "protocol": "socks",
            "settings": ["servers": [[
                "address": relay.host,
                "port": Int(relay.port),
                "users": [["user": relay.username, "pass": relay.password]]
            ] as [String: Any]]] as [String: Any]
        ])
    }

    /// 把 `dialerProxy` 合并进 streamSettings.sockopt，保留节点原有的 sockopt 字段。
    static func attachDialerProxy(_ tag: String, to outbound: [String: Any]) -> [String: Any] {
        var out = outbound
        var stream = (out["streamSettings"] as? [String: Any]) ?? [:]
        var sockopt = (stream["sockopt"] as? [String: Any]) ?? [:]
        sockopt["dialerProxy"] = tag
        stream["sockopt"] = sockopt
        out["streamSettings"] = stream
        return out
    }

    /// 经由 SOCKS5 中继拨号（`dialerProxy == "relay"`）时移除 `finalmask.quicParams.udpHop`：
    /// xray-core 的 `socks` UDP `PacketConnWrapper.RemoteAddr()` 返回 `0.0.0.0`，会导致
    /// `udphop.hopLoop` 在首次跳端口后向 `0.0.0.0:<port>` 拨号并彻底中断 Hysteria2 隧道。
    /// 移除后仍保留 `settings.port` 主端口稳定转发，并保留 `brutalUp`/`brutalDown`/`salamander` 等其余字段。
    static func stripUDPHop(from outbound: [String: Any]) -> [String: Any] {
        guard var stream = outbound["streamSettings"] as? [String: Any],
              var finalmask = stream["finalmask"] as? [String: Any],
              var quicParams = finalmask["quicParams"] as? [String: Any],
              quicParams.removeValue(forKey: "udpHop") != nil else {
            return outbound
        }
        if quicParams.isEmpty {
            finalmask.removeValue(forKey: "quicParams")
        } else {
            finalmask["quicParams"] = quicParams
        }
        if finalmask.isEmpty {
            stream.removeValue(forKey: "finalmask")
        } else {
            stream["finalmask"] = finalmask
        }
        var out = outbound
        out["streamSettings"] = stream
        return out
    }

    // MARK: - Routing

    public func routing() -> [String: Any] {
        var rules: [[String: Any]] = []

        // 0) DNS 模块自己发出的上游查询。
        //    国内解析器必须直连（走出口查国内 DNS 会拿到境外边缘 IP，也要绕一圈）；
        //    其余（海外 DoH）走海外出口 —— 这就是「海外域名由海外 DNS 经海外出口解析」。
        //    必须排在最前：这些查询本身也是 udp/tcp 53，抢在 `port:53 → dns-out` 之前
        //    拦下，否则会重入 dns 模块形成环。
        let domesticIPs = domesticResolvers.compactMap { Self.ipLiteral(from: $0) }
        if !domesticIPs.isEmpty {
            rules.append(["type": "field", "inboundTag": ["dns-module"],
                          "ip": domesticIPs, "outboundTag": Tag.direct])
        }
        rules.append(["type": "field", "inboundTag": ["dns-module"], "outboundTag": Tag.exit])

        // 1) App 发来的 DNS 查询 → dns-out（fake-ip 在这里分配假地址）
        rules.append(["type": "field", "inboundTag": ["tun-in"], "port": 53,
                      "network": "tcp,udp", "outboundTag": Tag.dnsOut])

        // 2) QUIC：经 SOCKS5 出口基本不通，先拒掉让浏览器回退 TCP
        if blockQUIC {
            rules.append(["type": "field", "network": "udp", "port": 443, "outboundTag": Tag.reject])
        }

        // 3) 用户自定义分流策略组（按配置顺序 first-match，优先于保留网段、geolocation-!cn 与国内名单）
        for group in policyGroups where group.isEnabled {
            let resolved = Self.resolvedEntries(for: group)
            switch group.target {
            case .exit:
                if !resolved.domains.isEmpty {
                    if rejectOverseasUDP {
                        rules.append(["type": "field", "domain": resolved.domains,
                                      "network": "tcp", "outboundTag": Tag.exit])
                        rules.append(["type": "field", "domain": resolved.domains,
                                      "network": "udp", "outboundTag": Tag.reject])
                    } else {
                        rules.append(["type": "field", "domain": resolved.domains, "outboundTag": Tag.exit])
                    }
                }
                if !resolved.cidrs.isEmpty {
                    if rejectOverseasUDP {
                        rules.append(["type": "field", "ip": resolved.cidrs,
                                      "network": "tcp", "outboundTag": Tag.exit])
                        rules.append(["type": "field", "ip": resolved.cidrs,
                                      "network": "udp", "outboundTag": Tag.reject])
                    } else {
                        rules.append(["type": "field", "ip": resolved.cidrs, "outboundTag": Tag.exit])
                    }
                }
            case .hop:
                if !resolved.domains.isEmpty {
                    rules.append(["type": "field", "domain": resolved.domains, "outboundTag": Tag.hop])
                }
                if !resolved.cidrs.isEmpty {
                    rules.append(["type": "field", "ip": resolved.cidrs, "outboundTag": Tag.hop])
                }
            case .direct:
                if !resolved.domains.isEmpty {
                    rules.append(["type": "field", "domain": resolved.domains, "outboundTag": Tag.direct])
                }
                if !resolved.cidrs.isEmpty {
                    rules.append(["type": "field", "ip": resolved.cidrs, "outboundTag": Tag.direct])
                }
            case .reject:
                if !resolved.domains.isEmpty {
                    rules.append(["type": "field", "domain": resolved.domains, "outboundTag": Tag.reject])
                }
                if !resolved.cidrs.isEmpty {
                    rules.append(["type": "field", "ip": resolved.cidrs, "outboundTag": Tag.reject])
                }
            }
        }

        // 4) 局域网 / 保留地址直连（含 100.64.0.0/10 与 fd7a:115c:a1e0::/48）
        rules.append(["type": "field", "ip": Self.reservedCIDRs, "outboundTag": Tag.direct])

        if effectiveBypassTailscaleControl {
            // Tailscale 控制面直连逃生（仅当 relay == nil 时生效）：必须严格排在 geolocation-!cn 之前。
            rules.append(["type": "field", "domain": XrayConfigComposer.tailscaleControlDomains,
                          "outboundTag": Tag.direct])
        }

        // 5) 海外域名分类 → 海外出口。必须在国内名单之前。
        //    UDP 单独拒：出口没有可用 UDP，明确拒绝而不是让它漏到直连；关闭拒绝时 TCP+UDP 均走出口。
        if rejectOverseasUDP {
            rules.append(["type": "field", "domain": ["geosite:geolocation-!cn"],
                          "network": "tcp", "outboundTag": Tag.exit])
            rules.append(["type": "field", "domain": ["geosite:geolocation-!cn"],
                          "network": "udp", "outboundTag": Tag.reject])
        } else {
            rules.append(["type": "field", "domain": ["geosite:geolocation-!cn"],
                          "network": "tcp,udp", "outboundTag": Tag.exit])
        }

        // 7) 国内域名 / 国内 IP → 直连。
        //    domainStrategy = AsIs：IP 规则只匹配字面 IP，**不会**为了匹配去做本地 DNS 解析
        //    （需求：IP 类规则不要为了匹配去本地解析域名）。
        var cnDomainEntries = ["geosite:cn"]
        cnDomainEntries += lists.cnDomains.map { "domain:\($0)" }
        // 关键字条目原样放进 domain 数组：xray 对不带前缀的串做子串匹配。
        cnDomainEntries += lists.cnDomainKeywords
        rules.append(["type": "field", "domain": cnDomainEntries, "outboundTag": Tag.direct])

        var cnIPEntries = ["geoip:cn"]
        cnIPEntries += lists.cnCIDRs
        rules.append(["type": "field", "ip": cnIPEntries, "outboundTag": Tag.direct])

        // 8) 兜底：TCP → 海外出口；UDP → 拒绝（出口关掉了 UDP，不回退直连）
        rules.append(["type": "field", "network": "tcp", "outboundTag": Tag.exit])
        rules.append(["type": "field", "network": "udp",
                      "outboundTag": rejectOverseasUDP ? Tag.reject : Tag.exit])

        return ["domainStrategy": "AsIs", "rules": rules]
    }

    // MARK: - DNS

    public func dns() -> [String: Any] {
        // 节点自己的域名（跳板 / 住宅的 host 若是域名）必须用国内 DNS 解析：
        // 用出口去解析「出口自己的地址」是自指的死循环。
        var nodeHosts: [String] = []
        for host in [exitNode.host, hopNode.host] where !Self.isIPLiteral(host) {
            nodeHosts.append("full:\(host.lowercased())")
        }
        // 国内域名与直连策略组域名走国内 DNS，拿国内边缘 IP（保持声明顺序并去重）。
        var rawDomesticMatch = ["geosite:cn"] + nodeHosts
        rawDomesticMatch += lists.cnDomains.map { "domain:\($0)" }
        rawDomesticMatch += lists.cnDomainKeywords
        for group in policyGroups where group.isEnabled && group.target == .direct {
            rawDomesticMatch += Self.resolvedEntries(for: group).domains
        }
        if effectiveBypassTailscaleControl {
            rawDomesticMatch += XrayConfigComposer.tailscaleControlDomains
        }
        var seenDomestic = Set<String>()
        let domesticMatch = rawDomesticMatch.filter { seenDomestic.insert($0).inserted }

        var servers: [Any] = ["fakedns"]
        for resolver in domesticResolvers {
            guard let ip = Self.ipLiteral(from: resolver) else { continue }
            // 带 root 中继时必须用 TCP 查：中继只做 SOCKS5 CONNECT（TCP），UDP 过不去。
            // xray 的 DNS 上游写法 `tcp://` 正好是"用 TCP 查这个地址"。
            let address = relay != nil ? "tcp://\(ip)" : ip
            servers.append([
                "address": address,
                "port": 53,
                "domains": domesticMatch
            ] as [String: Any])
        }
        servers.append(contentsOf: overseasResolvers as [Any])

        return [
            // dns 模块发出的上游查询打标，routing 首两条按 inboundTag 分流
            "tag": "dns-module",
            "servers": servers,
            // 刻意保持 UseIPv4 + 单一 IPv4 FakeDNS 池（与普通模式 XrayConfigComposer 的 UseIP 双栈不同）：
            // 1. 启用 root 中继（relay != nil）时，direct 出站去掉 ForceIP/happyEyeballs，把原始域名交给
            //    127.0.0.1:10808 的 qingzhou-relay，其 RelayDNS 只解析 IPv4 A 记录；
            // 2. 静态住宅 SOCKS5 出口普遍无 IPv6 且拒绝 UDP（rejectOverseasUDP = true），若用 UseIP 返回
            //    AAAA 记录会在无 happyEyeballs 回退的 SOCKS5/中继链路上导致连接卡死。
            // 详见 docs/IPV6.md 与 docs/DNS.md。
            "queryStrategy": "UseIPv4"
        ]
    }

    /// 只有 IPv4 假 IP 池（`198.18.0.0/15`）—— 与上方 `queryStrategy: "UseIPv4"` 配套，
    /// 不分配 `fc00::/18` 假 IPv6 地址（与 `XrayConfigComposer` 双栈模式的刻意差异）。
    public func fakeDNS() -> [[String: Any]] {
        [["ipPool": "198.18.0.0/15", "poolSize": 65535] as [String: Any]]
    }

    // MARK: - Compose

    /// 拼出可直接喂给 XrayCore.run 的完整配置。TUN inbound 与通用 compose 保持一致：
    /// MTU 1500、开 sniffing（fake-ip 反查域名靠它）。
    public func compose(
        accessLogPath: String? = nil,
        tunInterfaceName: String = "utun",
        metricsPort: Int? = nil,
        publicIPPort: Int? = nil
    ) throws -> [String: Any] {
        guard !exitNode.host.isEmpty else { throw PlanError.missingExitNode }
        if exitNode.host.lowercased() == hopNode.host.lowercased(),
           exitNode.port == hopNode.port,
           exitNode.protocolType == hopNode.protocolType {
            throw PlanError.hopEqualsExit
        }

        var routing = routing()
        var inbounds: [[String: Any]] = [[
            "tag": "tun-in",
            "protocol": "tun",
            "settings": ["name": tunInterfaceName, "mtu": 1500] as [String: Any],
            "sniffing": [
                "enabled": true,
                "destOverride": ["fakedns", "http", "tls", "quic"],
                "routeOnly": false
            ] as [String: Any]
        ]]

        if let metricsPort {
            inbounds.append([
                "tag": "metrics-in", "protocol": "dokodemo-door",
                "listen": "127.0.0.1", "port": metricsPort,
                "settings": ["address": "127.0.0.1"] as [String: Any]
            ])
            var rules = (routing["rules"] as? [[String: Any]]) ?? []
            rules.insert(["type": "field", "inboundTag": ["metrics-in"], "outboundTag": "metrics"], at: 0)
            routing["rules"] = rules
        }

        // 固定目标的「出口 IP」探针入口：只能连 PublicIPProbe.host，不能当通用代理用。
        // 必须排在所有路由规则之前 —— 验收要看的是「出口是谁」，不能被分流规则改道。
        if let publicIPPort, (1...65535).contains(publicIPPort) {
            inbounds.append([
                "tag": "public-ip-in", "protocol": "dokodemo-door",
                "listen": "127.0.0.1", "port": publicIPPort,
                "settings": ["address": PublicIPProbe.host, "port": 443, "network": "tcp"] as [String: Any]
            ])
            var rules = (routing["rules"] as? [[String: Any]]) ?? []
            rules.insert(["type": "field", "inboundTag": ["public-ip-in"], "outboundTag": Tag.exit], at: 0)
            routing["rules"] = rules
        }

        var logSection: [String: Any] = ["loglevel": "warning"]
        if let accessLogPath, !accessLogPath.isEmpty { logSection["access"] = accessLogPath }

        var config: [String: Any] = [
            "log": logSection,
            "inbounds": inbounds,
            "outbounds": try outbounds(),
            "routing": routing,
            "dns": dns(),
            "fakedns": fakeDNS(),
            "policy": XrayLongConnectionOptions.policy(includeSystemStats: metricsPort != nil)
        ]

        if metricsPort != nil {
            config["stats"] = [:] as [String: Any]
            config["metrics"] = ["tag": "metrics"]
        }
        return config
    }

    public func composeJSON(accessLogPath: String? = nil,
                            tunInterfaceName: String = "utun",
                            metricsPort: Int? = nil,
                            publicIPPort: Int? = nil) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: try compose(accessLogPath: accessLogPath,
                                        tunInterfaceName: tunInterfaceName,
                                        metricsPort: metricsPort,
                                        publicIPPort: publicIPPort),
            options: [.sortedKeys]
        )
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// 从主 App 控制消息 / `providerConfiguration` 负载解码并构造分流方案（供配置预检复用）。
    public static func fromPayload(
        exitNodeJSON: String,
        hopNodeJSON: String,
        guardRelayJSON: String = "",
        policyGroupsJSON: String = "",
        lists: Lists = Lists(),
        blockQUIC: Bool = true,
        bypassTailscaleControl: Bool = false
    ) throws -> SplitExitPlan {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        func decodeNode(_ raw: String, key: String) throws -> Node {
            guard !raw.isEmpty, let data = raw.data(using: .utf8) else {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1010,
                              userInfo: [NSLocalizedDescriptionKey: "分流方案缺少 \(key)"])
            }
            do {
                return try decoder.decode(Node.self, from: data)
            } catch {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1011,
                              userInfo: [NSLocalizedDescriptionKey: "分流方案的 \(key) 无法解析：\(error.localizedDescription)"])
            }
        }

        let exit = try decodeNode(exitNodeJSON, key: "exitNodeJSON")
        let hop = try decodeNode(hopNodeJSON, key: "hopNodeJSON")

        let relay: RelayEndpoint?
        if guardRelayJSON.isEmpty {
            relay = nil
        } else {
            guard let creds = GuardRelayCredentials.decode(guardRelayJSON) else {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1016,
                              userInfo: [NSLocalizedDescriptionKey: "中继凭据无效"])
            }
            relay = RelayEndpoint(host: creds.host, port: creds.port,
                                  username: creds.username, password: creds.password)
        }

        let policyGroups: [SplitExitPolicyGroup]
        if policyGroupsJSON.isEmpty {
            policyGroups = []
        } else {
            guard let data = policyGroupsJSON.data(using: .utf8) else {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1015,
                              userInfo: [NSLocalizedDescriptionKey: "分流策略组配置编码无效"])
            }
            do {
                policyGroups = try JSONDecoder().decode([SplitExitPolicyGroup].self, from: data)
            } catch {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1015,
                              userInfo: [NSLocalizedDescriptionKey: "分流策略组无法解析：\(error.localizedDescription)"])
            }
        }

        return SplitExitPlan(
            exitNode: exit,
            hopNode: hop,
            lists: lists,
            blockQUIC: blockQUIC,
            relay: relay,
            policyGroups: policyGroups,
            bypassTailscaleControl: bypassTailscaleControl
        )
    }

    // MARK: - 小工具

    /// 是否是字面 IP（不需要走 DNS 解析）。
    static func isIPLiteral(_ s: String) -> Bool {
        ipLiteral(from: s) != nil
    }

    /// 从 `8.8.8.8` / `tcp://8.8.8.8` / `https://...` 里取出字面 IP；不是 IP 返回 nil。
    static func ipLiteral(from s: String) -> String? {
        var v = s
        if let range = v.range(of: "://") { v = String(v[range.upperBound...]) }
        // 去掉可能的路径（DoH 地址形如 1.1.1.1/dns-query）
        if let slash = v.firstIndex(of: "/") { v = String(v[..<slash]) }
        if let colon = v.firstIndex(of: ":"), v.contains("]") == false, !v.contains("::") {
            // host:port 形式（IPv4 才会走到这里）
            v = String(v[..<colon])
        }
        var v4 = in_addr()
        if inet_pton(AF_INET, v, &v4) == 1 { return v }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, v, &v6) == 1 { return v }
        return nil
    }
}
