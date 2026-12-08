// XrayConfigComposer
//
// libXray.ConvertShareLinksToXrayJson 只产出 `outbounds` 段 —— 直接喂给
// xray-core 启动后什么都不做，因为没有 inbound 来源、没有 routing 决策。
//
// 这个 composer 把那段 outbound 包装成完整的 xray 配置：
//   - `tun` inbound：xray-core 通过 platform.TunFdKey 环境变量拿到 NEPacketTunnel
//     传来的文件描述符 (proxy/tun/tun_darwin.go 的 NewTun)，从 TUN 接管 IP 层流量
//   - `outbounds`：上游的 proxy + freedom (direct) + blackhole (reject)
//   - `routing`：按 ProxyMode 走全局 / 规则 / 直连
//   - `dns`：UseIP 策略避免 DNS 污染；规则模式下中国域名走阿里 DNS
//
// 这就是 S2 之前 ConfigurationError 报错 + 流量空跑 的真正原因 —— 谢谢用户跑通真机
// 发现这个坑。

import Foundation
import QingzhouCore

public enum XrayConfigComposer {

    public static let tailscalePrivateCIDRs = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"]
    public static let tailscaleControlDomains = ["domain:tailscale.com", "domain:tailscale.io"]
    public static let tailscaleControlDNSIPs = ["223.5.5.5", "119.29.29.29"]

    public enum Error: Swift.Error, LocalizedError {
        case invalidOutboundJSON
        case noProxyOutbound

        public var errorDescription: String? {
            switch self {
            case .invalidOutboundJSON:
                return "libXray 返回的不是合法 JSON"
            case .noProxyOutbound:
                return "libXray 输出的 outbounds 为空 —— 节点链接可能解析失败"
            }
        }
    }

