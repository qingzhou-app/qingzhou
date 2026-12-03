import SwiftUI
import QingzhouCore

/// Semantic role for each node and edge inside the real-time traffic DAG diagram.
enum TrafficDAGNodeRole: String, Equatable, Sendable {
    case localIngress
    case router
    case guardRelay
    case hopNode
    case exitNode
    case proxyNode
    case directEgress
    case rejectSink
}

/// Topological node displayed inside `TrafficDAGView`.
struct TrafficDAGNode: Identifiable, Equatable, Sendable {
    let id: String
    let role: TrafficDAGNodeRole
    let column: Int
    let row: Int
    let title: String
    let subtitle: String
    let exitIP: String?
    let detailText: String?
    let badge: String?
    let bytes: Int64
    let connectionCount: Int
    let latencyMs: Int?
    let isActive: Bool
    let isWarning: Bool

    init(
        id: String,
        role: TrafficDAGNodeRole,
        column: Int,
        row: Int,
        title: String,
        subtitle: String,
        exitIP: String? = nil,
        detailText: String?,
        badge: String?,
        bytes: Int64,
        connectionCount: Int,
        latencyMs: Int?,
        isActive: Bool,
        isWarning: Bool = false
    ) {
        self.id = id
        self.role = role
        self.column = column
        self.row = row
        self.title = title
        self.subtitle = subtitle
        self.exitIP = exitIP
        self.detailText = detailText
        self.badge = badge
        self.bytes = bytes
        self.connectionCount = connectionCount
        self.latencyMs = latencyMs
        self.isActive = isActive
        self.isWarning = isWarning
    }
}

/// Directed edge connecting two nodes (`from.column < to.column`) with flow intensity weight.
struct TrafficDAGEdge: Identifiable, Equatable, Sendable {
    let id: String
    let fromID: String
    let toID: String
    let role: TrafficDAGNodeRole
    let label: String?
    let weight: Double
    let isFlowing: Bool
}

/// Pure, side-effect-free DAG topology + deterministic bounds layout engine.
struct TrafficDAGModel: Equatable, Sendable {
    let columnCount: Int
    let nodes: [TrafficDAGNode]
    let edges: [TrafficDAGEdge]

