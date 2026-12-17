import Foundation
import QingzhouCore

/// 将 Swift `Node`（`protocolType == .wireguard`）转为 xray-core 原生 WireGuard 出站 JSON。
///
/// 关键约束（对应打包的 xray-core v26.6.27 `infra/conf/wireguard.go`）：
/// - 强制写入 `"noKernelTun": true`：iOS/macOS 沙箱内的 `NEPacketTunnelProvider` 禁止打开
///   内核 TUN，必须走 xray-core 内置用户态 `gVisor` TCP/IP 协议栈。
/// - `secretKey` / `publicKey` / `preSharedKey` 必须是 32 字节 X25519 密钥；兼容无 padding 或
///   URL-safe Base64，统一归一化为标准 44 字符 Base64。
/// - `reserved`（Cloudflare WARP 保留头）须为空或恰好 3 字节（`0...255`）。
/// - `mtu` 未显式指定时默认 `1280`（IPv6 最小 MTU，蜂窝网/PPPoE/多跳下最不易分片卡顿）。
enum WireGuardConverter {
    static let defaultMTU = 1280
    static let defaultAddress = ["10.0.0.1/32"]
    static let defaultKeepAlive = XrayLongConnectionOptions.wireGuardDefaultKeepAlive

    private static let allowedDomainStrategies: Set<String> = [
        "AsIs", "ForceIP", "ForceIPv4", "ForceIPv6", "ForceIPv4v6", "ForceIPv6v4"
    ]

    static func toOutbound(_ node: Node) throws -> [String: Any] {
        guard let rawSecret = node.password?.trimmingCharacters(in: .whitespaces), !rawSecret.isEmpty else {
            throw NodeConverterError.missingSecretKey
        }
        let secretKey = try normalizeKey(rawSecret, field: "secretKey")

        let p = node.parameters
        guard let rawPub = (p["publickey"] ?? p["publicKey"] ?? p["public-key"] ?? p["pbk"])?
            .trimmingCharacters(in: .whitespaces),
              !rawPub.isEmpty else {
            throw NodeConverterError.missingPublicKey
        }
        let publicKey = try normalizeKey(rawPub, field: "publicKey")

        let host = node.host.trimmingCharacters(in: .whitespaces)
        let endpoint: String
        if host.contains(":"), !host.hasPrefix("[") {
            endpoint = "[\(host)]:\(node.port)"
        } else {
            endpoint = "\(host):\(node.port)"
        }

        var peer: [String: Any] = [
            "publicKey": publicKey,
            "endpoint": endpoint
        ]
        if let rawPsk = (p["presharedkey"] ?? p["preSharedKey"] ?? p["pre-shared-key"] ?? p["psk"])?
            .trimmingCharacters(in: .whitespaces),
           !rawPsk.isEmpty {
            peer["preSharedKey"] = try normalizeKey(rawPsk, field: "preSharedKey")
        }
        if let rawKeepAlive = (p["keepalive"] ?? p["keepAlive"] ?? p["persistent-keepalive"])?
            .trimmingCharacters(in: .whitespaces),
           !rawKeepAlive.isEmpty {
            if let ka = Int(rawKeepAlive), (1...65535).contains(ka) {
                peer["keepAlive"] = ka
            }
            // 显式传 "0" 表示关闭保活，不写 peer.keepAlive
        } else {
            peer["keepAlive"] = defaultKeepAlive
        }
        if let rawAllowed = p["allowedips"] ?? p["allowedIPs"] ?? p["allowed-ips"] {
            let ips = rawAllowed.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if !ips.isEmpty {
                peer["allowedIPs"] = ips
            }
        }

        let addresses: [String]
        if let rawAddr = p["address"] ?? p["addresses"] ?? p["ip"] {
            let parsed = rawAddr.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            addresses = parsed.isEmpty ? defaultAddress : parsed
        } else {
            addresses = defaultAddress
        }

        let mtu: Int
        if let rawMTU = p["mtu"]?.trimmingCharacters(in: .whitespaces),
           let parsedMTU = Int(rawMTU), (576...9000).contains(parsedMTU) {
            mtu = parsedMTU
        } else {
            mtu = defaultMTU
        }

        var settings: [String: Any] = [
            "secretKey": secretKey,
            "address": addresses,
            "peers": [peer],
            "mtu": mtu,
            "noKernelTun": true
        ]

        if let rawReserved = p["reserved"]?.trimmingCharacters(in: .whitespaces), !rawReserved.isEmpty {
            settings["reserved"] = try parseReserved(rawReserved)
        }
        if let ds = p["domainStrategy"]?.trimmingCharacters(in: .whitespaces),
           allowedDomainStrategies.contains(ds) {
            settings["domainStrategy"] = ds
        }

        return [
            "protocol": "wireguard",
            "settings": settings
        ]
    }

    private static func normalizeKey(_ raw: String, field: String) throws -> String {
        guard let data = decodeBase64(raw), data.count == 32 else {
            throw NodeConverterError.invalidKey(field)
        }
        return data.base64EncodedString()
    }

    private static func parseReserved(_ raw: String) throws -> [Int] {
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if stripped.contains(",") {
            let parts = stripped.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 else { throw NodeConverterError.invalidReserved(raw) }
            var out: [Int] = []
            for part in parts {
                guard let v = Int(part), (0...255).contains(v) else {
                    throw NodeConverterError.invalidReserved(raw)
                }
                out.append(v)
            }
            return out
        }
        if let data = decodeBase64(stripped), data.count == 3 {
            return data.map { Int($0) }
        }
        throw NodeConverterError.invalidReserved(raw)
    }

    private static func decodeBase64(_ raw: String) -> Data? {
        var s = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem == 2 { s += "==" }
        else if rem == 3 { s += "=" }
        else if rem == 1 { return nil }
        return Data(base64Encoded: s)
    }
}
