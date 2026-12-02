import SwiftUI
import QingzhouCore

/// Classifies how Qingzhou's outbound traffic is currently routed for home pipeline visualization.
enum RoutePipelineKind: Equatable, Sendable {
    case splitExitActive
    case splitExitIncomplete(reason: String)
    case standardProxy
    case directOnly
}

/// Single node/hop stage inside the `SplitExitPipelineCard`.
struct RoutePipelineStage: Equatable, Sendable, Identifiable {
    let id: String
    let stepIndex: String
    let roleTitle: String
    let primaryValue: String
    let secondaryValue: String?
    let tag: String?
    let latencyMs: Int?
    let isWarning: Bool
    let isActiveHighlight: Bool
}

/// Pure, side-effect-free view model mapping tunnel, split-exit, and IP state into pipeline stages.
struct RoutePipelineModel: Equatable, Sendable {
    let kind: RoutePipelineKind
    let headerTitle: String
    let routeBadgeText: String
    let usesGuardRelay: Bool
    let stages: [RoutePipelineStage]
    let latestFetchedAt: Date?

    static func build(
        isVPNRunning: Bool,
        isSplitExitLocked: Bool,
        splitExitPair: (exit: Node, hop: Node)?,
        splitExitBlockedReason: String?,
        guardRelayEnabled: Bool,
        appliedConfig: AppliedTunnelConfiguration?,
        currentNode: Node?,
        runningNode: Node?,
        directIP: PublicIPInfo?,
        directIPFailed: Bool,
        proxyIP: PublicIPInfo?,
        proxyIPFailed: Bool,
        isRefreshingIP: Bool,
        isDirectLookupSuppressed: Bool = false
    ) -> RoutePipelineModel {
        let directStage = makeIPStage(
            id: "direct",
            stepIndex: "1",
            roleTitle: isSplitExitLocked ? L("本机入口") : (
                isVPNRunning
                    ? (appliedConfig?.mode == .direct ? L("直连 IP") : L("直连（不走节点）"))
                    : L("直连 IP（VPN 未连接）")
            ),
            info: directIP,
            failed: directIPFailed,
            isRefreshingIP: isRefreshingIP,
            fallbackSubtext: L("国内直连"),
            isActiveHighlight: false,
            isSuppressed: isDirectLookupSuppressed
        )

        if isSplitExitLocked {
            if let pair = splitExitPair {
                let hopStage = RoutePipelineStage(
                    id: "hop",
                    stepIndex: "2",
                    roleTitle: L("跳板节点"),
                    primaryValue: pair.hop.name,
                    secondaryValue: "\(pair.hop.host):\(pair.hop.port)",
                    tag: pair.hop.protocolType.rawValue.uppercased(),
                    latencyMs: pair.hop.lastLatencyMs,
                    isWarning: false,
                    isActiveHighlight: isVPNRunning
                )

                let exitStage: RoutePipelineStage
                if isVPNRunning {
                    let loc = formattedLocation(proxyIP)
                    let sub = proxyIP != nil
                        ? (loc.isEmpty ? pair.exit.name : "\(pair.exit.name) · \(loc)")
                        : (proxyIPFailed ? L("查询失败，请重试") : (isRefreshingIP ? L("查询中…") : L("尚未获取")))
                    exitStage = RoutePipelineStage(
                        id: "exit",
                        stepIndex: "3",
                        roleTitle: L("海外出口"),
                        primaryValue: proxyIP?.ip ?? pair.exit.name,
                        secondaryValue: sub,
                        tag: proxyIP?.countryCode?.uppercased() ?? pair.exit.protocolType.rawValue.uppercased(),
                        latencyMs: pair.exit.lastLatencyMs,
                        isWarning: proxyIP == nil && proxyIPFailed,
                        isActiveHighlight: true
                    )
                } else {
                    // Never display stale proxy IP from a previous session while disconnected.
                    exitStage = RoutePipelineStage(
                        id: "exit",
                        stepIndex: "3",
                        roleTitle: L("海外出口"),
                        primaryValue: pair.exit.name,
                        secondaryValue: L("未连接（启动后验证）"),
                        tag: pair.exit.protocolType.rawValue.uppercased(),
                        latencyMs: nil,
                        isWarning: false,
                        isActiveHighlight: false
                    )
                }

                return RoutePipelineModel(
                    kind: .splitExitActive,
                    headerTitle: L("多跳链路与出口溯源"),
                    routeBadgeText: "\(pair.hop.protocolType.rawValue.uppercased()) → \(pair.exit.protocolType.rawValue.uppercased())",
                    usesGuardRelay: guardRelayEnabled,
                    stages: [directStage, hopStage, exitStage],
                    latestFetchedAt: latestDate(directIP?.fetchedAt, isVPNRunning ? proxyIP?.fetchedAt : nil)
                )
            }

            let reason = splitExitBlockedReason ?? L("分流未就绪（请完成配置）")
            return RoutePipelineModel(
                kind: .splitExitIncomplete(reason: reason),
                headerTitle: L("多跳链路与出口溯源"),
                routeBadgeText: L("未完成配置"),
                usesGuardRelay: guardRelayEnabled,
                stages: [directStage],
                latestFetchedAt: directIP?.fetchedAt
            )
        }

        if isVPNRunning, appliedConfig?.mode != .direct {
            let activeNode = runningNode ?? currentNode
            let nodeName = appliedConfig?.nodeName ?? activeNode?.name ?? L("正在确认实际连接")
            let protoTag = (appliedConfig?.protocolType ?? activeNode?.protocolType)?.rawValue.uppercased()
            let nodeHostSub: String? = activeNode.map { "\($0.host):\($0.port)" }
            let isGlobal = appliedConfig?.mode == .global

            let proxyHopStage = RoutePipelineStage(
                id: "proxy-hop",
                stepIndex: isGlobal ? "1" : "2",
                roleTitle: L("代理节点"),
                primaryValue: nodeName,
                secondaryValue: nodeHostSub,
                tag: protoTag,
                latencyMs: activeNode?.lastLatencyMs,
                isWarning: false,
                isActiveHighlight: true
            )

            let proxyExitStage = makeIPStage(
                id: "proxy-exit",
                stepIndex: isGlobal ? "2" : "3",
                roleTitle: L("节点出口"),
                info: proxyIP,
                failed: proxyIPFailed,
                isRefreshingIP: isRefreshingIP,
                fallbackSubtext: nil,
                isActiveHighlight: true
            )

            let modeBadge = isGlobal ? L("全局") : L("双出口分流")
            let stages = isGlobal ? [proxyHopStage, proxyExitStage] : [directStage, proxyHopStage, proxyExitStage]
            let latest = isGlobal ? proxyIP?.fetchedAt : latestDate(directIP?.fetchedAt, proxyIP?.fetchedAt)
            return RoutePipelineModel(
                kind: .standardProxy,
                headerTitle: L("公网出口与路由链路"),
                routeBadgeText: modeBadge,
                usesGuardRelay: false,
                stages: stages,
                latestFetchedAt: latest
            )
        }

        return RoutePipelineModel(
            kind: .directOnly,
            headerTitle: L("公网出口与路由链路"),
            routeBadgeText: isVPNRunning ? L("直连") : L("本地直连"),
            usesGuardRelay: false,
            stages: [directStage],
            latestFetchedAt: directIP?.fetchedAt
        )
    }

