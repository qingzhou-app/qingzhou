import SwiftUI
import QingzhouCore
import QingzhouSpeedTest
#if os(macOS)
import AppKit
#endif

public struct HomeView: View {
    @Bindable var state: AppState
    @State private var isRefreshingIP = false
    @State private var showMonthlyTraffic = false
    @State private var showEmptySetupSheet = false
    #if os(iOS)
    /// iOS 上「连接」不再占 tab（tab 收敛到 5 个），从流量卡的入口 push 进来。
    @State private var showConnections = false
    @State private var showRemoteControl = false
    #endif

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            JinghaiCanvasBackground()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: 14) {
                        if FailoverBanner.shouldShow(state: state) {
                            FailoverBanner(state: state)
                        }
                        HomeVPNSwitchCard(state: state, showEmptySetupSheet: $showEmptySetupSheet)
                        if Self.shouldShowQuickStart(
                            nodeCount: state.nodes.count,
                            subscriptionCount: state.subscriptions.count,
                            proxyMode: state.settings.proxyMode
                        ) {
                            HomeQuickStartCard(state: state)
                        }
                        // Tier 1: 多跳链路与出口溯源（全宽突出展示，保留截图锚点）
                        SplitExitPipelineCard(state: state, isRefreshingIP: $isRefreshingIP)
                            .id("qz-card-network")
                        // Tier 2: 核心运维与测速网格（拆分为独立子 View struct，隔离 1Hz 流量采样重绘）
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 300), spacing: 14)],
                            spacing: 14
                        ) {
                            HomeTrafficCard(
                                state: state,
                                showMonthlyTraffic: $showMonthlyTraffic,
                                onOpenConnections: {
                                    #if os(iOS)
                                    showConnections = true
                                    #else
                                    state.activeSection = .connections
                                    #endif
                                }
                            )
                            HomeCurrentNodeCard(state: state)
                            HomeSubscriptionCard(state: state)
                            HomeSpeedTestCard(state: state)
                        }
                        // Tier 3: 低频系统元信息收敛到底部状态条
                        HomeSystemMetadataStrip(state: state)
                    }
                    .padding()
                }
                .scrollContentBackground(.hidden)
                // App Store 截图 demo 钩子（-qz-screenshot 才可达）：以「公网链路卡」为锚滚动页面
                .task {
                    if let y = ScreenshotDemoMode.scrollAnchorY {
                        try? await Task.sleep(for: .milliseconds(700))
                        scrollProxy.scrollTo("qz-card-network", anchor: UnitPoint(x: 0.5, y: y))
                    }
                }
            }
        }
        .navigationTitle(AppSection.home.localizedTitle(language: state.effectiveLanguage))
        .sheet(isPresented: $showMonthlyTraffic) {
            NavigationStack { DomainTrafficView(state: state) }
        }
        .sheet(isPresented: $showEmptySetupSheet) {
            HomeEmptySetupSheet(state: state, isPresented: $showEmptySetupSheet)
        }
        // 注意：之前在这里 .task { await firstLoad() } 会和 app entry 的 .task 重复触发
        // refreshRemoteRules / refreshPublicIPInfo，启动时争抢主线程导致 UI 卡顿。
        // 现在统一由 app entry 调度，HomeView 只读 state。
        .alert(
            "VPN 启动失败",
            isPresented: Binding(
                get: { state.tunnelError != nil },
                set: { if !$0 { state.tunnelError = nil } }
            ),
            presenting: state.tunnelError
        ) { _ in
            Button("好") { state.tunnelError = nil }
        } message: { msg in
            Text(msg)
        }
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showRemoteControl = true
                } label: {
                    Image(systemName: "desktopcomputer")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("遥控 Mac")
            }
        }
        .navigationDestination(isPresented: $showConnections) {
            ConnectionsView(state: state)
        }
        .navigationDestination(isPresented: $showRemoteControl) {
            RemoteControlView(state: state)
        }
        // App Store 截图 demo 钩子（-qz-screenshot 才可达）：连接明细 / 域名分析都挂在
        // 首页入口之后，自动替用户走一步 push —— 与真实点「查看连接明细」到达的状态一致。
        .task {
            if ScreenshotDemoMode.wantsConnectionsPush {
                try? await Task.sleep(for: .milliseconds(500))
                showConnections = true
            }
        }
        #endif
        // 触觉反馈（iOS；macOS 上这些反馈类型是 no-op）：
        // 开成功 .success、失败 .error、手动关一记轻 impact。只挂关键节点，不滥用。
        .sensoryFeedback(trigger: state.isVPNRunning) { wasOn, isOn in
            if isOn && !wasOn { return .success }
            if wasOn && !isOn { return .impact(weight: .light) }
            return nil
        }
        .sensoryFeedback(.error, trigger: state.tunnelError) { _, new in new != nil }
    }

    // MARK: - 纯判断辅助（供单测直接调用）

    nonisolated static func shouldShowHeroStatusPill(isVPNRunning: Bool, isSwitchingTunnel: Bool) -> Bool {
        isVPNRunning || isSwitchingTunnel
    }

    /// 新用户首启且无任何节点/订阅、非直连模式时展示「快速开始」引导卡。
    nonisolated static func shouldShowQuickStart(
        nodeCount: Int,
        subscriptionCount: Int,
        proxyMode: ProxyMode
    ) -> Bool {
        nodeCount == 0 && subscriptionCount == 0 && proxyMode != .direct
    }

    /// 秒数 → "1:23:45"（小时不补零，分秒补零）。
    nonisolated static func durationText(_ interval: TimeInterval) -> String {
        let s = Int(interval)
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}

