import XCTest
import QingzhouCore
@testable import XrayConfig

final class XrayConfigComposerTests: XCTestCase {

    /// 手工写的 trojan outbound（compose 不关心具体协议字段，只把 outbounds 数组裹进完整配置）。
    /// 不走 libXray —— 这层逻辑就是字典操作，没必要拖 Go runtime 进单测。
    private let fakeTrojanOutbounds = #"""
    {
      "outbounds": [
        {
          "protocol": "trojan",
          "settings": {
            "servers": [
              {"address": "example.com", "port": 443, "password": "pw"}
            ]
          },
          "streamSettings": {
            "network": "tcp",
            "security": "tls",
            "tlsSettings": {"serverName": "example.com"}
          }
        }
      ]
    }
    """#

    // MARK: - 结构性测试

    func testDirectModeNeedsNoProxyAndIgnoresInvalidProxyConfiguration() throws {
        for input in ["{\"outbounds\":[]}", "invalid unused node"] {
            let config = try parse(XrayConfigComposer.compose(outboundsJSON: input, mode: .direct, publicIPPort: 12345))
            let outbounds = config["outbounds"] as! [[String: Any]]
            XCTAssertFalse(outbounds.contains { $0["tag"] as? String == "proxy" })
            XCTAssertEqual(outbounds.first?["tag"] as? String, "direct")
            let inbounds = config["inbounds"] as! [[String: Any]]
            XCTAssertFalse(inbounds.contains { $0["tag"] as? String == "public-ip-in" })
        }
        XCTAssertThrowsError(try XrayConfigComposer.compose(outboundsJSON: "{\"outbounds\":[]}", mode: .rule))
    }

    func testTunInterfaceNameDefaultAndOverride() throws {
        // 真连接默认用 "utun"（xray 靠 fd 拿接口、忽略名字）
        let real = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global))
        let realTun = (real["inbounds"] as! [[String: Any]])[0]["settings"] as! [String: Any]
        XCTAssertEqual(realTun["name"] as? String, "utun")

        // 预检路径传合法 utunN —— TestXray 没有 fd 会严格校验名字，"utun" 会被拒
        let test = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .global, tunInterfaceName: "utun9"))
        let testTun = (test["inbounds"] as! [[String: Any]])[0]["settings"] as! [String: Any]
        XCTAssertEqual(testTun["name"] as? String, "utun9")
    }

    func testComposeWrapsOutboundIntoFullConfigGlobal() throws {
        let composed = try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global)

        let json = try parse(composed)
        XCTAssertNotNil(json["inbounds"])
        XCTAssertNotNil(json["outbounds"])
        XCTAssertNotNil(json["routing"])
        XCTAssertNotNil(json["dns"])
        XCTAssertNotNil(json["log"])

        let inbounds = json["inbounds"] as! [[String: Any]]
        XCTAssertEqual(inbounds.count, 1)
        XCTAssertEqual(inbounds[0]["protocol"] as? String, "tun")

        let outs = json["outbounds"] as! [[String: Any]]
        XCTAssertGreaterThanOrEqual(outs.count, 3)
        let tags = outs.compactMap { $0["tag"] as? String }
        XCTAssertTrue(tags.contains("proxy"))
        XCTAssertTrue(tags.contains("direct"))
        XCTAssertTrue(tags.contains("reject"))

        let proxy = outs.first(where: { $0["tag"] as? String == "proxy" })!
        XCTAssertEqual(proxy["protocol"] as? String, "trojan")

        let direct = outs.first(where: { $0["tag"] as? String == "direct" })!
        XCTAssertEqual((direct["settings"] as? [String: Any])?["domainStrategy"] as? String, "AsIs")

    }

    func testRoutingRulesGlobalSendsAllToProxy() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        let last = rules.last!
        XCTAssertEqual(last["outboundTag"] as? String, "proxy")
        XCTAssertTrue(rules.contains { r in
            (r["outboundTag"] as? String) == "direct" &&
            ((r["ip"] as? [String])?.contains("10.0.0.0/8") ?? false)
        })
    }

    func testRoutingRulesRuleModeIncludesGeositeCn() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .rule))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertTrue(rules.contains { r in
            (r["outboundTag"] as? String) == "direct" &&
            ((r["domain"] as? [String])?.contains("geosite:cn") ?? false)
        })
        XCTAssertTrue(rules.contains { r in
            (r["outboundTag"] as? String) == "direct" &&
            ((r["ip"] as? [String])?.contains("geoip:cn") ?? false)
        })
    }

    func testRuleModeFullGeoDataUnlocksForeignGeoIPRules() throws {
        // 完整版 geoip.dat 就位（扩展传 hasFullGeoIP=true）：GEOIP,us 之类的用户规则
        // 必须真实进入 routing —— 这正是"下载完整版"功能解锁的能力。
        let userRules = [Rule(type: .geoip, value: "us", target: .proxy)]
        let with = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule,
            userRules: userRules, hasFullGeoIP: true))
        let rulesWith = (with["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertTrue(rulesWith.contains { r in
            (r["outboundTag"] as? String) == "proxy" &&
            ((r["ip"] as? [String])?.contains("geoip:us") ?? false)
        }, "hasFullGeoIP=true 时 GEOIP,us 应进入 routing")

        // 默认（精简版）同一条规则必须被跳过 —— xray 对缺失分类直接启动失败。
        let without = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, userRules: userRules))
        let rulesWithout = (without["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertFalse(rulesWithout.contains { r in
            ((r["ip"] as? [String])?.contains("geoip:us") ?? false)
        }, "精简版下 GEOIP,us 不得透传")
    }

    // MARK: - 阻断 QUIC（reject UDP 443 → 强制浏览器回退 TCP 443）

    /// 判断一条路由规则是否是 QUIC reject（network=udp, port=443, outboundTag=reject）。
    private func isQUICReject(_ r: [String: Any]) -> Bool {
        (r["network"] as? String) == "udp" &&
        (r["port"] as? Int) == 443 &&
        (r["outboundTag"] as? String) == "reject"
    }

    /// rule 模式 blockQUIC=true：rule 模式 [0]=DNS 模块上游 inboundTag→direct（真正正修）、
    /// [1]=App DNS 劫持 dns-out，QUIC reject 紧跟其后（index 2），仍在用户规则 / 内置规则之前。
    func testBlockQUICRuleModeInsertsRejectRightAfterDNS() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, blockQUIC: true))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertEqual(rules[0]["inboundTag"] as? [String], ["dns-module"], "rule 模式最前是 DNS 上游直连")
        XCTAssertEqual(rules[1]["outboundTag"] as? String, "dns-out", "App DNS 拦截在 inboundTag 规则之后")
        XCTAssertTrue(isQUICReject(rules[2]),
                      "QUIC reject 应紧跟 DNS 规则（index 2），实得 \(rules[2])")
    }

    /// global 模式 blockQUIC=true：同样紧跟 DNS 之后（index 1），抢在 catch-all「→proxy」之前。
    func testBlockQUICGlobalModeInsertsRejectRightAfterDNS() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .global, blockQUIC: true))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertEqual(rules[0]["outboundTag"] as? String, "dns-out", "DNS 拦截仍须在最前")
        XCTAssertTrue(isQUICReject(rules[1]),
                      "QUIC reject 应紧跟 DNS 规则（index 1），实得 \(rules[1])")
    }

    /// blockQUIC=false：rule / global 模式都不得出现 UDP 443 reject 规则（放行 QUIC）。
    func testBlockQUICFalseOmitsRejectRule() throws {
        for mode in [ProxyMode.global, .rule] {
            let json = try parse(try XrayConfigComposer.compose(
                outboundsJSON: fakeTrojanOutbounds, mode: mode, blockQUIC: false))
            let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
            XCTAssertFalse(rules.contains(where: isQUICReject),
                           "\(mode) blockQUIC=false 不应含 UDP 443 reject")
        }
    }

    /// direct 模式：无论 blockQUIC 真假都**永不**加 UDP 443 reject —— 直连无代理，QUIC 本就正常，
    /// 加了反而改变直连行为。
    func testBlockQUICNeverInDirectMode() throws {
        for block in [true, false] {
            let json = try parse(try XrayConfigComposer.compose(
                outboundsJSON: fakeTrojanOutbounds, mode: .direct, blockQUIC: block))
            let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
            XCTAssertFalse(rules.contains(where: isQUICReject),
                           "direct 模式永不阻断 QUIC（blockQUIC=\(block)）")
        }
    }

    /// 默认参数 blockQUIC=true：现有 compose 调用（不传该参数）也应默认阻断 QUIC。
    func testBlockQUICDefaultsToTrueWhenOmitted() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertTrue(rules.contains(where: isQUICReject),
                      "compose 省略 blockQUIC 时应默认阻断 QUIC")
    }

    func testRoutingRulesDirectModeSendsAllToDirect() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .direct))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        // 除了最前面的 DNS 拦截（→ dns-out，fakedns 用），其余都走 direct
        for r in rules where r["outboundTag"] as? String != "dns-out" {
            XCTAssertEqual(r["outboundTag"] as? String, "direct")
        }
    }

    func testDirectDialerCanRaceBothRealAddressFamilies() throws {
        for mode in [ProxyMode.direct, .rule, .global] {
            let json = try parse(XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: mode))
            let direct = (json["outbounds"] as! [[String: Any]]).first { $0["tag"] as? String == "direct" }!
            XCTAssertEqual((direct["settings"] as? [String: Any])?["domainStrategy"] as? String, "AsIs")
            let socket = (direct["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
            XCTAssertEqual(socket?["domainStrategy"] as? String, "ForceIP")
            let race = socket?["happyEyeballs"] as? [String: Any]
            XCTAssertEqual(race?["prioritizeIPv6"] as? Bool, true)
            XCTAssertEqual(race?["tryDelayMs"] as? Int, 250)
        }
    }

    func testDualStackDNSPreservesFakeAddressAttribution() throws {
        for mode in [ProxyMode.direct, .rule, .global] {
            let json = try parse(XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: mode))
            XCTAssertEqual((json["dns"] as! [String: Any])["queryStrategy"] as? String, "UseIP")
            let pools = json["fakedns"] as! [[String: Any]]
            XCTAssertTrue(pools.contains { $0["ipPool"] as? String == "fc00::/18" })
        }
    }

    func testDNSInterceptionCannotRecaptureUpstreamQueries() throws {
        for mode in [ProxyMode.direct, .rule, .global] {
            let json = try parse(XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: mode))
            let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
            let intercept = rules.first { $0["outboundTag"] as? String == "dns-out" }!
            XCTAssertEqual(intercept["inboundTag"] as? [String], ["tun-in"])
            XCTAssertEqual(intercept["network"] as? String, "tcp,udp")
        }
    }

    func testDNSGlobalUsesPublicServers() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global))
        let dns = json["dns"] as! [String: Any]
        let servers = dns["servers"] as! [Any]
        XCTAssertEqual(servers.first as? String, "fakedns", "fakedns 拦在最前，才能给域名分配假 IP")
        XCTAssertTrue(servers.contains { $0 as? String == "8.8.8.8" }, "真实 DNS 仍在，用于实际连接解析")
        XCTAssertEqual(dns["queryStrategy"] as? String, "UseIP")
    }

    /// FakeDNS：让 access log/路由拿到真域名而不是 IP（SNI 常被 ECH 加密，纯 sniffing 只见 IP）。
    func testComposeEnablesFakeDNS() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global))
        let fakedns = json["fakedns"] as? [[String: Any]]
        XCTAssertEqual(fakedns?.first?["ipPool"] as? String, "198.18.0.0/15", "应配 fakedns 假 IP 池")
        let inbounds = json["inbounds"] as! [[String: Any]]
        let sniffing = inbounds[0]["sniffing"] as! [String: Any]
        XCTAssertTrue((sniffing["destOverride"] as! [String]).contains("fakedns"),
                      "sniffing destOverride 要含 fakedns 才能把假 IP 反查回域名")
    }

    /// fakedns 只有配了「DNS 查询 → dns-out」路由才会真正触发（否则 DNS 被当普通流量转发到真实 DNS）。
    func testDNSQueriesRoutedToDNSOut() throws {
        for mode in [ProxyMode.global, .rule, .direct] {
            let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: mode))
            let outs = json["outbounds"] as! [[String: Any]]
            XCTAssertTrue(outs.contains { $0["tag"] as? String == "dns-out" && $0["protocol"] as? String == "dns" },
                          "\(mode) 缺 dns-out outbound")
            let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
            // dns-out 劫持 App DNS 查询：rule 模式排在 [1]（[0] 是 DNS 上游 inboundTag→direct 正修），
            // global/direct 模式仍在 [0]。验证它存在、按 port 53 劫持、且在最前区。
            let dnsOutIdx = rules.firstIndex { ($0["outboundTag"] as? String) == "dns-out" }
            XCTAssertNotNil(dnsOutIdx, "\(mode) 缺 dns-out 路由")
            XCTAssertEqual(rules[dnsOutIdx!]["port"] as? Int, 53, "\(mode) dns-out 规则须按 port 53 劫持")
            XCTAssertLessThanOrEqual(dnsOutIdx!, 1, "\(mode) dns-out 须在最前区（rule 模式 [1]、其余 [0]）")
        }
    }

    func testDNSRuleModeIncludesChinaDNS() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .rule))
        let dns = json["dns"] as! [String: Any]
        let servers = dns["servers"] as! [Any]
        let alidns = servers.first { entry in
            (entry as? [String: Any])?["address"] as? String == "223.5.5.5"
        }
        XCTAssertNotNil(alidns)
        // expectIPs 会误伤 CN CDN（阿里给的港澳/国际边缘 IP 被丢弃 → 回退 8.8.8.8 走代理
        // 查 → 拿海外边缘 → 直连失败），必须不存在。见 buildDNS 注释（cctv 案）。
        XCTAssertNil((alidns as? [String: Any])?["expectIPs"],
                     "阿里 DNS 不应带 expectIPs：会误伤解析出非 CN 段边缘 IP 的国内 CDN")
        // domains 限定仍在（只让国内域名走阿里）
        XCTAssertEqual((alidns as? [String: Any])?["domains"] as? [String], ["geosite:cn"])
    }

    // MARK: - 用户规则注入（自定义 + 远程规则真正生效的关键）

    /// rule 模式：用户规则必须插在「DNS 拦截之后、内置 geosite/geoip 规则之前」——
    /// xray 按序 first-match，这个位置 = 用户规则优先于内置规则，但不破坏 fakedns。
    func testRuleModeInsertsUserRulesBeforeBuiltins() throws {
        let userRules = [
            Rule(type: .domainSuffix, value: "example.com", target: .reject),
            Rule(type: .ipCIDR, value: "1.2.3.0/24", target: .direct)
        ]
        // blockQUIC=false 隔离用户规则位置这一关注点（默认开时 QUIC reject 占 index 1，
        // 会把用户规则整体后移一格 —— 那条另有 testBlockQUIC* 专门覆盖）。
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, userRules: userRules, blockQUIC: false))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]

        // [0] DNS 模块上游查询 inboundTag → direct（东方甄选类 bug 真正正修，必须在最前，
        // 先于 dns-out，否则 dns 上游查询撞 port:53→dns-out 循环、被踢去代理，见 docs/DNS.md）
        XCTAssertEqual(rules[0]["inboundTag"] as? [String], ["dns-module"])
        XCTAssertEqual(rules[0]["outboundTag"] as? String, "direct")
        // [1] App 发来的 DNS 查询劫持到 fakedns（命脉）
        XCTAssertEqual(rules[1]["outboundTag"] as? String, "dns-out")
        // [2] 公共 DNS 目标 IP 直连（纯 ip 双保险，防漏网明文上游）
        XCTAssertEqual(rules[2]["outboundTag"] as? String, "direct")
        XCTAssertTrue((rules[2]["ip"] as? [String])?.contains("8.8.8.8") ?? false,
                      "index 2 应是公共 DNS 目标 IP 直连规则（含 8.8.8.8）")
        // 再之后才是用户规则，保持传入顺序
        XCTAssertEqual(rules[3]["domain"] as? [String], ["domain:example.com"])
        XCTAssertEqual(rules[3]["outboundTag"] as? String, "reject")
        XCTAssertEqual(rules[4]["ip"] as? [String], ["1.2.3.0/24"])
        XCTAssertEqual(rules[4]["outboundTag"] as? String, "direct")
        // 内置规则在用户规则之后
        let privateIdx = rules.firstIndex { ($0["ip"] as? [String])?.contains("geoip:private") ?? false }
        XCTAssertNotNil(privateIdx)
        XCTAssertGreaterThan(privateIdx!, 4, "内置规则必须排在所有用户规则之后")
    }

    /// global 模式维持现状：全局代理不吃分流规则（与主流客户端语义一致、行为可预期）。
    func testGlobalModeIgnoresUserRules() throws {
        let userRules = [Rule(type: .domainSuffix, value: "example.com", target: .reject)]
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .global, userRules: userRules))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertFalse(rules.contains { ($0["domain"] as? [String])?.contains("domain:example.com") ?? false })
    }

    func testDirectModeIgnoresUserRules() throws {
        let userRules = [Rule(type: .domainSuffix, value: "example.com", target: .proxy)]
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .direct, userRules: userRules))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertFalse(rules.contains { ($0["domain"] as? [String]) != nil })
    }

    /// 用户 FINAL 规则覆盖 rule 模式内置兜底出口（"其余走代理" → 用户指定的出口）。
    func testRuleModeUserFinalOverridesCatchAll() throws {
        let userRules = [Rule(type: .final, value: "", target: .direct)]
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, userRules: userRules))
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        let last = rules.last!
        XCTAssertEqual(last["network"] as? String, "tcp,udp")
        XCTAssertEqual(last["outboundTag"] as? String, "direct",
                       "FINAL,DIRECT 应把内置 catch-all 的出口从 proxy 改成 direct")
    }

    /// 空用户规则集 = 现状不变（回归保护）。
    func testRuleModeEmptyUserRulesKeepsBuiltinLayout() throws {
        let withEmpty = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, userRules: []))
        let without = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule))
        let r1 = (withEmpty["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        let r2 = (without["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertEqual(r1.count, r2.count)
        XCTAssertEqual(r1.last?["outboundTag"] as? String, "proxy")
    }

    // MARK: - 只有一个 tun inbound（本地代理已移除）

    func testComposeHasOnlyTunInbound() throws {
        let json = try parse(try XrayConfigComposer.compose(outboundsJSON: fakeTrojanOutbounds, mode: .global))
        let inbounds = json["inbounds"] as! [[String: Any]]
        XCTAssertEqual(inbounds.count, 1)
        XCTAssertEqual(inbounds[0]["protocol"] as? String, "tun")
    }

    // MARK: - 防御性清理 libXray 错填字段

    /// libXray 在某些 share link 上会把节点显示名塞进 outbound.sendThrough。
    /// sendThrough 本意是本地绑定 IP，xray-core 当 net.IP 解析必失败 →
    /// "unable to send through: <node 名>"。compose 必须主动剔除。
    func testComposeStripsSendThroughFromAllOutbounds() throws {
        let fakeOutboundsJSON = #"""
        {
          "outbounds": [
            {
              "tag": "whatever",
              "protocol": "trojan",
              "sendThrough": "日本-TY-2-流量倍率:1.0",
              "settings": {
                "servers": [{"address": "example.com", "port": 443, "password": "pw"}]
              }
            }
          ]
        }
        """#
        let composed = try XrayConfigComposer.compose(outboundsJSON: fakeOutboundsJSON, mode: .global)
        let json = try parse(composed)
        let outs = json["outbounds"] as! [[String: Any]]
        for out in outs {
            XCTAssertNil(out["sendThrough"],
                         "sendThrough 必须从所有 outbound 上剔除，否则 xray-core 启动会失败")
        }
    }

    /// libXray.convertShareLinks 对 hysteria2（`hy2://...insecure=1`）这类链接仍会在
    /// streamSettings 里产出 `allowInsecure`。我们打包的 xray-core 已硬移除该字段，带着它
    /// 整个 outbound TLS 解析失败、xray 起不来。compose 必须递归剔除——无论它藏多深。
    func testComposeStripsAllowInsecureRecursively() throws {
        let fakeOutboundsJSON = #"""
        {
          "outbounds": [
            {
              "tag": "whatever",
              "protocol": "hysteria2",
              "settings": {
                "servers": [{"address": "jp.example.com", "port": 443}]
              },
              "streamSettings": {
                "security": "tls",
                "tlsSettings": {"serverName": "jp.example.com", "allowInsecure": true}
              }
            }
          ]
        }
        """#
        let composed = try XrayConfigComposer.compose(outboundsJSON: fakeOutboundsJSON, mode: .global)
        XCTAssertFalse(composed.contains("allowInsecure"),
                       "allowInsecure 必须从最终配置里彻底消失，否则这版 xray-core 起不来")
    }

    // MARK: - xray 内置流量统计（metricsPort）

    /// metricsPort 非 nil：stats + policy + metrics 三段齐活，metrics inbound 只听 loopback，
    /// 且 inboundTag→metrics 的路由规则插在最前（不能被 catch-all 吞掉）。
    func testComposeWithMetricsPortEnablesStats() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule, metricsPort: 18888))

        XCTAssertNotNil(json["stats"])
        XCTAssertEqual((json["metrics"] as? [String: Any])?["tag"] as? String, "metrics")
        let policy = try XCTUnwrap(json["policy"] as? [String: Any])
        let system = try XCTUnwrap(policy["system"] as? [String: Any])
        XCTAssertEqual(system["statsOutboundUplink"] as? Bool, true)
        XCTAssertEqual(system["statsOutboundDownlink"] as? Bool, true)
        let level0 = try XCTUnwrap((policy["levels"] as? [String: Any])?["0"] as? [String: Any])
        XCTAssertEqual(level0["connIdle"] as? Int, 300)
        XCTAssertEqual(level0["handshake"] as? Int, 10)
        XCTAssertEqual(level0["uplinkOnly"] as? Int, 5)
        XCTAssertEqual(level0["downlinkOnly"] as? Int, 10)

        let inbounds = json["inbounds"] as! [[String: Any]]
        let metricsIn = inbounds.first(where: { $0["tag"] as? String == "metrics-in" })
        XCTAssertNotNil(metricsIn, "缺 metrics inbound")
        XCTAssertEqual(metricsIn?["listen"] as? String, "127.0.0.1", "metrics 只能听 loopback")
        XCTAssertEqual(metricsIn?["port"] as? Int, 18888)
        XCTAssertEqual(metricsIn?["protocol"] as? String, "dokodemo-door")

        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        let first = rules.first!
        XCTAssertEqual(first["inboundTag"] as? [String], ["metrics-in"])
        XCTAssertEqual(first["outboundTag"] as? String, "metrics")
    }

    /// 默认（nil）：不带 stats/metrics/policy.system，也没有第二个 inbound，仅保留长连接超时策略。
    func testComposeWithoutMetricsPortKeepsLegacyShape() throws {
        let json = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .global))
        XCTAssertNil(json["stats"])
        XCTAssertNil(json["metrics"])
        let policy = try XCTUnwrap(json["policy"] as? [String: Any])
        XCTAssertNil(policy["system"])
        let level0 = try XCTUnwrap((policy["levels"] as? [String: Any])?["0"] as? [String: Any])
        XCTAssertEqual(level0["connIdle"] as? Int, 300)
        XCTAssertEqual(level0["handshake"] as? Int, 10)
        XCTAssertEqual(level0["uplinkOnly"] as? Int, 5)
        XCTAssertEqual(level0["downlinkOnly"] as? Int, 10)
        let inbounds = json["inbounds"] as! [[String: Any]]
        XCTAssertEqual(inbounds.count, 1)
        let rules = (json["routing"] as! [String: Any])["rules"] as! [[String: Any]]
        XCTAssertFalse(rules.contains { ($0["inboundTag"] as? [String])?.contains("metrics-in") == true }, "没开 metrics 时不应有 metrics 入口规则")
    }

    func testComposeAttachesTCPKeepaliveToTCPProxyAndDirectButNotHysteria() throws {
        let trojanConfig = try parse(try XrayConfigComposer.compose(
            outboundsJSON: fakeTrojanOutbounds, mode: .rule))
        let trojanOutbounds = try XCTUnwrap(trojanConfig["outbounds"] as? [[String: Any]])
        for tag in ["proxy", "direct"] {
            let ob = try XCTUnwrap(trojanOutbounds.first { $0["tag"] as? String == tag })
            let sockopt = try XCTUnwrap((ob["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any])
            XCTAssertEqual(sockopt["tcpKeepAliveIdle"] as? Int, 15, "\(tag) missing tcpKeepAliveIdle")
            XCTAssertEqual(sockopt["tcpKeepAliveInterval"] as? Int, 15, "\(tag) missing tcpKeepAliveInterval")
        }

        let hysteriaOutboundsJSON = #"""
        {
          "outbounds": [
            {
              "protocol": "hysteria",
              "settings": {"version": 2, "address": "jp.example.com", "port": 443},
              "streamSettings": {
                "network": "hysteria",
                "security": "tls",
                "tlsSettings": {"serverName": "jp.example.com", "alpn": ["h3"]},
                "hysteriaSettings": {"version": 2, "auth": "pw"}
              }
            }
          ]
        }
        """#
        let hyConfig = try parse(try XrayConfigComposer.compose(
            outboundsJSON: hysteriaOutboundsJSON, mode: .global))
        let hyOutbounds = try XCTUnwrap(hyConfig["outbounds"] as? [[String: Any]])
        let hyProxy = try XCTUnwrap(hyOutbounds.first { $0["tag"] as? String == "proxy" })
        let hyStream = try XCTUnwrap(hyProxy["streamSettings"] as? [String: Any])
        XCTAssertNil(hyStream["sockopt"], "UDP/QUIC Hysteria outbound should not gain TCP keepalive sockopt")
        XCTAssertNil(hyStream["finalmask"], "Hysteria outbound should not gain synthetic finalmask/quicParams")
    }

    func testComposeBackfillsGRPCAndWebSocketKeepalivesOnRawFallbackOutbounds() throws {
        let rawGRPC = #"""
        {
          "outbounds": [{
            "protocol": "vless",
            "settings": {"vnext": [{"address": "sg.example.com", "port": 38007, "users": [{"id": "u", "encryption": "none"}]}]},
            "streamSettings": {
              "network": "grpc",
              "security": "tls",
              "tlsSettings": {"serverName": "sg.example.com"},
              "grpcSettings": {"serviceName": "tucl0ud"}
            }
          }]
        }
        """#
        let grpcConfig = try parse(try XrayConfigComposer.compose(outboundsJSON: rawGRPC, mode: .global))
        let grpcProxy = try XCTUnwrap((grpcConfig["outbounds"] as? [[String: Any]])?.first { $0["tag"] as? String == "proxy" })
        let grpcSettings = try XCTUnwrap((grpcProxy["streamSettings"] as? [String: Any])?["grpcSettings"] as? [String: Any])
        XCTAssertEqual(grpcSettings["idle_timeout"] as? Int, 300)
        XCTAssertEqual(grpcSettings["health_check_timeout"] as? Int, 20)

        let rawWS = #"""
        {
          "outbounds": [{
            "protocol": "vmess",
            "settings": {"vnext": [{"address": "us.example.com", "port": 80, "users": [{"id": "u", "alterId": 0, "security": "auto"}]}]},
            "streamSettings": {
              "network": "ws",
              "security": "none",
              "wsSettings": {"path": "/ws"}
            }
          }]
        }
        """#
        let wsConfig = try parse(try XrayConfigComposer.compose(outboundsJSON: rawWS, mode: .global))
        let wsProxy = try XCTUnwrap((wsConfig["outbounds"] as? [[String: Any]])?.first { $0["tag"] as? String == "proxy" })
        let wsSettings = try XCTUnwrap((wsProxy["streamSettings"] as? [String: Any])?["wsSettings"] as? [String: Any])
        XCTAssertEqual(wsSettings["heartbeatPeriod"] as? Int, 20)
    }

    // MARK: - 错误路径

    func testComposeRejectsInvalidJSON() {
        XCTAssertThrowsError(
            try XrayConfigComposer.compose(outboundsJSON: "not json", mode: .global)
        )
    }

    func testComposeRejectsEmptyOutbounds() {
        XCTAssertThrowsError(
            try XrayConfigComposer.compose(outboundsJSON: #"{"outbounds":[]}"#, mode: .global)
        )
    }

    // MARK: - extractPrimaryProxyOutboundJSON（switchNode 原地热换用）

    func testExtractPrimaryProxyOutboundJSONAcrossAllNodeConverterProtocols() throws {
        let nodes: [Node] = [
            Node(name: "tr", protocolType: .trojan, host: "tr.example.com", port: 443, password: "pw", parameters: ["sni": "tr.example.com"]),
            Node(name: "vm", protocolType: .vmess, host: "vm.example.com", port: 443, uuid: "11111111-2222-3333-4444-555555555555", cipher: "auto", alterId: 0),
            Node(name: "vl", protocolType: .vless, host: "vl.example.com", port: 443, uuid: "22222222-3333-4444-5555-666666666666", parameters: ["security": "tls"]),
            Node(name: "ss", protocolType: .shadowsocks, host: "ss.example.com", port: 8388, password: "secret", cipher: "aes-256-gcm"),
            Node(name: "hy", protocolType: .hysteria2, host: "hy.example.com", port: 443, password: "pw"),
            Node(name: "s5", protocolType: .socks5, host: "198.51.100.1", port: 1080, password: "p", parameters: ["username": "u"]),
        ]
        for node in nodes {
            let outboundsJSON = try NodeConverter.toOutboundsJSON(node)
            let extracted = try XrayConfigComposer.extractPrimaryProxyOutboundJSON(from: outboundsJSON)
            let obj = try parse(extracted)
            XCTAssertEqual(obj["tag"] as? String, "proxy", "\(node.protocolType) missing tag=proxy")
            let stream = obj["streamSettings"] as? [String: Any]
            let sockopt = stream?["sockopt"] as? [String: Any]
            if node.protocolType == .hysteria2 {
                XCTAssertNil(sockopt?["tcpKeepAliveIdle"], "hysteria2 must not gain TCP keepalive")
            } else {
                XCTAssertEqual(sockopt?["tcpKeepAliveIdle"] as? Int, 15, "\(node.protocolType) missing tcpKeepAliveIdle")
                XCTAssertEqual(sockopt?["tcpKeepAliveInterval"] as? Int, 15, "\(node.protocolType) missing tcpKeepAliveInterval")
            }
        }
    }

    func testExtractPrimaryProxyOutboundStripsSendThroughAndNestedAllowInsecure() throws {
        let dirtyJSON = #"""
        {
          "outbounds": [
            {
              "tag": "legacy",
              "protocol": "trojan",
              "sendThrough": "日本-Node:1.0",
              "settings": {"servers": [{"address": "example.com", "port": 443, "password": "pw"}]},
              "streamSettings": {
                "security": "tls",
                "tlsSettings": {"serverName": "example.com", "allowInsecure": true}
              }
            }
          ]
        }
        """#
        let extracted = try XrayConfigComposer.extractPrimaryProxyOutboundJSON(from: dirtyJSON)
        let obj = try parse(extracted)
        XCTAssertEqual(obj["tag"] as? String, "proxy")
        XCTAssertNil(obj["sendThrough"])
        XCTAssertFalse(extracted.contains("allowInsecure"))
    }

    func testExtractPrimaryProxyOutboundRejectsInvalidOrEmptyJSON() {
        XCTAssertThrowsError(try XrayConfigComposer.extractPrimaryProxyOutboundJSON(from: "not json"))
        XCTAssertThrowsError(try XrayConfigComposer.extractPrimaryProxyOutboundJSON(from: #"{"outbounds":[]}"#))
        XCTAssertThrowsError(try XrayConfigComposer.extractPrimaryProxyOutboundJSON(from: #"[]"#))
    }

    // MARK: - helpers

    private func parse(_ s: String) throws -> [String: Any] {
        let data = s.data(using: .utf8)!
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
}