    /// 拼装完整 xray 配置。整机流量走 TUN，不开放通用 HTTP/SOCKS 代理。
    /// 可选 loopback 入口仅用于内部统计和固定目标公网 IP 检测。
    /// - Parameters:
    ///   - outboundsJSON: libXray.convertShareLinks 的返回（顶层是 {"outbounds":[...]}）
    ///   - mode: 用户选的代理模式（global / rule / direct）
    ///   - userRules: 用户规则（自定义 + 远程，**自定义在前**）。只在 rule 模式生效，
    ///     插在内置 geosite/geoip 规则之前（xray 按序 first-match → 用户规则优先）。
    ///     global / direct 模式忽略 —— 全局/直连的语义就是不吃分流规则。
    ///   - hasFullGeoIP: 完整版 geoip.dat 是否就位（扩展检查 App Group 后传入）。
    ///     true 时外国 GEOIP 码的用户规则不再跳过（见 RoutingRuleConverter）。
    ///   - metricsPort: 非 nil 时开启 xray 内置流量统计（stats + policy + metrics），
    ///     在 127.0.0.1:metricsPort 起 expvar 服务（/debug/vars），扩展进程内自查
    ///     per-outbound 流量拆分（proxy / direct / reject）。只监听 loopback。
    ///     端口由扩展启动时向内核要（XrayCore.getFreePorts），避免写死端口被占用
    ///     导致 xray 起不来。nil = 不开（默认，配置与旧版完全一致）。
    /// - Returns: 可以直接喂给 `XrayCore.run(configJSON:)` 的完整 xray JSON
    /// - tunInterfaceName: TUN inbound 的接口名。真实连接用 `"utun"`——xray 靠 fd（env
    ///   TunFdKey）拿接口、忽略这个名字，能跑。但**配置预检（TestXray）没有 fd，会严格
    ///   校验名字**，xray 要求 `utunN`（带数字），`"utun"` 会报「interface name must be
    ///   utunN」→ 预检误判配置无效、中止热切换（真机踩过）。所以预检路径传合法的 `"utun9"`。
    public static func compose(
        outboundsJSON: String,
        mode: ProxyMode,
        accessLogPath: String? = nil,
        userRules: [Rule] = [],
        hasFullGeoIP: Bool = false,
        metricsPort: Int? = nil,
        publicIPPort: Int? = nil,
        tunInterfaceName: String = "utun",
        blockQUIC: Bool = true,
        bypassTailscaleControl: Bool = false
    ) throws -> String {
        // Direct tunnels have no upstream node, even when an old selected node is invalid.
        var outbounds: [[String: Any]] = []
        if mode != .direct {
            outbounds = try Self.parseOutboundsArray(from: outboundsJSON)
        }

        // libXray 把 share link 的 fragment（节点显示名）误填进 sendThrough，
        // 而 sendThrough 本意是本地绑定 IP，xray-core 当 net.IP 解析必失败 →
        // "unable to send through: <node 名>"。这里主动剔除，让 xray 用默认。
        // 顺手把 `streamSettings.sockopt.bindToDevice` 之类的也别让 libXray 乱写。
        //
        // 另外：libXray.convertShareLinks 这条 fallback 路径（hysteria2 等 NodeConverter
        // 还没覆盖的协议会走它）仍会从 `...insecure=1` 链接里产出 streamSettings 里的
        // `allowInsecure`。但我们打包的这版 xray-core 已经**硬移除**了该字段
        //（"The feature allowInsecure has been removed and migrated to pinnedPeerCertSha256"），
        // 带着它整个 outbound TLS 解析失败、xray 起不来。NodeConverter 那条路（path A）
        // 已经不再产出它，这里再递归兜底一次，把两条路径都覆盖住。
        for i in 0..<outbounds.count {
            outbounds[i] = Self.sanitizeOutbound(outbounds[i])
        }

        // libXray 给的第一个 outbound 就是用户那条链接对应的协议。打 "proxy" tag，并附带长连接 TCP keepalive。
        if !outbounds.isEmpty {
            outbounds[0] = Self.preparePrimaryProxyOutbound(outbounds[0])
        }
        // 之后所有规则 / 全局走 "proxy"，直连走 "direct"，拒绝走 "reject"。
        // Resolve real A + AAAA at the socket dialer, independently of the FakeDNS address.
        // Resolving in freedom.settings first would collapse the list to one IP and disable
        // Happy Eyeballs. Prefer IPv6, then race IPv4 after 250 ms; IPv4-only still works.
        outbounds.append(XrayLongConnectionOptions.attachTCPKeepalive(to: [
            "tag": "direct",
            "protocol": "freedom",
            "settings": ["domainStrategy": "AsIs"] as [String: Any],
            "streamSettings": ["sockopt": [
                "domainStrategy": "ForceIP",
                "happyEyeballs": ["prioritizeIPv6": true, "tryDelayMs": 250,
                                   "interleave": 1, "maxConcurrentTry": 4]
            ]] as [String: Any]
        ]))
        outbounds.append(["tag": "reject", "protocol": "blackhole", "settings": [:] as [String: Any]])
        // dns outbound：DNS 查询被路由到这里，交给 xray 的 dns 段（含 fakedns）处理，
        // 而不是当普通流量转发到真实 DNS。**没有它 fakedns 永远不会触发**。
        outbounds.append(["tag": "dns-out", "protocol": "dns"])

        // tun inbound：MTU 跟 PacketTunnelProvider 里 setTunnelNetworkSettings 保持一致。
        // sniffing 开启：让 xray 从 TLS SNI / HTTP Host 提取真实域名，便于按域名路由。
        var inbounds: [[String: Any]] = [[
            "tag": "tun-in",
            "protocol": "tun",
            "settings": [
                "name": tunInterfaceName,
                // v26.6.27 的 json tag 是小写 mtu（Go 解码大小写不敏感，改小写只为对齐 schema）
                "mtu": 1500
            ],
            "sniffing": [
                "enabled": true,
                "destOverride": ["fakedns", "http", "tls", "quic"],
                "routeOnly": false
            ]
        ]]

        var routing = buildRouting(
            mode: mode,
            userRules: userRules,
            hasFullGeoIP: hasFullGeoIP,
            blockQUIC: blockQUIC,
            bypassTailscaleControl: bypassTailscaleControl
        )

        // xray 内置流量统计：metrics 的 expvar 服务经典接法（xray 文档同款）——
        // 一个 loopback 上的 dokodemo-door inbound + 一条 inboundTag→"metrics" 的路由规则
        //（metrics 段会注册一个同名 tag 的特殊 outbound handler）。规则插在最前：
        // 它按 inboundTag 精确匹配不会误吞别的流量，但绝不能排在 catch-all 之后。
        if let metricsPort {
            inbounds.append([
                "tag": "metrics-in",
                "protocol": "dokodemo-door",
                "listen": "127.0.0.1",
                "port": metricsPort,
                "settings": ["address": "127.0.0.1"] as [String: Any]
            ])
            var rules = (routing["rules"] as? [[String: Any]]) ?? []
            rules.insert(
                ["type": "field", "inboundTag": ["metrics-in"], "outboundTag": "metrics"],
                at: 0
            )
            routing["rules"] = rules
        }

        // Fixed-target diagnostic inlet: cannot forward arbitrary destinations. It deliberately
        // precedes mode/user routing so "node exit" always measures the active proxy outbound.
        if mode != .direct, let publicIPPort, (1...65535).contains(publicIPPort) {
            inbounds.append([
                "tag": "public-ip-in", "protocol": "dokodemo-door",
                "listen": "127.0.0.1", "port": publicIPPort,
                "settings": ["address": PublicIPProbe.host, "port": 443, "network": "tcp"] as [String: Any]
            ])
            var rules = routing["rules"] as? [[String: Any]] ?? []
            rules.insert(["type": "field", "inboundTag": ["public-ip-in"], "outboundTag": "proxy"], at: 0)
            routing["rules"] = rules
        }

        // 开了 access log，xray 会把每条连接（from src accepted net:host:port [in -> out]）
        // 追加写到这个文件；主 App 读出来解析成真实连接（AccessLogParser）。sniffing 已开，
        // 所以 host 是嗅探出的域名而非 IP。
        var logSection: [String: Any] = ["loglevel": "warning"]
        if let accessLogPath, !accessLogPath.isEmpty {
            logSection["access"] = accessLogPath
        }

        var config: [String: Any] = [
            "log": logSection,
            "inbounds": inbounds,
            "outbounds": outbounds,
            "routing": routing,
            "dns": buildDNS(mode: mode, bypassTailscaleControl: bypassTailscaleControl),
            // FakeDNS：给每个域名分配一个 198.18.x.x 假 IP。App 连这个假 IP → TUN → xray 靠
            // sniffing 的 fakedns 反查回真域名，于是 access log / 路由都拿到域名，**不依赖 TLS SNI**
            //（SNI 越来越多被 ECH 加密，纯 sniffing 只能看到 IP，这就是"连接页全是 IP"的根因）。
            //
            // Both address families remain synthetic, preserving domain routing even with ECH.
            // The direct dialer resolves the real domain independently (including A-only sites).
            "fakedns": [
                ["ipPool": "198.18.0.0/15", "poolSize": 65535] as [String: Any],
                ["ipPool": "fc00::/18", "poolSize": 65535] as [String: Any]
            ],
            "policy": XrayLongConnectionOptions.policy(includeSystemStats: metricsPort != nil)
        ]

        if metricsPort != nil {
            // stats + policy.system：让 xray 给每个 outbound 记 uplink/downlink 计数器。
            // 只开 outbound 侧（proxy/direct/reject 拆分要的就是它），inbound 侧
            // TUN 层已有权威计数（traffic-stats.json），不重复记省一份计数器开销。
            config["stats"] = [:] as [String: Any]
            config["metrics"] = ["tag": "metrics"]
        }

        let out = try JSONSerialization.data(
            withJSONObject: config,
            options: [.sortedKeys]
        )
        return String(data: out, encoding: .utf8) ?? "{}"
    }