    static func build(
        isVPNRunning: Bool,
        proxyMode: ProxyMode,
        isSplitExitLocked: Bool,
        splitExitPair: (exit: Node, hop: Node)?,
        guardRelayEnabled: Bool,
        hasHopPolicyGroup: Bool,
        appliedConfig: AppliedTunnelConfiguration?,
        currentNode: Node?,
        runningNode: Node?,
        directIP: PublicIPInfo?,
        proxyIP: PublicIPInfo?,
        trafficLatest: TrafficStats?,
        outboundStats: XrayOutboundStats?,
        connections: [Connection],
        isDirectLookupSuppressed: Bool = false,
        directIPFailed: Bool = false,
        isRefreshingIP: Bool = false
    ) -> TrafficDAGModel {
        let outbounds = outboundStats?.outbounds ?? [:]
        let exitBytes = outbounds["exit"]?.totalBytes ?? 0
        let hopBytes = outbounds["hop"]?.totalBytes ?? 0
        let proxyBytes = outbounds["proxy"]?.totalBytes ?? 0
        let directBytes = outbounds["direct"]?.totalBytes ?? 0
        let rejectBytes = outbounds["reject"]?.totalBytes ?? 0
        let relayRawBytes = outbounds["relay"]?.totalBytes ?? 0

        let directConns = connections.filter { $0.route == "DIRECT" }.count
        let rejectConns = connections.filter { $0.route == "REJECT" }.count
        let proxyConns = connections.filter { $0.route != "DIRECT" && $0.route != "REJECT" }.count
        let totalConns = connections.count

        let sessionTotalBytes: Int64 = trafficLatest.map { $0.uploadBytes + $0.downloadBytes } ?? 0
        let localRateOrState: String = {
            if let trafficLatest, isVPNRunning {
                let totalSpeed = trafficLatest.downloadSpeedBps + trafficLatest.uploadSpeedBps
                if totalSpeed > 0 { return ByteFormatter.speed(totalSpeed) }
            }
            return isVPNRunning ? L("运行中") : L("待机")
        }()

        func directNodeCopy(defaultDetail: String?) -> (subtitle: String, detail: String?) {
            if let directIP {
                return (directIP.ip, formattedLocation(directIP) ?? defaultDetail)
            }
            if isDirectLookupSuppressed {
                return (L("物理直连"), L("防泄露保护已跳过直连 IP 探测"))
            }
            if directIPFailed {
                return (L("探测受限"), L("直连 IP 查询超时或受限"))
            }
            if isRefreshingIP {
                return (L("查询中…"), defaultDetail)
            }
            return (L("尚未获取"), defaultDetail)
        }

        // Helpers to derive weight & concise edge labels strictly from observed counters.
        func branchStats(
            bytes: Int64,
            totalBytes: Int64,
            conns: Int,
            idleWeight: Double
        ) -> (weight: Double, label: String?, hasFlow: Bool) {
            if totalBytes > 0 {
                let share = Double(max(0, bytes)) / Double(totalBytes)
                let label: String? = bytes > 0 ? "\(Int((share * 100).rounded()))%" : nil
                return (min(1.0, max(0.08, share)), label, bytes > 0)
            }
            if totalConns > 0 {
                let share = Double(max(0, conns)) / Double(totalConns)
                let label: String? = conns > 0 ? L("\(conns) 条") : nil
                return (min(1.0, max(0.08, share)), label, conns > 0)
            }
            return (idleWeight, nil, idleWeight >= 0.30)
        }

        // Topology 1 & 2: Split-Exit active pair
        if isSplitExitLocked, let pair = splitExitPair {
            let overseasBytes = exitBytes + hopBytes
            let trackedBytes = overseasBytes + directBytes + rejectBytes
            let nonRejectedBytes = overseasBytes + directBytes
            let showHopDirect = hasHopPolicyGroup || hopBytes > 0
            let relayBytes = max(relayRawBytes, nonRejectedBytes)

            let localNode = TrafficDAGNode(
                id: "local",
                role: .localIngress,
                column: 0,
                row: 0,
                title: L("本机 TUN"),
                subtitle: localRateOrState,
                detailText: sessionTotalBytes > 0 ? "\(L("会话累计")) \(ByteFormatter.format(sessionTotalBytes))" : nil,
                badge: isVPNRunning ? "TUN" : nil,
                bytes: sessionTotalBytes > 0 ? sessionTotalBytes : trackedBytes,
                connectionCount: totalConns,
                latencyMs: nil,
                isActive: isVPNRunning
            )

            let routerNode = TrafficDAGNode(
                id: "router",
                role: .router,
                column: 1,
                row: 0,
                title: L("规则引擎"),
                subtitle: L("分流决策"),
                detailText: L("策略组 · geolocation-!cn · 国内名单"),
                badge: nil,
                bytes: trackedBytes,
                connectionCount: totalConns,
                latencyMs: nil,
                isActive: isVPNRunning
            )

            let hopColumn = guardRelayEnabled ? 3 : 2
            let exitColumn = hopColumn + 1

            let hopNode = TrafficDAGNode(
                id: "hop",
                role: .hopNode,
                column: hopColumn,
                row: 0,
                title: L("跳板节点"),
                subtitle: pair.hop.name,
                detailText: "\(pair.hop.host):\(pair.hop.port)",
                badge: pair.hop.protocolType.rawValue.uppercased(),
                bytes: overseasBytes,
                connectionCount: proxyConns,
                latencyMs: pair.hop.lastLatencyMs,
                isActive: isVPNRunning
            )

            let directCopy = directNodeCopy(defaultDetail: L("国内直连免代理"))
            let directWarning = directIP == nil && !isDirectLookupSuppressed && directIPFailed
            let directNode = TrafficDAGNode(
                id: "direct",
                role: .directEgress,
                column: hopColumn,
                row: 1,
                title: L("国内直连"),
                subtitle: directCopy.subtitle,
                detailText: directCopy.detail,
                badge: directIP?.countryCode?.uppercased(),
                bytes: directBytes,
                connectionCount: directConns,
                latencyMs: nil,
                isActive: isVPNRunning && (directBytes > 0 || directConns > 0),
                isWarning: directWarning
            )

            let rejectNode = TrafficDAGNode(
                id: "reject",
                role: .rejectSink,
                column: guardRelayEnabled ? 2 : hopColumn,
                row: guardRelayEnabled ? 1 : 2,
                title: L("拒绝拦截"),
                subtitle: rejectConns > 0 ? L("\(rejectConns) 条已拦截") : L("QUIC / 阻断"),
                detailText: L("黑洞丢弃（UDP 443 QUIC 与策略拒绝）"),
                badge: "BLOCK",
                bytes: rejectBytes,
                connectionCount: rejectConns,
                latencyMs: nil,
                isActive: rejectBytes > 0 || rejectConns > 0
            )

            let exitSubtitle = isVPNRunning ? (proxyIP?.ip ?? pair.exit.name) : pair.exit.name
            let exitDetail: String? = isVPNRunning
                ? (formattedLocation(proxyIP).map { "\(pair.exit.name) · \($0)" } ?? "\(pair.exit.host):\(pair.exit.port)")
                : L("未连接（启动后验证）")
            let exitProto = pair.exit.protocolType.rawValue.uppercased()
            let exitNode = TrafficDAGNode(
                id: "exit",
                role: .exitNode,
                column: exitColumn,
                row: 0,
                title: L("海外出口"),
                subtitle: exitSubtitle,
                detailText: exitDetail,
                badge: isVPNRunning ? (proxyIP?.countryCode?.uppercased() ?? exitProto) : exitProto,
                bytes: exitBytes,
                connectionCount: proxyConns,
                latencyMs: pair.exit.lastLatencyMs,
                isActive: isVPNRunning
            )

            var nodes: [TrafficDAGNode] = [localNode, routerNode]
            if guardRelayEnabled {
                let relayNode = TrafficDAGNode(
                    id: "relay",
                    role: .guardRelay,
                    column: 2,
                    row: 0,
                    title: L("Root 中继"),
                    subtitle: "127.0.0.1",
                    detailText: L("经 root 中继出网（pf 防泄露放行）"),
                    badge: "PF",
                    bytes: relayBytes,
                    connectionCount: proxyConns + directConns,
                    latencyMs: nil,
                    isActive: isVPNRunning
                )
                nodes.append(relayNode)
            }
            nodes.append(contentsOf: [rejectNode, hopNode, directNode, exitNode])

            if showHopDirect {
                nodes.append(TrafficDAGNode(
                    id: "hopDirect",
                    role: .hopNode,
                    column: exitColumn,
                    row: 1,
                    title: L("策略直出"),
                    subtitle: pair.hop.name,
                    detailText: L("跳板策略组直出（绕过住宅出口）"),
                    badge: pair.hop.protocolType.rawValue.uppercased(),
                    bytes: hopBytes,
                    connectionCount: 0,
                    latencyMs: pair.hop.lastLatencyMs,
                    isActive: isVPNRunning && hopBytes > 0
                ))
            }

            let relayStats = branchStats(bytes: nonRejectedBytes, totalBytes: trackedBytes, conns: proxyConns + directConns, idleWeight: 0.85)
            let overseasStats = branchStats(bytes: overseasBytes, totalBytes: trackedBytes, conns: proxyConns, idleWeight: 0.60)
            let exitStats = branchStats(bytes: exitBytes, totalBytes: max(overseasBytes, trackedBytes), conns: proxyConns, idleWeight: 0.58)
            let directStats = branchStats(bytes: directBytes, totalBytes: trackedBytes, conns: directConns, idleWeight: 0.35)
            let rejectStats = branchStats(bytes: rejectBytes, totalBytes: trackedBytes, conns: rejectConns, idleWeight: 0.14)

            var edges: [TrafficDAGEdge] = [
                TrafficDAGEdge(
                    id: "local->router",
                    fromID: "local",
                    toID: "router",
                    role: .localIngress,
                    label: nil,
                    weight: 0.90,
                    isFlowing: isVPNRunning
                )
            ]

            let hubID = guardRelayEnabled ? "relay" : "router"
            if guardRelayEnabled {
                edges.append(TrafficDAGEdge(
                    id: "router->relay",
                    fromID: "router",
                    toID: "relay",
                    role: .guardRelay,
                    label: relayStats.label,
                    weight: relayStats.weight,
                    isFlowing: isVPNRunning && relayStats.hasFlow
                ))
            }

            edges.append(contentsOf: [
                TrafficDAGEdge(
                    id: "router->reject",
                    fromID: "router",
                    toID: "reject",
                    role: .rejectSink,
                    label: rejectStats.label,
                    weight: rejectStats.weight,
                    isFlowing: isVPNRunning && (rejectBytes > 0 || rejectConns > 0)
                ),
                TrafficDAGEdge(
                    id: "\(hubID)->hop",
                    fromID: hubID,
                    toID: "hop",
                    role: .hopNode,
                    label: overseasStats.label,
                    weight: overseasStats.weight,
                    isFlowing: isVPNRunning && overseasStats.hasFlow
                ),
                TrafficDAGEdge(
                    id: "\(hubID)->direct",
                    fromID: hubID,
                    toID: "direct",
                    role: .directEgress,
                    label: directStats.label,
                    weight: directStats.weight,
                    isFlowing: isVPNRunning && directStats.hasFlow
                ),
                TrafficDAGEdge(
                    id: "hop->exit",
                    fromID: "hop",
                    toID: "exit",
                    role: .exitNode,
                    label: exitStats.label,
                    weight: exitStats.weight,
                    isFlowing: isVPNRunning && exitStats.hasFlow
                )
            ])

            if showHopDirect {
                let hopOnlyStats = branchStats(bytes: hopBytes, totalBytes: max(overseasBytes, trackedBytes), conns: 0, idleWeight: 0.25)
                edges.append(TrafficDAGEdge(
                    id: "hop->hopDirect",
                    fromID: "hop",
                    toID: "hopDirect",
                    role: .hopNode,
                    label: hopOnlyStats.label,
                    weight: hopOnlyStats.weight,
                    isFlowing: isVPNRunning && hopBytes > 0
                ))
            }

            return TrafficDAGModel(columnCount: exitColumn + 1, nodes: nodes, edges: edges)
        }

        // Topology 3: Standard proxy running (.rule / .global)
        if !isSplitExitLocked, isVPNRunning, appliedConfig?.mode != .direct {
            let activeNode = runningNode ?? currentNode
            let nodeName = appliedConfig?.nodeName ?? activeNode?.name ?? L("正在确认实际连接")
            let protoTag = (appliedConfig?.protocolType ?? activeNode?.protocolType)?.rawValue.uppercased()
            let overseasBytes = proxyBytes + exitBytes + hopBytes
            let effectiveMode = appliedConfig?.mode ?? proxyMode
            let includeDirect = effectiveMode == .rule
            let includeReject = rejectBytes > 0 || rejectConns > 0 || (appliedConfig?.blockQUIC == true)
            let trackedBytes = overseasBytes + (includeDirect ? directBytes : 0) + (includeReject ? rejectBytes : 0)

            let localNode = TrafficDAGNode(
                id: "local",
                role: .localIngress,
                column: 0,
                row: 0,
                title: L("本机 TUN"),
                subtitle: localRateOrState,
                detailText: sessionTotalBytes > 0 ? "\(L("会话累计")) \(ByteFormatter.format(sessionTotalBytes))" : nil,
                badge: "TUN",
                bytes: sessionTotalBytes > 0 ? sessionTotalBytes : trackedBytes,
                connectionCount: totalConns,
                latencyMs: nil,
                isActive: true
            )

            let routerNode = TrafficDAGNode(
                id: "router",
                role: .router,
                column: 1,
                row: 0,
                title: effectiveMode == .global ? L("全局路由") : L("规则引擎"),
                subtitle: effectiveMode == .global ? L("全部代理") : L("自动分流"),
                detailText: effectiveMode == .global ? L("全部流量转发至当前代理节点") : L("按域名 / GeoSite / CIDR 自动分流"),
                badge: nil,
                bytes: trackedBytes,
                connectionCount: totalConns,
                latencyMs: nil,
                isActive: true
            )

            let detailParts: [String] = [
                proxyIP?.ip,
                formattedLocation(proxyIP),
                protoTag,
                activeNode.map { "\($0.host):\($0.port)" }
            ].compactMap { part -> String? in
                guard let part, !part.isEmpty else { return nil }
                return part
            }

            let proxyNode = TrafficDAGNode(
                id: "proxy",
                role: .proxyNode,
                column: 2,
                row: 0,
                title: L("代理节点"),
                subtitle: nodeName,
                exitIP: proxyIP?.ip,
                detailText: detailParts.isEmpty ? nil : detailParts.joined(separator: " · "),
                badge: proxyIP?.countryCode?.uppercased() ?? protoTag,
                bytes: overseasBytes,
                connectionCount: proxyConns,
                latencyMs: activeNode?.lastLatencyMs,
                isActive: true
            )

            var nodes: [TrafficDAGNode] = [localNode, routerNode, proxyNode]
            let pStats = branchStats(bytes: overseasBytes, totalBytes: trackedBytes, conns: proxyConns, idleWeight: 0.65)
            var edges: [TrafficDAGEdge] = [
                TrafficDAGEdge(
                    id: "local->router",
                    fromID: "local",
                    toID: "router",
                    role: .localIngress,
                    label: nil,
                    weight: 0.90,
                    isFlowing: true
                ),
                TrafficDAGEdge(
                    id: "router->proxy",
                    fromID: "router",
                    toID: "proxy",
                    role: .proxyNode,
                    label: pStats.label,
                    weight: pStats.weight,
                    isFlowing: pStats.hasFlow
                )
            ]

            var col2Row = 1
            if includeDirect {
                let directCopy = directNodeCopy(defaultDetail: L("直连（不走节点）"))
                let directWarning = directIP == nil && !isDirectLookupSuppressed && directIPFailed
                nodes.append(TrafficDAGNode(
                    id: "direct",
                    role: .directEgress,
                    column: 2,
                    row: col2Row,
                    title: L("国内直连"),
                    subtitle: directCopy.subtitle,
                    detailText: directCopy.detail,
                    badge: directIP?.countryCode?.uppercased(),
                    bytes: directBytes,
                    connectionCount: directConns,
                    latencyMs: nil,
                    isActive: directBytes > 0 || directConns > 0,
                    isWarning: directWarning
                ))
                let dStats = branchStats(bytes: directBytes, totalBytes: trackedBytes, conns: directConns, idleWeight: 0.35)
                edges.append(TrafficDAGEdge(
                    id: "router->direct",
                    fromID: "router",
                    toID: "direct",
                    role: .directEgress,
                    label: dStats.label,
                    weight: dStats.weight,
                    isFlowing: dStats.hasFlow
                ))
                col2Row += 1
            }

            if includeReject {
                nodes.append(TrafficDAGNode(
                    id: "reject",
                    role: .rejectSink,
                    column: 2,
                    row: col2Row,
                    title: L("拒绝拦截"),
                    subtitle: rejectConns > 0 ? L("\(rejectConns) 条已拦截") : L("QUIC / 阻断"),
                    detailText: L("黑洞丢弃（UDP 443 QUIC 与策略拒绝）"),
                    badge: "BLOCK",
                    bytes: rejectBytes,
                    connectionCount: rejectConns,
                    latencyMs: nil,
                    isActive: rejectBytes > 0 || rejectConns > 0
                ))
                let rStats = branchStats(bytes: rejectBytes, totalBytes: trackedBytes, conns: rejectConns, idleWeight: 0.14)
                edges.append(TrafficDAGEdge(
                    id: "router->reject",
                    fromID: "router",
                    toID: "reject",
                    role: .rejectSink,
                    label: rStats.label,
                    weight: rStats.weight,
                    isFlowing: rejectBytes > 0 || rejectConns > 0
                ))
            }

            return TrafficDAGModel(columnCount: 3, nodes: nodes, edges: edges)
        }

        // Topology 4: Direct-only or VPN disconnected (never leaks proxyIP)
        let localNode = TrafficDAGNode(
            id: "local",
            role: .localIngress,
            column: 0,
            row: 0,
            title: L("本机入口"),
            subtitle: isVPNRunning ? L("直连模式") : L("VPN 未连接"),
            detailText: isVPNRunning ? L("所有流量直接从本地网络发出") : L("启动 VPN 后展示实时分流路径"),
            badge: isVPNRunning ? "TUN" : nil,
            bytes: sessionTotalBytes,
            connectionCount: totalConns,
            latencyMs: nil,
            isActive: isVPNRunning
        )
        let directCopy = directNodeCopy(defaultDetail: nil)
        let directWarning = directIP == nil && !isDirectLookupSuppressed && directIPFailed
        let directNode = TrafficDAGNode(
            id: "direct",
            role: .directEgress,
            column: 1,
            row: 0,
            title: isVPNRunning ? L("直连 IP") : L("本地直连"),
            subtitle: directCopy.subtitle,
            detailText: directCopy.detail,
            badge: directIP?.countryCode?.uppercased(),
            bytes: directBytes,
            connectionCount: directConns,
            latencyMs: nil,
            isActive: isVPNRunning,
            isWarning: directWarning
        )
        let directEdge = TrafficDAGEdge(
            id: "local->direct",
            fromID: "local",
            toID: "direct",
            role: .directEgress,
            label: nil,
            weight: 0.65,
            isFlowing: isVPNRunning
        )
        return TrafficDAGModel(columnCount: 2, nodes: [localNode, directNode], edges: [directEdge])
    }

