#if os(macOS)
import SwiftUI
import QingzhouCore

/// 分流方案：「国内直连、其余全走海外出口」。
///
/// 只放两个手选项 + 一个开关，不提供"自动"选项 —— 出口挂了就应该断网，
/// 任何自动择优/故障切换都会破坏这个语义（AppState 在开启期间也会跳过择优）。
struct SettingsSplitExitSection: View {
    @Bindable var state: AppState
    @Binding var listsForDisplay: SplitExitLists?
    @Binding var showListsSheet: Bool
    @Binding var showPolicyGroupsSheet: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    /// 点了「查看名单内容」但磁盘上还没有文件 —— 显示原因，而不是把按钮藏起来。
    @State private var listsMissingHint = false

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("国内直连、其余全走海外出口", isOn: Binding(
                    get: { state.settings.splitExitEnabled },
                    set: { state.setSplitExitEnabled($0) }
                ))
                if !state.settings.splitExitEnabled {
                    Text("适合用高速机场作跳板，再落地到住宅 IP 出口，仅走一条稳定路线。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }
            }

            if state.settings.splitExitEnabled {
                nodePicker(
                    title: "海外出口",
                    selection: Binding(
                        get: { state.settings.splitExitExitNodeID },
                        set: { state.setSplitExitExitNode($0) }
                    )
                )
                nodePicker(
                    title: "跳板",
                    selection: Binding(
                        get: { state.settings.splitExitHopNodeID },
                        set: { state.setSplitExitHopNode($0) }
                    )
                )
                if let blocked = state.splitExitBlockedReason {
                    Text(blocked).font(.caption2).foregroundStyle(palette.warning)
                } else {
                    Text("海外流量经「跳板 → 海外出口」转发；所选出口离线时直接断网以防 IP 泄露。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }

                Divider()

                #if QINGZHOU_DIRECT_RELEASE
                Toggle("跟随出口地区（全局系统时区 + 界面语言）",
                       isOn: state.setting(\.followExitRegion))
                #else
                Toggle("跟随出口地区（应用内时区 + 界面语言）",
                       isOn: state.setting(\.followExitRegion))
                #endif
                if state.settings.followExitRegion {
                    if let region = state.exitRegion {
                        Text("出口地区：\(region.localizedSummary)")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                        if let lang = region.suggestedLanguage {
                            Text("界面语言 → \(lang.rawValue)（仅连接期间生效，不改原设置）")
                                .font(.caption2).foregroundStyle(palette.secondaryText)
                        }
                        if region.timezoneID != nil {
                            #if QINGZHOU_DIRECT_RELEASE
                            Text("系统时区将切换为 \(region.localizedSummary)（需先启用下方 guard，断开自动还原）。")
                                .font(.caption2).foregroundStyle(palette.secondaryText)
                            #else
                            Text("应用内时间将切换为 \(region.localizedSummary)（仅连接期间生效）。")
                                .font(.caption2).foregroundStyle(palette.secondaryText)
                            #endif
                        }
                    } else {
                        Text("连上 VPN 并拿到出口信息后显示。")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                    }
                }

                #if QINGZHOU_DIRECT_RELEASE
                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("经 root 中继出网", isOn: Binding(
                        get: { state.settings.guardRelayEnabled },
                        set: { state.setGuardRelayEnabled($0) }
                    ))
                    if state.settings.guardRelayEnabled {
                        Text("所有出站经本地 127.0.0.1 中继拨号，是开启下方断网保护的必要前提。")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                    }
                }
                #endif

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自定义分流策略组")
                            Text(policyGroupsSummaryText)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button("管理策略组") {
                            showPolicyGroupsSheet = true
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    Text("可指定部分域名或网段仅走跳板，绕过住宅出口。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }

                Divider()
                listsContent
            } else {
                DisclosureGroup("国内直连名单") {
                    listsContent
                }
            }
        } header: {
            JinghaiSectionHeader(title: "双出口分流（macOS）", systemImage: "arrow.triangle.branch", color: palette.moonAccent)
        }
        .onAppear { state.loadSplitExitListsStatus() }
    }

    @ViewBuilder
    private var listsContent: some View {
        HStack {
            Text(splitExitListsText)
                .font(.caption2)
                .foregroundStyle(state.splitExitListsStatus.error == nil ? palette.secondaryText : palette.warning)
            Spacer()
            Button(state.splitExitListsStatus.isLoading ? LocalizedStringKey("更新中…") : LocalizedStringKey("更新名单")) {
                Task { await state.refreshSplitExitLists(force: true) }
            }
            .buttonStyle(.borderless)
            .font(.caption2)
            .disabled(state.splitExitListsStatus.isLoading)
        }
        Button {
            if let lists = SplitExitListsUpdater.loadCached(), !lists.isEmpty {
                listsForDisplay = lists
                showListsSheet = true
                listsMissingHint = false
            } else {
                listsForDisplay = nil
                listsMissingHint = true
            }
        } label: {
            Label("查看名单内容", systemImage: "list.bullet.rectangle")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        if listsMissingHint {
            Text("磁盘上还没有名单文件。先点上面的「更新名单」，成功后再看。")
                .font(.caption2).foregroundStyle(palette.warning)
        }
    }

    private var policyGroupsSummaryText: String {
        let total = state.settings.splitExitPolicyGroups.count
        let enabled = state.settings.splitExitPolicyGroups.filter(\.isEnabled).count
        return L("已启用 \(enabled) / 共 \(total) 组")
    }

    private var splitExitListsText: String {
        let status = state.splitExitListsStatus
        if let error = status.error { return L("国内名单不可用：\(error)") }
        guard status.isLoaded else { return L("国内名单尚未下载，当前只用内置 geosite/geoip") }
        let when = status.updatedAt.map { $0.formatted(.relative(presentation: .named).locale(locale)) } ?? "—"
        let effectiveSource = max(status.domainCount, status.sourceDomainCount - status.deduplicatedDomainCount)
        let domainText = effectiveSource > status.domainCount
            ? "\(status.domainCount)/\(effectiveSource)"
            : "\(status.domainCount)"
        let cidrText = status.sourceCIDRCount > status.cidrCount
            ? "\(status.cidrCount)/\(status.sourceCIDRCount)"
            : "\(status.cidrCount)"
        return L("国内名单：\(domainText) 域名 / \(cidrText) 网段（\(when)）")
    }

    private func nodePicker(title: LocalizedStringKey,
                            selection: Binding<UUID?>) -> some View {
        Picker(title, selection: selection) {
            Text("未选择").tag(UUID?.none)
            ForEach(state.splitExitCandidates) { node in
                Text("\(node.name)（\(node.protocolType.rawValue)）").tag(UUID?.some(node.id))
            }
        }
    }
}
#endif
