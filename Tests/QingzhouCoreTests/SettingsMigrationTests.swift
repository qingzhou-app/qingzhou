import XCTest
@testable import QingzhouCore

/// Settings 的 Codable 解码必须容忍旧版本（字段缺失），给默认值。
/// 这点对持久化是刚性需求：用户升级 app 时不能因为新字段把旧 JSON 全报废。
final class SettingsMigrationTests: XCTestCase {

    private func decode(_ json: String) throws -> Settings {
        let data = Data(json.utf8)
        return try JSONDecoder().decode(Settings.self, from: data)
    }

    func testDecodeEmptyJSONUsesDefaults() throws {
        let s = try decode("{}")
        XCTAssertEqual(s.proxyMode, .rule)
        XCTAssertEqual(s.subscriptionRefreshIntervalSeconds, 3600)
        XCTAssertEqual(s.theme, .system)
    }

    func testDecodeOldSnapshotWithRemovedFields() throws {
        // 旧 settings.json 里可能还残留已移除的 httpPort/socksPort/systemProxyEnabled，
        // 解码应当忽略它们、不崩。
        let json = """
        {
          "proxyMode": "global",
          "autoSelectTrigger": "off",
          "autoSelectIntervalSeconds": 600,
          "nodeSortOrder": "name",
          "systemProxyEnabled": false,
          "launchAtLogin": false,
          "httpPort": 8888,
          "socksPort": 1080,
          "logLevel": "WARN",
          "theme": "dark",
          "language": "en"
        }
        """
        let s = try decode(json)
        XCTAssertEqual(s.proxyMode, .global)
        XCTAssertEqual(s.theme, .dark)
        XCTAssertEqual(s.language, .en)
        XCTAssertEqual(s.subscriptionRefreshIntervalSeconds, 3600)
    }