    private static func makeIPStage(
        id: String,
        stepIndex: String,
        roleTitle: String,
        info: PublicIPInfo?,
        failed: Bool,
        isRefreshingIP: Bool,
        fallbackSubtext: String?,
        isActiveHighlight: Bool,
        isSuppressed: Bool = false
    ) -> RoutePipelineStage {
        if let info {
            let loc = formattedLocation(info)
            return RoutePipelineStage(
                id: id,
                stepIndex: stepIndex,
                roleTitle: roleTitle,
                primaryValue: info.ip,
                secondaryValue: loc.isEmpty ? fallbackSubtext : loc,
                tag: info.countryCode?.uppercased(),
                latencyMs: nil,
                isWarning: false,
                isActiveHighlight: isActiveHighlight
            )
        }
        if isSuppressed {
            return RoutePipelineStage(
                id: id,
                stepIndex: stepIndex,
                roleTitle: roleTitle,
                primaryValue: L("物理直连"),
                secondaryValue: L("防泄露保护已跳过直连 IP 探测"),
                tag: nil,
                latencyMs: nil,
                isWarning: false,
                isActiveHighlight: isActiveHighlight
            )
        }
        let statusMsg = failed ? L("查询失败，请重试") : (isRefreshingIP ? L("查询中…") : L("尚未获取"))
        return RoutePipelineStage(
            id: id,
            stepIndex: stepIndex,
            roleTitle: roleTitle,
            primaryValue: statusMsg,
            secondaryValue: fallbackSubtext,
            tag: nil,
            latencyMs: nil,
            isWarning: failed,
            isActiveHighlight: isActiveHighlight
        )
    }

