import SwiftUI
import QingzhouCore

/// 域名维度的分析视图：按域名 / 每日 / 优化建议三个视角看连接数据。
/// 数据源是 `AppState.connections`（隧道上报的真实连接；access log 接入前是示例数据）。
public struct DomainAnalysisView: View {
    @Bindable var state: AppState
    /// 「按路由筛选」（全部/直连/代理/拒绝）：来自 ConnectionsView 的临时状态，两页联动。
    @Binding var routeFilter: ConnectionRouteFilter
    /// 「忽略 IP」过滤：来自 ConnectionsView 的临时状态（不持久化），两页联动。
    @Binding var hideBareIPs: Bool
    /// 「隐藏 DNS」过滤：同款临时状态，两页联动。
    @Binding var hideDNS: Bool
    @State private var mode = 0
    /// 域名关键字搜索：作用于所有 tab（页内搜索框 —— 本页是 sheet，
    /// macOS 上 .searchable 在 sheet 的 toolbar 里没有稳定落点，页内框两平台一致）。
    @State private var keyword = ""
    /// 点中的域名行 → 趋势详情页（sheet 内 push）。
    @State private var selectedStat: DomainStat?
    #if os(macOS)
    /// 「应用」tab 是否可用 = 内容过滤扩展（来源 App 标注）当前已启用。
    /// 跟随运行时开关而不是编译期 flag —— 用户在设置里关掉标注后，这个 tab 应当消失。
    @State private var appTabAvailable = false
    #endif
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    public init(state: AppState, routeFilter: Binding<ConnectionRouteFilter>,
                hideBareIPs: Binding<Bool>, hideDNS: Binding<Bool>) {
        self.state = state
        self._routeFilter = routeFilter
        self._hideBareIPs = hideBareIPs
        self._hideDNS = hideDNS
    }

