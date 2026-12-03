import SwiftUI
import QingzhouCore

/// 运行诊断：隧道扩展内存水位、日志级别与日志入口。
struct SettingsDiagnosticsSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let mem = state.tunnelMemory {
                    let age = context.date.timeIntervalSince(mem.sampledAt)
                    let live = age <= 3
                    let samplingFailed = mem.footprintBytes <= 0 && mem.error != nil
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("扩展内存", value: live
                            ? (samplingFailed
                               ? L("采样失败")
                               : L("\(ByteFormatter.format(mem.footprintBytes)) · 峰值 \(ByteFormatter.format(mem.sessionPeakBytes))"))
                            : L("未在上报"))
                        Text(live && !samplingFailed
                            ? memoryCaption(mem)
                            : idleMemoryCaption(mem))
                            .font(.caption2)
                            .foregroundStyle(live && mem.warningCount > 0 ? palette.warning : palette.secondaryText)
                        if let err = mem.error {
                            Text("采样诊断：\(err)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.warning)
                        }
                        Text("上次采样：\(Self.ageText(age))")
                            .font(.caption2)
                            .foregroundStyle(live ? palette.secondaryText : palette.warning)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("扩展内存", value: L("暂无数据"))
                        Text("启动 VPN 后即可实时查看内存水位（更新后重开一次 VPN 生效）。")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("日志级别", selection: state.setting(\.logLevel)) {
                    Text("DEBUG").tag("DEBUG")
                    Text("INFO").tag("INFO")
                    Text("WARN").tag("WARN")
                    Text("ERROR").tag("ERROR")
                }
                Text("日常建议保持 INFO；排查断流或规则问题时可调为 DEBUG。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }

            #if os(iOS)
            NavigationLink {
                LogsView(state: state)
            } label: {
                Label("日志", systemImage: "doc.text.magnifyingglass")
            }
            #endif
        } header: {
            JinghaiSectionHeader(title: "运行诊断", systemImage: "stethoscope", color: palette.accent)
        }
    }

    /// 「上次采样」的人话时间差。负值（时钟偏差）并进"刚刚"。
    static func ageText(_ age: TimeInterval) -> String {
        if age < 2 { return L("刚刚") }
        if age < 60 { return L("\(Int(age)) 秒前") }
        if age < 3600 { return L("\(Int(age / 60)) 分钟前") }
        return L("\(Int(age / 3600)) 小时前")
    }

    private func memoryCaption(_ mem: TunnelMemoryStats) -> String {
        var parts: [String] = []
        if mem.limitBytes > 0 {
            let headroom = max(0, mem.limitBytes - mem.footprintBytes)
            parts.append(L("距 \(ByteFormatter.format(mem.limitBytes)) 上限余 \(ByteFormatter.format(headroom))"))
        } else {
            parts.append(L("无硬性内存上限"))
        }
        parts.append(L("历史最高 \(ByteFormatter.format(mem.allTimePeakBytes))"))
        if mem.warningCount > 0 {
            parts.append(L("本次会话越过 40 MB 告警线 \(mem.warningCount) 次"))
        }
        return parts.joined(separator: " · ")
    }

    private func idleMemoryCaption(_ mem: TunnelMemoryStats) -> String {
        var line = L("上次会话峰值 \(ByteFormatter.format(mem.sessionPeakBytes)) · 历史最高 \(ByteFormatter.format(mem.allTimePeakBytes))")
        if mem.limitBytes > 0 {
            line += L("（上限 \(ByteFormatter.format(mem.limitBytes))）")
        }
        return line
    }
}
