import Foundation
import QingzhouCore

/// WireGuard 分享链接解析器（`wireguard://` / `wg://`）。
///
/// 常见格式（v2rayN / Shadowrocket / sing-box / Nekobox 互通约定）：
/// `wireguard://<privateKey>@<host>:<port>?address=172.16.0.2/32&publickey=<pub>&presharedkey=<psk>&reserved=1,2,3&mtu=1280&keepalive=25#name`
///
/// 所有查询参数别名在解析时归一化为规范小写键（`publickey` / `presharedkey` / `address` /
/// `reserved` / `mtu` / `keepalive` / `allowedips`），保证 `Node.identityFingerprint` 与
/// `NodeEncoder.shareLink` 稳定一致。
enum WireGuardParser {
    private static let amneziaKeys: Set<String> = [
        "jc", "jmin", "jmax", "s1", "s2", "h1", "h2", "h3", "h4"
    ]

    static func parse(_ urlString: String) throws -> Node {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = encodeRawSlashInUserinfo(ProxyURLParser.fragmentEncoded(trimmed))
        guard let comps = URLComponents(string: normalized) else {
            throw ProxyURLParseError.malformedURL
        }
        guard let rawHost = comps.host, !rawHost.isEmpty else {
            throw ProxyURLParseError.missingHost
        }
        let host = stripIPv6Brackets(rawHost)
        guard let port = comps.port else {
            throw ProxyURLParseError.missingPort
        }
        guard (1...65535).contains(port) else {
            throw ProxyURLParseError.invalidPort("\(port)")
        }
        guard let privateKey = comps.user?.trimmingCharacters(in: .whitespaces), !privateKey.isEmpty else {
            throw ProxyURLParseError.missingCredential
        }

        var params: [String: String] = [:]
        var addressParts: [String] = []

        for item in comps.queryItems ?? [] {
            let rawValue = (item.value ?? "").trimmingCharacters(in: .whitespaces)
            guard !rawValue.isEmpty else { continue }
            let lower = item.name.lowercased()
            if amneziaKeys.contains(lower) {
                throw ProxyURLParseError.unsupportedProtocol(name: "AmneziaWG")
            }
            switch lower {
            case "publickey", "public-key", "pbk", "peerpublickey":
                if params["publickey"] == nil { params["publickey"] = rawValue }
            case "presharedkey", "pre-shared-key", "psk":
                if params["presharedkey"] == nil { params["presharedkey"] = rawValue }
            case "address", "addresses", "ip", "ipv4", "ipv6":
                addressParts.append(contentsOf: splitCSV(rawValue))
            case "reserved":
                params["reserved"] = normalizeReserved(rawValue) ?? rawValue
            case "mtu":
                params["mtu"] = rawValue
            case "keepalive", "persistent-keepalive", "persistentkeepalive":
                params["keepalive"] = rawValue
            case "allowedips", "allowed-ips":
                params["allowedips"] = splitCSV(rawValue).joined(separator: ",")
            case "domainstrategy", "domain-strategy":
                params["domainStrategy"] = rawValue
            default:
                if params[item.name] == nil { params[item.name] = rawValue }
            }
        }

        guard let publicKey = params["publickey"], !publicKey.isEmpty else {
            throw ProxyURLParseError.missingCredential
        }
        if !addressParts.isEmpty {
            params["address"] = deduplicated(addressParts).joined(separator: ",")
        }

        let name = comps.fragment ?? "\(host):\(port)"
        return Node(
            name: name,
            protocolType: .wireguard,
            host: host,
            port: port,
            password: privateKey,
            parameters: params
        )
    }

