// StreamSettingsBuilder
//
// 把 Node.parameters 里 transport / TLS / REALITY 相关的 key 抽出来，组装成 xray-core v26.6.27 的
// `streamSettings` 字典。trojan / vmess / vless 三种协议都依赖这个 helper —— 它们的传输层配置
// 在 xray-core 里是同一套。
//
// 支持的 transport：tcp(raw) / ws / grpc(gun) / httpupgrade / xhttp(splithttp, 含 legacy http/h2 迁移) / kcp(mkcp)。
// 支持的 security：none / tls / reality / xtls（xtls 已被 xtls-rprx-vision flow 取代，仅留 fallback）。
//
// share link 里这些字段在不同客户端的命名不完全统一，这里尽量覆盖常见别名：
//   - SNI: `sni` / `peer` / `host`
//   - allowInsecure: 不输出（xray-core v26.6.27 已移除）
//   - WebSocket path / host / heartbeatPeriod: `path` / `host` / `heartbeatPeriod`
//   - gRPC service name / authority / keepalive: `serviceName` / `path` / `authority` / `idle_timeout` / `health_check_timeout`
//   - HTTPUpgrade / XHTTP: `path` / `host` / `mode` / `extra`
//   - ALPN: `alpn` 逗号分隔

import Foundation
import QingzhouCore

enum StreamSettingsBuilder {

    /// 拼装 streamSettings 字典。defaultSecurity 让每个协议指定"未声明 security 时的默认值"
    /// —— trojan 默认 tls，vmess/vless/ss 默认 none。
    static func build(node: Node, defaultSecurity: String) throws -> [String: Any] {
        let p = node.parameters

        let rawNetwork = resolveNetwork(p, protocolType: node.protocolType)
        let (network, migratedFromLegacyH2) = normalizeNetwork(rawNetwork)
        let security = (p["security"] ?? p["tls"].flatMap { $0.isEmpty ? nil : $0 } ?? defaultSecurity).lowercased()
        // 个别 vmess 链接里 tls 写的是 "tls"/"none"/"reality"，跟 security 字段语义一致 ——
        // 上面已经把 tls 当 security 的别名捡进来了。

        var stream: [String: Any] = [
            "network": network,
            "security": security == "" ? "none" : security
        ]

        // —— TLS / REALITY 配置 ——
        if security == "tls" || security == "xtls" {
            stream["tlsSettings"] = buildTLSSettings(p, host: node.host)
        } else if security == "reality" {
            stream["realitySettings"] = buildREALITYSettings(p, host: node.host)
        }

        // —— transport-specific 块 ——
        switch network {
        case "ws":
            stream["wsSettings"] = buildWSSettings(p)
        case "grpc":
            stream["grpcSettings"] = buildGRPCSettings(p, protocolType: node.protocolType)
        case "httpupgrade":
            stream["httpupgradeSettings"] = buildHTTPUpgradeSettings(p)
        case "xhttp":
            stream["xhttpSettings"] = buildXHTTPSettings(
                p,
                protocolType: node.protocolType,
                isLegacyH2: migratedFromLegacyH2
            )
        case "kcp":
            stream["kcpSettings"] = buildKCPSettings(p)
            if let finalmask = buildKCPFinalMask(p, protocolType: node.protocolType) {
                stream["finalmask"] = finalmask
            }
        case "quic":
            stream["quicSettings"] = buildQUICSettings(p)
        case "tcp":
            // TCP + HTTP 伪装：headerType=http（或 vmess JSON 里的 type=http）才需要 tcpSettings
            let rawHeader = p["headerType"] ?? (node.protocolType == .vmess && p["net"] != nil ? p["type"] : nil)
            if let header = rawHeader?.lowercased(), header == "http" {
                stream["tcpSettings"] = buildTCPHTTPSettings(p, host: node.host)
            }
        default:
            // 不识别的 transport：让 xray-core 自己报错，至少 streamSettings.network 已经透传
            break
        }

        return stream
    }

    // MARK: - helpers

    /// 解析传输层名称：
    /// vmess:// JSON (v2rayN) 用 `net` 存 transport（ws/grpc/tcp/...），而 `type` 存伪装头或模式（none/http/multi）。
    /// 若无条件按 `p["type"] ?? p["net"]` 取值，真实 `vmess://` 里的 `"type":"none"` 会盖掉 `"net":"ws"` 导致启动报错。
    private static func resolveNetwork(_ p: [String: String], protocolType: ProxyProtocol) -> String {
        if protocolType == .vmess, let net = p["net"], !net.isEmpty {
            return net.lowercased()
        }
        if let type = p["type"], !type.isEmpty, type.lowercased() != "none" {
            return type.lowercased()
        }
        if let net = p["net"], !net.isEmpty {
            return net.lowercased()
        }
        return "tcp"
    }