    public var body: some View {
        // 过滤（与连接页联动，同一套 ConnectionListFilter 口径）：路由（作用域）→ 隐藏 DNS →
        // 忽略 IP 在**聚合前**逐连接剔除。逐连接过滤 = 与连接页「按连接筛选」精确一致：
        // 某域名当天既走代理又走直连时，选「代理」只把它的代理连接聚进来（不会自相矛盾）。
        let filterResult = ConnectionListFilter.apply(
            state.connections, routeFilter: routeFilter, hideDNS: hideDNS, hideBareIPs: hideBareIPs)
        let unsearched = filterResult.visible
        let hiddenIPCount = filterResult.hiddenBareIPCount
        let hiddenDNSCount = filterResult.hiddenDNSCount
        // 搜索：在连接层（聚合之前）按域名关键字过滤 —— 域名/建议/应用三个 tab 吃同一份
        // 过滤结果，口径天然一致；「每日」吃持久化 digest，用 filtered(byDomainKeyword:) 单独过。
        let kw = keyword.trimmingCharacters(in: .whitespaces).lowercased()
        let connections = kw.isEmpty
            ? unsearched
            : unsearched.filter { $0.targetHost.lowercased().contains(kw) }
        // 排序/展示都用连接次数维度：接上 QueryStats 拿到真实字节前，per-连接流量恒 0，
        // 「按流量排序 + 显示 0B」是假数据。有真实字节后把 sortBy 切回 .traffic 并恢复字节列。
        let stats = DomainAnalyzer.aggregate(connections, sortBy: .connections)
        // 「每日」读按天聚合的持久化历史（跨重启、保留 30 天），不再从内存最近 200 条
        // 连接现算 —— 那是假历史。「忽略 IP」必须同样作用到这里，否则和域名 tab 数字对不上。
        // 路由筛选在「每日」历史上按 DomainStat 的**代表 route 精确匹配**（`accepts`）：
        // 持久化 digest 没有逐连接粒度可还原，只能按聚合后的代表 route 过滤，因此同一天走过
        // 多路由的 `.mixed` 域名只在「全部」下出现——这是历史视图刻意的取舍（活的域名/建议/应用
        // 三个 tab 走上面的连接级过滤，与连接页精确一致；仅此持久化视图退化到代表 route 口径）。
        let digests = state.domainHistory.digests(excludingBareIPs: hideBareIPs)
            .compactMap { $0.filtered(byDomainKeyword: kw) }
            .compactMap { digest -> DailyDigest? in
                guard routeFilter != .all else { return digest }
                var d = digest
                d.domains = digest.domains.filter { routeFilter.accepts($0.route) }
                return d.domains.isEmpty ? nil : d
            }
        let suggestions = DomainAnalyzer.suggestions(stats)
        // 「可合并规则」建议：来自自定义规则本身（与连接数据无关），跟随搜索关键字过滤
        let merges = RuleConsolidator.mergeSuggestions(customRules: state.customRules)
            .filter { kw.isEmpty || $0.domain.contains(kw) }

        List {
            Picker("", selection: $mode) {
                Text("域名").tag(0)
                Text("每日").tag(1)
                Text("建议 \(suggestions.count + merges.count)").tag(2)
                // 「应用」视角只在 macOS 有（iOS 拿不到进程归属，需 MDM 监督）。
                // 来源 App 标注下线（FeatureFlags.sourceAppLabeling=false）后整个 tab 消失；
                // 功能在线时 tab 常驻（没开启也不藏，tab 内给开启指引，验收反馈定的交互）。
                #if os(macOS)
                if FeatureFlags.sourceAppLabeling {
                    Text("应用").tag(3)
                }
                #endif
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)

            // 页内搜索框：搜索体验与连接页一致（按域名关键字过滤，所有 tab 生效）
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .imageScale(.small).foregroundStyle(.secondary)
                TextField("搜索域名", text: $keyword)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .imageScale(.small).foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(palette.cardElevated, in: RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous))
            .listRowSeparator(.hidden)

            // DoH 检测：裸 IP 连接占比异常高时说明原因（可关闭，与连接页共用会话级状态）
            if DoHNoticeBanner.shouldShow(state: state) {
                DoHNoticeBanner(state: state)
                    .listRowSeparator(.hidden)
            }
            // 过滤生效时的轻提示，避免用户忘了开着过滤、以为数据少了（与连接页同款）
            if let routeHint = routeFilter.filterHintText {
                filterHintRow(icon: "line.3.horizontal.decrease.circle", text: routeHint)
            }
            if hiddenIPCount > 0 {
                filterHintRow(icon: "eye.slash",
                              text: L("忽略 IP：已隐藏 \(hiddenIPCount) 条纯 IP 连接"))
            }
            if hiddenDNSCount > 0 {
                filterHintRow(icon: "point.3.filled.connected.trianglepath.dotted",
                              text: L("隐藏 DNS：已隐藏 \(hiddenDNSCount) 条 DNS 查询"))
            }

            let searching = !kw.isEmpty
            switch mode {
            case 0:
                if stats.isEmpty && searching {
                    searchEmptyState
                } else {
                    // 「今日新增」：今天首次出现、且 30 天历史里没见过的主域名（有才显示）。
                    // 数据源是持久化历史而不是内存连接 —— 重启后今天更早的新面孔也在。
                    let newToday = state.domainHistory
                        .newTodayStats(excludingBareIPs: hideBareIPs)
                        .filter { kw.isEmpty || $0.domain.lowercased().contains(kw) }
                        .filter { routeFilter.accepts($0.route) }   // 同「每日」历史的代表 route 口径
                    if !newToday.isEmpty {
                        Section {
                            ForEach(newToday.prefix(8)) { domainRow($0) }
                            if newToday.count > 8 {
                                Text("… 还有 \(newToday.count - 8) 个（按连接次数排序，仅显示前 8）")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        } header: {
                            HStack(spacing: 4) {
                                Image(systemName: "clock.badge.plus")
                                    .foregroundStyle(palette.accent)
                                    .accessibilityHidden(true)
                                Text("今日新增 · \(newToday.count) 个域名（30 天内首次出现）")
                            }
                            .textCase(nil)
                        }
                    }
                    Section("按连接次数排序 · \(stats.count) 个域名") {
                        ForEach(stats) { domainRow($0) }
                    }
                }
            case 1:
                if digests.isEmpty {
                    if searching {
                        searchEmptyState
                    } else {
                        ContentUnavailableView("暂无每日历史", systemImage: "calendar",
                                               description: Text("开启 VPN 浏览后，这里按天保留最近 30 天的域名访问汇总。"))
                    }
                } else {
                    ForEach(digests) { d in
                        Section {
                            ForEach(d.domains.prefix(8)) { domainRow($0) }
                            // 只展示 top 8，剩余的说明白 —— 否则行数和 header 的域名数对不上
                            if d.domains.count > 8 {
                                Text("… 还有 \(d.domains.count - 8) 个域名（按连接次数排序，仅显示前 8）")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        } header: { dailyHeader(d, searching: searching) }
                    }
                }
            case 2:
                // 非规则模式：分流建议没有直接行动含义（全局=全走代理、直连=全直连都是
                // 预期），顶部说明 + 条目弱化，但不吞掉数据 —— 连接可能是规则模式时期的
                // 历史，建议的事实层仍有参考价值，切回规则模式立即恢复常态显示。
                let modeNotice = Self.suggestionModeNotice(for: state.settings.proxyMode)
                if let modeNotice {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").imageScale(.small)
                            .accessibilityHidden(true)
                        Text(modeNotice)
                    }
                    .font(.caption2)
                    .foregroundStyle(palette.warning)
                    .listRowSeparator(.hidden)
                }
                // 可合并规则：规则表自身的收敛建议，不依赖连接数据、不受代理模式影响（不弱化）
                if !merges.isEmpty {
                    Section("可合并的自定义规则") {
                        ForEach(merges) { mergeRow($0) }
                    }
                }
                if suggestions.isEmpty && merges.isEmpty {
                    if searching {
                        searchEmptyState
                    } else {
                        ContentUnavailableView("暂无优化建议", systemImage: "checkmark.seal",
                                               description: Text("当前域名的代理/直连分流看起来都合理。"))
                    }
                } else if !suggestions.isEmpty {
                    Section(merges.isEmpty ? "" : "分流建议") {
                        ForEach(suggestions) { suggestionRow($0).opacity(modeNotice == nil ? 1 : 0.55) }
                    }
                }
            default:
                // 来源 App 标注下线后 mode 到不了 3（tab 已隐藏），保险起见仍 flag 门控。
                #if os(macOS)
                if FeatureFlags.sourceAppLabeling {
                    appSections(connections)
                } else {
                    EmptyView()
                }
                #else
                EmptyView()
                #endif
            }
        }
        .jinghaiListSurface()
        .navigationTitle("域名分析")
        // 域名行 → 趋势详情（本页在 ConnectionsView 的 sheet 内、外层已有 NavigationStack，直接 push）
        .navigationDestination(item: $selectedStat) { s in
            DomainDetailView(state: state, stat: s)
        }
        .toolbar {
            // 与连接页同一个统一「筛选」菜单（路由单选 + 忽略 IP + 隐藏 DNS），两页联动
            ToolbarItem(placement: .primaryAction) {
                ConnectionFilterMenu(routeFilter: $routeFilter,
                                     hideBareIPs: $hideBareIPs, hideDNS: $hideDNS)
            }
            ToolbarItem {
                // 导出当前过滤视图（搜索 + 路由 + 忽略 IP + 隐藏 DNS 生效后的域名聚合），空数据禁用
                DomainStatsExportButton(stats: stats, state: state)
            }
        }
        #if os(macOS)
        .task {
            // 每次进入本页刷新一次开关状态（页面是 sheet，改设置必先关掉它，够新鲜）。
            // tab 常驻，这个状态只用来区分「应用」tab 的两种空态：未开启 vs 已开启但暂无数据。
            // 必须走 loadFromPreferences 的版本 —— 冷启动后直接读 isEnabled 恒 false 会误判。
            // 注：不能写 `flag && (await …)`，&& 右侧是 autoclosure，不支持 await。
            #if QINGZHOU_ENABLE_CONTENT_FILTER
            if FeatureFlags.sourceAppLabeling {
                appTabAvailable = await ContentFilterManager.loadIsEnabled()
            } else {
                appTabAvailable = false
            }
            #else
            appTabAvailable = false
            #endif
        }
        #endif
    }