    // MARK: - 防御性清理 & 主代理 outbound 抽取

    /// 从 `NodeConverter.toOutboundsJSON` / `libXray.convertShareLinks` 的 JSON 输出中
    /// 抽取首个代理 outbound，清洗 `sendThrough`/`allowInsecure`，设 `tag = "proxy"` 并附加 TCP keepalive。
    /// `compose(...)` 与 `PacketTunnelProvider.switchNode(...)` 共用此逻辑，保证原地热切换与全量启动配置一致。
    public static func extractPrimaryProxyOutbound(from outboundsJSON: String) throws -> [String: Any] {
        let outbounds = try parseOutboundsArray(from: outboundsJSON)
        return preparePrimaryProxyOutbound(sanitizeOutbound(outbounds[0]))
    }

    public static func extractPrimaryProxyOutboundJSON(from outboundsJSON: String) throws -> String {
        let outbound = try extractPrimaryProxyOutbound(from: outboundsJSON)
        let data = try JSONSerialization.data(withJSONObject: outbound, options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private static func parseOutboundsArray(from outboundsJSON: String) throws -> [[String: Any]] {
        guard let data = outboundsJSON.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) else {
            throw Error.invalidOutboundJSON
        }
        let outbounds: [[String: Any]]
        if let root = raw as? [String: Any] {
            guard let list = root["outbounds"] as? [[String: Any]] else {
                throw Error.invalidOutboundJSON
            }
            outbounds = list
        } else if let list = raw as? [[String: Any]] {
            outbounds = list
        } else {
            throw Error.invalidOutboundJSON
        }
        guard !outbounds.isEmpty else { throw Error.noProxyOutbound }
        return outbounds
    }

    private static func sanitizeOutbound(_ outbound: [String: Any]) -> [String: Any] {
        var cleaned = outbound
        cleaned.removeValue(forKey: "sendThrough")
        return stripAllowInsecure(cleaned)
    }

    private static func preparePrimaryProxyOutbound(_ outbound: [String: Any]) -> [String: Any] {
        var prepared = outbound
        prepared["tag"] = "proxy"
        return XrayLongConnectionOptions.attachTCPKeepalive(to: prepared)
    }

    /// 递归剔除任意层级里名为 `allowInsecure` 的 key。allowInsecure 只是 TLS 校验开关，
    /// 移除它等价于"按默认校验证书"，对证书合法的节点（绝大多数）没有副作用；对自签节点
    /// 本就需要 pinnedPeerCertSha256（拿不到指纹，暂不支持）。无论它藏在
    /// streamSettings.tlsSettings / realitySettings 还是 hysteria 自己的字段里都能清掉。
    private static func stripAllowInsecure(_ value: Any) -> Any {
        if var dict = value as? [String: Any] {
            dict.removeValue(forKey: "allowInsecure")
            for (k, v) in dict {
                dict[k] = stripAllowInsecure(v)
            }
            return dict
        }
        if let array = value as? [Any] {
            return array.map { stripAllowInsecure($0) }
        }
        return value
    }

    private static func stripAllowInsecure(_ dict: [String: Any]) -> [String: Any] {
        stripAllowInsecure(dict as Any) as? [String: Any] ?? dict
    }

    // MARK: - Routing

    static func buildRouting(
        mode: ProxyMode,
        userRules: [Rule] = [],
        hasFullGeoIP: Bool = false,
        blockQUIC: Bool = true,
        bypassTailscaleControl: Bool = false
    ) -> [String: Any] {
        // 阻断 QUIC：对 UDP 443 一律 reject（blackhole）→ 浏览器自动回退 TCP 443 → 走代理正常。
        // QUIC 经代理节点普遍不通（真机确认 YouTube 等在 rule/global 模式打不开，关掉浏览器 QUIC
        // 即恢复）。必须**紧跟 DNS(udp 53→dns-out)规则之后**插入：first-match 下抢在 catch-all
        // 「tcp,udp→proxy」/ 用户规则之前拒掉，又不影响 DNS。direct 模式不加（无代理，QUIC 直连
        // 本就正常，避免改变直连行为）。详见 docs/QUIC.md。
        let quicRejectRule: [String: Any] = [
            "type": "field", "network": "udp", "port": 443, "outboundTag": "reject"
        ]
        switch mode {
        case .global:
            // 全局模式特意不引用 geoip / geosite，这样即使 geo .dat 文件加载失败
            // xray 也能启动。RFC1918 + 链路本地 + loopback + Tailscale 私网段用显式 CIDR 处理。
            var rules: [[String: Any]] = [
                // DNS 查询（udp 53）→ dns-out，交给 fakedns 处理。必须在最前，否则被下面
                // "tcp,udp→proxy" 抢走当普通流量转发，fakedns 永远不触发。
                ["type": "field", "inboundTag": ["tun-in"], "port": 53, "network": "tcp,udp", "outboundTag": "dns-out"]
            ]
            if blockQUIC { rules.append(quicRejectRule) }
            if bypassTailscaleControl {
                // 仅放行 dns-module 发往国内公共 DNS 的解析，以及 tailscale.com/tailscale.io 控制面连接；
                // 不添加无 IP 限定的 dns-module -> direct，确保 8.8.8.8/1.1.1.1 等其余查询继续走 proxy 零泄露。
                rules.append([
                    "type": "field",
                    "inboundTag": ["dns-module"],
                    "ip": Self.tailscaleControlDNSIPs,
                    "outboundTag": "direct"
                ])
                rules.append([
                    "type": "field",
                    "domain": Self.tailscaleControlDomains,
                    "outboundTag": "direct"
                ])
            }
            rules += [
                ["type": "field",
                 "ip": ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12",
                        "192.168.0.0/16", "169.254.0.0/16", "::1/128", "fc00::/7", "fe80::/10"]
                    + Self.tailscalePrivateCIDRs,
                 "outboundTag": "direct"],
                ["type": "field", "network": "tcp,udp", "outboundTag": "proxy"]
            ]
            return [
                "domainStrategy": "AsIs",
                "rules": rules
            ]
        case .rule:
            var rules: [[String: Any]] = [
                // ⭐ DNS 模块自己发出的上游查询强制直连（东方甄选类 bug 的**真正正修**，
                // 2026-07-14 从实际配置 dump 定位、xray 维护者 #6151 亲证的机制）：
                // dns 段打了 `"tag": "dns-module"`，这条按 inboundTag 把 dns 模块发出的所有查询
                // （阿里 / 8.8.8.8 / 1.1.1.1 明文上游）**在最前面**捞出来走 direct。
                // 为什么必须在 dns-out 之前、且必须用 inboundTag：dns 上游查询也是 udp:53，若先撞上
                // 下面的 `port:53→dns-out` 会重入 dns 模块造成循环、被 xray 踢去默认代理 —— 这就是
                // build 16~18 用 ip/port 规则（在 dns-out 之后）怎么都拦不住 8.8.8.8 的真因。
                // DoH（dns 里 `https+local://`）本就绕路由直连、不经此路。见 docs/DNS.md。
                ["type": "field", "inboundTag": ["dns-module"], "outboundTag": "direct"],
                // DNS 查询 → dns-out（fakedns 处理）—— 这拦的是 **App 发来的** DNS 查询
                // （inboundTag=tun-in，不匹配上面的 dns-module），劫持到 fakedns。
                ["type": "field", "inboundTag": ["tun-in"], "port": 53, "network": "tcp,udp", "outboundTag": "dns-out"]
            ]
            // QUIC 阻断紧跟 DNS 之后、用户规则之前 —— 强制 UDP 443 回退 TCP，先于任何走代理规则。
            if blockQUIC { rules.append(quicRejectRule) }
            // 公共 DNS 明文上游强制直连（东方甄选类 bug 的正修，真机+workaround 双实证）：
            // dns 模块用明文上游（阿里 / 8.8.8.8 / 1.1.1.1）解析时会**发出新的查询**，这些查询
            // 经过路由；catch-all「tcp,udp→proxy」会把 8.8.8.8 这种非 CN 目标当海外流量踹去代理
            // → 绕远（几百 ms/超时）+ 从海外出口查国内域名拿到错误边缘 IP。在用户规则之前钉死。
            //
            // ⚠️ **纯 IP 规则、不加 network/port 限定**（2026-07-14 真机定案）：build 16 曾加
            // `network:udp,port:53` 限定，真机实测**无效**、8.8.8.8 仍走代理；而用户手动加的
            // 无限定纯 IP 规则**有效**。原因：xray 的 DNS 内部 resolver 发出的上游查询，其在路由里
            // 呈现的 port 与真实 53 不一致（内部封装），port:53 限定匹配不到；只按目标 IP 匹配才拦得住。
            // 副作用可忽略：这些 IP 本就只做 DNS。见 docs/DNS.md。
            var publicDNSIPs = ["8.8.8.8", "8.8.4.4", "1.1.1.1", "1.0.0.1", "223.5.5.5", "223.6.6.6"]
            if bypassTailscaleControl {
                publicDNSIPs.append("119.29.29.29")
            }
            rules.append([
                "type": "field",
                "ip": publicDNSIPs,
                "outboundTag": "direct"
            ])
            if bypassTailscaleControl {
                rules.append([
                    "type": "field",
                    "domain": Self.tailscaleControlDomains,
                    "outboundTag": "direct"
                ])
            }
            // 用户规则（自定义 + 远程，自定义在前）优先于内置规则：xray 按序 first-match。
            rules += RoutingRuleConverter.xrayRules(from: userRules, hasFullGeoIP: hasFullGeoIP)
            rules += [
                // LAN
                ["type": "field", "ip": ["geoip:private"], "outboundTag": "direct"],
                // Tailscale 私网段直连（geoip:private 未必覆盖 100.64.0.0/10）
                ["type": "field", "ip": Self.tailscalePrivateCIDRs, "outboundTag": "direct"],
                // 中国 IP 段直连
                ["type": "field", "ip": ["geoip:cn"], "outboundTag": "direct"],
                // 中国域名直连
                ["type": "field", "domain": ["geosite:cn"], "outboundTag": "direct"],
                // Apple 域名直连：App Store / 账号 / iCloud / Game Center 等在国内有 CDN，
                // 走代理反而慢/被限（真机：profile.gc.apple.com 走日本节点 → App Store 打不开）。
                // 内置 geosite.dat 有 APPLE 分类。放在 category-ads-all 之前 —— apple 优先直连，
                // 不让个别 apple 遥测子域被广告规则误拒。
                ["type": "field", "domain": ["geosite:apple"], "outboundTag": "direct"],
                // 广告 / 隐私 / 恶意域名拒绝（geosite 自带分类）
                ["type": "field", "domain": ["geosite:category-ads-all"], "outboundTag": "reject"],
                // 其余走代理；用户写了 FINAL 规则时用它的出口覆盖（FINAL = 兜底，不是普通规则）
                ["type": "field", "network": "tcp,udp",
                 "outboundTag": RoutingRuleConverter.finalOutboundTag(from: userRules) ?? "proxy"]
            ]
            return ["domainStrategy": "IPIfNonMatch", "rules": rules]
        case .direct:
            return [
                "domainStrategy": "AsIs",
                "rules": [
                    // DNS 查询 → dns-out（fakedns 处理），必须在最前
                    ["type": "field", "inboundTag": ["tun-in"], "port": 53, "network": "tcp,udp", "outboundTag": "dns-out"],
                    ["type": "field", "network": "tcp,udp", "outboundTag": "direct"]
                ]
            ]
        }
    }

