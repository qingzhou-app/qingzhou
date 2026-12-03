import SwiftUI
import QingzhouCore

struct SettingsRegionSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = JinghaiPalette(colorScheme: colorScheme)
        let excludedCount = state.settings.excludedRegions.count
        Section {
            let regions = state.regionCounts
            if regions.isEmpty {
                Text("还没有节点，添加订阅后这里会列出各地区。")
                    .font(.caption).foregroundStyle(palette.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("优先地区", selection: state.setting(\.preferredRegion)) {
                        Text("无（按综合评分）").tag(String?.none)
                        ForEach(regions, id: \.region) { item in
                            Text(L10n.lookup(item.region)).tag(String?.some(item.region))
                        }
                    }
                    Text("有可用候选时优先选择该地区；不设则在全部合格节点中按评分挑选。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }

                DisclosureGroup {
                    ForEach(regions, id: \.region) { item in
                        Toggle(isOn: regionExcludedBinding(item.region)) {
                            HStack {
                                Text(L10n.lookup(item.region))
                                Text("\(item.count) 个节点")
                                    .font(.caption2).foregroundStyle(palette.secondaryText)
                            }
                        }
                        .tint(palette.warning)
                        .accessibilityLabel(Text(L10n.lookup(item.region)))
                        .accessibilityHint(Text("\(item.count) 个节点；开启后排除此地区"))
                    }
                    Text("开启后不参与自动择优（例如排除「香港」以避开部分 AI 服务限制）。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                } label: {
                    HStack {
                        Text("排除特定地区")
                        Spacer()
                        Text(excludedCount > 0 ? L("已排除 \(excludedCount) 个") : L("未排除"))
                            .font(.caption2.monospaced())
                            .foregroundStyle(excludedCount > 0 ? palette.warning : palette.secondaryText)
                    }
                }
            }
        } header: {
            JinghaiSectionHeader(title: "地区偏好", systemImage: "globe.asia.australia", color: palette.accent)
        }
    }

    private func regionExcludedBinding(_ region: String) -> Binding<Bool> {
        Binding(
            get: { state.settings.excludedRegions.contains(region) },
            set: { _ in state.toggleRegionExclusion(region) }
        )
    }
}
