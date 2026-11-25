import Foundation

/// Shared long-connection policy and transport keepalive settings for xray-core configs
/// (`XrayConfigComposer` and `SplitExitPlan`), preventing NAT / proxy / QUIC idle drops on
/// streaming connections.
enum XrayLongConnectionOptions {
    static let tcpKeepAliveIdle = 15
    static let tcpKeepAliveInterval = 15
    static let quicKeepAlivePeriod = 15
    static let quicMaxIdleTimeout = 120
    static let handshakeTimeout = 10
    static let connIdleTimeout = 600
    static let uplinkOnlyTimeout = 5
    static let downlinkOnlyTimeout = 10

    private static let quicProtocols: Set<String> = ["hysteria", "hysteria2"]

    /// Builds xray-core's top-level `policy` section, always setting `levels["0"]`
    /// long-connection timeouts and optionally enabling outbound stats collection.
    static func policy(includeSystemStats: Bool) -> [String: Any] {
        var policy: [String: Any] = [
            "levels": [
                "0": [
                    "handshake": handshakeTimeout,
                    "connIdle": connIdleTimeout,
                    "uplinkOnly": uplinkOnlyTimeout,
                    "downlinkOnly": downlinkOnlyTimeout,
                ] as [String: Any]
            ] as [String: Any]
        ]
        if includeSystemStats {
            policy["system"] = [
                "statsOutboundUplink": true,
                "statsOutboundDownlink": true,
            ] as [String: Any]
        }
        return policy
    }

    /// Attaches transport keepalive options to an outbound:
    /// - For Hysteria2 (`hysteria` / `hysteria2`), populates `finalmask.quicParams`
    ///   (`keepAlivePeriod = 15`, `maxIdleTimeout = 120`) without mutating TCP `sockopt`.
    /// - For TCP-capable outbounds, merges `tcpKeepAliveIdle = 15` and
    ///   `tcpKeepAliveInterval = 15` into `streamSettings.sockopt`, preserving existing keys.
    static func attachKeepalive(to outbound: [String: Any]) -> [String: Any] {
        if let proto = outbound["protocol"] as? String,
           quicProtocols.contains(proto.lowercased()) {
            return attachQUICKeepalive(to: outbound)
        }
        var out = outbound
        var stream = (out["streamSettings"] as? [String: Any]) ?? [:]
        var sockopt = (stream["sockopt"] as? [String: Any]) ?? [:]
        if sockopt["tcpKeepAliveIdle"] == nil {
            sockopt["tcpKeepAliveIdle"] = tcpKeepAliveIdle
        }
        if sockopt["tcpKeepAliveInterval"] == nil {
            sockopt["tcpKeepAliveInterval"] = tcpKeepAliveInterval
        }
        stream["sockopt"] = sockopt
        out["streamSettings"] = stream
        return out
    }

    private static func attachQUICKeepalive(to outbound: [String: Any]) -> [String: Any] {
        var out = outbound
        var stream = (out["streamSettings"] as? [String: Any]) ?? [:]
        var finalmask = (stream["finalmask"] as? [String: Any]) ?? [:]
        var quicParams = (finalmask["quicParams"] as? [String: Any]) ?? [:]
        if quicParams["keepAlivePeriod"] == nil {
            quicParams["keepAlivePeriod"] = quicKeepAlivePeriod
        }
        if quicParams["maxIdleTimeout"] == nil {
            quicParams["maxIdleTimeout"] = quicMaxIdleTimeout
        }
        finalmask["quicParams"] = quicParams
        stream["finalmask"] = finalmask
        out["streamSettings"] = stream
        return out
    }
}
