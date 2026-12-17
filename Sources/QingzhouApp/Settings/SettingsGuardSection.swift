#if os(macOS)
#if QINGZHOU_DIRECT_RELEASE
import AppKit
import QingzhouCore
import SwiftUI

/// 断网开关：命令面板。root 操作无法在 App 内静默完成（需终端管理员授权），
/// 顶部提供通俗原理说明与实时三态检查，并将 4 条终端 sudo 命令整洁排版在可展开面板内。
struct SettingsGuardSection: View {
    @State private var guardStatus: GuardStatus = .checking
    @State private var isRefreshing = false
    @State private var copiedCommand: String?
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Section {
            explainerCallout

            statusRow(LocalizedStringKey("已安装（中继 + 守护进程）"), ok: guardStatus.installed)
            statusRow(LocalizedStringKey("拦截已启用"), ok: guardStatus.enabled)
            statusRow(
                LocalizedStringKey(L("中继在监听 \(Int(guardStatus.forwardingPort))")),
                ok: guardStatus.relayListening
            )
            if let controlLine = guardStatus.controlStatusLine {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.connected)
                    Text("控制端口已鉴权：\(controlLine)")
                        .font(.caption)
                    Spacer()
                }
            }

            if !guardStatus.installed {
                Text("未安装时普通代理也能正常使用；仅在需要「VPN 断开即全机断网」时再装 guard。")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }

            Button {
                Task { await refreshGuardStatus() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                    Text(isRefreshing ? LocalizedStringKey("正在刷新…") : LocalizedStringKey("刷新状态"))
                }
                .font(.caption)
            }
            .disabled(isRefreshing)

            DisclosureGroup("终端安装与控制命令（需要 sudo）") {
                // macOS grouped Form 直接放多行子视图会对齐错乱，统一包在全宽 VStack 中排版。
                VStack(alignment: .leading, spacing: 8) {
                    commandRow(
                        badge: "1",
                        title: "安装 guard（只装不拦）",
                        hint: "首次使用执行，安装中继与守护进程，不会拦截网络。",
                        cmd: guardInstallCommand,
                        danger: false
                    )
                    commandRow(
                        badge: "2",
                        title: "启用拦截",
                        hint: "确认已开启分流与中继并能正常上网后执行。",
                        cmd: guardEnableCommand,
                        danger: false
                    )
                    commandRow(
                        badge: "!",
                        title: "解除拦截（断网时急救）",
                        hint: "无法上网时立即恢复普通网络，不影响正在运行的 VPN。",
                        cmd: guardOffCommand,
                        danger: true
                    )
                    commandRow(
                        badge: "×",
                        title: "彻底卸载",
                        hint: "移除守护进程、防火墙规则并还原系统时区。",
                        cmd: guardUninstallCommand,
                        danger: false
                    )
                    Text("涉及系统防火墙 pf，需在终端输入管理员密码执行；点「复制」后粘贴运行。")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        } header: {
            JinghaiSectionHeader(title: "断网开关", systemImage: "lock.shield", color: palette.connected)
        }
        .task { await refreshGuardStatus() }
    }

    private var explainerCallout: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.subheadline)
                .foregroundStyle(palette.accent)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("什么是断网开关（Kill Switch）？")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text("当 VPN 意外断开或切换中断时，系统防火墙会立即拦断所有普通外网流量，防止真实 IP 在无保护时暴露。不影响局域网，恢复 VPN 或执行「解除拦截」即可恢复上网。")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            palette.cardElevated,
            in: RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous)
                .stroke(palette.cardBorderBottom, lineWidth: 0.75)
        )
    }

    private struct GuardStatus: Sendable {
        var installed = false
        var enabled = false
        var relayListening = false
        var forwardingPort: UInt16 = SettingsGuardSection.defaultForwardingPort
        var controlStatusLine: String?
        static let checking = GuardStatus()
    }

    nonisolated private static let defaultForwardingPort: UInt16 = 10808

    private func refreshGuardStatus() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let creds = GuardRelayCredentials.load()
        let port = creds?.port ?? Self.defaultForwardingPort
        let host = (creds?.host.isEmpty == false ? creds?.host : nil) ?? "127.0.0.1"

        var status = await Task.detached(priority: .utility) {
            var s = GuardStatus()
            s.forwardingPort = port
            let base = Self.guardBase
            let fm = FileManager.default
            s.installed = fm.fileExists(atPath: base + "/qingzhou-relay")
                && fm.fileExists(atPath: "/Library/LaunchDaemons/com.sbraveyoung.qingzhou.guard.plist")
            s.enabled = fm.fileExists(atPath: base + "/enabled")
            s.relayListening = Self.isPortOpen(host: host, port: port)
            return s
        }.value

        if let creds, creds.hasValidControlCredentials {
            if let reply = try? await AppState.queryControlStatus(creds: creds, timeoutSeconds: 1.5) {
                let detail = reply.hasPrefix("OK ") ? String(reply.dropFirst(3)) : reply
                status.controlStatusLine = detail
            }
        }
        guardStatus = status
    }

    nonisolated private static func isPortOpen(host: String, port: UInt16) -> Bool {
        guard port > 0 else { return false }
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                connect(sock, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return r == 0
    }

    private func statusRow(_ title: LocalizedStringKey, ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? palette.connected : palette.secondaryText)
            Text(title).font(.caption)
            Spacer()
        }
    }

    private func commandRow(
        badge: String,
        title: LocalizedStringKey,
        hint: LocalizedStringKey,
        cmd: String,
        danger: Bool
    ) -> some View {
        let isCopied = copiedCommand == cmd
        let tintColor = danger ? palette.danger : palette.accent
        let badgeBg = danger ? palette.dangerSoft : palette.accentSoft

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(badge)
                    .font(.caption2.monospaced().weight(.bold))
                    .foregroundStyle(tintColor)
                    .frame(width: 18, height: 18)
                    .background(badgeBg, in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(danger ? palette.danger : palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    copyGuardCommand(cmd)
                    copiedCommand = cmd
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2))
                        if copiedCommand == cmd { copiedCommand = nil }
                    }
                } label: {
                    Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(isCopied ? palette.connected : palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(isCopied ? palette.connectedSoft : palette.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            Text(hint)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Text(cmd)
                .font(.caption2.monospaced())
                .foregroundStyle(danger ? palette.danger : palette.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    palette.cardFill,
                    in: RoundedRectangle(cornerRadius: JinghaiPalette.microCornerRadius, style: .continuous)
                )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            palette.cardElevated,
            in: RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JinghaiPalette.badgeCornerRadius, style: .continuous)
                .stroke(danger ? palette.danger.opacity(0.35) : palette.cardBorderBottom, lineWidth: 0.75)
        )
    }

    private func copyGuardCommand(_ cmd: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }

    nonisolated private static let guardBase = "/Library/Application Support/qingzhou-guard"

    private var guardInstallCommand: String {
        "sudo sh Tools/qingzhou-guard/install.sh"
    }
    private var guardEnableCommand: String {
        "sudo sh \"\(Self.guardBase)/enable.sh\""
    }
    private var guardOffCommand: String {
        "sudo sh \"\(Self.guardBase)/off.sh\""
    }
    private var guardUninstallCommand: String {
        "sudo sh \"\(Self.guardBase)/uninstall.sh\""
    }
}
#endif
#endif
