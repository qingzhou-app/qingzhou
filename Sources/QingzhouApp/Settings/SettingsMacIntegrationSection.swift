#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsMacIntegrationSection: View {
    @Bindable var state: AppState
    @State private var filterEnabled = false
    @Environment(\.colorScheme) private var colorScheme

    private var palette: JinghaiPalette { JinghaiPalette(colorScheme: colorScheme) }

    var body: some View {
        Section {
            Toggle("开机自启", isOn: state.setting(\.launchAtLogin))
            Button("立即应用") {
                state.applyMacSystemPreferences()
                state.showToast(L("已应用系统设置"))
            }
            autoConnectRows
            #if QINGZHOU_ENABLE_CONTENT_FILTER
            if FeatureFlags.sourceAppLabeling {
                Button(filterEnabled ? LocalizedStringKey("关闭来源 App 标注") : LocalizedStringKey("启用来源 App 标注")) {
                    ContentFilterManager.shared.onNeedsApproval = {
                        state.showToast(L("请到「系统设置 → 通用 → 登录项与扩展 → 网络扩展」批准轻舟"))
                    }
                    Task {
                        do {
                            if filterEnabled {
                                try await ContentFilterManager.shared.disable()
                            } else {
                                try await ContentFilterManager.shared.activateAndEnable()
                            }
                            filterEnabled = ContentFilterManager.isEnabled
                            state.showToast(filterEnabled ? L("已启用来源 App 标注") : L("已关闭来源 App 标注"))
                        } catch {
                            let ns = error as NSError
                            state.showToast(L("失败 [\(ns.domain) #\(ns.code)] \(ns.localizedDescription)"))
                            state.logger.error("Content filter toggle failed: domain=\(ns.domain) code=\(ns.code) info=\(ns.userInfo)", category: "filter")
                        }
                    }
                }
                .task { filterEnabled = ContentFilterManager.isEnabled }
                Text("开启后「连接」页会标注每条流量来自哪个 App，需在系统设置批准网络扩展。")
                    .font(.caption2).foregroundStyle(palette.secondaryText)
            }
            #endif
        } header: {
            JinghaiSectionHeader(title: "Mac 系统集成", systemImage: "macbook", color: palette.accent)
        }
    }

    @ViewBuilder
    private var autoConnectRows: some View {
        Toggle("打开指定 App 时自动连接", isOn: state.setting(\.autoConnectOnAppLaunch))
        if state.settings.autoConnectOnAppLaunch {
            ForEach(state.settings.autoConnectApps.sorted(), id: \.self) { bundleID in
                HStack {
                    let info = Self.appDisplayInfo(for: bundleID)
                    if let icon = info.icon {
                        Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                    }
                    Text(info.name)
                    Spacer()
                    Button {
                        var apps = state.settings.autoConnectApps
                        apps.remove(bundleID)
                        state.setting(\.autoConnectApps).wrappedValue = apps
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除 \(info.name)")
                    .help("移除")
                }
            }
            Button {
                addAutoConnectApps()
            } label: {
                Label("添加 App…", systemImage: "plus")
            }
            Text("所选 App 启动时自动连接，全部退出后自动断开（不影响手动开启的 VPN）。")
                .font(.caption2).foregroundStyle(palette.secondaryText)
        }
    }

    private func addAutoConnectApps() {
        let panel = NSOpenPanel()
        panel.title = L("选择触发自动连接的 App")
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        var apps = state.settings.autoConnectApps
        for url in panel.urls {
            if let bid = Bundle(url: url)?.bundleIdentifier { apps.insert(bid) }
        }
        state.setting(\.autoConnectApps).wrappedValue = apps
    }

    private static func appDisplayInfo(for bundleID: String) -> (name: String, icon: NSImage?) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return (bundleID, nil)
        }
        let name = (Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? FileManager.default.displayName(atPath: url.path)
        return (name, NSWorkspace.shared.icon(forFile: url.path))
    }
}
#endif