    /// 归一化各客户端别名到 xray-core v26.6.27 支持的 transport 名：
    /// - `http` / `h2` 已在 v26.6.27 硬移除，按上游迁移路径转为 `xhttp`（`mode = stream-one`）。
    /// - `gun` → `grpc`，`websocket` → `ws`，`splithttp` → `xhttp`，`mkcp` → `kcp`，`raw` → `tcp`。
    private static func normalizeNetwork(_ raw: String) -> (network: String, migratedFromLegacyH2: Bool) {
        switch raw {
        case "http", "h2":        return ("xhttp", true)
        case "splithttp", "xhttp": return ("xhttp", false)
        case "gun", "grpc":       return ("grpc", false)
        case "websocket", "ws":   return ("ws", false)
        case "mkcp", "kcp":       return ("kcp", false)
        case "", "raw", "tcp":    return ("tcp", false)
        default:                  return (raw, false)
        }
    }

    private static func buildTLSSettings(_ p: [String: String], host: String) -> [String: Any] {
        var tls: [String: Any] = [:]
        let sni = p["sni"] ?? p["peer"] ?? p["host"] ?? host
        tls["serverName"] = sni
        // 注意：**不要**写 `allowInsecure`。我们打包的这版 xray-core 已经移除了该字段
        //（"The feature allowInsecure has been removed and migrated to pinnedPeerCertSha256"），
        // 写了会导致整个 outbound TLS 解析失败、xray 起不来。绝大多数节点证书合法、不需要它；
        // 真用自签证书的节点需要 pinnedPeerCertSha256（我们拿不到证书指纹，暂不支持）。
        if let alpnStr = p["alpn"], !alpnStr.isEmpty {
            tls["alpn"] = alpnStr.split(separator: ",").map { String($0) }
        }
        if let fp = p["fp"], !fp.isEmpty {
            tls["fingerprint"] = fp
        }
        return tls
    }

    private static func buildREALITYSettings(_ p: [String: String], host: String) -> [String: Any] {
        // REALITY 是 xray-core 的 TLS 伪装：客户端拿 publicKey(pbk) + shortId(sid) 完成握手，
        // fingerprint 用来模拟真实浏览器 ClientHello，spiderX 是回落爬虫路径。
        // 注意：reality 跟 tls 互斥，这里绝不能输出 tlsSettings / allowInsecure。
        var reality: [String: Any] = [:]
        reality["serverName"] = p["sni"] ?? p["peer"] ?? host
        if let pbk = p["pbk"] { reality["publicKey"] = pbk }
        if let sid = p["sid"] { reality["shortId"] = sid }
        // fingerprint 默认 chrome、spiderX 默认 "/" —— 大多数分享链接会显式带 fp/spx，
        // 缺省时给 xray-core 一个能正常握手的合理值。
        reality["fingerprint"] = (p["fp"].flatMap { $0.isEmpty ? nil : $0 }) ?? "chrome"
        reality["spiderX"] = (p["spx"].flatMap { $0.isEmpty ? nil : $0 }) ?? "/"
        return reality
    }

    private static func buildWSSettings(_ p: [String: String]) -> [String: Any] {
        let path = (p["path"].flatMap { $0.isEmpty ? nil : $0 }) ?? "/"
        var ws: [String: Any] = ["path": path]
        // xray-core v26.6.27 中 wsSettings.headers["Host"] 已弃用，统一写顶层 host 字段。
        if let h = p["host"], !h.isEmpty {
            ws["host"] = h
        }
        if let rawHB = p["heartbeatPeriod"], let hb = Int(rawHB), hb >= 0 {
            ws["heartbeatPeriod"] = hb
        } else {
            ws["heartbeatPeriod"] = XrayLongConnectionOptions.wsHeartbeatPeriod
        }
        return ws
    }

    private static func buildGRPCSettings(_ p: [String: String], protocolType: ProxyProtocol) -> [String: Any] {
        var grpc: [String: Any] = [:]
        // gRPC 的 service name：通常 share link 里写在 `serviceName`，部分客户端用 `path`
        grpc["serviceName"] = p["serviceName"] ?? p["path"] ?? ""
        if let mode = p["mode"], !mode.isEmpty {
            grpc["multiMode"] = (mode.lowercased() == "multi")
        } else if protocolType == .vmess, p["net"] != nil, p["type"]?.lowercased() == "multi" {
            grpc["multiMode"] = true
        }
        if let authority = p["authority"], !authority.isEmpty {
            grpc["authority"] = authority
        }
        if let rawIdle = p["idle_timeout"] ?? p["idleTimeout"], let idle = Int(rawIdle), idle >= 10 {
            grpc["idle_timeout"] = idle
        } else {
            grpc["idle_timeout"] = XrayLongConnectionOptions.grpcIdleTimeout
        }
        if let rawHC = p["health_check_timeout"] ?? p["healthCheckTimeout"], let hc = Int(rawHC), hc > 0 {
            grpc["health_check_timeout"] = hc
        } else {
            grpc["health_check_timeout"] = XrayLongConnectionOptions.grpcHealthCheckTimeout
        }
        return grpc
    }