// MARK: - 首启快速开始引导卡与弹窗

private struct HomeQuickStartCard: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Card(title: "快速开始", systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                Text("还没有配置代理节点。可任选以下方式快速完成首启，或切换直连模式观测本机网络流量：")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        quickStartButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        quickStartButtons
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var quickStartButtons: some View {
        Button {
            state.activeSection = .subscriptions
        } label: {
            Label("添加订阅", systemImage: "tray.and.arrow.down")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.accentSoft, in: Capsule())
                .foregroundStyle(palette.accent)
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Button {
            state.activeSection = .nodes
        } label: {
            Label("粘贴链接 / 扫码", systemImage: "qrcode.viewfinder")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.cardElevated, in: Capsule())
                .foregroundStyle(palette.primaryText)
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        Button {
            state.setProxyMode(.direct)
        } label: {
            Label("纯直连观测", systemImage: "eye")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(palette.connectedSoft, in: Capsule())
                .foregroundStyle(palette.connected)
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HomeEmptySetupSheet: View {
    @Bindable var state: AppState
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    JinghaiSailboatEmblem(size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("先添加节点或订阅")
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        Text("当前代理模式需要至少一个可用节点才能开启 VPN。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(spacing: 10) {
                    Button {
                        isPresented = false
                        state.activeSection = .subscriptions
                    } label: {
                        Label("去添加订阅", systemImage: "tray.full")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        isPresented = false
                        state.activeSection = .nodes
                    } label: {
                        Label("去粘贴节点链接 / 扫码导入", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        state.setProxyMode(.direct)
                        isPresented = false
                    } label: {
                        Label("切换为纯直连观测模式（无需节点）", systemImage: "eye")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("快速开始")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后") { isPresented = false }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 280)
        #endif
    }
}

// MARK: - 静海航行 Hero 控制条（独立子视图）

private struct HomeVPNSwitchCard: View {
    @Bindable var state: AppState
    @Binding var showEmptySetupSheet: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    /// 空节点且非直连模式下点击开启：弹出快速开始引导 Sheet 而非直接触发报错 Alert。
    private var guardedVPNBinding: Binding<Bool> {
        Binding(
            get: { state.isVPNRunning },
            set: { wantOn in
                if wantOn && state.nodes.isEmpty && state.settings.proxyMode != .direct {
                    showEmptySetupSheet = true
                    return
                }
                state.vpnRunningBinding.wrappedValue = wantOn
            }
        )
    }

    var body: some View {
        let heroShape = RoundedRectangle(cornerRadius: JinghaiPalette.heroCornerRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                JinghaiSailboatEmblem(size: 46)
                    .shadow(color: Color.black.opacity(0.24), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text(statusText)
                                .font(.title3.bold())
                                .foregroundStyle(palette.heroText)
                                .lineLimit(1)
                                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)

                            heroInlineBadges
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(statusText)
                                .font(.title3.bold())
                                .foregroundStyle(palette.heroText)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .minimumScaleFactor(0.85)

                            if hasHeroInlineBadges {
                                HStack(spacing: 6) {
                                    heroInlineBadges
                                }
                            }
                        }
                    }

                    #if os(macOS)
                    if state.isSplitExitModeLocked {
                        if let split = state.activeSplitExit {
                            Text("分流出口：\(split.exit.name) → \(split.hop.name)")
                                .font(.caption)
                                .foregroundStyle(palette.heroSubtext)
                                .lineLimit(1)
                        } else {
                            Text("分流未就绪（请完成配置）")
                                .font(.caption)
                                .foregroundStyle(palette.heroMoonGold)
                                .lineLimit(1)
                        }
                    } else {
                        tunnelSubtitleText(foreground: palette.heroSubtext)
                            .lineLimit(1)
                    }
                    #else
                    tunnelSubtitleText(foreground: palette.heroSubtext)
                        .lineLimit(1)
                    #endif

                    // 已连接时长 + 本次会话累计流量：安全感信号，独立一行不挤倒计时胶囊。
                    if state.isVPNRunning, !state.isSwitchingTunnel,
                       let since = state.connectedSince {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(sessionStatusLine(since: since, now: context.date))
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.heroSubtext.opacity(0.92))
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                        }
                    }
                }

                Spacer(minLength: 4)

                Toggle("VPN 开关", isOn: guardedVPNBinding)
                    .toggleStyle(TunnelToggleStyle(isSwitching: state.isSwitchingTunnel, onHero: true))
                    .labelsHidden()
                    // 热切换窗口内禁点：重启中途再启停会和 stop→start 时序打架
                    .disabled(state.isSwitchingTunnel)
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.35), value: state.isVPNRunning)
            .animation(reduceMotion ? nil : .spring(duration: 0.35), value: state.isSwitchingTunnel)

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(height: 1)
                .padding(.vertical, 2)

            proxyModeRow

            #if os(macOS)
            if state.isSplitExitModeLocked {
                Label("分流方案已固定为规则模式", systemImage: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(palette.heroMoonGold)
            }
            #endif
        }
        .padding(14)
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
    private var proxyModeRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("代理模式")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.heroSubtext)
                proxyModeControl(fullWidth: true)
            }
        } else {
            HStack {
                Text("代理模式")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.heroSubtext)
                Spacer()
                proxyModeControl(fullWidth: false)
            }
        }
    }

    @ViewBuilder
    private func proxyModeControl(fullWidth: Bool) -> some View {
        #if os(macOS)
        ProxyModeSegmentedControl(
            selection: state.proxyModeBinding,
            title: Self.label(for:),
            onHero: true
        )
        .frame(maxWidth: fullWidth ? .infinity : 280)
        .disabled(state.isSplitExitModeLocked)
        .opacity(state.isSplitExitModeLocked ? 0.58 : 1)
        #else
        Picker("代理模式", selection: state.proxyModeBinding) {
            ForEach(ProxyMode.allCases, id: \.self) { m in
                Text(Self.label(for: m)).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .colorScheme(.dark)
        .frame(maxWidth: fullWidth ? .infinity : 280)
        #endif
    }

    private var hasHeroInlineBadges: Bool {
        HomeView.shouldShowHeroStatusPill(
            isVPNRunning: state.isVPNRunning,
            isSwitchingTunnel: state.isSwitchingTunnel
        ) || (state.autoStopDeadline != nil && state.isVPNRunning && !state.isSwitchingTunnel)
    }

    @ViewBuilder
    private var heroInlineBadges: some View {
        if HomeView.shouldShowHeroStatusPill(isVPNRunning: state.isVPNRunning, isSwitchingTunnel: state.isSwitchingTunnel) {
            heroStatusPill
        }

        // 定时关闭倒计时：月牙暖金胶囊，每秒随 TimelineView 重算
        if let deadline = state.autoStopDeadline,
           state.isVPNRunning, !state.isSwitchingTunnel {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Label(
                    AutoStopPresets.remainingText(until: deadline, now: context.date),
                    systemImage: "timer"
                )
                .font(.caption2.monospaced().weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                .foregroundStyle(palette.heroMoonGold)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.24), in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var heroStatusPill: some View {
        let dotColor: Color = state.isSwitchingTunnel ? palette.heroStatusSwitching
            : (state.isVPNRunning ? palette.heroStatusConnected : palette.heroStatusOffline)
        let pillLabel: String = {
            if state.isSwitchingTunnel { return L("切换中…") }
            if state.isVPNRunning {
                if let active = state.runningNode ?? state.currentNode,
                   let ms = active.lastLatencyMs {
                    return "\(active.protocolType.rawValue.uppercased()) · \(ms) ms"
                }
                return L("已保护")
            }
            return L("未连接")
        }()

        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.75))
                .frame(width: 7, height: 7)
            Text(pillLabel)
                .font(.caption2.monospaced().weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
        }
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        // 提高胶囊底色深色不透明度，确保切换态暖黄圆点在浅色模式下对比度 ≥ 3:1
        .background(Color.black.opacity(0.28), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
    }

    @ViewBuilder
    private func tunnelSubtitleText(foreground: Color) -> some View {
        if state.isVPNRunning, let applied = state.appliedTunnelConfiguration {
            Text("\(applied.nodeName) · \((applied.protocolType?.rawValue ?? "direct").uppercased())")
                .font(.caption).foregroundStyle(foreground)
        } else if state.isVPNRunning {
            Text("正在确认实际连接").font(.caption).foregroundStyle(foreground)
        } else if state.settings.proxyMode == .direct {
            Text("直连 · 无需节点").font(.caption).foregroundStyle(foreground)
        } else if let n = state.currentNode {
            Text("\(n.name) · \(n.protocolType.rawValue.uppercased())")
                .font(.caption).foregroundStyle(foreground)
        } else {
            Text("未选择节点").font(.caption).foregroundStyle(foreground)
        }
    }

    private func sessionStatusLine(since: Date, now: Date) -> String {
        var line = L("已连接 \(HomeView.durationText(max(0, now.timeIntervalSince(since))))")
        if let latest = state.trafficHistory.latest {
            line += L(" · ↑ \(ByteFormatter.format(latest.uploadBytes)) ↓ \(ByteFormatter.format(latest.downloadBytes))")
        }
        return line
    }

    private var statusText: String {
        state.isSwitchingTunnel ? L("切换中…") : (state.isVPNRunning ? L("VPN 已连接") : L("VPN 未连接"))
    }

    private static func label(for mode: ProxyMode) -> String {
        switch mode {
        case .global: return L("全局")
        case .rule:   return L("规则")
        case .direct: return L("直连")
        }
    }

    /// VPN 主开关的自绘滑轨样式：胶囊轨道 + 白色圆钮，支持 Hero 深蓝背景。
    private struct TunnelToggleStyle: ToggleStyle {
        var isSwitching: Bool
        var onHero: Bool = false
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
            let offTrack = onHero ? Color.white.opacity(0.26) : Color.secondary.opacity(0.3)
            let track: Color = isSwitching ? palette.toggleTrackSwitching
                : (configuration.isOn ? palette.toggleTrackOn : offTrack)
            Button {
                configuration.isOn.toggle()
            } label: {
                ZStack(alignment: .leading) {
                    Capsule().fill(track)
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
            .accessibilityLabel("VPN 开关")
            .accessibilityValue(isSwitching ? L("切换中…") : (configuration.isOn ? L("已连接") : L("未连接")))
        }
    }

    #if os(macOS)
    private struct ProxyModeSegmentedControl: View {
        @Binding var selection: ProxyMode
        let title: (ProxyMode) -> String
        var onHero: Bool = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            HStack(spacing: 2) {
                ForEach(ProxyMode.allCases, id: \.self) { mode in
                    let isSelected = selection == mode
                    Button {
                        selection = mode
                    } label: {
                        Text(title(mode))
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(
                                onHero
                                    ? (isSelected ? Color.white : Color.white.opacity(0.82))
                                    : (isSelected ? Color.white : Color.primary)
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(onHero ? Color.white.opacity(0.24) : Color(nsColor: .controlAccentColor))
                                        .overlay(
                                            Capsule().stroke(
                                                onHero ? Color.white.opacity(0.32) : Color.clear,
                                                lineWidth: 1
                                            )
                                        )
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(2.5)
            .background(
                onHero ? Color.white.opacity(0.12) : Color.primary.opacity(0.06),
                in: Capsule()
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selection)
        }
    }
    #endif
}

// MARK: - 独立子卡片（隔离 @Observable 观察域，1Hz 流量采样仅重绘 HomeTrafficCard）

private struct HomeTrafficCard: View {
    @Bindable var state: AppState
    @Binding var showMonthlyTraffic: Bool
    let onOpenConnections: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Card(title: "流量统计", systemImage: "chart.bar") {
            let latest = state.trafficHistory.latest
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 14) {
                    Label {
                        Text(verbatim: "\(ByteFormatter.format(latest?.downloadSpeedBps ?? 0))/s")
                    } icon: {
                        Image(systemName: "arrow.down")
                    }
                    .font(.callout.monospaced().weight(.semibold))
                    .foregroundStyle(palette.waveDown)
                    Label {
                        Text(verbatim: "\(ByteFormatter.format(latest?.uploadSpeedBps ?? 0))/s")
                    } icon: {
                        Image(systemName: "arrow.up")
                    }
                    .font(.callout.monospaced().weight(.semibold))
                    .foregroundStyle(palette.waveUp)
                    Spacer()
                }

                TrafficWaveform(history: state.trafficHistory)
                    .frame(height: 96)

                HStack {
                    statRowInline("总上行", value: ByteFormatter.format(latest?.uploadBytes ?? 0))
                    Spacer(minLength: 12)
                    statRowInline("总下行", value: ByteFormatter.format(latest?.downloadBytes ?? 0))
                }

                if let xs = state.outboundStats {
                    if let share = xs.proxyShare {
                        proxyDirectSplitBar(proxyShare: share)
                    }
                    statRow(
                        "代理 / 直连",
                        value: "\(ByteFormatter.format(xs.proxy.totalBytes)) / \(ByteFormatter.format(xs.direct.totalBytes))"
                            + (xs.proxyShare.map { String(format: L("（代理 %.0f%%）"), $0 * 100) } ?? "")
                    )
                }

                HStack {
                    Button { showMonthlyTraffic = true } label: {
                        Label("域名流量分析", systemImage: "chart.bar.xaxis")
                            .font(.caption.weight(.medium))
                            #if os(iOS)
                            .frame(minHeight: 44)
                            #endif
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(palette.accent)
                    #if os(iOS)
                    Spacer()
                    Button {
                        onOpenConnections()
                    } label: {
                        Label("查看连接明细", systemImage: "list.bullet.rectangle")
                            .font(.caption.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(palette.accent)
                    #endif
                }
            }
        }
    }

    private func proxyDirectSplitBar(proxyShare: Double) -> some View {
        let clamped = min(max(proxyShare, 0), 1)
        return GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.connected.opacity(0.45))
                    .frame(width: w, height: 6)
                Capsule()
                    .fill(palette.waveDown)
                    .frame(width: max(clamped > 0 ? 4 : 0, w * clamped), height: 6)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private func statRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(palette.secondaryText)
            Spacer()
            Text(value).font(.caption.monospaced()).foregroundStyle(palette.primaryText)
        }
    }

    private func statRowInline(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption2).foregroundStyle(palette.secondaryText)
            Text(value).font(.caption.monospaced().weight(.medium)).foregroundStyle(palette.primaryText)
        }
    }
}

private struct HomeCurrentNodeCard: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Card(title: "当前节点", systemImage: "server.rack") {
            VStack(alignment: .leading, spacing: 8) {
                #if os(macOS)
                if state.isSplitExitModeLocked {
                    if let split = state.activeSplitExit {
                        Text("分流出口：\(split.exit.name) → \(split.hop.name)")
                            .font(.caption).foregroundStyle(palette.secondaryText)
                    } else {
                        Text("分流未就绪（请完成配置）")
                            .font(.caption).foregroundStyle(palette.warning)
                    }
                }
                #endif
                if state.isVPNRunning {
                    if let applied = state.appliedTunnelConfiguration {
                        Text("实际连接：\(applied.nodeName)")
                            .font(.caption).foregroundStyle(palette.secondaryText)
                    } else {
                        Text("正在确认实际连接")
                            .font(.caption).foregroundStyle(palette.secondaryText)
                    }
                }
                if let node = state.currentNode {
                    VStack(alignment: .leading, spacing: 6) {
                        if state.isVPNRunning {
                            Text("已选择").font(.caption).foregroundStyle(palette.secondaryText)
                        }
                        Text(node.name)
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        Text("\(node.protocolType.rawValue.uppercased()) · \(node.host):\(node.port)")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
                        HStack {
                            latencyChip(node.lastLatencyMs)
                            if let t = node.lastTestedAt {
                                Text("测于 \(t.formatted(.relative(presentation: .named).locale(locale)))")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Button {
                                state.activeSection = .nodes
                            } label: {
                                Text("切换节点")
                                    .font(.caption.weight(.medium))
                                    #if os(iOS)
                                    .frame(minWidth: 44, minHeight: 44)
                                    #endif
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(palette.accent)
                        }
                    }
                } else {
                    HomeEmptyCard(icon: "questionmark.circle", text: "未选择节点", cta: "去节点页选择") {
                        state.activeSection = .nodes
                    }
                }
            }
        }
    }

    private func latencyChip(_ ms: Int?) -> some View {
        Group {
            if let ms {
                let c = palette.latencyColor(for: ms)
                Text("\(ms) ms")
                    .font(.caption.monospaced().weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(c.opacity(0.16))
                    .foregroundStyle(c)
                    .clipShape(Capsule())
                    .accessibilityLabel(L("当前节点延迟 \(ms) 毫秒"))
            } else {
                Text("未测速")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(palette.offlineSoft)
                    .foregroundStyle(palette.secondaryText)
                    .clipShape(Capsule())
            }
        }
    }
}

private struct HomeSubscriptionCard: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Card(title: "订阅", systemImage: "tray.full") {
            if state.subscriptions.isEmpty {
                HomeEmptyCard(icon: "tray", text: "暂无订阅", cta: "去订阅页添加") {
                    state.activeSection = .subscriptions
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(state.subscriptions.prefix(2)) { sub in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sub.name)
                                .font(.subheadline.bold())
                                .foregroundStyle(palette.primaryText)
                            HStack {
                                Text("节点 \(sub.nodeCount)").font(.caption2).foregroundStyle(palette.secondaryText)
                                if let upd = sub.lastUpdatedAt {
                                    Text("· 更新于 \(upd.formatted(.relative(presentation: .named).locale(locale)))")
                                        .font(.caption2).foregroundStyle(palette.secondaryText)
                                }
                            }
                            if let used = sub.usedBytes, let total = sub.totalBytes {
                                ProgressView(value: Double(used), total: Double(max(total, 1)))
                                    .tint(palette.accent)
                                Text("\(ByteFormatter.format(used)) / \(ByteFormatter.format(total))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                            }
                            if let exp = sub.expiresAt {
                                Text("到期：\(exp.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)))")
                                    .font(.caption2).foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                    if state.subscriptions.count > 2 {
                        Text("还有 \(state.subscriptions.count - 2) 条订阅…")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
    }
}

private struct HomeSpeedTestCard: View {
    @Bindable var state: AppState
    @State private var isTestingSpeed = false
    @State private var singleTesting: Set<SpeedTestTarget> = []
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Card(title: "网站测试", systemImage: "speedometer") {
            let byURL: [URL: LatencyResult] = Dictionary(
                uniqueKeysWithValues: (state.lastSpeedTestReport?.results ?? []).map { ($0.url, $0) }
            )
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SpeedTestTarget.allCases, id: \.self) { target in
                    HStack {
                        Text(L10n.lookup(target.displayName))
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        if singleTesting.contains(target) {
                            ProgressView().controlSize(.small)
                        } else if let r = byURL[target.url], let ms = r.latencyMs {
                            Text("\(ms) ms")
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(palette.latencyColor(for: ms))
                        } else if let r = byURL[target.url], r.latencyMs == nil {
                            Text("失败").font(.caption.monospaced()).foregroundStyle(palette.danger)
                        } else {
                            Text("—").font(.caption.monospaced()).foregroundStyle(palette.secondaryText)
                        }
                        Button {
                            Task { await runSingle(target) }
                        } label: {
                            Image(systemName: "play.circle")
                                #if os(iOS)
                                .frame(minWidth: 44, minHeight: 44)
                                #else
                                .frame(minWidth: 28, minHeight: 28)
                                #endif
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(palette.accent)
                        .disabled(singleTesting.contains(target) || isTestingSpeed)
                        .accessibilityLabel(L("测试 \(L10n.lookup(target.displayName))"))
                        .help("测试 \(L10n.lookup(target.displayName))")
                    }
                }
            }
            HStack {
                Spacer()
                Button {
                    Task { await runAll() }
                } label: {
                    Group {
                        if isTestingSpeed {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("一键全部测试", systemImage: "play.fill")
                                .font(.caption.weight(.medium))
                        }
                    }
                    #if os(iOS)
                    .frame(minHeight: 44)
                    #endif
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.accent)
                .disabled(isTestingSpeed)
            }
        }
    }

    private func runAll() async {
        isTestingSpeed = true
        state.lastSpeedTestReport = await state.speedTestRunner.runBuiltInTargets()
        isTestingSpeed = false
    }

    private func runSingle(_ target: SpeedTestTarget) async {
        singleTesting.insert(target)
        defer { singleTesting.remove(target) }
        let report = await state.speedTestRunner.run(urls: [target.url])
        guard let result = report.results.first else { return }
        var existing = state.lastSpeedTestReport?.results ?? []
        existing.removeAll(where: { $0.url == result.url })
        existing.append(result)
        state.lastSpeedTestReport = SpeedTestReport(
            startedAt: state.lastSpeedTestReport?.startedAt ?? Date(),
            finishedAt: Date(),
            results: existing
        )
    }
}

private struct HomeSystemMetadataStrip: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        let ruleCount = "\(state.customRules.count + state.remoteRules.count)"
        #if os(macOS)
        let platformName = "macOS"
        #else
        let platformName = "iOS"
        #endif

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 125), spacing: 10)],
            alignment: .leading,
            spacing: 8
        ) {
            metadataChip("App 版本", value: appVersion)
            if let xv = state.coreVersion, !xv.isEmpty {
                metadataChip("xray-core", value: xv)
            }
            metadataChip("平台", value: platformName)
            metadataChip("模式", value: L("TUN（虚拟网卡）"))
            metadataChip("日志级别", value: state.settings.logLevel)
            metadataChip("规则数", value: ruleCount)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jinghaiGlassCard(cornerRadius: JinghaiPalette.stripCornerRadius)
    }

    private func metadataChip(_ labelKey: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(labelKey)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
        }
    }

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

private struct HomeEmptyCard: View {
    let icon: String
    let text: LocalizedStringKey
    let cta: LocalizedStringKey
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).foregroundStyle(palette.secondaryText)
                Text(text).foregroundStyle(palette.secondaryText)
            }
            Button(action: action) {
                Label(cta, systemImage: "arrow.right.circle.fill")
                    .font(.caption.weight(.medium))
                    #if os(iOS)
                    .frame(minHeight: 44)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(palette.accent)
        }
    }
}