    func testRoundtripPreservesNewField() throws {
        var s = Settings()
        s.subscriptionRefreshIntervalSeconds = 900
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.subscriptionRefreshIntervalSeconds, 900)
    }

    func testZeroIntervalMeansOff() throws {
        var s = Settings()
        s.subscriptionRefreshIntervalSeconds = 0
        XCTAssertEqual(s.subscriptionRefreshIntervalSeconds, 0)
    }

    // MARK: - autoMeasureIntervalSeconds (S7 Phase 1)

    /// 新加字段，旧 JSON 里不会有 —— 解码必须给默认值（30 分钟），不能崩。
    func testDecodeWithoutAutoMeasureUsesDefault() throws {
        // 上面 testDecodeOldSnapshotWithoutNewFields 那段 JSON 故意没 autoMeasureIntervalSeconds
        let json = """
        {
          "proxyMode": "global",
          "autoSelectTrigger": "off",
          "subscriptionRefreshIntervalSeconds": 1800,
          "nodeSortOrder": "name",
          "httpPort": 8888,
          "socksPort": 1080
        }
        """
        let s = try decode(json)
        XCTAssertEqual(s.autoMeasureIntervalSeconds, 30 * 60)
    }

    func testAutoMeasureRoundtripsZero() throws {
        var s = Settings()
        s.autoMeasureIntervalSeconds = 0
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.autoMeasureIntervalSeconds, 0)
    }

    func testAutoMeasureRoundtripsCustom() throws {
        var s = Settings()
        s.autoMeasureIntervalSeconds = 15 * 60
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.autoMeasureIntervalSeconds, 15 * 60)
    }

    // MARK: - autoStopSeconds（VPN 定时自动关闭）

    /// 旧 JSON 没有 autoStopSeconds → 默认 0（关闭），解码不能崩。
    func testDecodeWithoutAutoStopDefaultsToOff() throws {
        let s = try decode("{}")
        XCTAssertEqual(s.autoStopSeconds, 0)

        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertEqual(old.autoStopSeconds, 0)
    }

    func testAutoStopRoundtrips() throws {
        var s = Settings()
        s.autoStopSeconds = 30 * 60
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.autoStopSeconds, 30 * 60)
    }

    func testAutoStopDefaultIsOff() {
        XCTAssertEqual(Settings().autoStopSeconds, 0)
    }

    // MARK: - ignoredUpdateVersion（App 内更新提醒）

    /// 旧 JSON 没有 ignoredUpdateVersion → 默认 ""（从未忽略），解码不能崩。
    func testDecodeWithoutIgnoredUpdateVersionDefaultsToEmpty() throws {
        XCTAssertEqual(try decode("{}").ignoredUpdateVersion, "")
        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertEqual(old.ignoredUpdateVersion, "")
    }

    func testIgnoredUpdateVersionRoundtrips() throws {
        var s = Settings()
        s.ignoredUpdateVersion = "1.5.0"
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.ignoredUpdateVersion, "1.5.0")
    }

    func testIgnoredUpdateVersionDefaultIsEmpty() {
        XCTAssertEqual(Settings().ignoredUpdateVersion, "")
    }

    // MARK: - autoCheckUpdates（GitHub Releases 自动检查更新开关）

    /// 旧 JSON 没有 autoCheckUpdates → 默认开启（true），解码不能崩。
    func testDecodeWithoutAutoCheckUpdatesDefaultsToTrue() throws {
        XCTAssertTrue(try decode("{}").autoCheckUpdates)
        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertTrue(old.autoCheckUpdates)
    }

    func testAutoCheckUpdatesDefaultIsTrueAndRoundtripsFalse() throws {
        XCTAssertTrue(Settings().autoCheckUpdates)
        var s = Settings()
        s.autoCheckUpdates = false
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertFalse(reloaded.autoCheckUpdates)
    }

    // MARK: - scoringProfile（三档打分预设）

    /// 旧 JSON 没有 scoringProfile → 默认 .balanced（均衡，= P1 现状权重），解码不能崩。
    func testDecodeWithoutScoringProfileDefaultsToBalanced() throws {
        XCTAssertEqual(try decode("{}").scoringProfile, .balanced)
        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertEqual(old.scoringProfile, .balanced)
    }

    func testScoringProfileDefaultIsBalanced() {
        XCTAssertEqual(Settings().scoringProfile, .balanced)
    }

    func testScoringProfileRoundtrips() throws {
        for profile in ScoringProfile.allCases {
            var s = Settings()
            s.scoringProfile = profile
            let data = try JSONEncoder().encode(s)
            let reloaded = try JSONDecoder().decode(Settings.self, from: data)
            XCTAssertEqual(reloaded.scoringProfile, profile)
        }
    }

    /// 未知档位值（未来新增档 / 手改文件）→ 回落 .balanced，不能崩。
    func testDecodeUnknownScoringProfileFallsBackToBalanced() throws {
        let s = try decode("""
        { "proxyMode": "rule", "scoringProfile": "turbo" }
        """)
        XCTAssertEqual(s.scoringProfile, .balanced)
    }

    // MARK: - autoConnectOnAppLaunch / autoConnectApps（S9 macOS「打开指定 App 自动连」）

    /// 旧 JSON 没有这两个字段 → 默认关闭 + 空集合，解码不能崩。
    func testDecodeWithoutAutoConnectDefaults() throws {
        let s = try decode("{}")
        XCTAssertFalse(s.autoConnectOnAppLaunch)
        XCTAssertTrue(s.autoConnectApps.isEmpty)

        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertFalse(old.autoConnectOnAppLaunch)
        XCTAssertTrue(old.autoConnectApps.isEmpty)
    }

    func testAutoConnectDefaultsAreOffAndEmpty() {
        XCTAssertFalse(Settings().autoConnectOnAppLaunch)
        XCTAssertTrue(Settings().autoConnectApps.isEmpty)
    }

    /// 开关 + 触发 App 集合（Set<String>）编解码往返：设置页写入的值必须能落盘再读回。
    func testAutoConnectRoundtrips() throws {
        var s = Settings()
        s.autoConnectOnAppLaunch = true
        s.autoConnectApps = ["com.openai.chat", "com.tinyspeck.slackmacgap"]
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertTrue(reloaded.autoConnectOnAppLaunch)
        XCTAssertEqual(reloaded.autoConnectApps, ["com.openai.chat", "com.tinyspeck.slackmacgap"])
    }

    /// 开关开着但触发列表为空 —— syncAppLaunchWatcher 视其为「未启用」，此处只校验编解码不丢。
    func testAutoConnectEnabledWithEmptyAppsRoundtrips() throws {
        var s = Settings()
        s.autoConnectOnAppLaunch = true
        s.autoConnectApps = []
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertTrue(reloaded.autoConnectOnAppLaunch)
        XCTAssertTrue(reloaded.autoConnectApps.isEmpty)
    }

    // MARK: - quicPolicy（QUIC 三档策略，取代 build 10 的 blockQUIC bool）

    /// 缺字段 → 默认 .auto（智能：hysteria2 放行实测、其余挡）。
    func testDecodeWithoutQUICPolicyDefaultsToAuto() throws {
        XCTAssertEqual(try decode("{}").quicPolicy, .auto)
        let old = try decode("""
        { "proxyMode": "global", "autoSelectTrigger": "off", "logLevel": "WARN" }
        """)
        XCTAssertEqual(old.quicPolicy, .auto)
    }

    /// build 10 的旧 `blockQUIC` bool 字段被解码忽略（不报错），quicPolicy 回落 .auto。
    /// 迁移语义：build 10 只在内测机上，无正式用户，旧值直接丢弃。
    func testLegacyBlockQUICFieldIgnored() throws {
        for legacy in ["true", "false"] {
            let s = try decode("{ \"blockQUIC\": \(legacy) }")
            XCTAssertEqual(s.quicPolicy, .auto, "旧 blockQUIC=\(legacy) 应被忽略并回落 .auto")
        }
    }

    /// 未知档位值（未来新增档 / 手改文件）→ 回落 .auto，不报废整个 Settings。
    func testDecodeUnknownQUICPolicyFallsBackToAuto() throws {
        let s = try decode("{ \"quicPolicy\": \"someFutureMode\" }")
        XCTAssertEqual(s.quicPolicy, .auto)
    }

    func testQUICPolicyDefaultIsAuto() {
        XCTAssertEqual(Settings().quicPolicy, .auto)
    }

    func testQUICPolicyRoundtrips() throws {
        for value in QUICPolicy.allCases {
            var s = Settings()
            s.quicPolicy = value
            let data = try JSONEncoder().encode(s)
            let reloaded = try JSONDecoder().decode(Settings.self, from: data)
            XCTAssertEqual(reloaded.quicPolicy, value)
        }
    }

    // MARK: - splitExitPolicyGroups（分流自定义策略组）

    func testDecodeWithoutSplitExitPolicyGroupsDefaultsToEmpty() throws {
        XCTAssertTrue(try decode("{}").splitExitPolicyGroups.isEmpty)
        let old = try decode("""
        { "proxyMode": "rule", "splitExitEnabled": true }
        """)
        XCTAssertTrue(old.splitExitPolicyGroups.isEmpty)
    }

    func testSplitExitPolicyGroupsRoundtrip() throws {
        let g1 = SplitExitPolicyGroup(
            name: "AI Exit",
            target: .exit,
            domains: ["example.com"],
            fullDomains: ["api.example.com"],
            keywords: ["examplekw"],
            geoSites: ["anthropic"],
            cidrs: ["198.51.100.0/24"],
            isEnabled: true
        )
        let g2 = SplitExitPolicyGroup(
            name: "Domestic Streaming",
            target: .direct,
            domains: ["stream.example.cn"],
            keywords: ["cdntag"],
            geoSites: ["bilibili"],
            isEnabled: false
        )
        let g3 = SplitExitPolicyGroup(
            name: "Ads Block",
            target: .reject,
            geoSites: ["category-ads-all"],
            cidrs: ["203.0.113.0/24"],
            isEnabled: true
        )
        let g4 = SplitExitPolicyGroup(
            name: "Direct Via Hop",
            target: .hop,
            domains: ["googleapis.com"],
            fullDomains: ["daily-cloudcode-pa.googleapis.com"],
            isEnabled: true
        )
        var s = Settings()
        s.splitExitPolicyGroups = [g1, g2, g3, g4]
        let data = try JSONEncoder().encode(s)
        let reloaded = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(reloaded.splitExitPolicyGroups, [g1, g2, g3, g4])
    }

    func testDecodeSplitExitPolicyGroupHopTargetFromJSON() throws {
        let json = """
        {
          "splitExitPolicyGroups": [
            { "name": "Hop Stream", "target": "hop", "domains": ["googleapis.com"] }
          ]
        }
        """
        let s = try decode(json)
        XCTAssertEqual(s.splitExitPolicyGroups.count, 1)
        XCTAssertEqual(s.splitExitPolicyGroups[0].target, .hop)
        XCTAssertEqual(s.splitExitPolicyGroups[0].domains, ["googleapis.com"])
    }

    func testDecodeSplitExitPolicyGroupWithMissingOptionalArraysDefaultsToEmpty() throws {
        let json = """
        {
          "splitExitPolicyGroups": [
            { "target": "direct" }
          ]
        }
        """
        let s = try decode(json)
        XCTAssertEqual(s.splitExitPolicyGroups.count, 1)
        let group = s.splitExitPolicyGroups[0]
        XCTAssertEqual(group.target, .direct)
        XCTAssertEqual(group.name, "")
        XCTAssertTrue(group.domains.isEmpty)
        XCTAssertTrue(group.fullDomains.isEmpty)
        XCTAssertTrue(group.keywords.isEmpty)
        XCTAssertTrue(group.geoSites.isEmpty)
        XCTAssertTrue(group.cidrs.isEmpty)
        XCTAssertTrue(group.isEnabled)
    }

    func testDeterministicEncodingSortsSetFieldsAcrossRounds() throws {
        var s1 = Settings()
        s1.excludedRegions = ["US", "JP", "HK", "SG"]
        s1.autoConnectApps = ["com.example.b", "com.example.a", "com.example.c"]

        var s2 = Settings()
        for region in ["SG", "HK", "JP", "US"] { s2.excludedRegions.insert(region) }
        for app in ["com.example.c", "com.example.a", "com.example.b"] { s2.autoConnectApps.insert(app) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let d1 = try encoder.encode(s1)
        let d2 = try encoder.encode(s2)
        XCTAssertEqual(d1, d2)

        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: d1) as? [String: Any])
        XCTAssertEqual(raw["excludedRegions"] as? [String], ["HK", "JP", "SG", "US"])
        XCTAssertEqual(raw["autoConnectApps"] as? [String], ["com.example.a", "com.example.b", "com.example.c"])
        let decoded = try JSONDecoder().decode(Settings.self, from: d1)
        XCTAssertEqual(decoded.excludedRegions, s1.excludedRegions)
        XCTAssertEqual(decoded.autoConnectApps, s1.autoConnectApps)
        XCTAssertEqual(decoded.proxyMode, s1.proxyMode)
        XCTAssertEqual(decoded.probeIPv6OnlyDomains, s1.probeIPv6OnlyDomains)
    }
}
