// iOS App 入口。
//
// **注意**：主 App 不要 `import XrayCore`。XrayCore 拖入 LibXray.xcframework（85 MB
// Go runtime），dyld 在进程启动时把它整个加载完才进 main()，会让 app 黑屏 1–3 秒。
// share link → xray 配置的转换都在 Extension（Apps/Tunnel-Shared/PacketTunnelProvider.swift）
// 里跑 —— Extension 进程独立加载 LibXray，跟主 App 启动无关。

import os
import SwiftUI
import QingzhouApp
import QingzhouLogging
import QingzhouCore

@main
struct VPNiOSApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: AppState = {
        let logger = Logger(capacity: 5000, minimumLevel: .debug)
        if let logsDir = AppGroupStorage.logsDirectoryURL {
            try? logger.enableFileSink(at: logsDir.appendingPathComponent("app.log"))
        }
        MetricKitDiagnostics.shared.start()
        return AppState(logger: logger, deferAuxiliaryHistoryLoad: true)
    }()

    var body: some Scene {
        WindowGroup {
            RootView(state: state)
                .preferredColorScheme(colorScheme(for: state.settings.theme))
                .environment(\.locale, LocaleResolver.locale(for: state.effectiveLanguage))
                .environment(\.timeZone, state.displayTimeZone)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task { await state.refreshVPNStatusFromSystem(reloadPreferences: true) }
                    } else {
                        state.disconnectRemotePeer()
                    }
                }
                .task {
                    #if DEBUG
                    if CommandLine.arguments.contains("--qz-acceptance-record") { AcceptanceTrace.begin() }
                    #endif
                    state.startSchedulers()
                    #if DEBUG
                    if CommandLine.arguments.contains("--qz-network-acceptance") {
                        Task { await NetworkAcceptanceRecorder.record(state,
                            diagnoseNodes: CommandLine.arguments.contains("--qz-diagnose-nodes")) }
                    }
                    #endif
                    #if DEBUG
                    if CommandLine.arguments.contains("--qz-acceptance-record") {
                        Task { await AcceptanceRecorder.record(state) }
                    }
                    // 远程验收钩子（仅 DEBUG）：让开发机能用
                    // `devicectl device process launch ... --qz-start-vpn` 驱动真机启停，
                    // 配合截图 / syslog 实现无人值守的真机回归。Release 构建不编译进来。
                    if CommandLine.arguments.contains("--qz-start-vpn") {
                        await state.startTunnel()
                    } else if CommandLine.arguments.contains("--qz-stop-vpn") {
                        await state.stopTunnel()
                    }
                    // 语言切换钩子 + L10n 自检：远程验证英文化（截图 + syslog 双通道）
                    if CommandLine.arguments.contains("--qz-lang-en") {
                        state.setting(\.language).wrappedValue = .en
                    } else if CommandLine.arguments.contains("--qz-lang-zh") {
                        state.setting(\.language).wrappedValue = .zhHans
                    }
                    let diag = os.Logger(subsystem: "com.sbraveyoung.qingzhou.diag", category: "l10n")
                    diag.info("lang=\(state.settings.language.rawValue, privacy: .public) bundle=\(L10n.bundle.bundlePath, privacy: .public) 关闭→\(L("关闭"), privacy: .public) 定时=\(AutoStopPresets.label(for: 0), privacy: .public)")
                    #endif
                    // 网络初始化延后到首屏稳定之后再跑：首次启动（尤其墙内/无网）这些请求会挂起，
                    // 别让它们和冷启动争抢。延迟 + 失败都不影响 UI。
                    try? await Task.sleep(for: .seconds(2))
                    if state.remoteRules.isEmpty {
                        await state.refreshRemoteRules()
                    }
                    await state.refreshPublicIPInfo()
                }
        }
    }

    private func colorScheme(for theme: AppearanceTheme) -> ColorScheme? {
        switch theme {
        case .system: return nil
        case .light:  return .light
        case .dark:   return .dark
        }
    }
}
