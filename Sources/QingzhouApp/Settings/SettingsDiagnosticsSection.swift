import SwiftUI
import QingzhouCore
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// 运行诊断：隧道扩展内存水位、日志级别、日志入口与一键完整诊断包导出。
struct SettingsDiagnosticsSection: View {
    @Bindable var state: AppState
    @State private var isExportingBundle = false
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
            ShareLink(
                item: DiagnosticBundleFileExport(state: state),
                preview: SharePreview("轻舟完整诊断包", image: Image(systemName: "doc.zipper"))
            ) {
                Label("导出完整诊断包", systemImage: "square.and.arrow.up")
            }
            #else
            Button {
                Task { await exportDiagnosticBundleMac() }
            } label: {
                HStack(spacing: 6) {
                    if isExportingBundle {
                        ProgressView().controlSize(.small)
                    }
                    Label("导出完整诊断包", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(isExportingBundle)
            #endif
            Text("包含主进程日志、隧道扩展滚动日志、最近断连原因、扩展内存水位、脱敏配置与崩溃摘要（已自动剔除密码与 Token）。")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        } header: {
            JinghaiSectionHeader(title: "运行诊断", systemImage: "stethoscope", color: palette.accent)
        }
    }

    #if os(macOS)
    @MainActor
    private func exportDiagnosticBundleMac() async {
        guard !isExportingBundle else { return }
        isExportingBundle = true
        let text = await DiagnosticBundleBuilder.collectAndRender(state: state)
        isExportingBundle = false

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = DiagnosticBundleBuilder.suggestedFileName()
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                state.showToast(L("完整诊断包已导出：\(url.lastPathComponent)"))
            } catch {
                state.logger.error("导出诊断包失败: \(error)", category: "app")
                state.showToast(L("导出失败，详见日志"))
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }
    #endif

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
