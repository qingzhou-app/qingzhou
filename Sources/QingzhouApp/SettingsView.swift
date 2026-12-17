import SwiftUI
import QingzhouCore

/// 设置页顶层信息架构分类：把高频常用项置顶，低频选路、进阶网络参数与运行诊断分层收敛，避免新手一屏眼花缭乱。
enum SettingsCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case routing
    case advanced
    case diagnostics

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general:     return "常用"
        case .routing:     return "选路与地区"
        case .advanced:    return "高级网络"
        case .diagnostics: return "诊断与关于"
        }
    }

    var systemImage: String {
        switch self {
        case .general:     return "slider.horizontal.3"
        case .routing:     return "point.3.connected.trianglepath.dotted"
        case .advanced:    return "network.badge.shield.half.filled"
        case .diagnostics: return "stethoscope"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .general:
            return "连接模式、定时、外观与 iCloud"
        case .routing:
            return "自动择优、测速偏好与地区筛选"
        case .advanced:
            #if os(macOS)
            #if QINGZHOU_DIRECT_RELEASE
            return "QUIC 策略、分流、断网保护、远程控制与规则"
            #else
            return "QUIC 策略、分流、远程控制与规则"
            #endif
            #else
            return "QUIC 策略、IPv6 探测、遥控 Mac、规则与 Geo"
            #endif
        case .diagnostics:
            return "扩展内存、日志级别与版本信息"
        }
    }
}

public struct SettingsView: View {
    @Bindable var state: AppState
    #if os(macOS)
    @State private var selectedCategory: SettingsCategory = .general
    @State private var splitExitListsForDisplay: SplitExitLists?
    @State private var showSplitExitListsSheet = false
    @State private var showPolicyGroupsSheet = false
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(state: AppState) { self.state = state }