    /// Computes non-overlapping node frames strictly inside `CGRect(origin: .zero, size: size)`.
    static func layout(model: TrafficDAGModel, size: CGSize) -> [String: CGRect] {
        guard model.columnCount > 0, !model.nodes.isEmpty, size.width > 40, size.height > 40 else {
            return [:]
        }

        let cols = model.columnCount
        let vPad: CGFloat = 10
        let usableH = max(20, size.height - vPad * 2)

        let colWidths: [CGFloat]
        let colXs: [CGFloat]
        if cols == 3 {
            let threeColPad: CGFloat = size.width < 420 ? 8 : 10
            let threeColUsableW = max(20, size.width - threeColPad * 2)
            let colWeights: [CGFloat] = [0.29, 0.27, 0.44]
            let maxColWidths: [CGFloat] = [140, 132, 176]
            let gap0Min: CGFloat = size.width < 420 ? 14 : 24
            let gap1Min: CGFloat = size.width < 420 ? 36 : 38
            let availNodeW = max(96, threeColUsableW - gap0Min - gap1Min)
            let widths = zip(colWeights, maxColWidths).map { w, maxW in min(max(32, availNodeW * w), maxW) }
            let extraGap = max(0, threeColUsableW - widths.reduce(0, +) - gap0Min - gap1Min)
            let gap0 = gap0Min + extraGap * 0.4
            let gap1 = gap1Min + extraGap * 0.6
            let totalUsedW = widths.reduce(0, +) + gap0 + gap1
            let startX = threeColPad + max(0, (threeColUsableW - totalUsedW) * 0.5)
            colWidths = widths
            colXs = [startX, startX + widths[0] + gap0, startX + widths[0] + gap0 + widths[1] + gap1]
        } else {
            let hPad: CGFloat = 10
            let usableW = max(20, size.width - hPad * 2)
            let minGapX: CGFloat = cols >= 4 ? 22 : 28
            let rawNodeW = (usableW - minGapX * CGFloat(max(0, cols - 1))) / CGFloat(cols)
            let nodeW = min(max(32, rawNodeW), 148)
            let actualGapX = cols > 1
                ? max(8, (usableW - nodeW * CGFloat(cols)) / CGFloat(cols - 1))
                : 0
            let totalUsedW = nodeW * CGFloat(cols) + actualGapX * CGFloat(max(0, cols - 1))
            let startX = hPad + max(0, (usableW - totalUsedW) * 0.5)
            colWidths = Array(repeating: nodeW, count: cols)
            colXs = (0..<cols).map { startX + CGFloat($0) * (nodeW + actualGapX) }
        }

        var grouped: [Int: [TrafficDAGNode]] = [:]
        for node in model.nodes {
            grouped[node.column, default: []].append(node)
        }
        let maxRows = max(1, grouped.values.map(\.count).max() ?? 1)
        let gapY: CGFloat = 10
        let maxNodeH: CGFloat = maxRows == 1 ? 68 : 58
        let computedNodeH = (usableH - gapY * CGFloat(max(0, maxRows - 1))) / CGFloat(maxRows)
        let nodeH = min(max(24, computedNodeH), maxNodeH)

        var result: [String: CGRect] = [:]
        for col in 0..<cols {
            let colNodes = (grouped[col] ?? []).sorted { $0.row < $1.row }
            guard !colNodes.isEmpty else { continue }
            let count = colNodes.count
            let effectiveGapY = count > 1
                ? min(gapY, max(2, (usableH - nodeH * CGFloat(count)) / CGFloat(count - 1)))
                : 0
            let colH = nodeH * CGFloat(count) + effectiveGapY * CGFloat(max(0, count - 1))
            let startY = vPad + max(0, (usableH - colH) * 0.5)
            let x = colXs[col]
            let nodeW = colWidths[col]

            for (idx, node) in colNodes.enumerated() {
                let y = startY + CGFloat(idx) * (nodeH + effectiveGapY)
                result[node.id] = CGRect(x: x, y: y, width: nodeW, height: nodeH)
            }
        }
        return result
    }