    // MARK: - DNS

    private static func tailscaleControlDNSServers() -> [[String: Any]] {
        [
            [
                "address": "https+local://dns.alidns.com/dns-query",
                "domains": tailscaleControlDomains
            ] as [String: Any],
            [
                "address": "223.5.5.5",
                "port": 53,
                "domains": tailscaleControlDomains
            ] as [String: Any],
            [
                "address": "119.29.29.29",
                "port": 53,
                "domains": tailscaleControlDomains
            ] as [String: Any]
        ]
    }

    private static func buildDNS(mode: ProxyMode, bypassTailscaleControl: Bool = false) -> [String: Any] {
        switch mode {
        case .global:
            if bypassTailscaleControl {
                var servers: [Any] = ["fakedns"]
                servers.append(contentsOf: tailscaleControlDNSServers() as [Any])
                servers.append(contentsOf: ["8.8.8.8", "1.1.1.1"] as [Any])
                return [
                    "tag": "dns-module",
                    "servers": servers,
                    "queryStrategy": "UseIP"
                ]
            }
            return [
                "servers": ["fakedns", "8.8.8.8", "1.1.1.1"],
                "queryStrategy": "UseIP"
            ]
        case .direct:
            return [
                "servers": ["fakedns", "8.8.8.8", "1.1.1.1"],
                "queryStrategy": "UseIP"
            ]
        case .rule:
            // `tag`：给 dns 模块发出的**上游查询**打标，routing 里用 inboundTag=dns-module
            // 把它们全部导向 direct（不绕代理）—— 治东方甄选类「DNS 上游被踹去代理」的真正正修。
            // 见 buildRouting rule 的第一条规则 + docs/DNS.md。
            //
            // 中国域名（geosite:cn）走阿里 DNS，从国内直连查、拿国内边缘 IP；其余用
            // Google + Cloudflare。
            //
            // ⚠️ 不加 `expectIPs: ["geoip:cn"]`：它要求阿里的答案必须落在中国 IP 段
            // 才被接受，本意是防污染，但国内域名走直连查阿里本就不会被污染，这层过滤的
            // 实际效果只剩**误伤 CN CDN** —— 央视统计 / 视频 CDN（p.data.cctv.com、
            // cbs-u.sports.cctv.com）解析出的边缘 IP 常在非 CN 注册段（港澳 / 国际 CDN /
            // IPv6），合法答案被 expectIPs 丢弃后回退到 8.8.8.8，而 8.8.8.8 的查询按路由走
            // 代理、从海外出口查 → 拿到服务海外用户的边缘 IP → freedom 从国内直连这个海外
            // 边缘 → 被风控 / 超时。表现为「连接页全 DIRECT、加直连规则和完整版 geo 都无效、
            // 一切直连正常」的跨域错误（真机 cctv 案定位）。去掉过滤，阿里给什么用什么。
            var servers: [Any] = [
                "fakedns",
                [
                    "address": "223.5.5.5",
                    "port": 53,
                    "domains": ["geosite:cn"]
                ] as [String: Any]
            ]
            if bypassTailscaleControl {
                servers.append(contentsOf: tailscaleControlDNSServers() as [Any])
            }
            servers.append(contentsOf: [
                // 海外 / 漏网（fakedns 接不住的 AAAA 等）查询优先走 DoH 直连：
                // `https+local://` = 加密（GFW 看不到查询内容、无法投毒）+ `+local` 绕过路由
                // 直接 Freedom 直连（不绕代理）。明文 8.8.8.8/1.1.1.1 作兜底（DoH 被干扰不通时），
                // 由 routing 的「公共 DNS → direct」规则保证它们也走直连、绝不绕代理（否则退回
                // 东方甄选那类「DNS 绕英国、慢/超时/拿错 IP」的 bug）。见 docs/DNS.md。
                "https+local://dns.google/dns-query",
                "https+local://cloudflare-dns.com/dns-query",
                "8.8.8.8",
                "1.1.1.1"
            ] as [Any])
            return [
                // dns 模块发出的上游查询打这个 tag，routing 首条 inboundTag=dns-module → direct。
                "tag": "dns-module",
                "servers": servers,
                "queryStrategy": "UseIP"
            ]
        }
    }
}
