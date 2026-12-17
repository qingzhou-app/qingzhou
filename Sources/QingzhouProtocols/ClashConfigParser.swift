import Foundation
// 只 import `load(yaml:)`，避免 Yams 里的 `Node` 类型和 QingzhouCore.Node 冲突。
import func Yams.load
import QingzhouCore

/// Clash / Mihomo / Stash 配置 YAML 解析器。
///
/// 这些工具的配置都遵循同一套 `proxies:` schema，字段命名差不多，差异在边角字段上。
/// 我们只解 `proxies:` 段 —— `rules:` 段交给 QingzhouRules 单独处理。
///
/// 典型结构：
/// ```yaml
/// proxies:
///   - name: "HK"
///     type: trojan
///     server: example.com
///     port: 443
///     password: pw
///     sni: example.com
///     network: ws
///     ws-opts:
///       path: /
/// ```
public enum ClashConfigParser {

    public enum Error: Swift.Error, Sendable {
        case notClashConfig
        case yamlParse(String)
    }

    /// 去掉可选 UTF-8 BOM。
    private static func stripBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    /// 启发式判断：内容是否像 Clash / Mihomo 配置（YAML 或 JSON 格式，含 `proxies` / `proxy-providers` 顶层 key）。
    public static func isClashConfig(_ text: String) -> Bool {
        let clean = stripBOM(text)
        let trimmedDoc = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        // 部分机场对 Clash Verge / clash.meta / ClashforWindows 下发 JSON 格式 Clash 配置
        //（YAML 1.2 为 JSON 超集，`"proxies": [...]` 常位于 100–300 行之后）。
        if trimmedDoc.hasPrefix("{") {
            return trimmedDoc.contains("\"proxies\"") || trimmedDoc.contains("\"proxy-providers\"")
        }
        // YAML 路径：扫描前 1000 行，兼容长 dns / hosts / sniffer 头部与带引号 key。
        let lines = clean.split(whereSeparator: { $0.isNewline })
        for line in lines.prefix(1000) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("proxies:")
                || trimmed.hasPrefix("\"proxies\":")
                || trimmed.hasPrefix("'proxies':")
                || trimmed.hasPrefix("proxy-providers:")
                || trimmed.hasPrefix("\"proxy-providers\":")
                || trimmed.hasPrefix("'proxy-providers':") {
                return true
            }
        }
        return false
    }

    /// 解析 Clash 配置（支持 YAML 与 JSON 格式）。失败 / 不识别的节点会被收集到 `errors`，不致命。
    public static func parse(_ text: String) throws -> (nodes: [Node], errors: [(name: String, reason: String)]) {
        let clean = stripBOM(text)
        let trimmedDoc = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        let root: Any
        if trimmedDoc.hasPrefix("{"),
           let data = trimmedDoc.data(using: .utf8),
           let jsonRoot = try? JSONSerialization.jsonObject(with: data) {
            root = jsonRoot
        } else {
            do {
                root = try load(yaml: clean) ?? [:]
            } catch {
                throw Error.yamlParse("\(error)")
            }
        }
        guard let dict = root as? [String: Any] else {
            throw Error.notClashConfig
        }
        guard let proxies = dict["proxies"] as? [[String: Any]] else {
            // 也尝试 proxies-providers 里 inline 的 payload
            if let providers = dict["proxy-providers"] as? [String: [String: Any]],
               let first = providers.values.first,
               let payload = first["payload"] as? [[String: Any]] {
                return convert(payload)
            }
            throw Error.notClashConfig
        }
        return convert(proxies)
    }

    // MARK: - 把 YAML 字典转成 Node

    static func convert(_ proxies: [[String: Any]]) -> (nodes: [Node], errors: [(name: String, reason: String)]) {
        var nodes: [Node] = []
        var errors: [(name: String, reason: String)] = []
        for raw in proxies {
            let name = (raw["name"] as? String) ?? "<unnamed>"
            do {
                if let node = try convertOne(raw) {
                    nodes.append(node)
                } else {
                    errors.append((name, "暂不支持的节点协议：\(raw["type"] ?? "unknown")"))
                }
            } catch let e as Error {
                errors.append((name, "\(e)"))
            } catch {
                errors.append((name, "\(error)"))
            }
        }
        return (nodes, errors)
    }

    static func convertOne(_ raw: [String: Any]) throws -> Node? {
        guard let typeStr = (raw["type"] as? String)?.lowercased() else {
            throw Error.yamlParse("missing type")
        }
        guard let name = raw["name"] as? String, !name.isEmpty else {
            throw Error.yamlParse("missing name")
        }
        guard let server = (raw["server"] as? String), !server.isEmpty else {
            throw Error.yamlParse("missing server")
        }
        guard let port = intValue(raw["port"]), port > 0, port < 65536 else {
            throw Error.yamlParse("missing/invalid port")
        }

        // 把 Clash 字段名映射到 ProxyProtocol。
        // 其他Clash协议暂不支持；convert会记录错误，避免把非空订阅误当合法空。
        let proto: ProxyProtocol
        switch typeStr {
        case "trojan":            proto = .trojan
        case "ss", "shadowsocks": proto = .shadowsocks
        case "vmess":             proto = .vmess
        case "vless":             proto = .vless
        case "hysteria2", "hy2":  proto = .hysteria2
        case "socks5", "socks":   proto = .socks5
        case "wireguard", "wg":   proto = .wireguard
        default:                  return nil   // convert记录unsupported条目
        }

        var node = Node(name: name, protocolType: proto, host: server, port: port)
        node.parameters = extractTransportParameters(raw)
        // 倍率元数据：部分机场在 Clash 节点里带非标字段（rate / 倍率 / multiplier）。
        // 有就存进 parameters["rate"]（Node.effectiveRate 优先读它，无则从节点名识别）。
        for key in ["rate", "倍率", "multiplier", "ratio"] {
            if let v = raw[key], let d = NodeRateParser.parse(String(describing: v)) {
                node.parameters["rate"] = String(d)
                break
            }
        }

        switch proto {
        case .trojan:
            node.password = raw["password"] as? String
            if let sni = firstNonEmptyString(raw["sni"], raw["servername"]) { node.parameters["sni"] = sni }
            if (raw["skip-cert-verify"] as? Bool) == true { node.parameters["allowInsecure"] = "1" }

        case .hysteria2:
            node.password = raw["password"] as? String
            if let sni = firstNonEmptyString(raw["sni"], raw["servername"]) { node.parameters["sni"] = sni }
            if (raw["skip-cert-verify"] as? Bool) == true { node.parameters["allowInsecure"] = "1" }
            // Clash.Meta hysteria2 扩展字段 → converter 认的 parameters 键。
            // 不映射 obfs = 带混淆的 hy2 节点走 Clash 订阅时握手必失败（机场兼容审计）。
            if let obfs = raw["obfs"] as? String, !obfs.isEmpty { node.parameters["obfs"] = obfs }
            if let obfsPwd = raw["obfs-password"] as? String, !obfsPwd.isEmpty {
                node.parameters["obfs-password"] = obfsPwd
            }
            // 端口跳跃：Clash 的 ports（"443,5000-6000"）统一到 mport 键（对齐 share link）。
            if let ports = stringValue(raw["ports"]), !ports.isEmpty { node.parameters["mport"] = ports }
            // brutal 带宽：up/down 可能是数字或带单位字符串，都转成字符串透传给 converter 归一化。
            if let up = stringValue(raw["up"]), !up.isEmpty { node.parameters["up"] = up }
            if let down = stringValue(raw["down"]), !down.isEmpty { node.parameters["down"] = down }
            if let cong = raw["congestion-controller"] as? String, !cong.isEmpty {
                node.parameters["congestion"] = cong
            }

        case .shadowsocks:
            node.cipher = raw["cipher"] as? String
            node.password = raw["password"] as? String

        case .vmess:
            node.uuid = raw["uuid"] as? String
            node.alterId = intValue(raw["alterId"]) ?? 0
            node.cipher = (raw["cipher"] as? String) ?? "auto"
            if (raw["tls"] as? Bool) == true { node.parameters["tls"] = "tls" }
            if let sni = firstNonEmptyString(raw["servername"], raw["sni"]) { node.parameters["sni"] = sni }

        case .vless:
            node.uuid = raw["uuid"] as? String
            if let enc = firstNonEmptyString(raw["encryption"]) { node.parameters["encryption"] = enc }
            if (raw["tls"] as? Bool) == true { node.parameters["security"] = "tls" }
            if let sni = firstNonEmptyString(raw["servername"], raw["sni"]) { node.parameters["sni"] = sni }
            if let flow = raw["flow"] as? String, !flow.isEmpty { node.parameters["flow"] = flow }
            applyRealityOpts(raw, into: &node)   // 放最后：reality 覆盖上面的 security=tls

        case .socks5:
            // Clash.Meta 的 socks5 节点字段是 username / password（老版本写作 user / pass）。
            if let u = stringValue(raw["username"]) ?? stringValue(raw["user"]), !u.isEmpty {
                node.parameters["username"] = u
            }
            if let p = stringValue(raw["password"]) ?? stringValue(raw["pass"]), !p.isEmpty {
                node.password = p
            } else if let n = intValue(raw["password"]) {
                node.password = String(n)
            }

        case .wireguard:
            if raw["amnezia-wg-option"] != nil || raw["jc"] != nil || raw["s1"] != nil || raw["h1"] != nil {
                throw Error.yamlParse("暂不支持 AmneziaWG 混淆参数（仅支持标准 WireGuard）")
            }
            let firstPeer = (raw["peers"] as? [[String: Any]])?.first
            guard let priv = firstNonEmptyString(raw["private-key"], raw["privateKey"]) else {
                throw Error.yamlParse("missing private-key")
            }
            guard let pub = firstNonEmptyString(
                raw["public-key"], raw["publicKey"],
                firstPeer?["public-key"], firstPeer?["publicKey"]
            ) else {
                throw Error.yamlParse("missing public-key")
            }
            node.password = priv
            node.parameters["publickey"] = pub
            if let psk = firstNonEmptyString(
                raw["pre-shared-key"], raw["preSharedKey"], raw["preshared-key"],
                firstPeer?["pre-shared-key"], firstPeer?["preSharedKey"]
            ) {
                node.parameters["presharedkey"] = psk
            }
            var addrs: [String] = []
            if let ip = firstNonEmptyString(raw["ip"], raw["ipv4"]) {
                addrs.append(contentsOf: WireGuardParser.splitCSV(ip))
            }
            if let ip6 = firstNonEmptyString(raw["ipv6"]) {
                addrs.append(contentsOf: WireGuardParser.splitCSV(ip6))
            }
            if !addrs.isEmpty {
                node.parameters["address"] = WireGuardParser.deduplicated(addrs).joined(separator: ",")
            }
            if let mtu = intValue(raw["mtu"]), mtu > 0 {
                node.parameters["mtu"] = String(mtu)
            }
            if let keepalive = intValue(raw["keepalive"] ?? raw["persistent-keepalive"] ?? firstPeer?["persistent-keepalive"]),
               keepalive > 0 {
                node.parameters["keepalive"] = String(keepalive)
            }
            let rawReserved = raw["reserved"] ?? firstPeer?["reserved"]
            if let arr = rawReserved as? [Any] {
                let ints = arr.compactMap { intValue($0) }
                if ints.count == 3, ints.allSatisfy({ (0...255).contains($0) }) {
                    node.parameters["reserved"] = ints.map(String.init).joined(separator: ",")
                }
            } else if let str = rawReserved as? String, !str.isEmpty {
                node.parameters["reserved"] = WireGuardParser.normalizeReserved(str) ?? str
            }
            if let allowed = (raw["allowed-ips"] ?? firstPeer?["allowed-ips"]) as? [String], !allowed.isEmpty {
                node.parameters["allowedips"] = allowed.joined(separator: ",")
            }
        }

        // trojan 也可能走 reality（Clash.Meta 支持）
        if proto == .trojan { applyRealityOpts(raw, into: &node) }

        return node
    }

    /// 把 Clash 的 `reality-opts`（public-key / short-id）+ client-fingerprint 映射到
    /// converter 认的参数键（pbk / sid / fp / security=reality）。
    /// **不映射 reality 参数 = vless+reality 节点走 Clash 订阅时 xray 起不来、连不上**
    /// （分享链接路径全 query 透传所以没这问题；机场兼容审计 P1）。reality 现在极普遍。
    static func applyRealityOpts(_ raw: [String: Any], into node: inout Node) {
        guard let reality = raw["reality-opts"] as? [String: Any] else { return }
        node.parameters["security"] = "reality"
        if let pbk = reality["public-key"] as? String { node.parameters["pbk"] = pbk }
        if let sid = reality["short-id"] as? String { node.parameters["sid"] = sid }
    }

    /// 提取 transport 层（network=ws/grpc/h2/tcp/...）参数。
    static func extractTransportParameters(_ raw: [String: Any]) -> [String: String] {
        var params: [String: String] = [:]
        if let net = raw["network"] as? String { params["net"] = net }
        // alpn（数组）+ client-fingerprint / fingerprint —— 各协议通用，reality/tls 都要用（审计 P1）
        if let alpn = raw["alpn"] as? [String], !alpn.isEmpty { params["alpn"] = alpn.joined(separator: ",") }
        if let fp = firstNonEmptyString(raw["client-fingerprint"], raw["fingerprint"]) { params["fp"] = fp }

        if let ws = raw["ws-opts"] as? [String: Any] {
            if let path = ws["path"] as? String { params["path"] = path }
            if let headers = ws["headers"] as? [String: Any],
               let host = (headers["Host"] as? String)
                ?? (headers.first(where: { $0.key.caseInsensitiveCompare("host") == .orderedSame })?.value as? String) {
                params["host"] = host
            }
            if (ws["v2ray-http-upgrade"] as? Bool) == true {
                params["net"] = "httpupgrade"
            }
        }
        if let hu = raw["httpupgrade-opts"] as? [String: Any] {
            if let path = hu["path"] as? String { params["path"] = path }
            if let host = hu["host"] as? String, !host.isEmpty {
                params["host"] = host
            } else if let headers = hu["headers"] as? [String: Any],
                      let host = (headers["Host"] as? String)
                        ?? (headers.first(where: { $0.key.caseInsensitiveCompare("host") == .orderedSame })?.value as? String) {
                params["host"] = host
            }
        }
        if let grpc = raw["grpc-opts"] as? [String: Any] {
            if let svc = grpc["grpc-service-name"] as? String { params["serviceName"] = svc }
            if let auth = firstNonEmptyString(grpc["grpc-authority"], grpc["authority"]) {
                params["authority"] = auth
            }
        }
        if let xhttp = (raw["xhttp-opts"] ?? raw["splithttp-opts"]) as? [String: Any] {
            if let path = xhttp["path"] as? String { params["path"] = path }
            if let host = xhttp["host"] as? String, !host.isEmpty { params["host"] = host }
            if let mode = xhttp["mode"] as? String, !mode.isEmpty { params["mode"] = mode }
        }
        if let h2 = raw["h2-opts"] as? [String: Any] {
            if let path = h2["path"] as? String { params["path"] = path }
            if let hosts = h2["host"] as? [String], !hosts.isEmpty {
                params["host"] = hosts.joined(separator: ",")
            } else if let host = h2["host"] as? String, !host.isEmpty {
                params["host"] = host
            }
        }
        return params
    }

    private static func firstNonEmptyString(_ candidates: Any?...) -> String? {
        for candidate in candidates {
            if let s = candidate as? String, !s.isEmpty { return s }
        }
        return nil
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.intValue }
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s) }
        return nil
    }

    /// 数字/字符串统一取字符串（YAML 里 `up: 100` 是数字、`down: 500 Mbps` 是字符串）。
    /// 整数不带小数点（`100`，不是 `100.0`），避免 converter 归一化时误判。
    private static func stringValue(_ any: Any?) -> String? {
        if let s = any as? String { return s }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            // 判断是不是整型：整数就不带小数点
            if CFNumberIsFloatType(n) {
                return "\(n.doubleValue)"
            }
            return "\(n.intValue)"
        }
        if let i = any as? Int { return "\(i)" }
        return nil
    }
}