    private static func buildHTTPUpgradeSettings(_ p: [String: String]) -> [String: Any] {
        let path = (p["path"].flatMap { $0.isEmpty ? nil : $0 }) ?? "/"
        var hu: [String: Any] = ["path": path]
        if let h = p["host"], !h.isEmpty {
            hu["host"] = h
        }
        return hu
    }

    private static func buildXHTTPSettings(
        _ p: [String: String],
        protocolType: ProxyProtocol,
        isLegacyH2: Bool
    ) -> [String: Any] {
        let path = (p["path"].flatMap { $0.isEmpty ? nil : $0 }) ?? "/"
        var xhttp: [String: Any] = ["path": path]
        if let rawHost = p["host"], !rawHost.isEmpty {
            let firstHost = rawHost.split(separator: ",").first.map {
                String($0).trimmingCharacters(in: .whitespaces)
            } ?? rawHost
            if !firstHost.isEmpty {
                xhttp["host"] = firstHost
            }
        }
        let rawMode = p["mode"]
            ?? (protocolType == .vmess && p["net"] != nil ? p["type"] : nil)
            ?? (isLegacyH2 ? "stream-one" : nil)
        if let mode = rawMode?.lowercased(),
           ["auto", "packet-up", "stream-up", "stream-one"].contains(mode) {
            xhttp["mode"] = mode
        }
        if let extraRaw = p["extra"], !extraRaw.isEmpty,
           let extraData = extraRaw.data(using: .utf8),
           let extraObj = try? JSONSerialization.jsonObject(with: extraData) as? [String: Any] {
            xhttp["extra"] = extraObj
        }
        return xhttp
    }

    /// xray-core v26.6.27 已移除 kcpSettings.header 与 kcpSettings.seed，只保留传输参数；
    /// 伪装头与 seed 迁至 `streamSettings.finalmask.udp` 的 `mkcp-legacy`。
    private static func buildKCPSettings(_ p: [String: String]) -> [String: Any] {
        var kcp: [String: Any] = [:]
        if let raw = p["mtu"], let v = Int(raw), v >= 21 { kcp["mtu"] = v }
        if let raw = p["tti"], let v = Int(raw), (10...1000).contains(v) { kcp["tti"] = v }
        if let raw = p["uplinkCapacity"], let v = Int(raw), v >= 0 { kcp["uplinkCapacity"] = v }
        if let raw = p["downlinkCapacity"], let v = Int(raw), v >= 0 { kcp["downlinkCapacity"] = v }
        return kcp
    }

    private static func buildKCPFinalMask(_ p: [String: String], protocolType: ProxyProtocol) -> [String: Any]? {
        var udpMasks: [[String: Any]] = []
        let seed = p["seed"] ?? (protocolType == .vmess && p["net"]?.lowercased() == "kcp" ? p["path"] : nil)
        if let seed, !seed.isEmpty {
            udpMasks.append([
                "type": "mkcp-legacy",
                "settings": ["value": seed]
            ])
        }
        let rawHeader = p["headerType"] ?? (protocolType == .vmess && p["net"] != nil ? p["type"] : nil)
        if let header = rawHeader?.lowercased(),
           ["dns", "dtls", "srtp", "utp", "wechat-video", "wireguard"].contains(header) {
            var settings: [String: Any] = ["header": header]
            if header == "dns", let domain = p["host"], !domain.isEmpty {
                settings["value"] = domain
            }
            udpMasks.append([
                "type": "mkcp-legacy",
                "settings": settings
            ])
        }
        guard !udpMasks.isEmpty else { return nil }
        return ["udp": udpMasks]
    }

    private static func buildQUICSettings(_ p: [String: String]) -> [String: Any] {
        var quic: [String: Any] = [:]
        if let header = p["headerType"], header != "none" {
            quic["header"] = ["type": header]
        }
        if let security = p["quicSecurity"] ?? p["securityType"] {
            quic["security"] = security
        }
        if let key = p["key"] { quic["key"] = key }
        return quic
    }

    private static func buildTCPHTTPSettings(_ p: [String: String], host: String) -> [String: Any] {
        // headerType=http 的 TCP 伪装：只在主流模板里见过，最小覆盖即可
        var req: [String: Any] = ["version": "1.1"]
        if let path = p["path"], !path.isEmpty {
            req["path"] = path.split(separator: ",").map { String($0) }
        }
        let hostRaw = (p["host"].flatMap { $0.isEmpty ? nil : $0 }) ?? host
        if !hostRaw.isEmpty {
            req["headers"] = ["Host": hostRaw.split(separator: ",").map { String($0) }]
        }
        return [
            "header": [
                "type": "http",
                "request": req
            ]
        ]
    }
}