/// 实时流量波形：Catmull-Rom 平滑曲线 + 渐变面积填充 + 60fps 连续滚动，并绘制浮于上下行上包络之上的「轻舟」。
/// 1Hz 预计算平滑归一化纵坐标缓存，60fps Canvas 仅做 X 轴位移与小船阻尼插值；
/// 最近 3 个采样全为 0 或应用/窗口不可见时自动暂停 60fps 渲染以节省电量。
struct TrafficWaveform: View {
    @MainActor
    private final class BoatMotionBox {
        var smoother = TrafficWaveBoatSmoother()
        var lastFrameDate: Date?
        var scrollCarry: CGFloat = 0

        func step(towards target: TrafficWaveBoatPose, now: Date, animated: Bool, reduceMotion: Bool) -> TrafficWaveBoatPose {
            guard animated else {
                lastFrameDate = nil
                return smoother.step(towards: target, dt: 0, reduceMotion: true)
            }
            let dt = lastFrameDate.map { now.timeIntervalSince($0) } ?? 0
            lastFrameDate = now
            return smoother.step(towards: target, dt: dt, reduceMotion: reduceMotion)
        }

        func reset() {
            smoother.reset()
            lastFrameDate = nil
            scrollCarry = 0
        }
    }

    let history: TrafficHistory
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var isWindowVisible: Bool = true
    @State private var lastSampleDate: Date?
    @State private var sampleArrivedAt: Date = .distantPast
    @State private var observedInterval: TimeInterval = 1.0
    @State private var peakFrom: Double = 1
    @State private var peakTo: Double = 1
    @State private var peakAnimStart: Date = .distantPast
    @State private var boatMotion = BoatMotionBox()
    /// 1Hz 预平滑后的原始速率数组（与 Canvas 尺寸解耦，避免 60fps 每帧跑 3 遍二项式平滑）。
    @State private var smoothedDownBps: [CGFloat] = []
    @State private var smoothedUpBps: [CGFloat] = []
    @State private var smoothedEnvelopeBps: [CGFloat] = []