    /// 归一化 `reserved`（Cloudflare WARP 3 字节保留头）为 `"a,b,c"` 十进制串。
    /// 支持 `"1,2,3"`、`"[1, 2, 3]"` 以及 3 字节 Base64（如 `"AQID"` → `"1,2,3"`）。
    static func normalizeReserved(_ raw: String) -> String? {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !stripped.isEmpty else { return nil }
        if stripped.contains(",") {
            let parts = splitCSV(stripped)
            guard parts.count == 3 else { return nil }
            var bytes: [Int] = []
            for p in parts {
                guard let v = Int(p), (0...255).contains(v) else { return nil }
                bytes.append(v)
            }
            return bytes.map(String.init).joined(separator: ",")
        }
        if let data = Data.fromPermissiveBase64(stripped), data.count == 3 {
            return data.map { String($0) }.joined(separator: ",")
        }
        return nil
    }

    static func splitCSV(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func deduplicated(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items where seen.insert(item).inserted {
            out.append(item)
        }
        return out
    }

    static func stripIPv6Brackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    /// 部分第三方工具生成的 `wireguard://` 链接未对私钥中的 `/` 做百分号编码，
    /// 直接喂给 `URLComponents` 会被误切为 path。仅对 `@` 之前的裸 `/` 编码为 `%2F`。
    private static func encodeRawSlashInUserinfo(_ url: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return url }
        let afterScheme = url[schemeEnd.upperBound...]
        let tailStart = afterScheme.firstIndex { $0 == "?" || $0 == "#" } ?? afterScheme.endIndex
        let authority = afterScheme[..<tailStart]
        guard let atIdx = authority.lastIndex(of: "@") else { return url }
        let userinfo = authority[..<atIdx]
        guard userinfo.contains("/") else { return url }
        let safeUserinfo = userinfo.replacingOccurrences(of: "/", with: "%2F")
        return String(url[..<schemeEnd.upperBound]) + safeUserinfo + String(url[atIdx...])
    }
}

/// 标准 WireGuard INI 配置文件（`.conf`）解析器。
///
/// 支持 `[Interface]` 与 `[Peer]` 段，覆盖官方客户端、OpenWrt、Mullvad、Proton、
/// Cloudflare WARP 等导出的配置文件与二维码明文。检测到 AmneziaWG 混淆参数时
/// 显式报错，避免静默剥离导致握手超时。
public enum WireGuardConfigParser {
    private static let amneziaKeys: Set<String> = [
        "jc", "jmin", "jmax", "s1", "s2", "h1", "h2", "h3", "h4"
    ]

