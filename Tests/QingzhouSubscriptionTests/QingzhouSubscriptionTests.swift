import XCTest
import QingzhouCore
@testable import QingzhouSubscription

final class QingzhouSubscriptionTests: XCTestCase {

    // MARK: - Userinfo header

    func testParseUserinfoHeaderFull() {
        let info = SubscriptionUserInfo.parse("upload=100; download=200; total=1000; expire=1730000000")
        XCTAssertEqual(info.upload, 100)
        XCTAssertEqual(info.download, 200)
        XCTAssertEqual(info.total, 1000)
        XCTAssertEqual(info.usedBytes, 300)
        XCTAssertEqual(info.expire, Date(timeIntervalSince1970: 1730000000))
    }

    func testParseUserinfoHeaderPartial() {
        let info = SubscriptionUserInfo.parse("upload=50, total=500")
        XCTAssertEqual(info.upload, 50)
        XCTAssertNil(info.download)
        XCTAssertEqual(info.total, 500)
        XCTAssertEqual(info.usedBytes, 50)
        XCTAssertNil(info.expire)
    }

    func testParseUserinfoHeaderIgnoresUnknown() {
        let info = SubscriptionUserInfo.parse("foo=bar; total=100; baz=qux")
        XCTAssertEqual(info.total, 100)
    }

    // MARK: - SubscriptionParser