    /// 非规则模式下「建议」tab 顶部的说明（nil = 规则模式，不需要说明）。
    /// 全局/直连模式不吃分流规则，「国内域名走了代理」这类建议是预期行为而非问题，
    /// 不说明会误导（真实验收反馈）。static 纯函数，单测直接断言文案语义。
    static func suggestionModeNotice(for mode: ProxyMode) -> String? {
        switch mode {
        case .rule:   return nil
        case .global: return L("全局模式下所有流量都走代理，分流建议仅供参考（切回规则模式后可按建议行动）")
        case .direct: return L("直连模式下所有流量都直连，分流建议仅供参考（切回规则模式后可按建议行动）")
        }
    }

    // MARK: - rows

    private func domainRow(_ s: DomainStat) -> some View {
        Button {
            selectedStat = s
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    routeBadge(s.route)
                    Text(s.domain).font(.subheadline).fontWeight(.medium).lineLimit(1)
                        .foregroundStyle(palette.primaryText)
                    // 追踪器徽章（静海深靛蓝，和路由徽章明确区隔）
                    if TrackerDomains.isTracker(s.domain) {
                        Text("追踪器")
                            .font(.caption2).fontWeight(.medium)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(palette.trackerSoft, in: Capsule())
                            .foregroundStyle(palette.trackerAccent)
                    }
                    Spacer()
                    // 流量字节在接上 QueryStats 前恒 0，不显示假 0B；先用连接次数当主指标
                    Text("\(s.connectionCount) 次").font(.caption.monospaced()).foregroundStyle(.secondary)
                    // 可点进详情的示意（List 行手动 push 没有系统自带的 chevron）
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 8) {
                    if DomainAnalyzer.isUnmatchedRule(s.lastMatchedRule) {
                        Text("未命中规则（默认策略）").font(.caption2).foregroundStyle(palette.warning)
                    } else {
                        Text(L10n.lookup(s.lastMatchedRule)).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 一键规则：iOS 长按/左滑，macOS 右键 →「加入直连 / 代理 / 拒绝」
        .quickRuleActions(host: s.domain, state: state)
    }

    #if os(macOS)
    // MARK: - 「应用」视角（macOS：来源 App 由内容过滤系统扩展标注）

    @ViewBuilder private func appSections(_ connections: [Connection]) -> some View {
        let appStats = DomainAnalyzer.aggregateByApp(connections)
        // 标注未开启：给开启指引（tab 常驻的代价是要在这里把「为什么没数据」说明白）。
        // 优先级最高 —— 没开标注时搜索/数据状态都没意义。
        // 不放「直达设置」按钮：设置页在主窗口导航里，本页是模态 sheet，跳转需要
        // 关 sheet + 全局导航状态联动，改动面大于收益，指引文案已足够找到入口。
        if !appTabAvailable {
            ContentUnavailableView {
                Label("来源 App 标注未开启", systemImage: "app.dashed")
            } description: {
                Text("开启后这里会按 App 分组展示各自访问的域名与连接次数。\n入口：设置 → macOS 集成 → 启用来源 App 标注（首次需在系统设置批准扩展）。")
            }
        }
        // 搜索无结果时明确说「是搜索导致的空」——下面的「暂无来源 App 数据」会误导
        else if appStats.isEmpty && !keyword.trimmingCharacters(in: .whitespaces).isEmpty {
            searchEmptyState
        }
        // 已开启但还没标注到任何连接（含完全没数据）
        else if appStats.allSatisfy({ $0.bundleID == nil }) {
            ContentUnavailableView {
                Label("暂无来源 App 数据", systemImage: "app.badge.checkmark")
            } description: {
                Text("「来源 App 标注」已启用，还没有可归属的连接。\n确认 VPN 已开启并浏览一会儿；启用标注之前建立的连接无法补标。")
            }
        } else {
            ForEach(appStats) { appSection($0) }
        }
    }

    @ViewBuilder private func appSection(_ a: DomainAnalyzer.AppUsageStat) -> some View {
        Section {
            ForEach(a.domains) { domainRow($0) }
            // 只展示 top N，剩余的说明白 —— 否则行数和 header 的次数对不上
            if a.totalDomainCount > a.domains.count {
                Text("… 还有 \(a.totalDomainCount - a.domains.count) 个域名（按连接次数排序，仅显示前 \(a.domains.count)）")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        } header: {
            HStack {
                if let bid = a.bundleID {
                    SourceAppLabel(bundleID: bid)
                } else {
                    Label("未知来源", systemImage: "questionmark.app")
                    Text("· 启用过滤前的连接 / 系统流量").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(a.connectionCount) 次连接").font(.caption2)
            }
            .textCase(nil)
        }
    }
    #endif

    /// 「可合并规则」行：列出将被替换的散规则 + 合并后形态，一键应用。
    /// 合并是放宽匹配（DOMAIN 精确 → SUFFIX 覆盖子域名），文案里说明白，由用户决定。
    private func mergeRow(_ m: RuleMergeSuggestion) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.merge").foregroundStyle(palette.accent).font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(m.domain).font(.subheadline).fontWeight(.medium)
                ForEach(m.rules) { r in
                    Text(r.lineForm)
                        .font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text("→ \(m.mergedLineForm)")
                    .font(.caption2.monospaced()).foregroundStyle(palette.accent)
                    .lineLimit(1).truncationMode(.middle)
                Text("同域名 \(m.rules.count) 条同目标规则，可收敛为一条后缀规则（覆盖全部子域名）")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("合并") { state.applyRuleMerge(m) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func suggestionRow(_ s: RuleSuggestion) -> some View {
        let (icon, color) = badge(for: s.kind)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.domain).font(.subheadline).fontWeight(.medium)
                Text(Self.localizedReason(s)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    /// 分流建议 reason 的显示层本地化。reason 由 QingzhouCore.DomainAnalyzer 生成（Core 无 UI
    /// 依赖、不做本地化）：三条固定文案走查表；追踪器一条内嵌连接次数，按 kind 提取次数后
    /// 用带占位符的 key 重建。任何不认识的 reason 原样返回（查表回落是 no-op），永不丢信息。
    static func localizedReason(_ s: RuleSuggestion) -> String {
        if s.kind == .shouldReject,
           let range = s.reason.range(of: #"连接 (\d+) 次"#, options: .regularExpression),
           let n = Int(s.reason[range].dropFirst(3).dropLast(2)) {
            return L("已知追踪器域名（连接 \(n) 次），拒绝可减少行为追踪；个别 App 的统计功能可能受影响")
        }
        return L10n.lookup(s.reason)
    }

    private func dailyHeader(_ d: DailyDigest, searching: Bool) -> some View {
        HStack {
            Text(d.day.formatted(date: .abbreviated, time: .omitted))
            Spacer()
            if searching {
                // 搜索态：domains 已被关键字过滤，代理/直连/拒绝的全天次数和行数对不上，
                // 只报匹配数（口径对账的老教训，别混着显示）
                Text("匹配 \(d.domains.count) 个域名")
                    .font(.caption2).textCase(nil)
            } else {
                // 口径：代理/直连/拒绝是**连接次数**（和行里的「N 次」同单位，三者之和 = 当天
                // 总次数）；域名数单独给。不显示 totalBytes —— 接上 QueryStats 前恒 0（假数据）。
                Text("\(d.domains.count) 个域名 · 代理 \(d.proxyCount) / 直连 \(d.directCount) / 拒绝 \(d.rejectCount) 次")
                    .font(.caption2).textCase(nil)
            }
        }
    }

    /// 搜索无结果的空态：和连接页一样明确说「是搜索导致的空」，别让用户以为没数据。
    private var searchEmptyState: some View {
        ContentUnavailableView.search(text: keyword)
    }

    /// 过滤生效轻提示行（List 行，警告色小字），路由/忽略 IP/隐藏 DNS 共用。
    private func filterHintRow(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).imageScale(.small)
                .accessibilityHidden(true)
            Text(text)
        }
        .font(.caption2)
        .foregroundStyle(palette.warning)
        .listRowSeparator(.hidden)
    }

    private func routeBadge(_ r: DomainRoute) -> some View {
        JinghaiRouteBadge(route: r, colorScheme: colorScheme)
    }

    private func badge(for kind: RuleSuggestion.Kind) -> (String, Color) {
        switch kind {
        case .shouldProxy:  return ("arrow.up.right.circle", palette.accent)
        case .shouldDirect: return ("arrow.down.right.circle", palette.connected)
        case .shouldReject: return ("nosign", palette.trackerAccent)
        case .unmatched:    return ("questionmark.circle", palette.warning)
        }
    }
}
