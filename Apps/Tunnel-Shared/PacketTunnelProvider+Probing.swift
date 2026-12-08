import Foundation
import QingzhouCore
import XrayConfig
import XrayCore

extension PacketTunnelProvider {
    // MARK: - 经代理延迟（pingNode）/ 配置预检（testNode）—— probeQueue 上串行跑

    /// 「经代理延迟」：给节点起一个临时 xray 实例（socks inbound + 该节点 outbound），
    /// 真实走节点发一次 HTTP HEAD，返回全链路毫秒数。
    /// 与主 App 的直连 TCP 探测是两个维度 —— 这里量的是「本机→节点→目标」代理链路。
    /// probeQueue 串行保证同一时刻至多一个临时实例（NE 50MB 内存预算）。
    func performPing(nodeJSON: String, url: String, timeoutSeconds: Int) -> Result<Int, Swift.Error> {
        // 内存余量护栏：iOS 上 footprint 已逼近 jetsam 线时拒绝再起临时实例 ——
        // 测个延迟把隧道整个搞断划不来。macOS 无硬上限（platformLimitBytes = 0），不拦。
        if MemoryFootprint.platformLimitBytes > 0,
           let fp = MemoryFootprint.currentFootprint(),
           fp > 38 * 1024 * 1024 {
            return .failure(ProxyProbeError(kind: .resourceLimited,
                message: "扩展内存余量不足，暂缓经代理测速"))
        }
        guard let target = URL(string: url), ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
              target.host != nil else {
            return .failure(ProxyProbeError(kind: .invalidTarget, message: "探测目标无效"))
        }
        var stage = ProxyProbeFailure.invalidConfiguration
        do {
            guard let data = nodeJSON.data(using: .utf8) else {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1006,
                              userInfo: [NSLocalizedDescriptionKey: "nodeJSON 为空"])
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let node = try decoder.decode(Node.self, from: data)
            let splitExit = splitExitNodes.withLock { $0 }
            let relay = guardRelay.withLock { $0 }
            let hopForPing: Node? = if let splitExit,
                node.id == splitExit.exit.id || node.identityFingerprint == splitExit.exit.identityFingerprint {
                splitExit.hop
            } else {
                nil
            }
            stage = .resourceLimited
            guard let port = try XrayCore.getFreePorts(1).first else {
                throw NSError(domain: "com.sbraveyoung.qingzhou.tunnel", code: 1007,
                              userInfo: [NSLocalizedDescriptionKey: "拿不到空闲端口"])
            }
            stage = .invalidConfiguration
            let configJSON = try PingConfigBuilder.makeConfigJSON(
                node: node,
                socksPort: port,
                hopNode: hopForPing,
                guardRelay: relay
            )
            // LibXray 目前未分拆启动/请求错误，不能进一步归因为凭据、出口或目标故障。
            stage = .probeFailed
            let ms = try XrayCore.ping(
                configJSON: configJSON,
                socksPort: port,
                url: url,
                timeoutSeconds: timeoutSeconds,
                datDir: activeGeoDir ?? ""
            )
            return .success(ms)
        } catch {
            return .failure(ProxyProbeError(kind: stage, message: error.localizedDescription))
        }
    }

    /// 配置预检：用与真实连接**完全相同**的 compose 产物（同 mode / 用户规则 / geo 数据）
    /// 走一遍 xray 的配置解析 + 组件构建，把 xray-core 原生错误文本带回主 App。
    /// 不写 access log（会清空在跑会话的日志）、不配 metrics（预检无需统计）。
    func performTest(
        nodeJSON: String,
        shareLink: String,
        mode: ProxyMode,
        userRules: [Rule],
        blockQUICOverride: Bool? = nil,
        splitExitOverride: Bool? = nil,
        exitNodeJSON: String = "",
        hopNodeJSON: String = "",
        guardRelayJSON: String = "",
        splitExitPolicyGroupsJSON: String = "",
        bypassTailscaleControlOverride: Bool? = nil
    ) -> Swift.Error? {
        let geo = resolveGeoData()
        let effectiveBlockQUIC = blockQUICOverride ?? self.blockQUIC
        let effectiveBypassTailscaleControl = bypassTailscaleControlOverride ?? self.bypassTailscaleControl
        do {
            // 当控制消息显式指明目标 splitExit 开关时，严格按目标负载构建预检配置，
            // 绝不复用旧会话遗留的 splitExitNodes / guardRelay / policyGroups / blockQUIC。
            if splitExitOverride == true {
                let plan = try SplitExitPlan.fromPayload(
                    exitNodeJSON: exitNodeJSON,
                    hopNodeJSON: hopNodeJSON,
                    guardRelayJSON: guardRelayJSON,
                    policyGroupsJSON: splitExitPolicyGroupsJSON,
                    lists: loadSplitExitLists(),
                    blockQUIC: effectiveBlockQUIC,
                    bypassTailscaleControl: effectiveBypassTailscaleControl
                )
                let xrayJSON = try plan.composeJSON(accessLogPath: nil, tunInterfaceName: "utun9")
                try XrayCore.testConfig(configJSON: xrayJSON, datDir: geo.dir)
                return nil
            }
            if splitExitOverride == nil, let splitExit = splitExitNodes.withLock({ $0 }) {
                let plan = SplitExitPlan(
                    exitNode: splitExit.exit,
                    hopNode: splitExit.hop,
                    lists: loadSplitExitLists(),
                    blockQUIC: effectiveBlockQUIC,
                    relay: guardRelay.withLock { $0 },
                    policyGroups: splitExitPolicyGroups.withLock { $0 },
                    bypassTailscaleControl: effectiveBypassTailscaleControl
                )
                let xrayJSON = try plan.composeJSON(accessLogPath: nil, tunInterfaceName: "utun9")
                try XrayCore.testConfig(configJSON: xrayJSON, datDir: geo.dir)
                return nil
            }
            let outboundsJSON = mode == .direct ? "{}" : try resolveOutboundsJSON(nodeJSON: nodeJSON, shareLink: shareLink)
            let xrayJSON = try XrayConfigComposer.compose(
                outboundsJSON: outboundsJSON,
                mode: mode,
                accessLogPath: nil,
                userRules: userRules,
                hasFullGeoIP: geo.isFull,
                // 预检没有 TUN fd，TestXray 会严格校验接口名 —— 必须传合法的 utunN，
                // 否则 xray 报「interface name must be utunN」把好配置误判成无效、中止热切换。
                tunInterfaceName: "utun9",
                // 预检要与真实连接**完全相同**的产物：blockQUIC 与 bypassTailscaleControl 也带上，否则预检配置和实跑不一致。
                blockQUIC: effectiveBlockQUIC,
                bypassTailscaleControl: effectiveBypassTailscaleControl
            )
            try XrayCore.testConfig(configJSON: xrayJSON, datDir: geo.dir)
            return nil
        } catch {
            return error
        }
    }
}
