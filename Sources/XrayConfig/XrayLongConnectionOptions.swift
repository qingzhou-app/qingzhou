import Foundation

/// Shared long-connection policy and TCP socket keepalive settings for xray-core configs
/// (`XrayConfigComposer` and `SplitExitPlan`), preventing 60-second NAT/xray idle drops on
/// streaming connections.
enum XrayLongConnectionOptions {
    static let tcpKeepAliveIdle = 15
    static let tcpKeepAliveInterval = 15
    static let handshakeTimeout = 10
    static let connIdleTimeout = 600
    static let uplinkOnlyTimeout = 5
    static let downlinkOnlyTimeout = 10

    private static let udpOnlyProtocols: Set<String> = ["hysteria", "hysteria2", "wireguard"]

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

    /// Merges TCP keepalive fields into `streamSettings.sockopt` for TCP-capable outbounds,
    /// preserving all existing sockopt keys (such as `dialerProxy` or `happyEyeballs`).
    static func attachTCPKeepalive(to outbound: [String: Any]) -> [String: Any] {
        if let proto = outbound["protocol"] as? String,
           udpOnlyProtocols.contains(proto.lowercased()) {
            return outbound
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
}
