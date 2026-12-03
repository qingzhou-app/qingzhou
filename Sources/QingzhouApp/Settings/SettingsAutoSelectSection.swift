import SwiftUI
import QingzhouCore

/// 日常定时与状态显示（置顶于设置首页「常用」分组，新手无需深翻就能找到）。
struct SettingsTimingSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Picker("定时关闭", selection: autoStopBinding) {
                    ForEach(AutoStopPresets.values, id: \.self) { v in
                        Text(AutoStopPresets.label(for: v)).tag(v)
                    }
                }
                Text("到点自动断开本次连接，避免忘记关闭（VPN 运行中修改会重新计时）。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            #if os(iOS)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("显示灵动岛实时活动", isOn: state.setting(\.showLiveActivity))
                Text("连接期间在灵动岛和锁屏显示实时速率与已连时长。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }
            #endif

            Picker("订阅自动刷新", selection: state.setting(\.subscriptionRefreshIntervalSeconds)) {
                Text("关闭").tag(TimeInterval(0))
                Text("15 分钟").tag(TimeInterval(15 * 60))
                Text("30 分钟").tag(TimeInterval(30 * 60))
                Text("1 小时").tag(TimeInterval(60 * 60))
                Text("6 小时").tag(TimeInterval(6 * 60 * 60))
                Text("24 小时").tag(TimeInterval(24 * 60 * 60))
            }
        } header: {
            JinghaiSectionHeader(title: "定时与显示", systemImage: "timer", color: palette.moonAccent)
        }
    }

    private var autoStopBinding: Binding<TimeInterval> {
        Binding(
            get: { AutoStopPresets.nearest(to: state.settings.autoStopSeconds) },
            set: { state.setAutoStopSeconds($0) }
        )
    }
}

struct SettingsAutoSelectSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Picker("自动择优时机", selection: state.setting(\.autoSelectTrigger)) {
                    Text("启动时").tag(AutoSelectTrigger.onAppLaunch)
                    Text("定时").tag(AutoSelectTrigger.interval)
                    Text("启动 + 定时").tag(AutoSelectTrigger.onAppLaunchAndInterval)
                    Text("关闭").tag(AutoSelectTrigger.off)
                }
                if state.settings.autoSelectTrigger == .interval
                    || state.settings.autoSelectTrigger == .onAppLaunchAndInterval {
                    Picker("择优间隔", selection: autoSelectIntervalBinding) {
                        Text("5 分钟").tag(TimeInterval(5 * 60))
                        Text("15 分钟").tag(TimeInterval(15 * 60))
                        Text("30 分钟").tag(TimeInterval(30 * 60))
                        Text("1 小时").tag(TimeInterval(60 * 60))
                        Text("6 小时").tag(TimeInterval(6 * 60 * 60))
                        Text("24 小时").tag(TimeInterval(24 * 60 * 60))
                    }
                }
                Text("按偏好与实时质量自动切到更佳节点；想固定手选节点时可关闭。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("择优偏好", selection: state.setting(\.scoringProfile)) {
                    Text("速度优先").tag(ScoringProfile.speed)
                    Text("均衡").tag(ScoringProfile.balanced)
                    Text("省流量").tag(ScoringProfile.saver)
                }
                Text("「速度优先」看重低延迟，「均衡」兼顾稳定性与带宽，「省流量」优先低倍率。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("自动测速", selection: state.setting(\.autoMeasureIntervalSeconds)) {
                    Text("关闭").tag(TimeInterval(0))
                    Text("15 分钟").tag(TimeInterval(15 * 60))
                    Text("30 分钟").tag(TimeInterval(30 * 60))
                    Text("1 小时").tag(TimeInterval(60 * 60))
                    Text("6 小时").tag(TimeInterval(6 * 60 * 60))
                }
                Text("仅定时刷新节点延迟列表，不会切换当前节点。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            if FeatureFlags.autoFailoverAlert {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("节点故障提醒", isOn: state.setting(\.autoFailoverAlert))
                    Text("上行发包正常但长时间无下行回流时发送通知，仅提醒不自动断线。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }
            }

            DisclosureGroup("进阶测速选项") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("择优用经代理延迟精选", isOn: Binding(
                        get: { state.settings.autoSelectUsesProxiedLatency },
                        set: { state.setAutoSelectUsesProxiedLatency($0) }
                    ))
                    Text("VPN 运行中抽样少量候选做真实代理测试，筛选更准；关闭会清空经代理延迟。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle("延迟接近时优先低倍率", isOn: state.setting(\.preferLowerRate))
                    Text("多个节点速度相近时，优先选流量倍率更低的节点。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Picker("测速探测目标", selection: proxiedTargetBinding) {
                        Text("自动（Cloudflare，最稳）").tag("")
                        ForEach(ConnectivityProbe.presets) { t in
                            Text(t.name).tag(t.url)
                        }
                    }
                    Text("经代理测速和连通性检测访问的站点；默认 Cloudflare 最稳。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }
            }

            LabeledContent("当前节点", value: state.currentNode?.name ?? L("未选"))
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        } header: {
            JinghaiSectionHeader(title: "自动选路", systemImage: "sparkles", color: palette.connected)
        }

        Section {
            VStack(alignment: .leading, spacing: 4) {
                NavigationLink {
                    AutomationGuideView()
                } label: {
                    Label("自动化玩法指南", systemImage: "bolt.badge.automatic")
                }
                Text("快捷指令、Siri、小组件与按 App 自动连接教程一页看懂。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                Label("专注模式联动", systemImage: "moon.fill")
                    .font(.subheadline.weight(.medium))
                Text("可在系统「设置 → 专注模式 → 添加过滤器 → 轻舟」中按专注状态自动开关 VPN。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }
        } header: {
            JinghaiSectionHeader(title: "自动化联动", systemImage: "wand.and.stars", color: palette.accent)
        }
    }

    private var autoSelectIntervalBinding: Binding<TimeInterval> {
        let raw = state.setting(\.autoSelectIntervalSeconds)
        return Binding(
            get: { AutoSelectIntervalPresets.nearest(to: raw.wrappedValue) },
            set: { raw.wrappedValue = $0 }
        )
    }

    private var proxiedTargetBinding: Binding<String> {
        let raw = state.setting(\.proxiedTestTarget)
        let known = Set(ConnectivityProbe.presets.map(\.url))
        return Binding(
            get: { known.contains(raw.wrappedValue) ? raw.wrappedValue : "" },
            set: { raw.wrappedValue = $0 }
        )
    }
}