    /// 最近 3 个采样全为 0 时停掉 60fps 空转动画（但仍保留静态波形呈现）。
    private var hasRecentNonZeroTraffic: Bool {
        history.samples.suffix(3).contains { $0.downloadSpeedBps > 0 || $0.uploadSpeedBps > 0 }
    }

    private var hasActiveTraffic: Bool {
        history.samples.count > 1 && history.peakSpeed > 0
    }

    private var shouldAnimate60fps: Bool {
        hasActiveTraffic
            && hasRecentNonZeroTraffic
            && !reduceMotion
            && scenePhase == .active
            && isWindowVisible
    }

    private var accessibilitySummary: String {
        guard let latest = history.latest else { return L("实时流量波形：等待流量") }
        return L("实时流量波形：下行 \(ByteFormatter.format(latest.downloadSpeedBps))/s，上行 \(ByteFormatter.format(latest.uploadSpeedBps))/s，峰值 \(ByteFormatter.format(history.peakSpeed))/s")
    }

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)

        Group {
            if shouldAnimate60fps {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    waveformCanvas(palette: palette, now: context.date, animated: true)
                }
            } else {
                waveformCanvas(palette: palette, now: Date(), animated: false)
            }
        }
        .clipShape(shape)
        .overlay(alignment: .topLeading) {
            if history.samples.count <= 1 {
                Text("等待流量…")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            } else if history.peakSpeed > 0 {
                Text(verbatim: "\(L("峰值")) \(ByteFormatter.format(history.peakSpeed))/s")
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 8) {
                Label("下行", systemImage: "circle.fill").foregroundStyle(palette.waveDown)
                Label("上行", systemImage: "circle.fill").foregroundStyle(palette.waveUp)
            }
            .font(.caption2)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
        .background(palette.cardElevated, in: shape)
        .overlay(shape.stroke(palette.cardBorderBottom, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let window = notification.object as? NSWindow, window.canBecomeMain else { return }
            isWindowVisible = NSApp.windows.contains { w in
                w.canBecomeMain && w.isVisible && w.occlusionState.contains(.visible)
            }
        }
        #endif
        .onAppear {
            lastSampleDate = history.samples.last?.sampledAt
            let initialPeak = Double(max(history.peakSpeed, 1))
            peakFrom = initialPeak
            peakTo = initialPeak
            recomputeSmoothedSeries()
        }
        .onChange(of: history.samples.last?.sampledAt) { _, newDate in
            let now = Date()
            recomputeSmoothedSeries()
            guard let newDate else {
                lastSampleDate = nil
                sampleArrivedAt = .distantPast
                boatMotion.reset()
                return
            }
            if sampleArrivedAt != .distantPast && history.samples.count >= 6 {
                let denom = max(0.35, observedInterval)
                let prevProgress = CGFloat(min(max(now.timeIntervalSince(sampleArrivedAt) / denom, 0.0), 1.0))
                boatMotion.scrollCarry = max(-0.6, prevProgress - 1.0)
            } else {
                boatMotion.scrollCarry = 0
            }
            if let prev = lastSampleDate {
                let dt = newDate.timeIntervalSince(prev)
                if dt > 0.1 && dt < 5.0 {
                    observedInterval = min(max(observedInterval * 0.65 + dt * 0.35, 0.5), 2.0)
                }
            }
            lastSampleDate = newDate
            sampleArrivedAt = now
        }
        .onChange(of: history.peakSpeed) { _, newPeak in
            let now = Date()
            peakFrom = easedPeak(at: now)
            peakTo = Double(max(newPeak, 1))
            peakAnimStart = now
        }
    }

    /// 1Hz 预平滑：对速率数组执行二项式平滑并计算上包络，避免 60fps 每帧重复构造数组。
    private func recomputeSmoothedSeries() {
        let samples = history.samples
        guard samples.count > 1 else {
            smoothedDownBps = []
            smoothedUpBps = []
            smoothedEnvelopeBps = []
            return
        }
        let down = Self.binomialSmooth(samples.map { CGFloat(max(0, $0.downloadSpeedBps)) }, passes: 2)
        let up = Self.binomialSmooth(samples.map { CGFloat(max(0, $0.uploadSpeedBps)) }, passes: 2)
        let rawEnv = zip(down, up).map(max)
        smoothedDownBps = down
        smoothedUpBps = up
        smoothedEnvelopeBps = Self.binomialSmooth(rawEnv, passes: 1)
    }

    private static func binomialSmooth(_ values: [CGFloat], passes: Int) -> [CGFloat] {
        guard values.count > 2, passes > 0 else { return values }
        var cur = values
        for _ in 0..<passes {
            var next = cur
            for i in 1..<(cur.count - 1) {
                next[i] = 0.25 * cur[i - 1] + 0.5 * cur[i] + 0.25 * cur[i + 1]
            }
            cur = next
        }
        return cur
    }

    private func easedPeak(at now: Date) -> Double {
        let target = max(Double(history.peakSpeed), 1.0)
        let duration: TimeInterval = 0.65
        let elapsed = now.timeIntervalSince(peakAnimStart)
        guard peakAnimStart != .distantPast, elapsed < duration else {
            return target
        }
        guard elapsed > 0 else { return max(1.0, peakFrom) }
        let progress = elapsed / duration
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        return max(1.0, peakFrom + (peakTo - peakFrom) * eased)
    }

    private func waveformCanvas(palette: JinghaiPalette, now: Date, animated: Bool) -> some View {
        Canvas { ctx, size in
            guard size.width > 10, size.height > 10 else { return }
            let topPad: CGFloat = 22
            let bottomPad: CGFloat = 5
            let maxCurveY = max(topPad + 2, size.height - bottomPad)
            let usableH = max(1, maxCurveY - topPad)

            // 水平参考基线（25% / 50% / 75%）
            for ratio in [0.25, 0.50, 0.75] {
                let y = topPad + usableH * ratio
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(
                    grid,
                    with: .color(palette.cardBorderBottom),
                    style: StrokeStyle(lineWidth: 0.75, dash: [3, 4])
                )
            }

            let samples = history.samples
            let active = samples.count > 1 && history.peakSpeed > 0
            var boatTrackPts: [CGPoint] = []

            if active {
                let smoothPeak = animated
                    ? CGFloat(easedPeak(at: now))
                    : CGFloat(max(history.peakSpeed, 1))
                let stepX = size.width / CGFloat(max(history.capacity - 1, 1))
                let n = samples.count

                let useContinuousScroll = animated && n >= 3 && sampleArrivedAt != .distantPast
                let rightAnchorIndex = useContinuousScroll ? (n >= 5 ? n - 3 : n - 2) : (n - 1)
                let effectiveProgress: CGFloat
                if useContinuousScroll {
                    let rawProgress = CGFloat(min(max(now.timeIntervalSince(sampleArrivedAt) / max(0.35, observedInterval), 0.0), 1.0))
                    let easedCarry = boatMotion.scrollCarry * (1.0 - min(1.0, rawProgress * 1.4))
                    effectiveProgress = rawProgress + easedCarry
                } else {
                    effectiveProgress = 0
                }

                let downValues = smoothedDownBps.count == n ? smoothedDownBps : samples.map { CGFloat($0.downloadSpeedBps) }
                let upValues = smoothedUpBps.count == n ? smoothedUpBps : samples.map { CGFloat($0.uploadSpeedBps) }
                let envValues = smoothedEnvelopeBps.count == n ? smoothedEnvelopeBps : zip(downValues, upValues).map(max)

                func project(_ series: [CGFloat]) -> [CGPoint] {
                    series.enumerated().map { idx, bps in
                        let x = size.width - (CGFloat(rightAnchorIndex - idx) + effectiveProgress) * stepX
                        let norm = min(1.0, max(0.0, bps / smoothPeak))
                        let y = maxCurveY - norm * usableH
                        return CGPoint(x: x, y: y)
                    }
                }

                func drawSeries(_ points: [CGPoint], color: Color, lineWidth: CGFloat, fillTopOpacity: Double) {
                    guard let first = points.first, let last = points.last, points.count > 1 else { return }
                    let curve = TrafficWaveMath.smoothSplinePath(points: points, minY: topPad, maxY: maxCurveY)

                    var area = curve
                    area.addLine(to: CGPoint(x: last.x, y: size.height))
                    area.addLine(to: CGPoint(x: first.x, y: size.height))
                    area.closeSubpath()

                    ctx.fill(
                        area,
                        with: .linearGradient(
                            Gradient(colors: [color.opacity(fillTopOpacity), color.opacity(0.01)]),
                            startPoint: CGPoint(x: 0, y: topPad),
                            endPoint: CGPoint(x: 0, y: size.height)
                        )
                    )
                    ctx.stroke(
                        curve,
                        with: .color(color),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                    )
                }

                let downPts = project(downValues)
                let upPts = project(upValues)
                drawSeries(downPts, color: palette.waveDown, lineWidth: 2.0, fillTopOpacity: 0.28)
                drawSeries(upPts, color: palette.waveUp, lineWidth: 1.5, fillTopOpacity: 0.14)
                boatTrackPts = project(envValues)
            } else {
                // 待机海面微澜：让轻舟在无流量时平稳泊于柔和海波上
                let baseY = size.height - bottomPad - 10
                let amp: CGFloat = 3.2
                var ripple = Path()
                ripple.move(to: CGPoint(x: 0, y: baseY))
                let segments = 6
                let segW = size.width / CGFloat(segments)
                for idx in 0..<segments {
                    let startX = CGFloat(idx) * segW
                    let midX = startX + segW * 0.5
                    let endX = startX + segW
                    let ctrlY = idx.isMultiple(of: 2) ? baseY - amp : baseY + amp
                    ripple.addQuadCurve(to: CGPoint(x: endX, y: baseY), control: CGPoint(x: midX, y: ctrlY))
                }
                var rippleArea = ripple
                rippleArea.addLine(to: CGPoint(x: size.width, y: size.height))
                rippleArea.addLine(to: CGPoint(x: 0, y: size.height))
                rippleArea.closeSubpath()
                ctx.fill(
                    rippleArea,
                    with: .linearGradient(
                        Gradient(colors: [palette.waveDown.opacity(0.14), palette.waveDown.opacity(0.01)]),
                        startPoint: CGPoint(x: 0, y: baseY - amp),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
                ctx.stroke(
                    ripple,
                    with: .color(palette.waveDown.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                )
            }

            if let rawPose = TrafficWaveBoatPose.compute(
                points: boatTrackPts,
                canvasSize: size,
                topPad: topPad,
                bottomPad: bottomPad,
                hasActiveTraffic: active,
                reduceMotion: reduceMotion
            ) {
                let pose = boatMotion.step(
                    towards: rawPose,
                    now: now,
                    animated: active && animated,
                    reduceMotion: reduceMotion
                )
                JinghaiMiniBoatDrawer.draw(in: &ctx, pose: pose, palette: palette)
            } else {
                boatMotion.reset()
            }
        }
    }
}
