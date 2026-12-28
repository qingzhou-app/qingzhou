import QingzhouCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// iOS / 跨平台「遥控 Mac」控制台：配对管理、Mac VPN 实时状态 Hero、故障救网与节点切换。
public struct RemoteControlView: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale

    @State private var searchText = ""
    @State private var showScannerSheet = false
    @State private var pendingOpenPasteSheetAfterScannerDismiss = false
    @State private var showPasteSheet = false
    @State private var showEditPeerSheet = false
    @State private var showUnpairConfirmation = false

    @State private var pasteInput = ""
    @State private var pasteError: String?
    @State private var scannerError: String?
    @State private var commandError: String?
    @State private var lastActionFailed = false

    @State private var editPeerSource: PairedMacPeer?
    @State private var editDisplayName = ""
    @State private var editTailscaleHost = ""
    @State private var editManualHost = ""
    @State private var editPortText = ""
    @State private var editLanHintHost: String?
    @State private var editError: String?

    @State private var isViewVisible = false

    public init(state: AppState) {
        self.state = state
    }

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }
    private var client: RemoteControlClient { state.remoteControlClient }

    private var activePeer: PairedMacPeer? {
        if let activeID = state.activeRemotePeerID,
           let match = state.pairedMacPeers.first(where: { $0.deviceID == activeID }) {
            return match
        }
        return state.pairedMacPeers.first
    }

    private var navigationTitleText: String {
        if let peer = activePeer {
            return L("遥控 Mac · \(peer.displayName)")
        }
        return L("遥控 Mac")
    }

    // MARK: - Testable Pure Helpers

    public struct ActionFeedback: Equatable, Sendable {
        public let message: String
        public let isError: Bool

        public init(message: String, isError: Bool) {
            self.message = message
            self.isError = isError
        }
    }

    public nonisolated static func actionFeedback(
        commandError: String?,
        lastActionMessage: String?,
        lastActionFailed: Bool
    ) -> ActionFeedback? {
        if let err = commandError?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty {
            return ActionFeedback(message: err, isError: true)
        }
        if let msg = lastActionMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
            return ActionFeedback(message: msg, isError: lastActionFailed)
        }
        return nil
    }

    public nonisolated static func consumePendingPasteSheetHandoff(pending: inout Bool) -> Bool {
        guard pending else { return false }
        pending = false
        return true
    }

    public nonisolated static func filterNodes(_ nodes: [RemoteNodeSummary], query: String) -> [RemoteNodeSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nodes }
        let q = trimmed.lowercased()
        return nodes.filter { node in
            node.name.lowercased().contains(q)
                || node.region.lowercased().contains(q)
                || node.protocolType.rawValue.lowercased().contains(q)
        }
    }

    public nonisolated static func channelBadgeText(channel: RemoteConnectionChannel, rttMs: Int?) -> String {
        let prefix: String
        switch channel {
        case .lanBonjour:
            prefix = L("局域网直连")
        case .tailscale:
            prefix = "Tailscale"
        case .manual:
            prefix = L("固定地址")
        }
        if let rttMs {
            return "\(prefix) · \(rttMs) ms"
        }
        return prefix
    }

    public nonisolated static func peerWithLanHintAsManualHost(_ peer: PairedMacPeer) -> PairedMacPeer {
        guard let hint = peer.lanHintHost?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hint.isEmpty else {
            return peer
        }
        var updated = peer
        updated.manualHost = hint
        return updated
    }

    nonisolated static func durationText(_ interval: TimeInterval) -> String {
        let s = Int(max(0, interval))
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    nonisolated static func pairingErrorDescription(_ error: Error) -> String {
        guard let uriError = error as? RemoteControlPairingURIError else {
            return L("配对失败：\(error.localizedDescription)")
        }
        switch uriError {
        case .invalidURI, .invalidScheme, .invalidHost, .duplicateParameter, .missingParameter:
            return L("配对链接格式无效，请重新扫码或完整粘贴链接。")
        case .unsupportedVersion:
            return L("不支持的配对协议版本，请更新轻舟后重试。")
        case .invalidDeviceID, .emptyMacName, .invalidPort:
            return L("配对信息不完整，请在 Mac 端重新生成配对二维码。")
        case .invalidSecret:
            return L("配对密钥无效，请在 Mac 端重新生成配对二维码。")
        case .invalidHostHint:
            return L("配对链接中的网络地址格式无效。")
        }
    }

    // MARK: - Body

    public var body: some View {
        ZStack {
            JinghaiCanvasBackground()

            if state.pairedMacPeers.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        connectedConsoleOrStatusContent
                    }
                    .padding()
                }
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle(navigationTitleText)
        .toolbar {
            if !state.pairedMacPeers.isEmpty {
                ToolbarItem(placement: toolbarTrailingPlacement) {
                    peerActionsMenu
                }
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showScannerSheet, onDismiss: {
            if Self.consumePendingPasteSheetHandoff(pending: &pendingOpenPasteSheetAfterScannerDismiss) {
                showPasteSheet = true
            }
        }) {
            scannerSheet
        }
        #endif
        .sheet(isPresented: $showPasteSheet) {
            pastePairingSheet
        }
        .sheet(isPresented: $showEditPeerSheet) {
            editPeerSheet
        }
        .alert("确认取消配对？", isPresented: $showUnpairConfirmation) {
            Button("取消配对", role: .destructive) {
                guard let peer = activePeer else { return }
                let removedName = peer.displayName
                state.removePairedMac(deviceID: peer.deviceID)
                searchText = ""
                commandError = nil
                lastActionFailed = false
                if !state.pairedMacPeers.isEmpty {
                    state.connectActiveRemotePeer()
                }
                state.showToast(L("已取消配对 \(removedName)"))
            }
            Button("保留", role: .cancel) {}
        } message: {
            Text("取消配对后将从本机钥匙串删除该 Mac 的配对密钥，如需恢复请重新扫码。")
        }
        .onAppear {
            isViewVisible = true
            commandError = nil
            lastActionFailed = false
            if !state.pairedMacPeers.isEmpty {
                state.connectActiveRemotePeer()
            }
        }
        .onDisappear {
            isViewVisible = false
            state.disconnectRemotePeer()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                state.disconnectRemotePeer()
            } else if isViewVisible && !state.pairedMacPeers.isEmpty {
                state.connectActiveRemotePeer()
            }
        }
    }

    private var toolbarTrailingPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("尚未配对 Mac", systemImage: "desktopcomputer")
        } description: {
            Text("在 Mac 版轻舟「设置 → 高级网络 → 手机远程控制」开启后，扫码或粘贴配对链接即可随时管理与救网。")
        } actions: {
            VStack(spacing: 10) {
                #if os(iOS)
                Button {
                    presentScannerSheet()
                } label: {
                    Label("扫码配对", systemImage: "qrcode.viewfinder")
                        .frame(minWidth: 200, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                #endif

                Button {
                    pasteInput = ""
                    pasteError = nil
                    showPasteSheet = true
                } label: {
                    Label("粘贴配对链接", systemImage: "doc.on.clipboard")
                        .frame(minWidth: 200, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(palette.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Toolbar Menu

    private var peerActionsMenu: some View {
        Menu {
            if state.pairedMacPeers.count > 1 {
                Section("切换已配对 Mac") {
                    ForEach(state.pairedMacPeers) { peer in
                        Button {
                            commandError = nil
                            lastActionFailed = false
                            searchText = ""
                            state.selectActiveRemotePeer(peer.deviceID)
                            state.connectActiveRemotePeer()
                        } label: {
                            if peer.deviceID == activePeer?.deviceID {
                                Label(peer.displayName, systemImage: "checkmark")
                            } else {
                                Text(peer.displayName)
                            }
                        }
                    }
                }
                Divider()
            }

            if let peer = activePeer {
                Button {
                    beginEditingPeer(peer)
                } label: {
                    Label("编辑连接地址", systemImage: "slider.horizontal.3")
                }
            }

            #if os(iOS)
            Button {
                presentScannerSheet()
            } label: {
                Label("扫码添加新 Mac", systemImage: "qrcode.viewfinder")
            }
            #endif

            Button {
                pasteInput = ""
                pasteError = nil
                showPasteSheet = true
            } label: {
                Label("粘贴配对链接", systemImage: "doc.on.clipboard")
            }

            if activePeer != nil {
                Divider()
                Button(role: .destructive) {
                    showUnpairConfirmation = true
                } label: {
                    Label("取消配对", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    // MARK: - Connection States & Console

    @ViewBuilder
    private var connectedConsoleOrStatusContent: some View {
        switch client.state {
        case .disconnected:
            statusCard(
                icon: "bolt.slash.fill",
                iconColor: palette.warning,
                title: "与 Mac 的连接已断开",
                detail: activePeer?.displayName
            ) {
                HStack(spacing: 10) {
                    Button {
                        commandError = nil
                        state.connectActiveRemotePeer()
                    } label: {
                        Label("立即重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)

                    if let peer = activePeer {
                        Button {
                            beginEditingPeer(peer)
                        } label: {
                            Label("编辑连接地址", systemImage: "slider.horizontal.3")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

        case .connecting(let detail):
            statusCard(
                icon: nil,
                iconColor: palette.accent,
                title: "正在连接 Mac",
                detail: detail
            ) {
                HStack(spacing: 10) {
                    Button {
                        commandError = nil
                        state.connectActiveRemotePeer()
                    } label: {
                        Label("立即重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)

                    if let peer = activePeer {
                        Button {
                            beginEditingPeer(peer)
                        } label: {
                            Label("编辑连接地址", systemImage: "slider.horizontal.3")
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

        case .authFailed(let message):
            statusCard(
                icon: "exclamationmark.shield.fill",
                iconColor: palette.danger,
                title: "配对鉴权失败",
                detail: message
            ) {
                VStack(spacing: 10) {
                    #if os(iOS)
                    Button {
                        presentScannerSheet()
                    } label: {
                        Label("重新扫码配对", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.danger)
                    #endif

                    Button {
                        pasteInput = ""
                        pasteError = nil
                        showPasteSheet = true
                    } label: {
                        Label("粘贴配对链接", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }

        case .unreachable(let message):
            statusCard(
                icon: "wifi.exclamationmark",
                iconColor: palette.warning,
                title: "无法连接到 Mac",
                detail: message
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if let peer = activePeer,
                       let hint = peer.lanHintHost?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !hint.isEmpty,
                       (peer.manualHost?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                        Text(L("局域网参考地址：\(hint)。若路由器屏蔽了局域网发现，可在「编辑连接地址」中一键填入固定地址。"))
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            let updated = Self.peerWithLanHintAsManualHost(peer)
                            commandError = nil
                            lastActionFailed = false
                            state.updatePairedMac(updated)
                        } label: {
                            Label("填入固定地址", systemImage: "arrow.down.doc")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(palette.accent)
                    }

                    HStack(spacing: 10) {
                        Button {
                            commandError = nil
                            state.connectActiveRemotePeer()
                        } label: {
                            Label("立即重试", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)

                        if let peer = activePeer {
                            Button {
                                beginEditingPeer(peer)
                            } label: {
                                Label("编辑连接地址", systemImage: "slider.horizontal.3")
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }

        case .connected(let channel, let rttMs):
            if let snapshot = client.snapshot {
                heroCard(snapshot: snapshot, channel: channel, rttMs: rttMs)
                rescueAndHealthCard(snapshot: snapshot)
                nodeListCard(snapshot: snapshot)
            } else {
                statusCard(
                    icon: nil,
                    iconColor: palette.accent,
                    title: "正在同步 Mac 状态…",
                    detail: Self.channelBadgeText(channel: channel, rttMs: rttMs)
                ) {
                    Button {
                        sendCommand(.getSnapshot)
                    } label: {
                        Label("刷新状态", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func statusCard<Actions: View>(
        icon: String?,
        iconColor: Color,
        title: LocalizedStringKey,
        detail: String?,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let icon {
                    Image(systemName: icon)
                        .font(.title3)
                        .foregroundStyle(iconColor)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                }

                Text(title)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
            }

            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actions()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard()
    }

    // MARK: - 1. Hero Card

    private func heroCard(
        snapshot: RemoteMacSnapshot,
        channel: RemoteConnectionChannel,
        rttMs: Int?
    ) -> some View {
        let heroShape = RoundedRectangle(cornerRadius: JinghaiPalette.heroCornerRadius, style: .continuous)
        let statusTitle: LocalizedStringKey = snapshot.isSwitchingTunnel
            ? "切换中…"
            : (snapshot.isVPNRunning ? "Mac VPN 已连接" : "Mac VPN 未连接")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                JinghaiSailboatEmblem(size: 46)
                    .shadow(color: Color.black.opacity(0.24), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(statusTitle)
                                .font(.title3.bold())
                                .foregroundStyle(palette.heroText)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            channelPill(channel: channel, rttMs: rttMs)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(statusTitle)
                                .font(.title3.bold())
                                .foregroundStyle(palette.heroText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            channelPill(channel: channel, rttMs: rttMs)
                        }
                    }

                    Text(activeNodeSubtitle(for: snapshot))
                        .font(.caption)
                        .foregroundStyle(palette.heroSubtext)
                        .lineLimit(1)

                    if snapshot.isVPNRunning && !snapshot.isSwitchingTunnel,
                       snapshot.connectedSince != nil || snapshot.autoStopDeadline != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    sessionTimingItems(snapshot: snapshot, now: context.date)
                                }
                                .fixedSize(horizontal: true, vertical: false)

                                VStack(alignment: .leading, spacing: 3) {
                                    sessionTimingItems(snapshot: snapshot, now: context.date)
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Toggle("Mac VPN 开关", isOn: Binding(
                    get: { snapshot.isVPNRunning && !snapshot.isSwitchingTunnel },
                    set: { sendCommand(.setVPN(enabled: $0)) }
                ))
                .toggleStyle(RemoteTunnelToggleStyle(isSwitching: snapshot.isSwitchingTunnel))
                .labelsHidden()
                .disabled(snapshot.isSwitchingTunnel || client.isPerformingAction)
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.35), value: snapshot.isVPNRunning)
            .animation(reduceMotion ? nil : .spring(duration: 0.35), value: snapshot.isSwitchingTunnel)

            if snapshot.directIP != nil || snapshot.proxyIP != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ipSummaryItems(snapshot: snapshot, middleTruncate: false)
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    VStack(alignment: .leading, spacing: 4) {
                        ipSummaryItems(snapshot: snapshot, middleTruncate: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous))
            }

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(height: 1)
                .padding(.vertical, 1)

            HStack {
                Text("代理模式")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.heroSubtext)
                Spacer()
                Picker("代理模式", selection: Binding(
                    get: { snapshot.proxyMode },
                    set: { newMode in
                        guard !snapshot.isSplitExitLocked, newMode != snapshot.proxyMode else { return }
                        sendCommand(.setProxyMode(mode: newMode))
                    }
                )) {
                    Text("全局").tag(ProxyMode.global)
                    Text("规则").tag(ProxyMode.rule)
                    Text("直连").tag(ProxyMode.direct)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .colorScheme(.dark)
                .frame(maxWidth: 260)
                .disabled(snapshot.isSplitExitLocked || client.isPerformingAction)
                .opacity(snapshot.isSplitExitLocked ? 0.58 : 1)
            }

            if snapshot.isSplitExitLocked {
                Label(
                    snapshot.splitExitBlockedReason ?? L("Mac 已开启分流方案，代理模式已固定为规则"),
                    systemImage: "lock.fill"
                )
                .font(.caption2)
                .foregroundStyle(palette.heroMoonGold)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottomTrailing) {
            ZStack(alignment: .bottomTrailing) {
                LinearGradient(
                    colors: [palette.heroGradientStart, palette.heroGradientEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                JinghaiWaveWatermark()
            }
        }
        .clipShape(heroShape)
        .overlay(heroShape.stroke(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: palette.shadowColor, radius: 18, y: 8)
    }

    @ViewBuilder
    private func sessionTimingItems(snapshot: RemoteMacSnapshot, now: Date) -> some View {
        if let since = snapshot.connectedSince {
            Text(L("已连接 \(Self.durationText(now.timeIntervalSince(since)))"))
                .font(.caption2.monospaced())
                .foregroundStyle(palette.heroSubtext.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        if let deadline = snapshot.autoStopDeadline {
            Label(
                AutoStopPresets.remainingText(until: deadline, now: now),
                systemImage: "timer"
            )
            .font(.caption2.monospaced().weight(.medium))
            .foregroundStyle(palette.heroMoonGold)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.14), in: Capsule())
        }
    }

    @ViewBuilder
    private func ipSummaryItems(snapshot: RemoteMacSnapshot, middleTruncate: Bool) -> some View {
        if let direct = snapshot.directIP {
            HStack(spacing: 4) {
                Text("直连 IP")
                    .font(.caption2)
                    .foregroundStyle(palette.heroSubtext)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(direct)
                    .font(.caption2.monospaced().weight(.medium))
                    .foregroundStyle(palette.heroText)
                    .lineLimit(1)
                    .truncationMode(middleTruncate ? .middle : .tail)
            }
        }
        if let proxy = snapshot.proxyIP {
            HStack(spacing: 4) {
                Text("出口 IP")
                    .font(.caption2)
                    .foregroundStyle(palette.heroSubtext)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(snapshot.proxyCountry.map { "\(proxy) (\($0))" } ?? proxy)
                    .font(.caption2.monospaced().weight(.medium))
                    .foregroundStyle(palette.heroText)
                    .lineLimit(1)
                    .truncationMode(middleTruncate ? .middle : .tail)
            }
        }
    }

    private func channelPill(channel: RemoteConnectionChannel, rttMs: Int?) -> some View {
        let dotColor: Color = {
            switch channel {
            case .lanBonjour: return palette.heroStatusConnected
            case .tailscale:  return palette.heroMoonGold
            case .manual:     return Color.white
            }
        }()
        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(Self.channelBadgeText(channel: channel, rttMs: rttMs))
                .font(.caption2.monospaced().weight(.semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color.white.opacity(0.14), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
    }

    private func activeNodeSubtitle(for snapshot: RemoteMacSnapshot) -> String {
        if snapshot.isVPNRunning {
            if let name = snapshot.appliedNodeName {
                let proto = (snapshot.appliedProtocol?.rawValue ?? "direct").uppercased()
                return "\(name) · \(proto)"
            }
            return L("正在确认实际连接")
        }
        if snapshot.proxyMode == .direct {
            return L("直连 · 无需节点")
        }
        if let current = snapshot.nodes.first(where: { $0.id == snapshot.currentNodeID }) {
            return "\(current.name) · \(current.protocolType.rawValue.uppercased())"
        }
        return L("未选择节点")
    }

    // MARK: - 2. Rescue & Health Card

    private func rescueAndHealthCard(snapshot: RemoteMacSnapshot) -> some View {
        let hasHealthAlert = snapshot.healthSuspectNodeName != nil || snapshot.tunnelError != nil

        return VStack(alignment: .leading, spacing: 10) {
            if hasHealthAlert {
                VStack(alignment: .leading, spacing: 6) {
                    if let suspect = snapshot.healthSuspectNodeName {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.danger)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("节点疑似故障：\(suspect)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.danger)
                                Text(snapshot.healthSuspectReason ?? L("代理上行还在发、下行却没有回流"))
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let tunnelErr = snapshot.tunnelError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "xmark.octagon.fill")
                                .foregroundStyle(palette.danger)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Mac 隧道异常")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.danger)
                                Text(tunnelErr)
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.dangerSoft,
                    in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                )
            } else {
                JinghaiSectionHeader(
                    title: "救网与状态同步",
                    systemImage: "wand.and.stars",
                    color: palette.accent
                )
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    rescueButtons(snapshot: snapshot, hasHealthAlert: hasHealthAlert)
                }
                VStack(spacing: 8) {
                    rescueButtons(snapshot: snapshot, hasHealthAlert: hasHealthAlert)
                }
            }

            if snapshot.isSplitExitLocked {
                Text("Mac 已开启分流方案，已禁用自动择优")
                    .font(.caption2)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if client.isPerformingAction {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在向 Mac 发送指令…")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            } else if let feedback = Self.actionFeedback(
                commandError: commandError,
                lastActionMessage: client.lastActionMessage,
                lastActionFailed: lastActionFailed
            ) {
                Label(
                    feedback.message,
                    systemImage: feedback.isError ? "exclamationmark.circle" : "info.circle"
                )
                .font(.caption)
                .foregroundStyle(feedback.isError ? palette.danger : palette.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard()
    }

    @ViewBuilder
    private func rescueButtons(snapshot: RemoteMacSnapshot, hasHealthAlert: Bool) -> some View {
        Button {
            sendCommand(.autoSelectBestNode)
        } label: {
            Label("一键择优救网", systemImage: "wand.and.stars")
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(hasHealthAlert ? palette.danger : palette.accent)
        .disabled(snapshot.isSplitExitLocked || client.isPerformingAction)

        Button {
            sendCommand(.getSnapshot)
        } label: {
            Label("刷新状态", systemImage: "arrow.clockwise")
                .font(.callout.weight(.medium))
                .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(palette.accent)
        .disabled(client.isPerformingAction)
    }

    // MARK: - 3. Searchable Mac Node List

    private func nodeListCard(snapshot: RemoteMacSnapshot) -> some View {
        let filtered = Self.filterNodes(snapshot.nodes, query: searchText)
        let activeNodeID = snapshot.isVPNRunning
            ? (snapshot.appliedNodeID ?? snapshot.currentNodeID)
            : snapshot.currentNodeID

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                JinghaiSectionHeader(
                    title: "Mac 节点列表",
                    systemImage: "server.rack",
                    color: palette.accent
                )
                Spacer()
                Text(verbatim: "\(filtered.count) / \(snapshot.nodes.count)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.secondaryText)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
                TextField("搜索 Mac 节点…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.body)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.secondaryText)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(
                palette.cardElevated,
                in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    .stroke(palette.cardBorderBottom, lineWidth: 1)
            )

            if snapshot.nodes.isEmpty {
                ContentUnavailableView {
                    Label("Mac 暂无可用节点", systemImage: "tray")
                } description: {
                    Text("请先在 Mac 端添加订阅或节点。")
                }
                .padding(.vertical, 12)
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .padding(.vertical, 12)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filtered) { node in
                        remoteNodeRow(
                            node: node,
                            isActive: node.id == activeNodeID,
                            disabled: snapshot.isSplitExitLocked || client.isPerformingAction
                        )
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard()
    }

    private func remoteNodeRow(
        node: RemoteNodeSummary,
        isActive: Bool,
        disabled: Bool
    ) -> some View {
        Button {
            sendCommand(.selectNode(nodeID: node.id))
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.connected)
                                .accessibilityLabel("当前已选节点")
                        }
                        Text(node.name)
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)

                        if node.isExcluded {
                            JinghaiPillBadge(
                                text: L("已排除"),
                                foreground: palette.offline,
                                background: palette.offlineSoft
                            )
                        }

                        if let rate = node.effectiveRate, rate != 1.0 {
                            let rateLabel = rate == rate.rounded()
                                ? String(format: "%.0fx", rate)
                                : String(format: "%gx", rate)
                            let rateColor = rate < 1.0 ? palette.connected : palette.warning
                            JinghaiPillBadge(
                                text: rateLabel,
                                foreground: rateColor,
                                background: rateColor.opacity(0.16),
                                monospaced: true
                            )
                        }
                    }

                    HStack(spacing: 6) {
                        Text(verbatim: node.protocolType.rawValue.uppercased())
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                palette.accentSoft,
                                in: RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous)
                            )

                        if !node.region.isEmpty {
                            Text(node.region)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    if let ms = node.lastLatencyMs {
                        let color = palette.directLatencyColor(for: ms)
                        JinghaiPillBadge(
                            text: "\(ms) ms",
                            foreground: color,
                            background: color.opacity(0.16),
                            monospaced: true
                        )
                    } else {
                        Text("—")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
                    }

                    if let pms = node.lastProxiedLatencyMs {
                        let pColor = palette.proxiedLatencyColor(for: pms)
                        JinghaiPillBadge(
                            text: "\(pms) ms",
                            systemImage: "point.3.connected.trianglepath.dotted",
                            foreground: pColor,
                            background: pColor.opacity(0.16),
                            monospaced: true
                        )
                    }
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44, alignment: .leading)
            .background(
                isActive ? palette.accentSoft : palette.cardElevated,
                in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    .stroke(isActive ? palette.accent.opacity(0.65) : palette.cardBorderBottom, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.68 : 1)
    }

    // MARK: - Top-Level Sheets

    #if os(iOS)
    private var scannerSheet: some View {
        ZStack(alignment: .bottom) {
            QRCodeScannerView(
                onScan: { value in
                    do {
                        _ = try state.pairMac(fromURI: value)
                        pendingOpenPasteSheetAfterScannerDismiss = false
                        showScannerSheet = false
                        scannerError = nil
                        commandError = nil
                        lastActionFailed = false
                        state.connectActiveRemotePeer()
                        state.showToast(L("已配对 Mac"))
                    } catch {
                        scannerError = Self.pairingErrorDescription(error)
                    }
                },
                onError: { message in
                    scannerError = message
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                if let err = scannerError {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("扫码配对失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.danger)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            pasteInput = ""
                            pasteError = nil
                            pendingOpenPasteSheetAfterScannerDismiss = true
                            showScannerSheet = false
                        } label: {
                            Label("改用粘贴配对链接", systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                    }
                    .padding(14)
                    .jinghaiGlassCard()
                }

                HStack {
                    Button {
                        showScannerSheet = false
                    } label: {
                        Text("取消")
                            .frame(minWidth: 72, minHeight: 44)
                    }
                    .padding(.horizontal, 12)
                    .background(.regularMaterial, in: Capsule())
                    Spacer()
                }
            }
            .padding()
        }
    }
    #endif

    private var pastePairingSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴 Mac 版轻舟「设置 → 高级网络 → 手机远程控制」中的配对链接（以 qingzhou-remote:// 开头）。")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                TextEditor(text: $pasteInput)
                    .font(.body.monospaced())
                    .frame(minHeight: 120)
                    .padding(6)
                    .background(
                        palette.cardElevated,
                        in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                            .stroke(palette.cardBorderTop, lineWidth: 1)
                    )

                Button {
                    pasteFromClipboard()
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)

                if let err = pasteError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding()
            .background(JinghaiCanvasBackground())
            .navigationTitle("粘贴配对链接")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showPasteSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("配对") {
                        do {
                            _ = try state.pairMac(fromURI: pasteInput)
                            showPasteSheet = false
                            pasteInput = ""
                            pasteError = nil
                            commandError = nil
                            lastActionFailed = false
                            state.connectActiveRemotePeer()
                            state.showToast(L("已配对 Mac"))
                        } catch {
                            pasteError = Self.pairingErrorDescription(error)
                        }
                    }
                    .disabled(pasteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var editPeerSheet: some View {
        NavigationStack {
            Form {
                Section("设备名称") {
                    TextField("Mac 名称", text: $editDisplayName)
                }

                Section {
                    TextField("Tailscale IP / 主机（可选）", text: $editTailscaleHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif

                    TextField("固定地址（可选，优先于 Tailscale）", text: $editManualHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif

                    TextField("端口", text: $editPortText)
                        .font(.body.monospacedDigit())
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif

                    if let hint = editLanHintHost?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("局域网参考地址")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                Spacer()
                                Text(hint)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.primaryText)
                            }
                            Button {
                                if let source = editPeerSource {
                                    let copied = Self.peerWithLanHintAsManualHost(source)
                                    editManualHost = copied.manualHost ?? ""
                                }
                            } label: {
                                Label("填入固定地址", systemImage: "arrow.down.doc")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text("连接地址")
                } footer: {
                    Text("参考地址仅用于手动填入固定地址，不会在陌生 Wi-Fi 下自动拨号。")
                }

                if let err = editError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .jinghaiListSurface()
            .navigationTitle("编辑连接地址")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showEditPeerSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saveEditedPeer()
                    }
                }
            }
        }
    }

    // MARK: - Actions & Helpers

    #if os(iOS)
    private func presentScannerSheet() {
        scannerError = nil
        pendingOpenPasteSheetAfterScannerDismiss = false
        showScannerSheet = true
    }
    #endif

    private func sendCommand(_ action: RemoteControlAction) {
        commandError = nil
        Task { @MainActor in
            do {
                let response = try await client.send(action)
                if response.ok {
                    commandError = nil
                    if action != .getSnapshot {
                        lastActionFailed = false
                    }
                } else {
                    if action != .getSnapshot {
                        lastActionFailed = true
                    }
                    commandError = response.errorMessage
                }
            } catch {
                commandError = error.localizedDescription
            }
        }
    }

    private func pasteFromClipboard() {
        #if os(iOS)
        let clipboardText = UIPasteboard.general.string
        #elseif os(macOS)
        let clipboardText = NSPasteboard.general.string(forType: .string)
        #else
        let clipboardText: String? = nil
        #endif
        if let value = clipboardText, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pasteInput = value
            pasteError = nil
        } else {
            pasteError = L("剪贴板为空，请先在 Mac 端复制配对链接")
        }
    }

    private func beginEditingPeer(_ peer: PairedMacPeer) {
        editPeerSource = peer
        editDisplayName = peer.displayName
        editTailscaleHost = peer.tailscaleHost ?? ""
        editManualHost = peer.manualHost ?? ""
        editPortText = String(peer.port)
        editLanHintHost = peer.lanHintHost
        editError = nil
        showEditPeerSheet = true
    }

    private func saveEditedPeer() {
        guard let source = editPeerSource else { return }
        let name = editDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            editError = L("请输入 Mac 设备名称")
            return
        }
        let portString = editPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(portString), port > 0 else {
            editError = L("端口须为 1–65535 之间的整数")
            return
        }
        let tsHost = editTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let manualHost = editManualHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if containsInvalidHostChars(tsHost) || containsInvalidHostChars(manualHost) {
            editError = L("主机地址格式无效，请勿包含空格或换行")
            return
        }

        var updated = source
        updated.displayName = name
        updated.tailscaleHost = tsHost.isEmpty ? nil : tsHost
        updated.manualHost = manualHost.isEmpty ? nil : manualHost
        updated.port = port

        commandError = nil
        lastActionFailed = false
        state.updatePairedMac(updated)
        showEditPeerSheet = false
    }

    private func containsInvalidHostChars(_ raw: String) -> Bool {
        raw.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
    }
}

/// 远程控制卡片专用 VPN 滑轨开关，样式对齐首页 Hero 开关并满足 iOS 44pt 触控热区。
private struct RemoteTunnelToggleStyle: ToggleStyle {
    var isSwitching: Bool
    @Environment(\.colorScheme) private var colorScheme

    #if os(macOS)
    private static let trackWidth: CGFloat = 40
    private static let trackHeight: CGFloat = 23
    #else
    private static let trackWidth: CGFloat = 51
    private static let trackHeight: CGFloat = 31
    #endif

    func makeBody(configuration: Configuration) -> some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        let offTrack = Color.white.opacity(0.26)
        let track: Color = isSwitching
            ? palette.toggleTrackSwitching
            : (configuration.isOn ? palette.toggleTrackOn : offTrack)

        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)
                    .frame(width: Self.trackWidth, height: Self.trackHeight)
                Circle()
                    .fill(.white)
                    .frame(width: Self.trackHeight - 4, height: Self.trackHeight - 4)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
                    .padding(2)
                    .offset(x: configuration.isOn ? Self.trackWidth - Self.trackHeight : 0)
            }
            #if os(iOS)
            .frame(minWidth: Self.trackWidth, minHeight: 44)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mac VPN 开关")
        .accessibilityValue(isSwitching ? L("切换中…") : (configuration.isOn ? L("已连接") : L("未连接")))
    }
}
