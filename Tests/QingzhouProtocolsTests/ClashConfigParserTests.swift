import XCTest
import QingzhouCore
@testable import QingzhouProtocols

final class ClashConfigParserTests: XCTestCase {

    func testDetectClashConfig() {
        let yaml = """
        proxies:
          - name: a
            type: trojan
        """
        XCTAssertTrue(ClashConfigParser.isClashConfig(yaml))
    }

    func testParseVLESSRealityFromClash() throws {
        // Clash.Meta vless+reality —— 旧实现漏抽 reality-opts，节点走 Clash 订阅连不上（审计 P1）
        let yaml = """
        proxies:
          - name: 🇭🇰 香港 reality
            type: vless
            server: hk.example.com
            port: 443
            uuid: 11111111-2222-3333-4444-555555555555
            network: tcp
            tls: true
            servername: www.microsoft.com
            flow: xtls-rprx-vision
            client-fingerprint: chrome
            alpn: [h2, http/1.1]
            reality-opts:
              public-key: abcdefPUBKEYxyz
              short-id: 0123abcd
        """
        let (nodes, errs) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errs.isEmpty)
        let node = try XCTUnwrap(nodes.first)
        XCTAssertEqual(node.protocolType, .vless)
        XCTAssertEqual(node.parameters["security"], "reality", "reality-opts 存在时 security 应是 reality（覆盖 tls）")
        XCTAssertEqual(node.parameters["pbk"], "abcdefPUBKEYxyz")
        XCTAssertEqual(node.parameters["sid"], "0123abcd")
        XCTAssertEqual(node.parameters["fp"], "chrome")
        XCTAssertEqual(node.parameters["sni"], "www.microsoft.com")
        XCTAssertEqual(node.parameters["flow"], "xtls-rprx-vision")
        XCTAssertEqual(node.parameters["alpn"], "h2,http/1.1")
    }

    func testDetectClashProviders() {
        let yaml = """
        proxy-providers:
          inline:
            type: http
            payload:
              - name: x
                type: trojan
                server: h
                port: 443
                password: pw
        """
        XCTAssertTrue(ClashConfigParser.isClashConfig(yaml))
    }

    func testDoesNotMatchPlainLinks() {
        let text = "trojan://pw@x.com:443\nss://abc@y.com:8388"
        XCTAssertFalse(ClashConfigParser.isClashConfig(text))
    }

    func testParseTrojan() throws {
        let yaml = """
        proxies:
          - name: HK01
            type: trojan
            server: hk.example.com
            port: 443
            password: secret
            sni: hk.example.com
            skip-cert-verify: true
            network: ws
            ws-opts:
              path: /trojan
              headers:
                Host: hk.example.com
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(nodes.count, 1)
        let n = nodes[0]
        XCTAssertEqual(n.name, "HK01")
        XCTAssertEqual(n.protocolType, .trojan)
        XCTAssertEqual(n.host, "hk.example.com")
        XCTAssertEqual(n.port, 443)
        XCTAssertEqual(n.password, "secret")
        XCTAssertEqual(n.parameters["sni"], "hk.example.com")
        XCTAssertEqual(n.parameters["allowInsecure"], "1")
        XCTAssertEqual(n.parameters["net"], "ws")
        XCTAssertEqual(n.parameters["path"], "/trojan")
        XCTAssertEqual(n.parameters["host"], "hk.example.com")
    }

    func testParseShadowsocks() throws {
        let yaml = """
        proxies:
          - name: SS-1
            type: ss
            server: ss.example.com
            port: 8388
            cipher: aes-256-gcm
            password: sspw
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .shadowsocks)
        XCTAssertEqual(nodes[0].cipher, "aes-256-gcm")
        XCTAssertEqual(nodes[0].password, "sspw")
    }

    func testParseVMess() throws {
        let yaml = """
        proxies:
          - name: VM-WS
            type: vmess
            server: vm.example.com
            port: 443
            uuid: 11111111-2222-3333-4444-555555555555
            alterId: 0
            cipher: auto
            tls: true
            servername: vm.example.com
            network: ws
            ws-opts:
              path: /ray
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .vmess)
        XCTAssertEqual(nodes[0].uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(nodes[0].alterId, 0)
        XCTAssertEqual(nodes[0].cipher, "auto")
        XCTAssertEqual(nodes[0].parameters["tls"], "tls")
        XCTAssertEqual(nodes[0].parameters["sni"], "vm.example.com")
        XCTAssertEqual(nodes[0].parameters["net"], "ws")
        XCTAssertEqual(nodes[0].parameters["path"], "/ray")
    }

    func testParseVLESS() throws {
        let yaml = """
        proxies:
          - name: VL
            type: vless
            server: vl.example.com
            port: 443
            uuid: abcd-1234
            tls: true
            servername: vl.example.com
            flow: xtls-rprx-vision
            network: grpc
            grpc-opts:
              grpc-service-name: srv
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .vless)
        XCTAssertEqual(nodes[0].uuid, "abcd-1234")
        XCTAssertEqual(nodes[0].parameters["security"], "tls")
        XCTAssertEqual(nodes[0].parameters["flow"], "xtls-rprx-vision")
        XCTAssertEqual(nodes[0].parameters["serviceName"], "srv")
    }

    func testParseHysteria2() throws {
        let yaml = """
        proxies:
          - name: HY2
            type: hysteria2
            server: hy.example.com
            port: 36500
            password: hypw
            sni: hy.example.com
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].protocolType, .hysteria2)
        XCTAssertEqual(nodes[0].password, "hypw")
        XCTAssertEqual(nodes[0].parameters["sni"], "hy.example.com")
    }

    /// Clash.Meta hysteria2 扩展字段：obfs / obfs-password / ports(端口跳跃) / up / down
    /// 都要映射进 parameters —— 不映射 obfs = 带混淆的 hy2 节点转出来握手必失败
    ///（机场兼容审计遗留，对应 share link 路径的同名参数）。
    func testParseHysteria2ObfsAndPortHopping() throws {
        let yaml = """
        proxies:
          - name: HY2-OBFS
            type: hysteria2
            server: hy.example.com
            port: 443
            ports: 443,5000-6000
            password: hypw
            obfs: salamander
            obfs-password: obpw
            up: 100
            down: 500 Mbps
        """
        let (nodes, errs) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errs.isEmpty)
        let n = try XCTUnwrap(nodes.first)
        XCTAssertEqual(n.parameters["obfs"], "salamander")
        XCTAssertEqual(n.parameters["obfs-password"], "obpw")
        XCTAssertEqual(n.parameters["mport"], "443,5000-6000", "Clash 的 ports 统一映射到 mport 键")
        XCTAssertEqual(n.parameters["up"], "100")
        XCTAssertEqual(n.parameters["down"], "500 Mbps")
    }

    func testParseUnsupportedTypeReportsErrorAndKeepsSupportedNodes() throws {
        let yaml = """
        proxies:
          - name: SnellNode
            type: snell
            server: x
            port: 1
            psk: y
          - name: Good
            type: trojan
            server: y
            port: 443
            password: pw
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].name, "Good")
        XCTAssertEqual(errors.count, 1, "不支持条目必须留痕，非空订阅不能被误识别为合法空")
        XCTAssertEqual(errors.first?.name, "SnellNode")
    }

    func testParseInvalidEntryCollectsError() throws {
        let yaml = """
        proxies:
          - name: missing-server
            type: trojan
            port: 443
            password: pw
          - name: ok
            type: trojan
            server: h
            port: 443
            password: pw
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual(errors[0].name, "missing-server")
    }

    func testParseRejectsNonClash() {
        XCTAssertThrowsError(try ClashConfigParser.parse("rules:\n  - DOMAIN,a.com,PROXY"))
    }

    func testParseProviderInlinePayload() throws {
        let yaml = """
        proxy-providers:
          local:
            type: http
            payload:
              - name: PA
                type: trojan
                server: pa.example
                port: 443
                password: pw
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.count, 1)
        XCTAssertEqual(nodes[0].name, "PA")
    }

    func testPortAsStringStillParses() throws {
        let yaml = """
        proxies:
          - name: PS
            type: trojan
            server: x
            port: "443"
            password: pw
        """
        let (nodes, _) = try ClashConfigParser.parse(yaml)
        XCTAssertEqual(nodes.first?.port, 443)
    }

    func testParsesAlternativeSNIFingerprintCaseInsensitiveWSHostAndStringH2Host() throws {
        let yaml = """
        proxies:
          - name: T-Servername
            type: trojan
            server: t.example
            port: 443
            password: pw
            servername: t-alt.example
            fingerprint: safari
            network: ws
            ws-opts:
              path: /ws
              headers:
                host: ws-lower.example
          - name: V-SNI-H2
            type: vless
            server: v.example
            port: 443
            uuid: 11111111-1111-1111-1111-111111111111
            tls: true
            sni: v-alt.example
            network: h2
            h2-opts:
              path: /h2
              host: h2-single.example
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errors.isEmpty, "\(errors)")
        XCTAssertEqual(nodes.count, 2)
        XCTAssertEqual(nodes[0].parameters["sni"], "t-alt.example")
        XCTAssertEqual(nodes[0].parameters["fp"], "safari")
        XCTAssertEqual(nodes[0].parameters["host"], "ws-lower.example")
        XCTAssertEqual(nodes[1].parameters["sni"], "v-alt.example")
        XCTAssertEqual(nodes[1].parameters["host"], "h2-single.example")
    }

    func testParsesHTTPUpgradeXHTTPGRPCAuthorityAndVLESSEncryption() throws {
        let yaml = """
        proxies:
          - name: WS-Upgrade
            type: vless
            server: hu.example
            port: 443
            uuid: 11111111-1111-1111-1111-111111111111
            tls: true
            network: ws
            ws-opts:
              path: /up
              v2ray-http-upgrade: true
              headers:
                Host: h.example
          - name: HU-Opts
            type: vless
            server: hu2.example
            port: 443
            uuid: 22222222-2222-2222-2222-222222222222
            tls: true
            network: httpupgrade
            httpupgrade-opts:
              path: /hu
              host: hu.example
          - name: XHTTP-Node
            type: vless
            server: xh.example
            port: 443
            uuid: 33333333-3333-3333-3333-333333333333
            encryption: mlkem768x25519plus.native.0rtt.abc
            tls: true
            network: xhttp
            xhttp-opts:
              path: /xh
              host: xh.example
              mode: stream-up
          - name: GRPC-Auth
            type: vless
            server: gr.example
            port: 38007
            uuid: 44444444-4444-4444-4444-444444444444
            tls: true
            network: grpc
            grpc-opts:
              grpc-service-name: svc
              authority: auth.example
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errors.isEmpty, "\(errors)")
        XCTAssertEqual(nodes.count, 4)
        XCTAssertEqual(nodes[0].parameters["net"], "httpupgrade")
        XCTAssertEqual(nodes[0].parameters["path"], "/up")
        XCTAssertEqual(nodes[0].parameters["host"], "h.example")
        XCTAssertEqual(nodes[1].parameters["net"], "httpupgrade")
        XCTAssertEqual(nodes[1].parameters["path"], "/hu")
        XCTAssertEqual(nodes[1].parameters["host"], "hu.example")
        XCTAssertEqual(nodes[2].parameters["net"], "xhttp")
        XCTAssertEqual(nodes[2].parameters["path"], "/xh")
        XCTAssertEqual(nodes[2].parameters["host"], "xh.example")
        XCTAssertEqual(nodes[2].parameters["mode"], "stream-up")
        XCTAssertEqual(nodes[2].parameters["encryption"], "mlkem768x25519plus.native.0rtt.abc")
        XCTAssertEqual(nodes[3].parameters["serviceName"], "svc")
        XCTAssertEqual(nodes[3].parameters["authority"], "auth.example")
    }

    func testParsesPrettyPrintedJSONClashConfigBeyond200Lines() throws {
        // 模拟机场给 Clash Verge / clash.meta / ClashforWindows 下发的 pretty-printed JSON 格式 Clash 配置：
        // "proxies" 带双引号且前面有超过 220 行 dns/hosts 字段。
        let paddingHosts = (1...230).map { "    \"h\($0).example\": \"127.0.0.1\"" }.joined(separator: ",\n")
        let json = """
        {
          "allow-lan": false,
          "dns": {
            "enable": true,
            "nameserver": [
              "223.5.5.5"
            ]
          },
          "hosts": {
        \(paddingHosts)
          },
          "proxies": [
            {
              "name": "HK-VLESS-GRPC",
              "type": "vless",
              "server": "hk.example.com",
              "port": 38011,
              "uuid": "11111111-2222-3333-4444-555555555555",
              "tls": true,
              "udp": true,
              "servername": "sni.hk.example.com",
              "network": "grpc",
              "skip-cert-verify": false,
              "grpc-opts": {
                "grpc-service-name": "svc-hk"
              }
            },
            {
              "name": "SG-HY2",
              "type": "hysteria2",
              "server": "sg.example.com",
              "port": 20000,
              "ports": "20000-50000",
              "password": "secret",
              "sni": "sni.sg.example.com",
              "obfs": "salamander",
              "obfs-password": "obfsp",
              "skip-cert-verify": true
            },
            {
              "name": "US-VMESS",
              "type": "vmess",
              "server": "us.example.com",
              "port": 80,
              "uuid": "22222222-3333-4444-5555-666666666666",
              "alterId": 0,
              "cipher": "auto",
              "tls": false,
              "network": "ws",
              "ws-opts": {
                "path": "/ws",
                "headers": {
                  "Host": "ws.us.example.com"
                }
              }
            }
          ]
        }
        """

        XCTAssertTrue(ClashConfigParser.isClashConfig(json), "JSON 格式 Clash 配置必须被识别")
        let (nodes, errors) = try ClashConfigParser.parse(json)
        XCTAssertTrue(errors.isEmpty, "Unexpected errors: \(errors)")
        XCTAssertEqual(nodes.count, 3)
        XCTAssertEqual(nodes[0].protocolType, .vless)
        XCTAssertEqual(nodes[0].parameters["security"], "tls")
        XCTAssertEqual(nodes[0].parameters["sni"], "sni.hk.example.com")
        XCTAssertEqual(nodes[0].parameters["net"], "grpc")
        XCTAssertEqual(nodes[0].parameters["serviceName"], "svc-hk")

        XCTAssertEqual(nodes[1].protocolType, .hysteria2)
        XCTAssertEqual(nodes[1].parameters["obfs"], "salamander")
        XCTAssertEqual(nodes[1].parameters["obfs-password"], "obfsp")
        XCTAssertEqual(nodes[1].parameters["mport"], "20000-50000")
        XCTAssertEqual(nodes[1].parameters["allowInsecure"], "1")

        XCTAssertEqual(nodes[2].protocolType, .vmess)
        XCTAssertEqual(nodes[2].alterId, 0)
        XCTAssertEqual(nodes[2].parameters["net"], "ws")
        XCTAssertEqual(nodes[2].parameters["path"], "/ws")
        XCTAssertEqual(nodes[2].parameters["host"], "ws.us.example.com")
    }
}
