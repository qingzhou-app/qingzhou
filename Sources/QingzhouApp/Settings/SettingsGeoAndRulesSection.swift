import SwiftUI
import QingzhouCore

struct SettingsRuleSourceSection: View {
    @Bindable var state: AppState
    @State private var isRefreshing = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        Section {
            TextField(
                "规则源 URL",
                text: state.setting(\.ruleSourceURL).mapURL()
            )
            .font(.caption.monospaced())
            Button {
                Task {
                    isRefreshing = true
                    await state.refreshRemoteRules()
                    isRefreshing = false
                }
            } label: {
                if isRefreshing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在刷新…")
                    }
                } else {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isRefreshing)
            switch state.remoteRulesStatus {
            case .idle, .loading:
                EmptyView()
            case let .success(at, count):
                Text("\(count) 条 · \(at.formatted(.relative(presentation: .named)))")
                    .font(.caption2)
                    .foregroundStyle(palette.connected)
            case let .failure(message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(palette.danger)
            }
        } header: {
            JinghaiSectionHeader(title: "规则源", systemImage: "list.bullet.rectangle.portrait", color: palette.accent)
        }
    }
}

/// Geo 数据：内置精简版（geoip 仅 cn/private）↔ 完整版（全部国家码，~20MB）。
struct SettingsGeoDataSection: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        Section {
            LabeledContent("当前版本") {
                if state.geoData.hasFullGeoIP, let info = state.geoData.info {
                    Text("完整版 · \(info.downloadedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))) · 来源：\(L10n.lookup(info.sourceName))")
                        .font(.caption)
                } else {
                    Text("精简版（内置，GEOIP 仅 cn / private）")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                }
            }

            switch state.geoData.phase {
            case .downloading(let sourceName, let progress):
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                    Text("正在从\(sourceName)下载…")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                        .fixedSize()
                }
            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("sha256 校验中…").font(.caption).foregroundStyle(palette.secondaryText)
                }
            default:
                Button {
                    Task { await state.downloadFullGeoData() }
                } label: {
                    Label(state.geoData.hasFullGeoIP ? "重新下载完整版" : "下载完整版（约 20 MB）",
                          systemImage: "arrow.down.circle")
                }
                Button {
                    Task { await state.geoData.checkForUpdate() }
                } label: {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                }
                if let message = state.geoData.lastCheckMessage {
                    Text(message).font(.caption).foregroundStyle(palette.secondaryText)
                }
                if case .failed(let message) = state.geoData.phase {
                    Text(message).font(.caption).foregroundStyle(palette.danger)
                }
            }
        } header: {
            JinghaiSectionHeader(title: "Geo 地理数据库", systemImage: "globe", color: palette.accent)
        } footer: {
            Text("完整版支持全部国家/地区码规则（如 GEOIP,us），从轻舟仓库与 v2fly 源下载并校验 sha256。")
                .font(.caption2)
        }
    }
}
