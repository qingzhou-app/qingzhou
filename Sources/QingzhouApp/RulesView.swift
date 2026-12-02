import SwiftUI
import QingzhouCore
import QingzhouRules

public struct RulesView: View {
    @Bindable var state: AppState
    @State private var searchText: String = ""
    @State private var newType: RuleType = .domainSuffix
    @State private var newValue: String = ""
    @State private var newTarget: RuleTarget = .proxy
    @State private var newNoResolve: Bool = false
    @State private var addError: String?
    @State private var refreshing = false
    @State private var showAddRule = false
    @State private var deleteTarget: Rule?
    /// 远程规则一次渲染多少条。远程规则动辄几千上万条，一次性铺开会卡住列表；
    /// 但"只能看前 200 条"也说不过去 —— 所以给「再显示 N 条」和「全部显示」。
    @State private var remoteLimit = 200
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    public init(state: AppState) { self.state = state }

    public var body: some View {
        let customFiltered = engine.search(keyword: searchText).filter { rule in
            state.customRules.contains(where: { $0.id == rule.id })
        }
        let remoteFiltered = engine.search(keyword: searchText).filter { rule in
            state.remoteRules.contains(where: { $0.id == rule.id })
        }
        ScrollViewReader { scrollProxy in
            List {
                statusSection
                if !searchText.isEmpty && customFiltered.isEmpty && remoteFiltered.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .listRowBackground(Color.clear)
                } else {
                    customSection(filtered: customFiltered)
                        .id("qz-rules-custom")   // App Store 截图 demo 的滚动锚点（无副作用）
                    remoteSection(filtered: remoteFiltered)
                }
            }
            .jinghaiListSurface()
            .navigationTitle(AppSection.rules.localizedTitle(language: state.effectiveLanguage))
            .searchable(text: $searchText, prompt: "搜索规则")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddRule = true
                    } label: {
                        Label("添加规则", systemImage: "plus")
                    }
                    .help("添加自定义规则")
                }
            }
            .sheet(isPresented: $showAddRule) {
                addRuleSheet
            }
            .confirmationDialog(
                "确定删除此规则？",
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                titleVisibility: .visible,
                presenting: deleteTarget
            ) { rule in
                Button("删除规则", role: .destructive) {
                    state.removeCustomRule(rule)
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) {
                    deleteTarget = nil
                }
            } message: { rule in
                Text(verbatim: rule.lineForm)
            }
            // 规则添加成功一记 .success（iOS 触觉；macOS no-op）。用条数增长当触发器 ——
            // 删除（减少）不响，避免误报
            .sensoryFeedback(.success, trigger: state.customRules.count) { old, new in new > old }
            .task {
                if state.remoteRules.isEmpty {
                    await refreshRemote()
                }
            }
            // App Store 截图 demo 钩子（-qz-screenshot 才可达）：滚动到自定义规则区。
            .task {
                if let y = ScreenshotDemoMode.scrollAnchorY {
                    try? await Task.sleep(for: .milliseconds(700))
                    scrollProxy.scrollTo("qz-rules-custom", anchor: UnitPoint(x: 0.5, y: y))
                }
            }
        }
    }

    private var addRuleSheet: some View {
        NavigationStack {
            Form {
                addSection
            }
            .jinghaiListSurface()
            .formStyle(.grouped)
            .navigationTitle("添加自定义规则")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showAddRule = false
                        addError = nil
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    private var engine: RuleEngine { state.currentRuleEngine() }

    private var statusSection: some View {
        Section {
            HStack {
                Image(systemName: "list.bullet.rectangle")
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text("当前生效规则").font(.subheadline.bold())
                    Text("自定义 \(state.customRules.count) · 远程 \(state.remoteRules.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                statusBadge
            }
            HStack {
                TextField(
                    "规则源 URL",
                    text: state.setting(\.ruleSourceURL).mapURL()
                )
                .font(.caption.monospaced())
                Button {
                    Task { await refreshRemote() }
                } label: {
                    if refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            #if os(iOS)
                            .frame(minWidth: 44, minHeight: 44)
                            #endif
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.accent)
                .accessibilityLabel("刷新远程规则")
                .disabled(refreshing)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch state.remoteRulesStatus {
        case .idle:
            Text("未拉取").font(.caption2).foregroundStyle(.secondary)
        case .loading:
            ProgressView().controlSize(.small)
        case let .success(at, count):
            Text("\(count) 条 · \(at.formatted(.relative(presentation: .named)))")
                .font(.caption2).foregroundStyle(palette.connected)
        case let .failure(message):
            Text(message).font(.caption2).foregroundStyle(palette.danger).lineLimit(1)
        }
    }

    private var addSection: some View {
        Section {
            // 类型下拉 —— RuleType 是 CaseIterable，直接遍历
            Picker("类型", selection: $newType) {
                ForEach(visibleRuleTypes, id: \.self) { type in
                    Text(Self.displayName(for: type)).tag(type)
                }
            }
            .onChange(of: newType) { _, _ in
                if !supportsNoResolve { newNoResolve = false }
            }

            // FINAL 类型不需要 value（它就是"以上全没命中时怎么走"）
            if newType != .final {
                TextField(Self.placeholder(for: newType), text: $newValue)
                    .font(.body.monospaced())
                    #if os(iOS)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    #endif
            }

            // GEOIP 提示三态：完整版已就位（全部国家码可用）/ 输入了精简版不含的码
            //（需下载完整版 + 一键下载）/ 普通说明。用户一输入就知道，别等真机跑了才发现分流不对。
            if newType == .geoip {
                let v = newValue.trimmingCharacters(in: .whitespaces)
                if state.geoData.hasFullGeoIP {
                    Text("已启用完整版 geo 数据，支持全部国家/地区码。")
                        .font(.caption2).foregroundStyle(.secondary)
                } else if !v.isEmpty && !GeoDataBundle.supportsGeoIP(v) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("「\(v)」需下载完整版 geo 数据后才会生效（内置精简版仅含 cn / private）")
                            .font(.caption2).foregroundStyle(palette.warning)
                        geoDownloadControl
                    }
                } else {
                    Text("内置 geo 数据为精简版，GEOIP 仅支持 cn 与 private；其他国家码需下载完整版。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            // GEOSITE 只能用内置 geosite.dat 里存在的分类：xray 遇到缺失分类会直接启动失败，
            // 所以未知分类会被**跳过**而不是透传 —— 这里提前说清，别让用户以为规则生效了。
            if newType == .geoSite {
                let v = newValue.trimmingCharacters(in: .whitespaces)
                if !v.isEmpty && !GeoDataBundle.supportsGeoSite(v) {
                    Text("「\(v)」不在内置 geosite 分类白名单里，这条规则会被跳过。")
                        .font(.caption2).foregroundStyle(palette.warning)
                }
            }

            if newType == .processName {
                Text("PROCESS-NAME 仅用于本机规则模拟与命中归因，xray TUN 隧道不匹配进程名。")
                    .font(.caption2).foregroundStyle(palette.warning)
            }

            if newType == .userAgent {
                Text("USER-AGENT 仅用于本机规则模拟，xray TUN 隧道无法匹配 HTTP User-Agent。")
                    .font(.caption2).foregroundStyle(palette.warning)
            }

            if supportsNoResolve {
                Toggle("no-resolve（不触发本地 DNS 解析）", isOn: $newNoResolve)
                if newNoResolve {
                    Text("xray 隧道无单条 no-resolve 开关，规则模式全局使用 IPIfNonMatch。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            // 命中后动作 —— 三选一，segmented 紧凑
            Picker("匹配后", selection: $newTarget) {
                ForEach(RuleTarget.allCases, id: \.self) { target in
                    Text(Self.displayName(for: target)).tag(target)
                }
            }
            .pickerStyle(.segmented)

            let canAdd = newType == .final || !newValue.trimmingCharacters(in: .whitespaces).isEmpty
            Button {
                addCustomRule()
            } label: {
                Label("添加规则", systemImage: "plus.circle")
            }
            .foregroundStyle(canAdd ? palette.accent : palette.offline)
            .disabled(!canAdd)

            if let err = addError {
                Text(err).font(.caption).foregroundStyle(palette.danger)
            }
            // 实时预览生成的规则行 —— 让懂语法的用户能确认
            Text("预览：\(previewLine)")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        } header: {
            Text("规则详情")
        }
    }

    private var supportsNoResolve: Bool {
        newType == .ipCIDR || newType == .ipCIDR6 || newType == .geoip
    }

    private var previewLine: String {
        if newType == .final {
            return "\(newType.rawValue),\(newTarget.rawValue)"
        }
        let v = newValue.trimmingCharacters(in: .whitespaces)
        let base = "\(newType.rawValue),\(v.isEmpty ? "…" : v),\(newTarget.rawValue)"
        return (supportsNoResolve && newNoResolve) ? "\(base),no-resolve" : base
    }

    /// iOS 上隐藏 PROCESS-NAME —— iOS App 沙箱看不到其他进程名，规则永远命不中。
    private var visibleRuleTypes: [RuleType] {
        #if os(macOS)
        return RuleType.allCases
        #else
        return RuleType.allCases.filter { $0 != .processName }
        #endif
    }

    private func addCustomRule() {
        let trimmed = newValue.trimmingCharacters(in: .whitespaces)
        if newType != .final, trimmed.isEmpty {
            addError = L("请填写规则值")
            return
        }
        let rule = Rule(type: newType, value: trimmed, target: newTarget,
                        noResolve: supportsNoResolve ? newNoResolve : false)
        state.addCustomRule(rule)
        newValue = ""
        newNoResolve = false
        addError = nil
        showAddRule = false
    }

    private static func displayName(for type: RuleType) -> LocalizedStringKey {
        switch type {
        case .domain:        return "域名（精确）"
        case .domainSuffix:  return "域名后缀"
        case .domainKeyword: return "域名关键字"
        case .ipCIDR:        return "IPv4 网段"
        case .ipCIDR6:       return "IPv6 网段"
        case .geoip:         return "GEOIP（国家代码）"
        case .geoSite:       return "GEOSITE（域名分类）"
        case .processName:   return "进程名（仅 macOS）"
        case .userAgent:     return "User-Agent"
        case .final:         return "FINAL（兜底）"
        }
    }

    private static func displayName(for target: RuleTarget) -> LocalizedStringKey {
        switch target {
        case .proxy:  return "代理"
        case .direct: return "直连"
        case .reject: return "拒绝"
        }
    }

    private static func placeholder(for type: RuleType) -> String {
        switch type {
        case .domain:        return "example.com"
        case .domainSuffix:  return "google.com"
        case .domainKeyword: return "google"
        case .ipCIDR:        return "192.168.0.0/16"
        case .ipCIDR6:       return "fc00::/7"
        case .geoip:         return "cn / private"
        case .geoSite:       return "geolocation-!cn"
        case .processName:   return "Telegram"
        case .userAgent:     return "MyApp/*"
        case .final:         return ""
        }
    }

    private func customSection(filtered: [Rule]) -> some View {
        Section("自定义规则（优先匹配）") {
            if filtered.isEmpty {
                Text(searchText.isEmpty ? LocalizedStringKey("暂无自定义规则") : LocalizedStringKey("无匹配规则"))
                    .foregroundStyle(.secondary).font(.caption)
            } else {
                ForEach(filtered) { rule in
                    ruleRow(rule, isCustom: true)
                }
            }
        }
    }

    private func remoteSection(filtered: [Rule]) -> some View {
        Section("远程规则") {
            if filtered.isEmpty {
                Text(state.remoteRules.isEmpty ? LocalizedStringKey("尚未加载远程规则") : LocalizedStringKey("无匹配规则"))
                    .foregroundStyle(.secondary).font(.caption)
            } else {
                ForEach(filtered.prefix(remoteLimit)) { rule in
                    ruleRow(rule, isCustom: false)
                }
                if filtered.count > remoteLimit {
                    Text("已显示 \(remoteLimit) / \(filtered.count) 条")
                        .font(.caption2).foregroundStyle(.secondary)
                    Button {
                        remoteLimit += 200
                    } label: {
                        Label("再显示 200 条", systemImage: "chevron.down")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    // 全部展开是把上万行一次性塞进 List，会明显卡顿；先用文字说清代价，
                    // 让用户自己决定要不要。
                    Button {
                        remoteLimit = filtered.count
                    } label: {
                        Label("全部显示（\(filtered.count) 条，可能卡顿）", systemImage: "list.bullet")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        // 搜索词变了就回到 200 条，否则上一次"全部显示"会让下一次搜索也铺满全表
        .onChange(of: searchText) { _, _ in remoteLimit = 200 }
    }

    /// 内置 geoip.dat 是精简版（仅 cn/private，给 NE 扩展 50MB 内存预算省地）——
    /// 其他国家码的 GEOIP 规则转换层会跳过（xray 对缺失分类直接启动失败），这里如实标注。
    /// 完整版 geo 数据（此页一键下载 / 设置 → Geo 数据）就位后全部解锁，不再标注。
    private func isIneffectiveGeoIP(_ rule: Rule) -> Bool {
        !state.geoData.hasFullGeoIP && rule.type == .geoip && !GeoDataBundle.supportsGeoIP(rule.value)
    }

    private func isIneffectiveGeoSite(_ rule: Rule) -> Bool {
        rule.type == .geoSite && !GeoDataBundle.supportsGeoSite(rule.value)
    }

    /// 一键下载完整版 geo 数据的控件（下载进度 / 校验中 / 按钮 + 错误三态）。
    /// 下载成功后 AppState.downloadFullGeoData 自动热切换，GEOIP 规则立即生效。
    @ViewBuilder
    private var geoDownloadControl: some View {
        switch state.geoData.phase {
        case .downloading(let sourceName, let progress):
            HStack(spacing: 6) {
                ProgressView(value: progress)
                    .frame(maxWidth: 140)
                Text("正在从\(sourceName)下载…")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        case .verifying:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("校验中…").font(.caption2).foregroundStyle(.secondary)
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    Task { await state.downloadFullGeoData() }
                } label: {
                    Label("下载完整版 geo 数据", systemImage: "arrow.down.circle")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                if case .failed(let message) = state.geoData.phase {
                    Text(message).font(.caption2).foregroundStyle(palette.danger)
                }
            }
        }
    }

    private func ruleRow(_ rule: Rule, isCustom: Bool) -> some View {
        HStack {
            targetChip(rule.target)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.lineForm)
                    .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                if isIneffectiveGeoIP(rule) {
                    Text("需下载完整版 geo 数据，该规则暂不生效")
                        .font(.caption2).foregroundStyle(palette.warning)
                } else if isIneffectiveGeoSite(rule) {
                    Text("不在内置 geosite 分类白名单里，xray 隧道将跳过此规则")
                        .font(.caption2).foregroundStyle(palette.warning)
                } else if rule.type == .processName {
                    Text("仅本机规则模拟生效，xray TUN 隧道不匹配进程名")
                        .font(.caption2).foregroundStyle(palette.warning)
                } else if rule.type == .userAgent {
                    Text("仅本机规则模拟生效，xray TUN 隧道不匹配 User-Agent")
                        .font(.caption2).foregroundStyle(palette.warning)
                }
                if rule.noResolve && rule.type != .final {
                    Text("含 no-resolve（xray 隧道无单条开关，规则模式按 IPIfNonMatch 处理）")
                        .font(.caption2).foregroundStyle(palette.warning)
                }
                // 命中计数只给自定义规则：远程规则整包换源，id 不稳定，计数没有参考价值
                if isCustom {
                    hitCountLabel(rule)
                }
            }
            Spacer()
            if isCustom {
                Button {
                    deleteTarget = rule
                } label: {
                    Image(systemName: "trash")
                        #if os(iOS)
                        .frame(minWidth: 44, minHeight: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(palette.danger)
                .accessibilityLabel("删除规则")
            }
        }
    }

    /// 「近 30 天命中 N 次」+ 零命中弱提示。计数口径：MatchedRuleResolver 认领该规则的
    /// **新连接**数（本地统计，不上云）。跟踪不满 7 天观察期时不给「可考虑删除」——
    /// 否则功能上线首日所有规则都被误标（见 RuleHitStats.minObservedDays）。
    @ViewBuilder
    private func hitCountLabel(_ rule: Rule) -> some View {
        let count = state.ruleHitStats.hitCount(for: rule.id)
        HStack(spacing: 6) {
            Text("近 30 天命中 \(count) 次")
                .font(.caption2).foregroundStyle(.secondary)
            if state.ruleHitStats.isIdleCandidate(rule.id) {
                Text("· 长期未命中，可考虑删除")
                    .font(.caption2).foregroundStyle(palette.warning.opacity(0.9))
            }
        }
    }

    private func targetChip(_ target: RuleTarget) -> some View {
        Text(target.rawValue.prefix(1).uppercased())
            .font(.caption2.bold())
            .frame(width: 22, height: 22)
            .background(color(for: target).opacity(0.22))
            .foregroundStyle(color(for: target))
            .clipShape(RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous))
    }

    private func color(for target: RuleTarget) -> Color {
        palette.routeColor(for: target)
    }

    private func refreshRemote() async {
        refreshing = true
        await state.refreshRemoteRules()
        refreshing = false
    }
}

/// Binding<URL?> ↔ Binding<String> 桥接：UI 上展示成字符串。
extension Binding where Value == URL? {
    func mapURL() -> Binding<String> {
        Binding<String>(
            get: { self.wrappedValue?.absoluteString ?? "" },
            set: { self.wrappedValue = URL(string: $0) }
        )
    }
}
