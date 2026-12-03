import SwiftUI
import QingzhouCore

struct SettingsCloudSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        Section {
            Toggle("同步到 iCloud Drive", isOn: cloudSyncBinding)
            LabeledContent("状态", value: state.cloudSyncStatus.displayText)
                .font(.caption)
            Button {
                Task { await state.requestManualCloudRestore() }
            } label: {
                Label("立即恢复 iCloud 数据", systemImage: "icloud.and.arrow.down")
            }
            .disabled(!state.settings.iCloudSyncEnabled)
        } header: {
            JinghaiSectionHeader(title: "iCloud 同步", systemImage: "icloud", color: palette.accent)
        } footer: {
            Text("订阅、节点、规则与设置会备份到 iCloud Drive，换机可手动恢复；不含连接与流量记录。")
                .font(.caption2)
        }
    }

    /// iCloud 同步开关走专用方法 —— 开启时要立刻跑一次云端比对（只更新状态，不弹恢复提示）。
    private var cloudSyncBinding: Binding<Bool> {
        Binding(
            get: { state.settings.iCloudSyncEnabled },
            set: { state.setCloudSyncEnabled($0) }
        )
    }
}

/// 版本选择 sheet 三态：点击瞬间以 .loading 呈现（iCloud 读取秒级，sheet 不能干等），
/// 读完切列表；失败留在 sheet 内展示 + 重试。
struct SettingsCloudVersionPicker: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        NavigationStack {
            Group {
                switch state.cloudVersionLoad {
                case nil, .loading:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在读取 iCloud 版本…")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(JinghaiCanvasBackground())
                case .failed(let message):
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.icloud")
                            .font(.largeTitle).foregroundStyle(.secondary)
                        Text(message)
                            .font(.subheadline).multilineTextAlignment(.center)
                        Button("重试") {
                            Task { await state.loadCloudVersionOptions() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(JinghaiCanvasBackground())
                case .loaded(let options):
                    if options.isEmpty {
                        ContentUnavailableView {
                            Label("暂无云端备份", systemImage: "icloud.slash")
                        } description: {
                            Text("开启 iCloud 同步后，配置备份会出现在这里。")
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(JinghaiCanvasBackground())
                    } else {
                        List(options) { option in
                            Button {
                                state.chooseCloudRestoreCandidate(option)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(option.backupFileName == nil ? "云端当前版本" : "历史版本")
                                            .font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text("r\(option.header.revision)")
                                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Text(option.header.contentSummary)
                                        .font(.subheadline)
                                        .foregroundStyle(
                                            (option.header.nodeCount ?? 1) == 0 ? palette.warning
                                                                                : palette.primaryText)
                                    Text("\(option.header.deviceName) · \(option.header.modifiedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .jinghaiListSurface()
                    }
                }
            }
            .navigationTitle("选择要恢复的版本")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { state.dismissCloudVersionOptions() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }
}