    /// Returns all upstream & downstream connected edge/node IDs reachable from `nodeID` for interactive path highlighting.
    func connectedComponent(for nodeID: String) -> (nodes: Set<String>, edges: Set<String>) {
        var activeNodes: Set<String> = [nodeID]
        var activeEdges: Set<String> = []

        // Trace upstream
        var upstreamFrontier = [nodeID]
        while let current = upstreamFrontier.popLast() {
            for edge in edges where edge.toID == current {
                activeEdges.insert(edge.id)
                if activeNodes.insert(edge.fromID).inserted {
                    upstreamFrontier.append(edge.fromID)
                }
            }
        }

        // Trace downstream
        var downstreamFrontier = [nodeID]
        while let current = downstreamFrontier.popLast() {
            for edge in edges where edge.fromID == current {
                activeEdges.insert(edge.id)
                if activeNodes.insert(edge.toID).inserted {
                    downstreamFrontier.append(edge.toID)
                }
            }
        }

        return (activeNodes, activeEdges)
    }

    private static func formattedLocation(_ info: PublicIPInfo?) -> String? {
        guard let info else { return nil }
        let parts = [info.city, info.region, info.country]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Interactive Jinghai-glass Traffic DAG diagram rendered with smooth animated Bezier ribbons and tappable glass nodes.
struct TrafficDAGView: View {
    let model: TrafficDAGModel
    let isVPNRunning: Bool

    @State private var selectedNodeID: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    private var shouldAnimateFlow: Bool {
        isVPNRunning && !reduceMotion && model.edges.contains(where: \.isFlowing)
    }

    private var maxRows: Int {
        var counts: [Int: Int] = [:]
        for node in model.nodes { counts[node.column, default: 0] += 1 }
        return max(1, counts.values.max() ?? 1)
    }

    private var canvasHeight: CGFloat {
        switch maxRows {
        case 1:  return 128
        case 2:  return 168
        default: return 224
        }
    }

    private var minCanvasWidth: CGFloat {
        switch model.columnCount {
        case 5:  return 700
        case 4:  return 580
        case 3:  return 360
        default: return 300
        }
    }

    var body: some View {
        let highlighted = selectedNodeID.map { model.connectedComponent(for: $0) }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let targetWidth = max(geo.size.width, minCanvasWidth)
                let isHorizontallyScrollable = targetWidth > geo.size.width + 1
                let canvasSize = CGSize(width: targetWidth, height: canvasHeight)
                let frames = TrafficDAGModel.layout(model: model, size: canvasSize)

                ZStack(alignment: .trailing) {
                    ScrollView(.horizontal, showsIndicators: isHorizontallyScrollable) {
                        ZStack(alignment: .topLeading) {
                            edgeLayer(canvasSize: canvasSize, frames: frames, highlightedEdges: highlighted?.edges)

                            ForEach(model.nodes) { node in
                                if let rect = frames[node.id] {
                                    let isDimmed = highlighted.map { !$0.nodes.contains(node.id) } ?? false
                                    dagNodeCard(
                                        node: node,
                                        cardWidth: rect.width,
                                        isSelected: selectedNodeID == node.id,
                                        isDimmed: isDimmed
                                    )
                                    .frame(width: rect.width, height: rect.height)
                                    .position(x: rect.midX, y: rect.midY)
                                }
                            }
                        }
                        .frame(width: canvasSize.width, height: canvasSize.height)
                    }

                    if isHorizontallyScrollable {
                        LinearGradient(
                            colors: [.clear, palette.cardElevated.opacity(0.92)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 28)
                        .overlay(alignment: .trailing) {
                            Image(systemName: "chevron.compact.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.trailing, 4)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .frame(height: canvasHeight)
            .background(
                palette.cardElevated.opacity(0.65),
                in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    .stroke(palette.cardBorderBottom, lineWidth: 1)
            )

            inspectorBar
        }
        .onChange(of: model.nodes.map(\.id)) { _, ids in
            if let selectedNodeID, !ids.contains(selectedNodeID) {
                self.selectedNodeID = nil
            }
        }
    }

    @ViewBuilder
    private func edgeLayer(
        canvasSize: CGSize,
        frames: [String: CGRect],
        highlightedEdges: Set<String>?
    ) -> some View {
        if shouldAnimateFlow {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100) * 0.55
                edgesCanvas(size: canvasSize, frames: frames, highlightedEdges: highlightedEdges, phase: phase)
            }
        } else {
            edgesCanvas(size: canvasSize, frames: frames, highlightedEdges: highlightedEdges, phase: nil)
        }
    }

    private func edgesCanvas(
        size: CGSize,
        frames: [String: CGRect],
        highlightedEdges: Set<String>?,
        phase: Double?
    ) -> some View {
        Canvas { ctx, _ in
            for (edgeIndex, edge) in model.edges.enumerated() {
                guard let fromRect = frames[edge.fromID], let toRect = frames[edge.toID] else { continue }
                let start = CGPoint(x: fromRect.maxX, y: fromRect.midY)
                let end = CGPoint(x: toRect.minX, y: toRect.midY)
                let dx = max(12, end.x - start.x)
                let c1 = CGPoint(x: start.x + dx * 0.48, y: start.y)
                let c2 = CGPoint(x: end.x - dx * 0.48, y: end.y)

                var curve = Path()
                curve.move(to: start)
                curve.addCurve(to: end, control1: c1, control2: c2)

                let baseColor = edgeColor(for: edge)
                let isHighlighted = highlightedEdges.map { $0.contains(edge.id) } ?? true
                let alphaScale: Double = isHighlighted ? (edge.isFlowing || !isVPNRunning ? 1.0 : 0.45) : 0.18
                let lineWidth = 1.6 + CGFloat(edge.weight) * 3.8

                // Soft glow under active edges
                if isHighlighted && edge.isFlowing {
                    ctx.stroke(
                        curve,
                        with: .color(baseColor.opacity(0.20 * alphaScale)),
                        style: StrokeStyle(lineWidth: lineWidth + 4.5, lineCap: .round)
                    )
                }

                // Smooth horizontal gradient ribbon
                ctx.stroke(
                    curve,
                    with: .linearGradient(
                        Gradient(colors: [
                            baseColor.opacity(0.65 * alphaScale),
                            baseColor.opacity(0.95 * alphaScale)
                        ]),
                        startPoint: start,
                        endPoint: end
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )

                // Subtle arrowhead at target left port
                let tip = CGPoint(x: end.x - 1, y: end.y)
                var arrow = Path()
                arrow.move(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x - 5.5, y: tip.y - 3.2))
                arrow.addLine(to: CGPoint(x: tip.x - 5.5, y: tip.y + 3.2))
                arrow.closeSubpath()
                ctx.fill(arrow, with: .color(baseColor.opacity(0.9 * alphaScale)))

                // Flowing directional light particles when live traffic runs
                if let phase, edge.isFlowing, isHighlighted {
                    let count = edge.weight > 0.38 ? 2 : 1
                    for pIdx in 0..<count {
                        let offset = Double(pIdx) * 0.5 + Double(edgeIndex) * 0.17
                        let t = CGFloat((phase + offset).truncatingRemainder(dividingBy: 1.0))
                        let pt = cubicBezierPoint(t: t, p0: start, p1: c1, p2: c2, p3: end)
                        let r: CGFloat = 2.6
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                            with: .color(.white.opacity(0.92))
                        )
                    }
                }

                // Compact share / count pill near edge midpoint
                if let label = edge.label, !label.isEmpty, isHighlighted {
                    let mid = cubicBezierPoint(t: 0.5, p0: start, p1: c1, p2: c2, p3: end)
                    let text = Text(label)
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    let resolved = ctx.resolve(text)
                    let textSize = resolved.measure(in: size)
                    let pillRect = CGRect(
                        x: mid.x - textSize.width * 0.5 - 3,
                        y: mid.y - textSize.height * 0.5 - 1.5,
                        width: textSize.width + 6,
                        height: textSize.height + 3
                    )
                    ctx.fill(
                        Path(roundedRect: pillRect, cornerRadius: JinghaiPalette.microCornerRadius),
                        with: .color(palette.cardFill.opacity(0.95))
                    )
                    ctx.stroke(
                        Path(roundedRect: pillRect, cornerRadius: JinghaiPalette.microCornerRadius),
                        with: .color(baseColor.opacity(0.45)),
                        lineWidth: 0.75
                    )
                    ctx.draw(resolved, at: mid, anchor: .center)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func dagNodeCard(node: TrafficDAGNode, cardWidth: CGFloat, isSelected: Bool, isDimmed: Bool) -> some View {
        let isCompact = cardWidth < 118
        let showBadge = !(isCompact && node.role == .localIngress)
        let roleColor = nodeColor(for: node)
        let borderColor: Color = isSelected
            ? roleColor
            : (node.isActive || node.isWarning ? roleColor.opacity(0.42) : palette.cardBorderBottom)

        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                selectedNodeID = (selectedNodeID == node.id) ? nil : node.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: symbol(for: node.role))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(roleColor)
                        .accessibilityHidden(true)
                    Text(node.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                    Spacer(minLength: 2)
                    if showBadge, let badge = node.badge, !badge.isEmpty {
                        Text(verbatim: badge)
                            .font(.caption2.monospaced().weight(.bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(roleColor)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(roleColor.opacity(0.14), in: RoundedRectangle(cornerRadius: JinghaiPalette.microCornerRadius, style: .continuous))
                    }
                }

                Text(verbatim: node.subtitle)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(node.isWarning ? palette.warning : palette.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)

                if let metricText = Self.metricSummary(for: node, compactWidth: cardWidth) {
                    Text(verbatim: metricText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(.horizontal, cardWidth < 144 ? 6 : 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                isSelected ? roleColor.opacity(0.14) : palette.cardFill,
                in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    .stroke(borderColor, lineWidth: isSelected ? 1.5 : 1)
            )
            .opacity(isDimmed ? 0.38 : 1.0)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var inspectorBar: some View {
        if let selectedNodeID, let node = model.nodes.first(where: { $0.id == selectedNodeID }) {
            let roleColor = nodeColor(for: node)
            HStack(spacing: 8) {
                Image(systemName: symbol(for: node.role))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(roleColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(verbatim: node.subtitle)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(roleColor)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        if let detail = node.detailText, !detail.isEmpty {
                            Text(verbatim: detail)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                        if node.bytes > 0 {
                            Text(verbatim: ByteFormatter.format(node.bytes))
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.primaryText)
                        }
                        if node.connectionCount > 0 {
                            Text("\(node.connectionCount) 条")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                        }
                        if let ms = node.latencyMs {
                            Text(verbatim: "\(ms) ms")
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(palette.latencyColor(for: ms))
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    self.selectedNodeID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("关闭节点详情")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                palette.cardElevated,
                in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    .stroke(roleColor.opacity(0.35), lineWidth: 1)
            )
        } else {
            Text("点击任意节点追踪路径明细")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
    }

    nonisolated static func metricSummary(for node: TrafficDAGNode, compactWidth: CGFloat? = nil) -> String? {
        if let compactWidth {
            if compactWidth < 148, let ip = node.exitIP, !ip.isEmpty, node.bytes > 0 {
                return "\(ip) · \(ByteFormatter.format(node.bytes))"
            }
            if compactWidth < 110, node.bytes > 0 {
                return ByteFormatter.format(node.bytes)
            }
        }
        var parts: [String] = []
        if let ip = node.exitIP, !ip.isEmpty {
            parts.append(ip)
        }
        if node.bytes > 0 {
            parts.append(ByteFormatter.format(node.bytes))
        }
        if let ms = node.latencyMs {
            parts.append("\(ms)ms")
        } else if node.connectionCount > 0 {
            parts.append(L("\(node.connectionCount) 条"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func nodeColor(for node: TrafficDAGNode) -> Color {
        if node.isWarning { return palette.warning }
        return color(for: node.role)
    }

    private func edgeColor(for edge: TrafficDAGEdge) -> Color {
        if let targetNode = model.nodes.first(where: { $0.id == edge.toID }), targetNode.isWarning {
            return palette.warning
        }
        return color(for: edge.role)
    }

    private func color(for role: TrafficDAGNodeRole) -> Color {
        switch role {
        case .localIngress: return palette.accent
        case .router:       return palette.accent
        case .guardRelay:   return palette.connected
        case .hopNode:      return palette.moonAccent
        case .exitNode:     return palette.accent
        case .proxyNode:    return palette.accent
        case .directEgress: return palette.connected
        case .rejectSink:   return palette.danger
        }
    }

    private func symbol(for role: TrafficDAGNodeRole) -> String {
        switch role {
        case .localIngress:
            #if os(iOS)
            return "iphone"
            #else
            return "laptopcomputer"
            #endif
        case .router:       return "arrow.triangle.branch"
        case .guardRelay:   return "checkmark.shield"
        case .hopNode:      return "point.topleft.down.curvedto.point.bottomright.up"
        case .exitNode:     return "globe"
        case .proxyNode:    return "server.rack"
        case .directEgress: return "arrow.up.right.circle"
        case .rejectSink:   return "hand.raised"
        }
    }

    private func cubicBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) -> CGPoint {
        let u = 1 - t
        let tt = t * t
        let uu = u * u
        let uuu = uu * u
        let ttt = tt * t
        return CGPoint(
            x: uuu * p0.x + 3 * uu * t * p1.x + 3 * u * tt * p2.x + ttt * p3.x,
            y: uuu * p0.y + 3 * uu * t * p1.y + 3 * u * tt * p2.y + ttt * p3.y
        )
    }
}