    func testParsePlainLinks() {
        let body = """
        trojan://pw@a.com:443#A
        ss://YWVzLTEyOC1nY206cHc=@b.com:8388#B
        """
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 2)
        XCTAssertEqual(payload.nodes[0].protocolType, .trojan)
        XCTAssertEqual(payload.nodes[1].protocolType, .shadowsocks)
    }

    func testParseBase64Encoded() {
        let inner = "trojan://pw@a.com:443#A\nhy2://pw@b.com:443#B"
        let b64 = Data(inner.utf8).base64EncodedString()
        let payload = SubscriptionParser.parse(body: b64)
        XCTAssertEqual(payload.nodes.count, 2)
    }

    func testParseBase64WithoutPadding() {
        // 模拟订阅源去掉 = padding
        let inner = "trojan://pw@a.com:443#A"
        var b64 = Data(inner.utf8).base64EncodedString()
        while b64.hasSuffix("=") { b64.removeLast() }
        let payload = SubscriptionParser.parse(body: b64)
        XCTAssertEqual(payload.nodes.count, 1)
    }

    func testParseWithUserinfoHeader() {
        let body = "trojan://pw@a.com:443#A"
        let payload = SubscriptionParser.parse(
            body: body,
            userInfoHeader: "upload=10; download=20; total=100"
        )
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.userInfo?.usedBytes, 30)
    }

    func testParseCollectsErrors() {
        let body = "trojan://pw@a.com:443#A\nblahblahblah"
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.failedLines.count, 1)
    }

    // MARK: - SIP008 JSON 订阅

    func testParseSIP008Standard() {
        let body = """
        {
          "version": 1,
          "servers": [
            {"id":"a","remarks":"香港01","server":"1.2.3.4","server_port":8388,"method":"aes-256-gcm","password":"pw1"},
            {"id":"b","remarks":"日本02","server":"5.6.7.8","server_port":443,"method":"chacha20-ietf-poly1305","password":"pw2"}
          ]
        }
        """
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 2)
        XCTAssertTrue(payload.formatRecognized)
        XCTAssertTrue(payload.failedLines.isEmpty)

        let n0 = payload.nodes[0]
        XCTAssertEqual(n0.protocolType, .shadowsocks)
        XCTAssertEqual(n0.name, "香港01")
        XCTAssertEqual(n0.host, "1.2.3.4")
        XCTAssertEqual(n0.port, 8388)
        XCTAssertEqual(n0.cipher, "aes-256-gcm")
        XCTAssertEqual(n0.password, "pw1")

        XCTAssertEqual(payload.nodes[1].name, "日本02")
        XCTAssertEqual(payload.nodes[1].port, 443)
    }

    func testParseSIP008MissingFieldsAreToleratedPerServer() {
        // 第二个 server 缺 method、第三个缺 server → 都进 failedLines，好的照收
        let body = """
        {
          "servers": [
            {"remarks":"好节点","server":"1.2.3.4","server_port":8388,"method":"aes-256-gcm","password":"pw"},
            {"remarks":"缺method","server":"5.6.7.8","server_port":8388,"password":"pw"},
            {"remarks":"缺server","server_port":8388,"method":"aes-256-gcm","password":"pw"}
          ]
        }
        """
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.nodes[0].name, "好节点")
        XCTAssertEqual(payload.failedLines.count, 2)
        XCTAssertTrue(payload.formatRecognized)
    }

    func testParseSIP008EmptyServersIsRecognizedButEmpty() {
        let body = #"{"version":1,"servers":[]}"#
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertTrue(payload.nodes.isEmpty)
        XCTAssertTrue(payload.formatRecognized, "空 servers 是已识别但为空，不该判成格式无法识别")
    }

    func testParseSIP008WithPluginPassthrough() {
        let body = """
        {
          "servers": [
            {"remarks":"带插件","server":"1.2.3.4","server_port":8388,"method":"aes-256-gcm","password":"pw",
             "plugin":"obfs-local","plugin_opts":"obfs=http;obfs-host=www.bing.com"}
          ]
        }
        """
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.nodes[0].parameters["plugin"], "obfs-local")
        XCTAssertEqual(payload.nodes[0].parameters["plugin-opts"], "obfs=http;obfs-host=www.bing.com")
    }

    func testParseSIP008RemarksFallbackAndTagAlias() {
        // 无 remarks 退化成 host:port；tag 作为 remarks 的别名
        let body = """
        {
          "servers": [
            {"server":"1.2.3.4","server_port":8388,"method":"aes-256-gcm","password":"pw"},
            {"tag":"用tag命名","server":"5.6.7.8","server_port":9999,"method":"aes-256-gcm","password":"pw"}
          ]
        }
        """
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 2)
        XCTAssertEqual(payload.nodes[0].name, "1.2.3.4:8388")
        XCTAssertEqual(payload.nodes[1].name, "用tag命名")
    }

    func testParseSIP008PortAsStringAccepted() {
        // 个别机场把 server_port 给成字符串
        let body = #"{"servers":[{"remarks":"x","server":"1.2.3.4","server_port":"8388","method":"aes-256-gcm","password":"pw"}]}"#
        let payload = SubscriptionParser.parse(body: body)
        XCTAssertEqual(payload.nodes.count, 1)
        XCTAssertEqual(payload.nodes[0].port, 8388)
    }

    // MARK: - 零节点：格式已识别 vs 无法识别

    func testFormatRecognizedForPlainLinks() {
        let payload = SubscriptionParser.parse(body: "trojan://pw@a.com:443#A")
        XCTAssertTrue(payload.formatRecognized)
    }

    func testFormatRecognizedForBase64() {
        let b64 = Data("trojan://pw@a.com:443#A".utf8).base64EncodedString()
        let payload = SubscriptionParser.parse(body: b64)
        XCTAssertTrue(payload.formatRecognized)
    }

    func testUnrecognizedGarbageBody() {
        // 乱码、没有任何已知格式特征、不含 ://
        let payload = SubscriptionParser.parse(body: "这是一段随便乱写的东西 not a subscription at all")
        XCTAssertTrue(payload.nodes.isEmpty)
        XCTAssertFalse(payload.formatRecognized, "无法识别的格式应标记 formatRecognized=false")
    }

    func testUnrecognizedHTMLLoginPage() {
        // 订阅链接填错/过期常返回 HTML 页面
        let payload = SubscriptionParser.parse(body: "<html><body>Please login</body></html>")
        XCTAssertTrue(payload.nodes.isEmpty)
        XCTAssertFalse(payload.formatRecognized)
    }

    func testLinkListWithOnlyBadLinksStillRecognized() {
        // 含 :// 就算是链接列表（只是链接坏了），算已识别，不该报「格式无法识别」
        let payload = SubscriptionParser.parse(body: "ssd://somethingunsupported")
        XCTAssertTrue(payload.nodes.isEmpty)
        XCTAssertTrue(payload.formatRecognized)
        XCTAssertFalse(payload.failedLines.isEmpty)
    }

    // MARK: - SubscriptionFetcher with mock HTTPClient

    struct MockHTTPClient: HTTPClient {
        let body: String
        let headers: [String: String]
        func get(_ url: URL) async throws -> (Data, [String: String]) {
            (Data(body.utf8), headers)
        }
    }

    func testFetcherUpdatesSubscriptionMeta() async throws {
        let body = "trojan://pw@a.com:443#A\ntrojan://pw@b.com:443#B"
        let client = MockHTTPClient(
            body: body,
            headers: ["subscription-userinfo": "upload=1; download=2; total=100; expire=1730000000"]
        )
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "S", url: URL(string: "https://example.com/sub")!)
        let (updated, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(updated.nodeCount, 2)
        XCTAssertNotNil(updated.lastUpdatedAt)
        XCTAssertEqual(updated.usedBytes, 3)
        XCTAssertEqual(updated.totalBytes, 100)
        XCTAssertEqual(payload.nodes.count, 2)
        // 节点应该被打上订阅 id
        XCTAssertEqual(payload.nodes[0].subscriptionId, updated.id)
        XCTAssertEqual(payload.nodes[1].subscriptionId, updated.id)
    }

    /// 同一 URL 按 UA 返回不同内容：首个 UA 只给 1 条占位节点时，应继续试下一个 UA。
    struct UAAwareHTTPClient: HTTPClient {
        let bodiesByUA: [String: String]
        let headersByUA: [String: [String: String]]
        let errorsByUA: [String: Error]

        init(
            bodiesByUA: [String: String],
            headersByUA: [String: [String: String]] = [:],
            errorsByUA: [String: Error] = [:]
        ) {
            self.bodiesByUA = bodiesByUA
            self.headersByUA = headersByUA
            self.errorsByUA = errorsByUA
        }

        func get(_ url: URL) async throws -> (Data, [String: String]) {
            try await get(url, userAgent: SubscriptionFetcher.userAgentCandidates[0])
        }

        func get(_ url: URL, userAgent: String) async throws -> (Data, [String: String]) {
            if let error = errorsByUA[userAgent] {
                throw error
            }
            let body = bodiesByUA[userAgent] ?? ""
            return (Data(body.utf8), headersByUA[userAgent] ?? [:])
        }
    }

    func testFetcherFallsBackToUAWithMoreNodes() async throws {
        let one = "trojan://pw@a.com:443#A"
        let many = "trojan://pw@a.com:443#A\ntrojan://pw@b.com:443#B"
        let client = UAAwareHTTPClient(bodiesByUA: [
            SubscriptionFetcher.userAgentCandidates[0]: one,
            SubscriptionFetcher.userAgentCandidates[1]: many
        ])
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "S", url: URL(string: "https://example.com/sub")!)

        let (updated, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(payload.nodes.count, 2)
        XCTAssertEqual(updated.nodeCount, 2)
    }

    func testFetcherKeepsSingleNodeSubscriptionWhenAllUAsAgree() async throws {
        let one = "trojan://pw@a.com:443#A"
        let bodies = Dictionary(uniqueKeysWithValues: SubscriptionFetcher.userAgentCandidates.map { ($0, one) })
        let client = UAAwareHTTPClient(bodiesByUA: bodies)
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "S", url: URL(string: "https://example.com/sub")!)

        let (_, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(payload.nodes.count, 1)
    }

    func testFetcherDoesNotStopOnDuplicatePlaceholderNodesWithSingleUniqueFingerprint() async throws {
        // 模拟机场给旧/非 Meta UA 返回 4 条名称不同但 host/port/凭据完全相同的占位公告节点（去重后仅 1 条）
        let placeholders = """
        trojan://same@placeholder.example.com:80#剩余流量：76 GB
        trojan://same@placeholder.example.com:80#距离下次重置剩余：13 天
        trojan://same@placeholder.example.com:80#套餐到期：2026-12-23
        trojan://same@placeholder.example.com:80#US X0.1
        """
        let realNodes = """
        vless://11111111-2222-3333-4444-555555555555@sg1.example.com:38007?type=grpc&security=tls&serviceName=svc#SG-01
        vless://11111111-2222-3333-4444-555555555555@sg2.example.com:38008?type=grpc&security=tls&serviceName=svc#SG-02
        hysteria2://pw@hy.example.com:443?sni=hy.example.com#SG-HY2
        """
        let client = UAAwareHTTPClient(bodiesByUA: [
            SubscriptionFetcher.userAgentCandidates[0]: placeholders,
            "v2rayN/6.45": Data(realNodes.utf8).base64EncodedString()
        ])
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "tutusub", url: URL(string: "https://example.com/subscribe/token")!)

        let (updated, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(updated.nodeCount, 3)
        XCTAssertEqual(payload.nodes.count, 3)
    }

    func testFetcherFallsBackToV2rayNWhenFirstCandidateFails() async throws {
        let singleBrowserNode = "ss://YWVzLTEyOC1nY206cHc=@single.example.com:8388#IEPL"
        let placeholders = """
        trojan://same@placeholder.example.com:80#剩余流量
        trojan://same@placeholder.example.com:80#套餐到期
        trojan://same@placeholder.example.com:80#重置时间
        trojan://same@placeholder.example.com:80#US
        """
        let realNodes = """
        vless://11111111-2222-3333-4444-555555555555@sg1.example.com:38007?type=grpc&security=tls&serviceName=svc#SG-01
        vless://11111111-2222-3333-4444-555555555555@sg2.example.com:38008?type=grpc&security=tls&serviceName=svc#SG-02
        hysteria2://pw@hy.example.com:443?sni=hy.example.com#SG-HY2
        """
        let client = UAAwareHTTPClient(
            bodiesByUA: [
                "v2rayN/6.45": Data(realNodes.utf8).base64EncodedString(),
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36": Data(singleBrowserNode.utf8).base64EncodedString(),
                "ClashforWindows/0.20.39": placeholders
            ],
            errorsByUA: [
                "Clash Verge/2.0.0": URLError(.timedOut)
            ]
        )
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "tutusub", url: URL(string: "https://example.com/subscribe/token")!)

        let (updated, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(updated.nodeCount, 3)
        XCTAssertEqual(payload.nodes.count, 3)
    }

    func testFetcherParsesJSONClashConfigOnFirstCandidateInsteadOfBrowserSingleNode() async throws {
        let paddingHosts = (1...230).map { "    \"h\($0).example\": \"127.0.0.1\"" }.joined(separator: ",\n")
        let clashJSON = """
        {
          "allow-lan": false,
          "hosts": {
        \(paddingHosts)
          },
          "proxies": [
            {
              "name": "HK-01",
              "type": "vless",
              "server": "hk1.example.com",
              "port": 38011,
              "uuid": "11111111-2222-3333-4444-555555555555",
              "tls": true,
              "network": "grpc",
              "grpc-opts": { "grpc-service-name": "svc" }
            },
            {
              "name": "JP-01",
              "type": "vless",
              "server": "jp1.example.com",
              "port": 38004,
              "uuid": "11111111-2222-3333-4444-555555555555",
              "tls": true,
              "network": "grpc",
              "grpc-opts": { "grpc-service-name": "svc" }
            },
            {
              "name": "SG-HY2",
              "type": "hysteria2",
              "server": "sg1.example.com",
              "port": 20000,
              "password": "pw",
              "sni": "sg1.example.com"
            }
          ]
        }
        """
        let singleBrowserNode = "ss://YWVzLTEyOC1nY206cHc=@single.example.com:8388#IEPL"
        let firstUA = SubscriptionFetcher.userAgentCandidates[0]
        let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

        let client = UAAwareHTTPClient(
            bodiesByUA: [
                firstUA: clashJSON,
                browserUA: Data(singleBrowserNode.utf8).base64EncodedString()
            ],
            headersByUA: [
                firstUA: ["subscription-userinfo": "upload=100; download=200; total=1000; expire=1798026432"]
            ]
        )
        let fetcher = SubscriptionFetcher(client: client)
        let sub = Subscription(name: "tutusub", url: URL(string: "https://example.com/subscribe/token")!)

        let (updated, payload) = try await fetcher.refresh(sub)
        XCTAssertEqual(updated.nodeCount, 3)
        XCTAssertEqual(payload.nodes.count, 3)
        XCTAssertEqual(updated.usedBytes, 300)
        XCTAssertEqual(updated.totalBytes, 1000)
        XCTAssertNotNil(updated.expiresAt)
    }
}