    /// 启发式判断文本是否为 WireGuard `.conf` 配置（同时包含 `[Interface]` 与 `[Peer]` 段头）。
    public static func isWireGuardConfig(_ text: String) -> Bool {
        var hasInterface = false
        var hasPeer = false
        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces).lowercased()
            if trimmed == "[interface]" { hasInterface = true }
            else if trimmed == "[peer]" { hasPeer = true }
            if hasInterface && hasPeer { return true }
        }
        return false
    }

    /// 解析单个 WireGuard `.conf` 文本为 `Node`。
    /// - Parameters:
    ///   - text: `.conf` 原文
    ///   - defaultName: 配置文件中无 `# Name = ...` 注释时使用的回退名称（如导入文件名）
    public static func parse(_ text: String, defaultName: String? = nil) throws -> Node {
        enum Section { case none, interface, peer, extraPeer }
        var section: Section = .none
        var commentName: String?
        var privateKey: String?
        var publicKey: String?
        var presharedKey: String?
        var endpointRaw: String?
        var mtu: String?
        var keepalive: String?
        var reserved: String?
        var addresses: [String] = []
        var allowedIPs: [String] = []

        for rawLine in text.split(whereSeparator: { $0.isNewline }) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                if commentName == nil, let extracted = extractCommentName(trimmed) {
                    commentName = extracted
                }
                continue
            }
            let lower = trimmed.lowercased()
            if lower == "[interface]" {
                section = .interface
                continue
            }
            if lower == "[peer]" {
                section = (section == .peer || section == .extraPeer) ? .extraPeer : .peer
                continue
            }
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                section = .none
                continue
            }
            guard section == .interface || section == .peer else { continue }
            let cleanLine = stripInlineComment(trimmed)
            guard let eq = cleanLine.firstIndex(of: "=") else { continue }
            let key = cleanLine[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = cleanLine[cleanLine.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }

            if amneziaKeys.contains(key) {
                throw ProxyURLParseError.unsupportedProtocol(name: "AmneziaWG")
            }

            switch (section, key) {
            case (.interface, "privatekey"):
                privateKey = value
            case (.interface, "address"):
                addresses.append(contentsOf: WireGuardParser.splitCSV(value))
            case (.interface, "mtu"):
                mtu = value
            case (.interface, "reserved"), (.peer, "reserved"):
                reserved = WireGuardParser.normalizeReserved(value) ?? value
            case (.peer, "publickey"):
                publicKey = value
            case (.peer, "presharedkey"):
                presharedKey = value
            case (.peer, "allowedips"):
                allowedIPs.append(contentsOf: WireGuardParser.splitCSV(value))
            case (.peer, "endpoint"):
                endpointRaw = value
            case (.peer, "persistentkeepalive"):
                keepalive = value
            default:
                break
            }
        }

        guard let privateKey, !privateKey.isEmpty,
              let publicKey, !publicKey.isEmpty else {
            throw ProxyURLParseError.missingCredential
        }
        guard let endpointRaw, !endpointRaw.isEmpty else {
            throw ProxyURLParseError.missingHost
        }
        let (host, port) = try parseEndpoint(endpointRaw)

        var params: [String: String] = ["publickey": publicKey]
        if let presharedKey, !presharedKey.isEmpty { params["presharedkey"] = presharedKey }
        if !addresses.isEmpty {
            params["address"] = WireGuardParser.deduplicated(addresses).joined(separator: ",")
        }
        if let mtu, !mtu.isEmpty { params["mtu"] = mtu }
        if let keepalive, !keepalive.isEmpty { params["keepalive"] = keepalive }
        if let reserved, !reserved.isEmpty { params["reserved"] = reserved }
        if !allowedIPs.isEmpty {
            params["allowedips"] = WireGuardParser.deduplicated(allowedIPs).joined(separator: ",")
        }

        let trimmedDefault = defaultName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = commentName
            ?? (trimmedDefault?.isEmpty == false ? trimmedDefault! : "\(host):\(port)")
        return Node(
            name: name,
            protocolType: .wireguard,
            host: host,
            port: port,
            password: privateKey,
            parameters: params
        )
    }

    private static func parseEndpoint(_ raw: String) throws -> (host: String, port: Int) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let host: String
        let portStr: String
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { throw ProxyURLParseError.malformedURL }
            host = String(s[s.index(after: s.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
            let tail = s[s.index(after: close)...]
            guard tail.hasPrefix(":") else { throw ProxyURLParseError.missingPort }
            portStr = String(tail.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else {
            guard let colon = s.lastIndex(of: ":") else { throw ProxyURLParseError.missingPort }
            let candidateHost = String(s[..<colon]).trimmingCharacters(in: .whitespaces)
            // 裸 IPv6 含多个冒号且未加方括号，避免误把最后一段当作端口。
            if candidateHost.contains(":") { throw ProxyURLParseError.malformedURL }
            host = candidateHost
            portStr = String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        guard !host.isEmpty else { throw ProxyURLParseError.missingHost }
        guard !portStr.isEmpty else { throw ProxyURLParseError.missingPort }
        guard let port = Int(portStr), (1...65535).contains(port) else {
            throw ProxyURLParseError.invalidPort(portStr)
        }
        return (host, port)
    }

    private static func stripInlineComment(_ line: String) -> String {
        if let idx = line.firstIndex(where: { $0 == "#" || $0 == ";" }) {
            return String(line[..<idx]).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    private static func extractCommentName(_ commentLine: String) -> String? {
        let body = commentLine.drop(while: { $0 == "#" || $0 == ";" || $0 == " " || $0 == "\t" })
        let lower = body.lowercased()
        guard lower.hasPrefix("name") else { return nil }
        let after = body.dropFirst(4).trimmingCharacters(in: .whitespaces)
        guard after.hasPrefix("=") || after.hasPrefix(":") else { return nil }
        let name = after.dropFirst().trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
