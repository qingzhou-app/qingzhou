import Foundation
import XCTest
import QingzhouCore
@testable import QingzhouApp

final class RemoteControlUITests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // QingzhouAppTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    func testNodeSearchChannelBadgeAndLanHintCopy() {
        let nodes = [
            RemoteNodeSummary(
                id: UUID(),
                name: "SG 02",
                region: "新加坡",
                protocolType: .vless,
                lastLatencyMs: 42,
                lastProxiedLatencyMs: 95,
                isExcluded: false,
                effectiveRate: 1.0
            ),
            RemoteNodeSummary(
                id: UUID(),
                name: "JP 01",
                region: "日本",
                protocolType: .trojan,
                lastLatencyMs: 60,
                lastProxiedLatencyMs: nil,
                isExcluded: false,
                effectiveRate: 2.0
            ),
        ]

        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "").map(\.name), ["SG 02", "JP 01"])
        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "   \n ").map(\.name), ["SG 02", "JP 01"])
        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "新加坡").map(\.name), ["SG 02"])
        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "sg 02").map(\.name), ["SG 02"])
        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "trojan").map(\.name), ["JP 01"])
        XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "VLESS").map(\.name), ["SG 02"])
        XCTAssertTrue(RemoteControlView.filterNodes(nodes, query: "nonexistent").isEmpty)

        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .lanBonjour, rttMs: 3), "局域网直连 · 3 ms")
        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .tailscale, rttMs: 42), "Tailscale · 42 ms")
        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .manual, rttMs: 18), "固定地址 · 18 ms")
        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .lanBonjour, rttMs: nil), "局域网直连")
        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .tailscale, rttMs: nil), "Tailscale")
        XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .manual, rttMs: nil), "固定地址")

        let peer = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: "100.110.130.66",
            manualHost: nil,
            lanHintHost: "192.168.124.3",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let copied = RemoteControlView.peerWithLanHintAsManualHost(peer)
        XCTAssertEqual(copied.manualHost, "192.168.124.3")
        XCTAssertEqual(copied.tailscaleHost, "100.110.130.66")
        XCTAssertEqual(copied.deviceID, peer.deviceID)
        XCTAssertEqual(copied.port, 19527)

        let noHintPeer = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: "100.110.130.66",
            manualHost: "10.0.0.2",
            lanHintHost: "  ",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(RemoteControlView.peerWithLanHintAsManualHost(noHintPeer).manualHost, "10.0.0.2")
    }

    func testActionFeedbackPrioritizesCommandErrorAndPreservesFailureSeverity() {
        XCTAssertNil(
            RemoteControlView.actionFeedback(
                commandError: nil,
                lastActionMessage: nil,
                lastActionFailed: false
            )
        )
        XCTAssertNil(
            RemoteControlView.actionFeedback(
                commandError: "   \n ",
                lastActionMessage: "  ",
                lastActionFailed: true
            )
        )

        // commandError must shadow stale lastActionMessage from a previous command
        let timeoutOverStaleSuccess = RemoteControlView.actionFeedback(
            commandError: "请求超时，请检查网络连接",
            lastActionMessage: "已为你选择延迟最优节点：SG 02",
            lastActionFailed: false
        )
        XCTAssertEqual(
            timeoutOverStaleSuccess,
            RemoteControlView.ActionFeedback(message: "请求超时，请检查网络连接", isError: true)
        )

        // Failed non-snapshot response recorded in lastActionMessage must keep error severity
        let failedAction = RemoteControlView.actionFeedback(
            commandError: nil,
            lastActionMessage: "Mac 已开启分流方案，已禁用自动择优",
            lastActionFailed: true
        )
        XCTAssertEqual(
            failedAction,
            RemoteControlView.ActionFeedback(message: "Mac 已开启分流方案，已禁用自动择优", isError: true)
        )

        // Successful action feedback renders as informational
        let successAction = RemoteControlView.actionFeedback(
            commandError: nil,
            lastActionMessage: "已为你选择延迟最优节点：SG 02",
            lastActionFailed: false
        )
        XCTAssertEqual(
            successAction,
            RemoteControlView.ActionFeedback(message: "已为你选择延迟最优节点：SG 02", isError: false)
        )
    }

    func testScannerToPasteSheetPendingHandoff() {
        var pending = false
        XCTAssertFalse(RemoteControlView.consumePendingPasteSheetHandoff(pending: &pending))
        XCTAssertFalse(pending)

        pending = true
        XCTAssertTrue(RemoteControlView.consumePendingPasteSheetHandoff(pending: &pending))
        XCTAssertFalse(pending, "Handoff flag must reset immediately after consumption")
        XCTAssertFalse(RemoteControlView.consumePendingPasteSheetHandoff(pending: &pending))
    }

    func testProjectYMLDeclaresRequiredPermissionsAndNoExternalURLScheme() throws {
        let projectYML = try String(
            contentsOf: repoRoot.appendingPathComponent("Apps/project.yml"),
            encoding: .utf8
        )

        XCTAssertFalse(projectYML.contains("CFBundleURLTypes"))
        XCTAssertTrue(projectYML.contains("com.apple.security.network.server: true"))
        XCTAssertTrue(projectYML.contains("_qingzhou-ctrl._tcp"))

        let macSliceStart = try XCTUnwrap(projectYML.range(of: "  Qingzhou-macOS:")?.lowerBound)
        let tunnelSliceStart = try XCTUnwrap(projectYML.range(of: "  Qingzhou-Tunnel-iOS:")?.lowerBound)
        let iOSSliceStart = try XCTUnwrap(projectYML.range(of: "  Qingzhou-iOS:")?.lowerBound)

        let iOSSlice = String(projectYML[iOSSliceStart..<macSliceStart])
        let macOSSlice = String(projectYML[macSliceStart..<tunnelSliceStart])

        XCTAssertTrue(
            iOSSlice.contains("NSLocalNetworkUsageDescription: 轻舟用于局域网内发现并连接你已配对的 Mac 设备"),
            "Qingzhou-iOS must declare NSLocalNetworkUsageDescription"
        )
        XCTAssertTrue(iOSSlice.contains("NSBonjourServices:"), "Qingzhou-iOS must declare NSBonjourServices")
        XCTAssertTrue(iOSSlice.contains("_qingzhou-ctrl._tcp"), "Qingzhou-iOS must declare _qingzhou-ctrl._tcp")

        XCTAssertTrue(
            macOSSlice.contains("NSLocalNetworkUsageDescription: 轻舟用于局域网内接收已配对手机的加密控制指令"),
            "Qingzhou-macOS must declare NSLocalNetworkUsageDescription"
        )
        XCTAssertTrue(macOSSlice.contains("NSBonjourServices:"), "Qingzhou-macOS must declare NSBonjourServices")
        XCTAssertTrue(macOSSlice.contains("_qingzhou-ctrl._tcp"), "Qingzhou-macOS must declare _qingzhou-ctrl._tcp")
        XCTAssertTrue(
            macOSSlice.contains("com.apple.security.network.server: true"),
            "Qingzhou-macOS entitlements must declare com.apple.security.network.server"
        )
    }

    func testRemoteControlSourcesAndInfoPlistHaveCompleteFourLanguageTranslations() throws {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                struct Loc: Decodable {
                    struct StringUnit: Decodable {
                        let state: String?
                        let value: String?
                    }
                    let stringUnit: StringUnit?
                }
                let shouldTranslate: Bool?
                let localizations: [String: Loc]?
            }
            let sourceLanguage: String
            let strings: [String: Entry]
        }

        let decoder = JSONDecoder()

        let infoPlistURL = repoRoot.appendingPathComponent("Apps/App-Shared/InfoPlist.xcstrings")
        let infoCatalog = try decoder.decode(Catalog.self, from: Data(contentsOf: infoPlistURL))
        let localNetworkEntry = try XCTUnwrap(
            infoCatalog.strings["NSLocalNetworkUsageDescription"],
            "InfoPlist.xcstrings missing NSLocalNetworkUsageDescription"
        )
        for lang in ["zh-Hans", "zh-Hant", "en", "ja"] {
            let value = localNetworkEntry.localizations?[lang]?.stringUnit?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(value.isEmpty, "NSLocalNetworkUsageDescription missing '\(lang)' translation")
        }

        let localizableURL = repoRoot.appendingPathComponent("Apps/App-Shared/Localizable.xcstrings")
        let catalog = try decoder.decode(Catalog.self, from: Data(contentsOf: localizableURL))
        let requiredLanguages = ["en", "ja", "zh-Hant"]

        let remoteControlDir = repoRoot.appendingPathComponent("Sources/QingzhouApp/RemoteControl")
        let remoteControlFiles = try FileManager.default.contentsOfDirectory(atPath: remoteControlDir.path)
            .filter { $0.hasSuffix(".swift") }
            .sorted()
            .map { "Sources/QingzhouApp/RemoteControl/\($0)" }

        let scannedFiles = remoteControlFiles + [
            "Sources/QingzhouApp/HomeView.swift",
            "Sources/QingzhouApp/SettingsView.swift",
        ]

        let intentionalNonTranslated: Set<String> = ["简体中文", "繁體中文", "日本語"]
        let literalRegex = try NSRegularExpression(pattern: #""([^"\\]*(?:\\.[^"\\]*)*)""#)
        let hanRegex = try NSRegularExpression(pattern: #"\p{Han}"#)

        for rel in scannedFiles {
            let content = try String(contentsOf: repoRoot.appendingPathComponent(rel), encoding: .utf8)
            for (idx, rawLine) in content.components(separatedBy: .newlines).enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("///") || trimmed.hasPrefix("logger.") { continue }
                let nsLine = rawLine as NSString
                let matches = literalRegex.matches(in: rawLine, range: NSRange(location: 0, length: nsLine.length))
                for match in matches {
                    let literal = nsLine.substring(with: match.range(at: 1))
                    if literal.contains(#"\("#) || intentionalNonTranslated.contains(literal) { continue }
                    let nsLit = literal as NSString
                    guard hanRegex.firstMatch(in: literal, range: NSRange(location: 0, length: nsLit.length)) != nil else { continue }
                    let entry = catalog.strings[literal]
                    XCTAssertNotNil(
                        entry,
                        "\(rel):\(idx + 1) uninterpolated Chinese literal \"\(literal)\" missing from Localizable.xcstrings"
                    )
                    for lang in requiredLanguages {
                        let v = entry?.localizations?[lang]?.stringUnit?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        XCTAssertFalse(v.isEmpty, "Key \"\(literal)\" missing '\(lang)' translation")
                    }
                }
            }
        }

        let dynamicKeys = [
            // Task 5: AppState+RemoteControl & RemoteControlClient
            "代理上行还在发、下行却没有回流",
            "Mac 已开启分流方案，当前出口由分流设置固定",
            "未找到目标节点",
            "Mac 已开启分流方案，当前仅支持规则代理模式",
            "Mac 已开启分流方案，已禁用自动择优",
            "当前没有可用节点",
            "测速或择优正在进行中，请稍候",
            "未开始新一轮择优，已有测速任务或没有节点",
            "控制服务已停止",
            "尚未连接到 Mac",
            "与 Mac 的连接已断开",
            "请求超时，请检查网络连接",
            "配对密钥无效，请重新扫码配对",
            "控制指令编码失败",
            "配对密钥已重置，请重新扫码配对",
            "正在搜索局域网中的 %@…",
            "正在连接 %@…",
            "局域网未发现该 Mac，且 Tailscale 地址 %@ 不可达。若你当前不在同一 Wi-Fi，请确认手机已开启 Tailscale，并确认 Mac 上的轻舟正在运行。",
            "无法连接到 %@:%@，请确认两台设备在同一网络且 Mac 上的轻舟正在运行。",
            "局域网未发现 %@，请确认两台设备在同一 Wi-Fi 且 Mac 端已开启手机远程控制。",
            "已发现局域网 %@，正在加密握手…",
            "正在通过 Tailscale (%@) 连接…",
            "正在连接 %@:%@…",
            // Task 6: SettingsRemoteControlSection, RemoteControlView, SettingsView
            "服务运行中 · 端口 %@",
            "控制服务异常：%@",
            "已连接设备：%lld 台",
            "重置配对密钥失败：%@",
            "遥控 Mac · %@",
            "配对失败：%@",
            "点击立即重连以同步 %@ 的运行状态。",
            "点击立即重连以同步状态。",
            "剪贴板为空，请先在 Mac 端复制配对链接",
            "局域网参考地址：%@。若路由器屏蔽了局域网发现，可在「编辑连接地址」中一键填入固定地址。",
            "已连接 %@",
            "节点疑似故障：%@",
            "已取消配对 %@",
            "已配对 %lld 台",
        ]

        for key in dynamicKeys {
            let entry = catalog.strings[key]
            XCTAssertNotNil(entry, "Localizable.xcstrings missing dynamic remote control key: \"\(key)\"")
            for lang in requiredLanguages {
                let v = entry?.localizations?[lang]?.stringUnit?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                XCTAssertFalse(v.isEmpty, "Dynamic key \"\(key)\" missing '\(lang)' translation")
            }
        }
    }
}