    public var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        Group {
            #if os(macOS)
            macOSContent(palette: palette)
            #else
            iOSContent(palette: palette)
            #endif
        }
        // 语言切换时强制整页重建：iOS 的 Form 是 UICollectionView，cell 复用会让个别
        // 收起态 Picker 的值文案残留旧语种。
        .id(state.effectiveLanguage)
        .navigationTitle(AppSection.settings.localizedTitle(language: state.effectiveLanguage))
        // 「立即恢复」的版本选择 sheet：必须挂在顶层（不要挂进 Section）且 binding 只读稳定 Bool。
        .sheet(isPresented: cloudVersionSheetBinding, onDismiss: {
            state.presentPendingCloudRestoreOffer()
        }) {
            SettingsCloudVersionPicker(state: state)
        }
        #if os(macOS)
        .sheet(isPresented: $showSplitExitListsSheet) {
            if let lists = splitExitListsForDisplay {
                SplitExitListsView(lists: lists)
            }
        }
        .sheet(isPresented: $showPolicyGroupsSheet) {
            SplitExitPolicyGroupsView(state: state)
        }
        #endif
    }

    /// 「上次采样」的人话时间差（转发给 SettingsDiagnosticsSection，保持既有测试接口）。
    static func ageText(_ age: TimeInterval) -> String {
        SettingsDiagnosticsSection.ageText(age)
    }

    /// 为 iOS「选路与地区」入口生成一行简明摘要。
    static func routingSummary(
        trigger: AutoSelectTrigger,
        profile: ScoringProfile,
        excludedCount: Int
    ) -> String {
        let base: String
        if trigger == .off {
            base = L("已关闭")
        } else {
            switch profile {
            case .speed:    base = L("速度优先")
            case .balanced: base = L("均衡")
            case .saver:    base = L("省流量")
            }
        }
        if excludedCount > 0 {
            return "\(base) · \(L("排除 \(excludedCount) 地区"))"
        }
        return base
    }

    /// 为 iOS「高级网络」入口生成一行简明摘要。
    static func advancedSummary(
        quicPolicy: QUICPolicy,
        hasFullGeoIP: Bool,
        isSplitExitActive: Bool
    ) -> String {
        if isSplitExitActive {
            return L("双出口分流已启用")
        }
        if quicPolicy == .auto && hasFullGeoIP {
            return L("完整 Geo")
        }
        switch quicPolicy {
        case .auto:        return L("QUIC 自动")
        case .alwaysBlock: return L("强制挡 QUIC")
        case .neverBlock:  return L("放行 QUIC")
        }
    }

    #if os(macOS)
    private func macOSContent(palette: JinghaiPalette) -> some View {
        VStack(spacing: 0) {
            macCategoryBar(palette: palette)
            Form {
                switch selectedCategory {
                case .general:
                    SettingsProxySection(state: state, scope: .basic)
                    SettingsTimingSection(state: state)
                    appearanceSection(palette: palette)
                    SettingsMacIntegrationSection(state: state)
                    SettingsCloudSection(state: state)
                case .routing:
                    SettingsAutoSelectSection(state: state)
                    SettingsRegionSection(state: state)
                case .advanced:
                    Section {
                        Label("默认参数已针对日常使用优化，普通用户通常无需修改。", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(palette.connected)
                    }
                    SettingsProxySection(state: state, scope: .advanced)
                    SettingsSplitExitSection(
                        state: state,
                        listsForDisplay: $splitExitListsForDisplay,
                        showListsSheet: $showSplitExitListsSheet,
                        showPolicyGroupsSheet: $showPolicyGroupsSheet
                    )
                    SettingsRemoteControlSection(state: state)
                    #if QINGZHOU_DIRECT_RELEASE
                    SettingsGuardSection()
                    #endif
                    SettingsRuleSourceSection(state: state)
                    SettingsGeoDataSection(state: state)
                case .diagnostics:
                    SettingsDiagnosticsSection(state: state)
                    aboutSection(palette: palette)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .background(JinghaiCanvasBackground())
    }

    private func macCategoryBar(palette: JinghaiPalette) -> some View {
        HStack(spacing: 4) {
            ForEach(SettingsCategory.allCases) { category in
                let isSelected = selectedCategory == category
                Button {
                    selectedCategory = category
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: category.systemImage)
                            .font(.caption.weight(.semibold))
                        Text(category.title)
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.white : palette.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [palette.heroGradientStart, palette.heroGradientEnd],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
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
        .padding(4)
        .background(palette.cardElevated, in: Capsule())
        .overlay(Capsule().stroke(palette.cardBorderTop, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selectedCategory)
    }
    #else
    private func iOSContent(palette: JinghaiPalette) -> some View {
        Form {
            SettingsProxySection(state: state, scope: .basic)
            SettingsTimingSection(state: state)
            appearanceSection(palette: palette)
            SettingsCloudSection(state: state)

            Section {
                NavigationLink(value: SettingsCategory.routing) {
                    categoryRow(
                        category: .routing,
                        trailing: Self.routingSummary(
                            trigger: state.settings.autoSelectTrigger,
                            profile: state.settings.scoringProfile,
                            excludedCount: state.settings.excludedRegions.count
                        ),
                        color: palette.connected,
                        palette: palette
                    )
                }
                NavigationLink(value: SettingsCategory.advanced) {
                    categoryRow(
                        category: .advanced,
                        trailing: Self.advancedSummary(
                            quicPolicy: state.settings.quicPolicy,
                            hasFullGeoIP: state.geoData.hasFullGeoIP,
                            isSplitExitActive: false
                        ),
                        color: palette.moonAccent,
                        palette: palette
                    )
                }
                NavigationLink(value: SettingsCategory.diagnostics) {
                    categoryRow(
                        category: .diagnostics,
                        trailing: state.availableUpdate.map { L("新版本 \($0.version)") } ?? appVersion,
                        color: state.availableUpdate != nil ? palette.connected : palette.accent,
                        palette: palette
                    )
                }
            } header: {
                JinghaiSectionHeader(title: "更多设置", systemImage: "ellipsis.circle", color: palette.accent)
            }
        }
        .formStyle(.grouped)
        .jinghaiListSurface()
        .navigationDestination(for: SettingsCategory.self) { category in
            iOSCategoryDetailView(category: category, palette: palette)
        }
    }

    private func categoryRow(
        category: SettingsCategory,
        trailing: String,
        color: Color,
        palette: JinghaiPalette
    ) -> some View {
        HStack(spacing: 12) {
            JinghaiSettingsIconBadge(systemImage: category.systemImage, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                    .font(.body)
                    .foregroundStyle(palette.primaryText)
                Text(category.subtitle)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(trailing)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func iOSCategoryDetailView(category: SettingsCategory, palette: JinghaiPalette) -> some View {
        Form {
            switch category {
            case .general:
                SettingsProxySection(state: state, scope: .basic)
                SettingsTimingSection(state: state)
                appearanceSection(palette: palette)
                SettingsCloudSection(state: state)
            case .routing:
                SettingsAutoSelectSection(state: state)
                SettingsRegionSection(state: state)
            case .advanced:
                Section {
                    Label("默认参数已针对日常使用优化，普通用户通常无需修改。", systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(palette.connected)
                }
                Section {
                    NavigationLink {
                        RemoteControlView(state: state)
                    } label: {
                        HStack(spacing: 12) {
                            JinghaiSettingsIconBadge(systemImage: "desktopcomputer", color: palette.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("遥控 Mac")
                                    .font(.body)
                                    .foregroundStyle(palette.primaryText)
                                Text("局域网或 Tailscale 下远程启停与救网")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(state.pairedMacPeers.isEmpty
                                ? L("未配对")
                                : L("已配对 \(state.pairedMacPeers.count) 台"))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    JinghaiSectionHeader(
                        title: "远程控制",
                        systemImage: "iphone.radiowaves.left.and.right",
                        color: palette.accent
                    )
                }
                SettingsProxySection(state: state, scope: .advanced)
                SettingsRuleSourceSection(state: state)
                SettingsGeoDataSection(state: state)
            case .diagnostics:
                SettingsDiagnosticsSection(state: state)
                aboutSection(palette: palette)
            }
        }
        .formStyle(.grouped)
        .jinghaiListSurface()
        .navigationTitle(category.title)
    }
    #endif

    private func appearanceSection(palette: JinghaiPalette) -> some View {
        Section {
            Picker("主题", selection: state.setting(\.theme)) {
                Text("跟随系统").tag(AppearanceTheme.system)
                Text("浅色").tag(AppearanceTheme.light)
                Text("深色").tag(AppearanceTheme.dark)
            }
            // 每种语言的 Text 用其母语自称，不随当前界面语言变化。
            Picker("语言", selection: state.setting(\.language)) {
                Text("简体中文").tag(AppLanguage.zhHans)
                Text("繁體中文").tag(AppLanguage.zhHant)
                Text("English").tag(AppLanguage.en)
                Text("日本語").tag(AppLanguage.ja)
            }
        } header: {
            JinghaiSectionHeader(title: "外观与语言", systemImage: "paintbrush", color: palette.accent)
        }
    }

    private var cloudVersionSheetBinding: Binding<Bool> {
        Binding(
            get: { state.isCloudVersionSheetPresented },
            set: { if !$0 { state.dismissCloudVersionOptions() } }
        )
    }

    private func aboutSection(palette: JinghaiPalette) -> some View {
        Section {
            HStack(spacing: 12) {
                JinghaiSailboatEmblem(size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("轻舟")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Text("基于 Xray-core 的原生加密代理客户端")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(.vertical, 2)

            LabeledContent("App 版本", value: appVersion)
            Toggle("自动检查更新", isOn: state.setting(\.autoCheckUpdates))
            Button {
                Task { await state.checkForAppUpdate(manual: true) }
            } label: {
                if state.updateCheckStatus == .checking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("检查中…")
                    }
                } else {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(state.updateCheckStatus == .checking)
            updateCheckStatusCaption(palette: palette)
            DisclosureGroup("技术信息") {
                LabeledContent("数据目录", value: dataDir)
                    .font(.caption.monospaced())
            }
            Link("GitHub 仓库", destination: URL(string: "https://github.com/qingzhou-app/qingzhou")!)
        } header: {
            JinghaiSectionHeader(title: "关于", systemImage: "info.circle", color: palette.accent)
        }
    }

    @ViewBuilder
    private func updateCheckStatusCaption(palette: JinghaiPalette) -> some View {
        switch state.updateCheckStatus {
        case .idle, .checking:
            Text("开启后将在启动时自动检查 GitHub Releases 是否有新版本。")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        case .upToDate(let checkedAt):
            Text("已是最新版本 · \(checkedAt.formatted(Date.RelativeFormatStyle(presentation: .named).locale(locale)))")
                .font(.caption2)
                .foregroundStyle(palette.connected)
        case .updateAvailable(let version):
            Text("发现新版本 \(version)")
                .font(.caption2)
                .foregroundStyle(palette.connected)
        case .failed(let message):
            Text(message)
                .font(.caption2)
                .foregroundStyle(palette.danger)
                .lineLimit(3)
        }
    }

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    private var dataDir: String {
        Persistence.defaultDirectory().path
    }
}
