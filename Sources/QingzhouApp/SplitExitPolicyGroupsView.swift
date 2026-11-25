import SwiftUI
import QingzhouCore

#if os(macOS)
/// 管理分流方案的自定义策略组（`Settings.splitExitPolicyGroups`）。
///
/// 策略组按列表顺序 first-match 生效，优先于保留网段、`geosite:geolocation-!cn`
/// 与国内名单；其中「仅走跳板（`.hop`）」可让指定域名/网段绕过住宅 SOCKS5 出口直连跳板，
/// 仍受中继与断网开关保护、不会回落直连。
struct SplitExitPolicyGroupsView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var editingGroup: SplitExitPolicyGroup?
    @State private var isCreatingNew = false

    private var groups: [SplitExitPolicyGroup] {
        state.settings.splitExitPolicyGroups
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if groups.isEmpty {
                        Text("暂无自定义分流策略组。可将对延时或长连接敏感的域名设为「仅走跳板」，绕过住宅 SOCKS5 出口。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            groupRow(group, at: index)
                        }
                    }
                } footer: {
                    Text("按从上到下顺序优先匹配；「仅走跳板」仍经由 root 中继与断网开关保护，不会回退直连。")
                }
            }
            .navigationTitle("自定义分流策略组")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("添加策略组") {
                        isCreatingNew = true
                        editingGroup = SplitExitPolicyGroup(name: "", target: .hop)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editingGroup) { draft in
                SplitExitPolicyGroupEditorSheet(
                    draft: draft,
                    isNew: isCreatingNew,
                    onSave: { saved in
                        saveGroup(saved)
                        isCreatingNew = false
                        editingGroup = nil
                    },
                    onCancel: {
                        isCreatingNew = false
                        editingGroup = nil
                    }
                )
            }
        }
        .frame(minWidth: 540, minHeight: 420)
    }

    private func groupRow(_ group: SplitExitPolicyGroup, at index: Int) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { group.isEnabled },
                set: { enabled in
                    var updated = groups
                    guard index < updated.count else { return }
                    updated[index].isEnabled = enabled
                    state.setSplitExitPolicyGroups(updated)
                }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(group.name.isEmpty ? L("未命名策略组") : group.name)
                            .font(.body)
                        Text(group.target.localizedTitle)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(group.target.badgeColor.opacity(0.16), in: Capsule())
                            .foregroundStyle(group.target.badgeColor)
                    }
                    Text(groupSummary(group))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)

            Spacer()

            Button {
                moveGroup(from: index, by: -1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)

            Button {
                moveGroup(from: index, by: 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .buttonStyle(.borderless)
            .disabled(index + 1 >= groups.count)

            Button("编辑") {
                isCreatingNew = false
                editingGroup = group
            }
            .buttonStyle(.borderless)

            Button(role: .destructive) {
                var updated = groups
                guard index < updated.count else { return }
                updated.remove(at: index)
                state.setSplitExitPolicyGroups(updated)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private func moveGroup(from index: Int, by offset: Int) {
        let dest = index + offset
        guard index >= 0, index < groups.count, dest >= 0, dest < groups.count else { return }
        var updated = groups
        let item = updated.remove(at: index)
        updated.insert(item, at: dest)
        state.setSplitExitPolicyGroups(updated)
    }

    private func saveGroup(_ group: SplitExitPolicyGroup) {
        var updated = groups
        if let existingIdx = updated.firstIndex(where: { $0.id == group.id }) {
            updated[existingIdx] = group
        } else {
            updated.append(group)
        }
        state.setSplitExitPolicyGroups(updated)
    }

    private func groupSummary(_ group: SplitExitPolicyGroup) -> String {
        let count = group.domains.count
            + group.fullDomains.count
            + group.keywords.count
            + group.geoSites.count
            + group.cidrs.count
        return L("\(count) 条匹配项")
    }
}

private struct SplitExitPolicyGroupEditorSheet: View {
    @State private var name: String
    @State private var target: SplitExitPolicyTarget
    @State private var domainsText: String
    @State private var fullDomainsText: String
    @State private var keywordsText: String
    @State private var geoSitesText: String
    @State private var cidrsText: String

    private let groupID: UUID
    private let isEnabled: Bool
    private let isNew: Bool
    let onSave: (SplitExitPolicyGroup) -> Void
    let onCancel: () -> Void

    init(
        draft: SplitExitPolicyGroup,
        isNew: Bool,
        onSave: @escaping (SplitExitPolicyGroup) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.groupID = draft.id
        self.isEnabled = draft.isEnabled
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: draft.name)
        _target = State(initialValue: draft.target)
        _domainsText = State(initialValue: draft.domains.joined(separator: "\n"))
        _fullDomainsText = State(initialValue: draft.fullDomains.joined(separator: "\n"))
        _keywordsText = State(initialValue: draft.keywords.joined(separator: "\n"))
        _geoSitesText = State(initialValue: draft.geoSites.joined(separator: "\n"))
        _cidrsText = State(initialValue: draft.cidrs.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本设置") {
                    TextField("策略组名称", text: $name)
                    Picker("路由目标", selection: $target) {
                        ForEach(SplitExitPolicyTarget.allCases, id: \.self) { option in
                            Text(option.localizedTitle).tag(option)
                        }
                    }
                    if target == .hop {
                        Text("匹配流量将直接经「跳板」出站，绕过住宅 SOCKS5 出口，不回退直连。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("匹配规则（每行或逗号分隔一条）") {
                    LabeledContent("域名后缀") {
                        TextEditor(text: $domainsText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 54)
                    }
                    LabeledContent("精确域名") {
                        TextEditor(text: $fullDomainsText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 44)
                    }
                    LabeledContent("关键字") {
                        TextEditor(text: $keywordsText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 40)
                    }
                    LabeledContent("GeoSite 分类") {
                        TextEditor(text: $geoSitesText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 40)
                    }
                    LabeledContent("网段 (CIDR)") {
                        TextEditor(text: $cidrsText)
                            .font(.caption.monospaced())
                            .frame(minHeight: 44)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? LocalizedStringKey("新建分流策略组") : LocalizedStringKey("编辑分流策略组"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let saved = SplitExitPolicyGroup(
                            id: groupID,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            target: target,
                            domains: Self.parseTokens(domainsText),
                            fullDomains: Self.parseTokens(fullDomainsText),
                            keywords: Self.parseTokens(keywordsText),
                            geoSites: Self.parseTokens(geoSitesText),
                            cidrs: Self.parseTokens(cidrsText),
                            isEnabled: isEnabled
                        )
                        onSave(saved)
                    }
                    .disabled(!hasAnyRule)
                }
            }
        }
        .frame(minWidth: 500, minHeight: 480)
    }

    private var hasAnyRule: Bool {
        !Self.parseTokens(domainsText).isEmpty
            || !Self.parseTokens(fullDomainsText).isEmpty
            || !Self.parseTokens(keywordsText).isEmpty
            || !Self.parseTokens(geoSitesText).isEmpty
            || !Self.parseTokens(cidrsText).isEmpty
    }

    private static func parseTokens(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

private extension SplitExitPolicyTarget {
    var localizedTitle: String {
        switch self {
        case .exit:   return L("海外出口")
        case .hop:    return L("仅走跳板")
        case .direct: return L("国内直连")
        case .reject: return L("拒绝")
        }
    }

    var badgeColor: Color {
        switch self {
        case .exit:   return .blue
        case .hop:    return .purple
        case .direct: return .green
        case .reject: return .red
        }
    }
}
#endif
