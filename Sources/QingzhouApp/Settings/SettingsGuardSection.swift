#if os(macOS)
import AppKit
import QingzhouCore
import SwiftUI

/// 断网开关：命令面板。root 操作没法在 App 内完成（sudo 密码框不允许预填），
/// 所以把命令摆出来让用户一键复制、到终端粘贴执行，并显示当前状态。
struct SettingsGuardSection: View {
    /// 断网开关的安装/拦截状态（命令面板展示用）。异步刷新，不阻塞主线程。
    @State private var guardStatus: GuardStatus = .checking
    @State private var isRefreshing = false
    @State private var copiedCommand: String?
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Group {
            Section {
                statusRow(LocalizedStringKey("已安装（中继 + 守护进程）"), ok: guardStatus.installed)
                statusRow(LocalizedStringKey("拦截已启用"), ok: guardStatus.enabled)
                statusRow(
                    LocalizedStringKey(L("中继在监听 \(Int(guardStatus.forwardingPort))")),
                    ok: guardStatus.relayListening
                )
                if let controlLine = guardStatus.controlStatusLine {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.connected)
                        Text("控制端口已鉴权：\(controlLine)")
                            .font(.caption)
                        Spacer()
                    }
                }

                if !guardStatus.installed {
                    Text("尚未安装。先装 guard，再配分流 + 「经 root 中继出网」，确认能上网后开拦截。")
                        .font(.caption2).foregroundStyle(palette.warning)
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
            } header: {
                Text("断网开关")
            } footer: {
                Text("以下命令需要 root（sudo）。App 无法代替你敲密码，请点「复制」后到终端粘贴执行。")
            }

            Section("命令（复制到终端执行）") {
                commandRow("安装 guard（只装不拦）", cmd: guardInstallCommand, danger: false)
                commandRow("启用拦截", cmd: guardEnableCommand, danger: false)
                commandRow("解除拦截（断网时急救）", cmd: guardOffCommand, danger: true)
                commandRow("彻底卸载", cmd: guardUninstallCommand, danger: false)
            }
        }
        .task { await refreshGuardStatus() }
    }

    /// 断网开关的运行状态（命令面板展示）。检测只读、不触发任何 root 操作。
    private struct GuardStatus: Sendable {
        var installed = false
        var enabled = false
        var relayListening = false
        var forwardingPort: UInt16 = SettingsGuardSection.defaultForwardingPort
        var controlStatusLine: String?
        static let checking = GuardStatus()
    }

    nonisolated private static let defaultForwardingPort: UInt16 = 10808

    /// 在后台只读检测断网开关三态：装没装（目录+守护进程）、开没开（enabled 标记）、
    /// 中继在不在听（配置端口，默认 10808），并尝试向控制端口发送鉴权 `STATUS`。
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

    private func commandRow(_ title: LocalizedStringKey, cmd: String, danger: Bool) -> some View {
        let isCopied = copiedCommand == cmd
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).fontWeight(.medium)
            Text(cmd)
                .font(.caption2.monospaced())
                .foregroundStyle(danger ? palette.danger : palette.secondaryText)
                .textSelection(.enabled)
            Button {
                copyGuardCommand(cmd)
                copiedCommand = cmd
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if copiedCommand == cmd { copiedCommand = nil }
                }
            } label: {
                Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(isCopied ? palette.connected : palette.accent)
        }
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
