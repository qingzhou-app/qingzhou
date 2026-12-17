import SwiftUI
import QingzhouCore

/// 跨平台根视图。iOS 用 TabView，macOS 用 NavigationSplitView。
public struct RootView: View {
    @Bindable public var state: AppState
    /// 「前往下载」按钮打开 GitHub Release 页面（releaseURL）用。
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        rootContent
            .tint(palette.accent)
            .toastOverlay(state: state)
            // App Store 截图 demo（-qz-screenshot 启动参数才激活，正常启动不可达）
            .task { ScreenshotDemoMode.applyIfRequested(to: state) }
            #if os(macOS)
            #if QINGZHOU_ENABLE_CONTENT_FILTER
            // 「来源 App 标注」已下线：启动时静默关掉老用户遗留的内容过滤扩展（见 FeatureFlags.sourceAppLabeling）。
            .task { await state.deactivateRetiredContentFilterIfNeeded() }
            #endif
            #endif
            // iCloud vault：云端备份更新（或新装机）时的恢复确认。挂在根上 —— 启动检查
            // 在任何页面都能弹；设置页的「立即恢复」也复用这里。
            .alert(
                "发现 iCloud 备份",
                isPresented: cloudRestoreAlertBinding,
                presenting: state.cloudRestoreOffer
            ) { offer in
                // ⚠️ 必须用 presenting 闭包参数 offer（呈现 alert 那一刻捕获的值）传给恢复：
                // 按钮 action 的 Task 执行前，dismiss 会先经 isPresented binding 调
                // declineCloudRestore() 把 state.cloudRestoreOffer 清成 nil —— Task 里
                // 再读它恒为 nil，用户选的历史版本会被忽略、错恢复成云端主文档（真机踩过）。
                Button("恢复") { Task { await state.restoreFromCloud(candidate: offer) } }
                Button("暂不恢复", role: .cancel) { state.declineCloudRestore() }
            } message: { offer in
                // 内容计数放最前 —— 「0 个订阅 · 0 个节点」一眼可见，防止误恢复空数据；
                // 第二行是与本机配置的差异摘要（生成 offer 时算好），读不到云端全文时降级省略。
                // 单条长字面量（不用 + 拼接）以命中本地化 —— Text("a"+"b") 会落到 Text(String) 重载不翻译。
                if let diff = offer.diffSummary {
                    Text("内容：\(offer.header.contentSummary)\n\(diff)\n来自 \(offer.header.deviceName)，\(offer.header.modifiedAt.formatted(date: .abbreviated, time: .shortened))。\n恢复会用它覆盖本机配置；本机当前配置会先自动备份。")
                } else {
                    Text("内容：\(offer.header.contentSummary)\n来自 \(offer.header.deviceName)，\(offer.header.modifiedAt.formatted(date: .abbreviated, time: .shortened))。\n恢复会用它覆盖本机配置；本机当前配置会先自动备份。")
                }
            }
            // App 内更新提醒：开启「自动检查更新」或手动检查发现 GitHub Releases 新版本时弹出。
            .alert(
                updateAlertTitle,
                isPresented: updateAlertBinding,
                presenting: state.availableUpdate
            ) { update in
                if let url = update.releaseURL {
                    Button("前往下载") {
                        openURL(url)
                        state.dismissUpdate()
                    }
                }
                Button("忽略此版本") { state.ignoreUpdate(update.version) }
                Button("稍后", role: .cancel) { state.dismissUpdate() }
            } message: { update in
                if let notes = update.releaseNotes, !notes.isEmpty {
                    Text(notes)
                } else {
                    Text("GitHub Releases 已有新版本可供下载。")
                }
            }
    }

    /// alert 的显隐 Binding：关掉（点按钮 / 系统 dismiss）等价于「暂不恢复」。
    private var cloudRestoreAlertBinding: Binding<Bool> {
        Binding(
            get: { state.cloudRestoreOffer != nil },
            set: { if !$0 { state.declineCloudRestore() } }
        )
    }

    /// 更新 alert 的标题（带版本号）。只在 availableUpdate 非 nil 时呈现，故此处读得到版本。
    private var updateAlertTitle: Text {
        Text("发现新版本 \(state.availableUpdate?.version ?? "")")
    }

    /// 更新 alert 的显隐 Binding：关掉（点按钮 / 系统 dismiss）等价于「稍后」——不记忽略，下次再提示。
    /// 约束仅在无恢复确认弹窗且无隧道报错弹窗时呈现，消除同层多 `.alert` 竞态。
    private var updateAlertBinding: Binding<Bool> {
        Binding(
            get: {
                state.availableUpdate != nil
                    && state.cloudRestoreOffer == nil
                    && state.tunnelError == nil
            },
            set: { if !$0 { state.dismissUpdate() } }
        )
    }

    @ViewBuilder private var rootContent: some View {
        #if os(iOS)
        iOSRoot
        #else
        macOSRoot
        #endif
    }

    #if os(iOS)
    private var iOSRoot: some View {
        // iPhone 的 tab bar 只放得下 5 个，多了会被塞进 "More" tab（设置/日志曾因此
        // 藏了两层）。收敛到 5：连接页挂在首页流量卡的「查看连接明细」入口（push），
        // 日志挂在设置页的「日志」入口（push）；macOS 侧栏不受限，保持全量列表。
        // 规则和订阅不合并 —— 一个是路由策略、一个是节点来源，语义无关。
        // selection 绑定 state.activeSection —— 首页空态按钮等可编程式切 tab。
        TabView(selection: iOSTabBinding) {
            NavigationStack { HomeView(state: state) }
                .tabItem { Label("首页", systemImage: "house") }
                .tag(AppSection.home)
            NavigationStack { NodesView(state: state) }
                .tabItem { Label("节点", systemImage: "server.rack") }
                .tag(AppSection.nodes)
            NavigationStack { SubscriptionsView(state: state) }
                .tabItem { Label("订阅", systemImage: "tray.full") }
                .tag(AppSection.subscriptions)
            NavigationStack { RulesView(state: state) }
                .tabItem { Label("规则", systemImage: "list.bullet.rectangle") }
                .tag(AppSection.rules)
            NavigationStack { SettingsView(state: state) }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(AppSection.settings)
        }
    }

    /// iOS 只有 5 个 tab：activeSection 被设成非 tab 页（连接/日志）时就近落到
    /// 承载它入口的 tab（连接→首页、日志→设置），不让 TabView 拿到无 tag 可匹配的值。
    private var iOSTabBinding: Binding<AppSection> {
        Binding(
            get: {
                switch state.activeSection {
                case .connections: return .home
                case .logs:        return .settings
                default:           return state.activeSection
                }
            },
            set: { state.activeSection = $0 }
        )
    }
    #else
    private var macOSRoot: some View {
        // 侧栏由 push 式 NavigationLink 改为 selection 驱动：detail 跟随
        // state.activeSection 切换，任意视图（首页空态按钮 / 菜单栏等）都能编程式换页。
        let activeConnCount = state.activeConnectionCount
        return NavigationSplitView {
            List(selection: sidebarSelectionBinding) {
                HStack(spacing: 10) {
                    JinghaiSailboatEmblem(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("轻舟")
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        Text(verbatim: "Qingzhou")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(.vertical, 4)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                Section("连接与流量") {
                    sidebarRow(.home, systemImage: "house", badgeCount: nil)
                    sidebarRow(.nodes, systemImage: "server.rack",
                               badgeCount: state.nodes.isEmpty ? nil : state.nodes.count)
                    sidebarRow(.connections, systemImage: "waveform.path.ecg",
                               badgeCount: activeConnCount == 0 ? nil : activeConnCount)
                }

                Section("配置") {
                    sidebarRow(.subscriptions, systemImage: "tray.full",
                               badgeCount: state.subscriptions.isEmpty ? nil : state.subscriptions.count)
                    sidebarRow(.rules, systemImage: "list.bullet.rectangle", badgeCount: nil)
                }

                Section("系统") {
                    sidebarRow(.logs, systemImage: "doc.text", badgeCount: nil)
                    sidebarRow(.settings, systemImage: "gearshape", badgeCount: nil)
                }
            }
            .navigationTitle("轻舟")
            .frame(minWidth: 200)
            .safeAreaInset(edge: .bottom) {
                sidebarStatusFooter
            }
        } detail: {
            // 包一层 NavigationStack：detail 内的 navigationDestination push（如流量卡
            // →连接明细）才有宿主。
            NavigationStack {
                detailView(for: state.activeSection)
            }
        }
    }

    private func sidebarRow(_ section: AppSection, systemImage: String, badgeCount: Int?) -> some View {
        HStack(spacing: 8) {
            Label(section.localizedTitle(language: state.effectiveLanguage), systemImage: systemImage)
            Spacer()
            if let badgeCount {
                Text(verbatim: "\(badgeCount)")
                    .font(.caption2.monospaced().weight(.medium))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(palette.accentSoft, in: Capsule())
            }
        }
        .tag(section)
    }

    private var sidebarStatusFooter: some View {
        let dotColor = state.isSwitchingTunnel ? palette.warning
            : (state.isVPNRunning ? palette.connected : palette.offline)
        let titleKey: LocalizedStringKey = state.isSwitchingTunnel ? "切换中…"
            : (state.isVPNRunning ? "VPN 已连接" : "VPN 未连接")

        return Button {
            state.activeSection = (state.splitExitBlockedReason != nil) ? .settings : .home
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleKey)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    if state.isSplitExitModeLocked {
                        #if QINGZHOU_DIRECT_RELEASE
                        let subKey: LocalizedStringKey = state.settings.guardRelayEnabled
                            ? "经 root 中继出网"
                            : (state.splitExitBlockedReason != nil ? "分流未就绪" : "多跳分流")
                        #else
                        let subKey: LocalizedStringKey = state.splitExitBlockedReason != nil ? "分流未就绪" : "多跳分流"
                        #endif
                        Text(subKey)
                            .font(.caption2)
                            .foregroundStyle(state.splitExitBlockedReason != nil ? palette.warning : palette.secondaryText)
                            .lineLimit(1)
                    } else if state.isVPNRunning,
                              let activeNodeName = state.appliedTunnelConfiguration?.nodeName ?? state.currentNode?.name {
                        Text(activeNodeName)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .jinghaiGlassCard(cornerRadius: 12)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    /// List(selection:) 要 Optional Binding；置 nil（点空白处取消选中）时保持当前页不变。
    private var sidebarSelectionBinding: Binding<AppSection?> {
        Binding(
            get: { state.activeSection },
            set: { if let section = $0 { state.activeSection = section } }
        )
    }

    @ViewBuilder private func detailView(for section: AppSection) -> some View {
        switch section {
        case .home:          HomeView(state: state)
        case .nodes:         NodesView(state: state)
        case .subscriptions: SubscriptionsView(state: state)
        case .rules:         RulesView(state: state)
        case .connections:   ConnectionsView(state: state)
        case .logs:          LogsView(state: state)
        case .settings:      SettingsView(state: state)
        }
    }
    #endif
}
