#if os(macOS)
import AppKit
import QingzhouCore
import SwiftUI

/// macOS 设置页「高级网络」内的手机远程控制卡片（配对二维码 + 服务状态 + Tailscale 逃生直连开关）。
public struct SettingsRemoteControlSection: View {
    @Bindable var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pairingURI: String?
    @State private var didCopyPairingURI = false
    @State private var showResetConfirmation = false

    public init(state: AppState) {
        self.state = state
    }

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    private var guardBypassSuppressed: Bool {
        state.settings.splitExitEnabled && state.settings.guardRelayEnabled
    }

    public var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Toggle("允许已配对的 iPhone 远程控制本机 VPN", isOn: Binding(
                    get: { state.remoteControlServerConfig.enabled },
                    set: { enabled in
                        state.setRemoteControlEnabled(enabled)
                        if enabled {
                            refreshPairingURI()
                        } else {
                            pairingURI = nil
                        }
                    }
                ))
                Text("允许已配对的 iPhone 在局域网或 Tailscale 下远程控制本机 VPN")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }

            if state.remoteControlServerConfig.enabled {
                liveStatusRow
                localAddressesRow
                tailscaleEscapeRow
                pairingBlock
            }
        } header: {
            JinghaiSectionHeader(
                title: "手机远程控制",
                systemImage: "iphone.radiowaves.left.and.right",
                color: palette.accent
            )
        }
        .onAppear {
            if state.remoteControlServerConfig.enabled {
                state.refreshRemoteControlNetworkAddresses()
                refreshPairingURI()
            }
        }
        .onChange(of: state.remoteControlServerStatus.listeningPort) { _, _ in
            if state.remoteControlServerConfig.enabled {
                refreshPairingURI()
            }
        }
        .task(id: state.remoteControlServerConfig.enabled) {
            guard state.remoteControlServerConfig.enabled else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, state.remoteControlServerConfig.enabled else { break }
                let latest = RemoteControlNetworkAddresses.current()
                if latest != state.remoteControlNetworkAddresses {
                    state.remoteControlNetworkAddresses = latest
                    refreshPairingURI()
                }
            }
        }
        .alert("确认重置配对密钥？", isPresented: $showResetConfirmation) {
            Button("重置配对密钥", role: .destructive) {
                do {
                    try state.resetRemoteControlPairingKey()
                    refreshPairingURI()
                    state.showToast(L("已重置配对密钥"))
                } catch {
                    state.showToast(L("重置配对密钥失败：\(error.localizedDescription)"))
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("重置后所有已配对手机将立即断开，需要重新扫码配对。")
        }
    }

    private var liveStatusRow: some View {
        let status = state.remoteControlServerStatus
        let dotColor: Color = {
            if status.lastError != nil { return palette.danger }
            return status.isRunning ? palette.connected : palette.warning
        }()

        return HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)

            if let error = status.lastError {
                Text("控制服务异常：\(error)")
                    .font(.caption)
                    .foregroundStyle(palette.danger)
                    .lineLimit(2)
            } else if status.isRunning {
                let port = status.listeningPort ?? state.remoteControlServerConfig.preferredPort
                let portText = String(port)
                Text("服务运行中 · 端口 \(portText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.primaryText)
            } else {
                Text("控制服务启动中…")
                    .font(.caption)
                    .foregroundStyle(palette.warning)
            }

            Spacer(minLength: 8)

            Text("已连接设备：\(status.connectedClientCount) 台")
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryText)
                .layoutPriority(1)
        }
    }

    private var localAddressesRow: some View {
        let addrs = state.remoteControlNetworkAddresses
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("局域网地址")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    Text(addrs.lanIPv4 ?? L("未检测到"))
                        .font(.caption.monospaced())
                        .foregroundStyle(addrs.lanIPv4 != nil ? palette.primaryText : palette.secondaryText)
                        .textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Text("Tailscale")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    Text(addrs.tailscaleIPv4 ?? L("未检测到"))
                        .font(.caption.monospaced())
                        .foregroundStyle(addrs.tailscaleIPv4 != nil ? palette.primaryText : palette.secondaryText)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 8)

            Button {
                state.refreshRemoteControlNetworkAddresses()
                refreshPairingURI()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(palette.accent)
            .accessibilityLabel("刷新本机地址")
            .help("刷新局域网与 Tailscale 地址")
        }
    }

    private var tailscaleEscapeRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("节点异常时保持 Tailscale 逃生直连", isOn: Binding(
                get: { state.remoteControlServerConfig.tailscaleControlBypassEnabled },
                set: { state.setRemoteControlTailscaleBypass($0) }
            ))
            .disabled(guardBypassSuppressed)

            if guardBypassSuppressed {
                Text("已开启断网保护中继，为守住防泄漏边界已暂停逃生直连")
                    .font(.caption2)
                    .foregroundStyle(palette.warning)
            } else {
                Text("放行 Tailscale 控制面与内网段，避免坏节点阻断救网连接")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private var pairingBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let uri = pairingURI {
                HStack(alignment: .center, spacing: 14) {
                    QRCodeView(text: uri, size: 156)
                        .padding(10)
                        .background(
                            Color.white,
                            in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                                .stroke(palette.cardBorderBottom, lineWidth: 1)
                        )
                        .accessibilityLabel("Mac 远程控制配对二维码")

                    VStack(alignment: .leading, spacing: 10) {
                        Text("用手机轻舟「遥控 Mac」扫码即可配对")
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                            .fixedSize(horizontal: false, vertical: true)

                        if state.remoteControlNetworkAddresses.tailscaleIPv4 == nil {
                            Text("未检测到 Tailscale 地址；离开当前 Wi-Fi 时可在手机端手动填写固定地址。")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                pairingActionButtons(uri: uri)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                pairingActionButtons(uri: uri)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(
                    palette.cardElevated,
                    in: RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: JinghaiPalette.innerCornerRadius, style: .continuous)
                        .stroke(palette.cardBorderBottom, lineWidth: 1)
                )
            } else {
                HStack(spacing: 8) {
                    Text("无法生成配对二维码，请检查本机钥匙串权限。")
                        .font(.caption)
                        .foregroundStyle(palette.danger)
                    Spacer()
                    Button("重试") {
                        refreshPairingURI()
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func pairingActionButtons(uri: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(uri, forType: .string)
            state.showToast(L("已复制配对链接"))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                didCopyPairingURI = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    didCopyPairingURI = false
                }
            }
        } label: {
            Label(
                didCopyPairingURI ? LocalizedStringKey("已复制配对链接") : LocalizedStringKey("复制配对链接"),
                systemImage: didCopyPairingURI ? "checkmark" : "doc.on.doc"
            )
            .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .foregroundStyle(didCopyPairingURI ? palette.connected : palette.accent)

        Button(role: .destructive) {
            showResetConfirmation = true
        } label: {
            Label("重置配对密钥", systemImage: "arrow.triangle.2.circlepath")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
    }

    private func refreshPairingURI() {
        pairingURI = state.remoteControlPairingURI()
    }
}
#endif
