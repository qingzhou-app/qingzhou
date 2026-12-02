import Foundation
import QingzhouCore

/// 构建临时 `pingNode` 测速实例的最小 xray 配置，按需串联跳板（`hop`）与 root 中继（`relay`）。
public enum PingConfigBuilder {
    public static func makeConfigDict(
        node: Node,
        socksPort: Int,
        hopNode: Node? = nil,
        guardRelay: SplitExitPlan.RelayEndpoint? = nil
    ) throws -> [String: Any] {
        var primary = try NodeConverter.toOutboundDict(node)
        primary["tag"] = "proxy"
        primary = XrayLongConnectionOptions.attachTCPKeepalive(to: primary)

        var outbounds: [[String: Any]] = []
        if let hopNode, hopNode.identityFingerprint != node.identityFingerprint {
            primary = SplitExitPlan.attachDialerProxy(SplitExitPlan.Tag.hop, to: primary)
            var hop = try NodeConverter.toOutboundDict(hopNode)
            hop["tag"] = SplitExitPlan.Tag.hop
            if guardRelay != nil {
                hop = SplitExitPlan.attachDialerProxy(SplitExitPlan.Tag.relay, to: hop)
                hop = SplitExitPlan.stripUDPHop(from: hop)
            }
            hop = XrayLongConnectionOptions.attachTCPKeepalive(to: hop)
            outbounds = [primary, hop]
            if let guardRelay {
                outbounds.append(SplitExitPlan.relayOutbound(for: guardRelay))
            }
        } else {
            if guardRelay != nil {
                primary = SplitExitPlan.attachDialerProxy(SplitExitPlan.Tag.relay, to: primary)
                primary = SplitExitPlan.stripUDPHop(from: primary)
            }
            outbounds = [primary]
            if let guardRelay {
                outbounds.append(SplitExitPlan.relayOutbound(for: guardRelay))
            }
        }

        return [
            "log": ["loglevel": "warning"],
            "inbounds": [[
                "tag": "ping-in",
                "protocol": "socks",
                "listen": "127.0.0.1",
                "port": socksPort,
                "settings": ["udp": false] as [String: Any]
            ] as [String: Any]],
            "outbounds": outbounds
        ]
    }

    public static func makeConfigJSON(
        node: Node,
        socksPort: Int,
        hopNode: Node? = nil,
        guardRelay: SplitExitPlan.RelayEndpoint? = nil
    ) throws -> String {
        let dict = try makeConfigDict(node: node, socksPort: socksPort, hopNode: hopNode, guardRelay: guardRelay)
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
