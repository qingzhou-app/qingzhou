import Foundation

/// Shared long-connection policy, TCP socket keepalive, and Layer-7 transport keepalive
/// settings for xray-core configs (`XrayConfigComposer`, `SplitExitPlan`, and `PingConfigBuilder`),
/// preventing NAT, reverse-proxy (`Nginx`/`CDN`), and idle stream drops on long-lived connections.
enum XrayLongConnectionOptions {
    static let tcpKeepAliveIdle = 15
    static let tcpKeepAliveInterval = 15
    /// Matches xray-core's gRPC server default `EnforcementPolicy.MinTime` (5m = 300s, `maxPingStrikes = 2`).
    /// Values < 300s trigger server `GOAWAY: ENHANCE_YOUR_CALM ("too_many_pings")` after 3 consecutive pings
    /// during idle stretches; Layer-4 TCP keepalive (15s/15s) keeps intermediate transit NATs alive below HTTP/2.
    static let grpcIdleTimeout = 300
    static let grpcHealthCheckTimeout = 20
    static let wsHeartbeatPeriod = 20
    static let wireGuardDefaultKeepAlive = 25
    static let handshakeTimeout = 10
    static let connIdleTimeout = 300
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

    /// Merges TCP socket keepalive fields into `streamSettings.sockopt` and backfills
    /// Layer-7 transport keepalives (`grpcSettings` / `wsSettings`) for TCP-capable outbounds,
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

        if let network = (stream["network"] as? String)?.lowercased() {
            switch network {
            case "grpc", "gun":
                var grpc = (stream["grpcSettings"] as? [String: Any]) ?? [:]
                if ((grpc["idle_timeout"] as? Int) ?? 0) <= 0 {
                    grpc["idle_timeout"] = grpcIdleTimeout
                }
                if ((grpc["health_check_timeout"] as? Int) ?? 0) <= 0 {
                    grpc["health_check_timeout"] = grpcHealthCheckTimeout
                }
                stream["grpcSettings"] = grpc
            case "ws", "websocket":
                var ws = (stream["wsSettings"] as? [String: Any]) ?? [:]
                if ws["heartbeatPeriod"] == nil {
                    ws["heartbeatPeriod"] = wsHeartbeatPeriod
                }
                stream["wsSettings"] = ws
            default:
                break
            }
        }

        out["streamSettings"] = stream
        return out
    }
}