    private static func formattedLocation(_ info: PublicIPInfo?) -> String {
        guard let info else { return "" }
        return [info.city, info.region, info.country]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private static func latestDate(_ d1: Date?, _ d2: Date?) -> Date? {
        switch (d1, d2) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

/// Visual multi-hop routing & public IP attribution card adapted from Style C into Jinghai Maritime Glass.
struct SplitExitPipelineCard: View {
    enum PipelineDisplayMode: String, CaseIterable {
        case dag
        case cards
    }

    @Bindable var state: AppState
    @Binding var isRefreshingIP: Bool
    @State private var displayMode: PipelineDisplayMode = .dag
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    private var model: RoutePipelineModel {
        #if os(macOS)
        let splitLocked = state.isSplitExitModeLocked
        let splitPair = state.activeSplitExit
        let splitReason = state.splitExitBlockedReason
        let guardEnabled = state.settings.guardRelayEnabled
        let directLookupSuppressed = state.isVPNRunning && (state.settings.splitExitEnabled || state.settings.guardRelayEnabled)
        #else
        let splitLocked = false
        let splitPair: (exit: Node, hop: Node)? = nil
        let splitReason: String? = nil
        let guardEnabled = false
        let directLookupSuppressed = false
        #endif

        return RoutePipelineModel.build(
            isVPNRunning: state.isVPNRunning,
            isSplitExitLocked: splitLocked,
            splitExitPair: splitPair,
            splitExitBlockedReason: splitReason,
            guardRelayEnabled: guardEnabled,
            appliedConfig: state.appliedTunnelConfiguration,
            currentNode: state.currentNode,
            runningNode: state.runningNode,
            directIP: state.directIPInfo,
            directIPFailed: state.directIPFailed,
            proxyIP: state.proxyIPInfo,
            proxyIPFailed: state.proxyIPFailed,
            isRefreshingIP: isRefreshingIP,
            isDirectLookupSuppressed: directLookupSuppressed
        )
    }

    private var dagModel: TrafficDAGModel {
        #if os(macOS)
        let splitLocked = state.isSplitExitModeLocked
        let splitPair = state.activeSplitExit
        let guardEnabled = state.settings.guardRelayEnabled
        let hasHopPolicy = state.settings.splitExitPolicyGroups.contains { $0.isEnabled && $0.target == .hop }
        let directLookupSuppressed = state.isVPNRunning && (state.settings.splitExitEnabled || state.settings.guardRelayEnabled)
        #else
        let splitLocked = false
        let splitPair: (exit: Node, hop: Node)? = nil
        let guardEnabled = false
        let hasHopPolicy = false
        let directLookupSuppressed = false
        #endif

        return TrafficDAGModel.build(
            isVPNRunning: state.isVPNRunning,
            proxyMode: state.settings.proxyMode,
            isSplitExitLocked: splitLocked,
            splitExitPair: splitPair,
            guardRelayEnabled: guardEnabled,
            hasHopPolicyGroup: hasHopPolicy,
            appliedConfig: state.appliedTunnelConfiguration,
            currentNode: state.currentNode,
            runningNode: state.runningNode,
            directIP: state.directIPInfo,
            proxyIP: state.proxyIPInfo,
            trafficLatest: state.trafficHistory.latest,
            outboundStats: state.outboundStats,
            connections: state.connections,
            isDirectLookupSuppressed: directLookupSuppressed,
            directIPFailed: state.directIPFailed,
            isRefreshingIP: isRefreshingIP
        )
    }

    var body: some View {
        let currentModel = model
        VStack(alignment: .leading, spacing: 12) {
            headerRow(for: currentModel)

            if case .splitExitIncomplete(let reason) = currentModel.kind {
                incompleteBanner(reason: reason)
            }

            if displayMode == .dag {
                TrafficDAGView(model: dagModel, isVPNRunning: state.isVPNRunning)
            } else {
                if currentModel.stages.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        horizontalPipeline(stages: currentModel.stages)
                        verticalPipeline(stages: currentModel.stages)
                    }
                } else if let onlyStage = currentModel.stages.first {
                    stageTile(onlyStage)
                }
            }

            footerRow(for: currentModel)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard()
    }

    private func headerRow(for model: RoutePipelineModel) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                headerTitleGroup(for: model)
                Spacer(minLength: 8)
                headerBadges(for: model)
                displayModeSwitcher
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    headerTitleGroup(for: model)
                    Spacer(minLength: 8)
                    displayModeSwitcher
                }
                headerBadges(for: model)
            }
        }
    }

    private func headerTitleGroup(for model: RoutePipelineModel) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: JinghaiPalette.iconBadgeCornerRadius, style: .continuous)
                    .fill(palette.accentSoft)
                    .frame(width: 24, height: 24)
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }
            .accessibilityHidden(true)
            Text(model.headerTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    @ViewBuilder
    private func headerBadges(for model: RoutePipelineModel) -> some View {
        HStack(spacing: 6) {
            #if os(macOS)
            if model.usesGuardRelay {
                JinghaiPillBadge(
                    text: L("Root 中继"),
                    systemImage: "checkmark.shield.fill",
                    foreground: palette.connected,
                    background: palette.connectedSoft
                )
            }
            #endif

            JinghaiPillBadge(
                text: model.routeBadgeText,
                foreground: palette.accent,
                background: palette.accentSoft,
                monospaced: true
            )
        }
    }

    private var displayModeSwitcher: some View {
        HStack(spacing: 2) {
            modeChip(mode: .dag, label: Text(verbatim: "DAG"), icon: "point.3.connected.trianglepath.dotted")
            modeChip(mode: .cards, label: Text("卡片"), icon: "rectangle.split.3x1")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(2)
        .background(palette.cardElevated, in: Capsule())
        .overlay(Capsule().stroke(palette.cardBorderBottom, lineWidth: 1))
    }

    private func modeChip(mode: PipelineDisplayMode, label: Text, icon: String) -> some View {
        let selected = displayMode == mode
        return Button {
            displayMode = mode
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                label
                    .font(.caption2.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(selected ? palette.accent : palette.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                selected ? palette.accentSoft : Color.clear,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func incompleteBanner(reason: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
            Text(reason)
                .font(.caption)
                .foregroundStyle(palette.warning)
            Spacer()
            Button("前往设置配置") {
                state.activeSection = .settings
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.accent)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            palette.warningSoft,
            in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                .stroke(palette.warning.opacity(0.35), lineWidth: 1)
        )
    }

    private func horizontalPipeline(stages: [RoutePipelineStage]) -> some View {
        HStack(alignment: .center, spacing: 6) {
            ForEach(Array(stages.enumerated()), id: \.element.id) { idx, stage in
                stageTile(stage)
                if idx < stages.count - 1 {
                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func verticalPipeline(stages: [RoutePipelineStage]) -> some View {
        VStack(spacing: 6) {
            ForEach(Array(stages.enumerated()), id: \.element.id) { idx, stage in
                stageTile(stage)
                if idx < stages.count - 1 {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func stageTile(_ stage: RoutePipelineStage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(verbatim: "\(stage.stepIndex). \(stage.roleTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let ms = stage.latencyMs {
                    Text(verbatim: "\(ms) ms")
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(palette.latencyColor(for: ms))
                }
                if let tag = stage.tag, !tag.isEmpty {
                    Text(verbatim: tag)
                        .font(.caption2.monospaced().weight(.bold))
                        .foregroundStyle(stage.isActiveHighlight ? palette.accent : palette.primaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            stage.isActiveHighlight ? palette.accentSoft : palette.cardFill,
                            in: RoundedRectangle(cornerRadius: JinghaiPalette.microCornerRadius, style: .continuous)
                        )
                }
            }

            Text(stage.primaryValue)
                .font(.callout.monospaced().weight(.semibold))
                .foregroundStyle(stage.isWarning ? palette.warning : palette.primaryText)
                .lineLimit(1)
                .textSelection(.enabled)

            if let secondary = stage.secondaryValue, !secondary.isEmpty {
                Text(secondary)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            palette.cardElevated,
            in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                .stroke(
                    stage.isActiveHighlight ? palette.accent.opacity(0.45) : palette.cardBorderBottom,
                    lineWidth: 1
                )
        )
    }

    private func footerRow(for model: RoutePipelineModel) -> some View {
        HStack {
            if let fetchedAt = model.latestFetchedAt {
                Text("更新于 \(fetchedAt.formatted(.relative(presentation: .named).locale(locale)))")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            Button {
                Task {
                    isRefreshingIP = true
                    await state.refreshPublicIPInfo()
                    isRefreshingIP = false
                }
            } label: {
                HStack(spacing: 4) {
                    if isRefreshingIP {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text("刷新")
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(palette.accent)
            .disabled(isRefreshingIP)
        }
    }
}
