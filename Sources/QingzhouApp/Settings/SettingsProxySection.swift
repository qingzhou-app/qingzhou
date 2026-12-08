import SwiftUI
import QingzhouCore

struct SettingsProxySection: View {
    enum Scope {
        case basic
        case advanced
        case all
    }

    @Bindable var state: AppState
    var scope: Scope = .all
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        if scope == .basic || scope == .all {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Picker("代理模式", selection: state.proxyModeBinding) {
                        ForEach(ProxyMode.allCases, id: \.self) { m in
                            Text(label(for: m)).tag(m)
                        }
                    }
                    .disabled(state.isSplitExitModeLocked)
                    if state.isSplitExitModeLocked {
                        Text("分流方案已固定为规则模式")
                            .font(.caption2).foregroundStyle(palette.warning)
                    } else {
                        Text("推荐「规则代理」：国内直连、海外走节点。整机经虚拟网卡自动转发，无需设置系统代理。")
                            .font(.caption2).foregroundStyle(palette.secondaryText)
                    }
                }
            } header: {
                JinghaiSectionHeader(
                    title: scope == .basic ? "连接模式" : "代理",
                    systemImage: "network",
                    color: palette.accent
                )
            }
        }

        if scope == .advanced || scope == .all {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Picker("阻断 QUIC", selection: state.quicPolicyBinding) {
                        Text("自动").tag(QUICPolicy.auto)
                        Text("强制开启").tag(QUICPolicy.alwaysBlock)
                        Text("强制关闭").tag(QUICPolicy.neverBlock)
                    }
                    Text("建议保持「自动」：仅 Hysteria2 / WireGuard 等原生 UDP 节点尝试 HTTP/3，其余走稳定 TCP。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                    // 当前 QUIC 运行态（隧道开着才显示）—— auto 档的「放行→实测→通过/改挡」过程见 docs/QUIC.md §9。
                    if let quicStatus = state.quicRuntimeStatus {
                        Text(Self.quicStatusText(quicStatus))
                            .font(.caption2)
                            .foregroundStyle(palette.connected)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Toggle("探测仅 IPv6 域名", isOn: state.setting(\.probeIPv6OnlyDomains))
                    Text("开启后通过 DoH 检查域名 A/AAAA 记录并标注「仅 IPv6」站点，默认关闭。")
                        .font(.caption2).foregroundStyle(palette.secondaryText)
                }
            } header: {
                JinghaiSectionHeader(title: "协议与网络探测", systemImage: "bolt.shield", color: palette.accent)
            }
        }
    }

    /// QUIC 运行态 → 状态行文案。状态推导在 QingzhouCore（纯函数、有单测），这里只做文案映射。
    static func quicStatusText(_ status: QUICRuntimeStatus) -> String {
        switch status {
        case .forcedBlock:         return L("当前：已阻断 QUIC（策略强制开启）")
        case .forcedAllow:         return L("当前：放行 QUIC（策略强制关闭）")
        case .autoBlockedTCPBased: return L("当前：已阻断 QUIC（TCP 系协议节点）")
        case .autoProbing:         return L("当前：暂放行 QUIC，HTTP/3 实测中…")
        case .autoProbePassed:     return L("当前：放行 QUIC（HTTP/3 实测通过）")
        case .autoBrokenBlocked:   return L("当前：已阻断 QUIC（实测不通，已自动改挡）")
        }
    }

    private func label(for mode: ProxyMode) -> String {
        switch mode {
        case .global: return L("全局代理")
        case .rule:   return L("规则代理")
        case .direct: return L("直连")
        }
    }
}
