import XCTest
import QingzhouCore
@testable import QingzhouProtocols

final class WireGuardParserTests: XCTestCase {
    // Valid 32-byte base64 keys; keyWithSpecials includes '+' and '/' to test URL escaping.
    private let privKey = Data(repeating: 0x11, count: 32).base64EncodedString()
    private let pubKey = Data(repeating: 0x22, count: 32).base64EncodedString()
    private let pskKey = Data(repeating: 0x33, count: 32).base64EncodedString()
    private let keyWithSpecials = Data([0xfb, 0xff, 0xfe] + Array(repeating: 0x42, count: 29)).base64EncodedString()

    // MARK: - wireguard:// and wg:// share links

    func testParsesStandardWireGuardURL() throws {
        let encodedPriv = privKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? privKey
        let encodedPub = pubKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pubKey
        let encodedPsk = pskKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pskKey
        let url = "wireguard://\(encodedPriv)@engage.cloudflareclient.com:2408"
            + "?address=172.16.0.2/32,2606:4700:110:8a36::2/128"
            + "&publickey=\(encodedPub)&presharedkey=\(encodedPsk)"
            + "&reserved=1,2,3&mtu=1280&keepalive=25#Cloudflare%20WARP"

        let node = try ProxyURLParser.parse(url)
        XCTAssertEqual(node.protocolType, .wireguard)
        XCTAssertEqual(node.name, "Cloudflare WARP")
        XCTAssertEqual(node.host, "engage.cloudflareclient.com")
        XCTAssertEqual(node.port, 2408)
        XCTAssertEqual(node.password, privKey)
        XCTAssertEqual(node.parameters["publickey"], pubKey)
        XCTAssertEqual(node.parameters["presharedkey"], pskKey)
        XCTAssertEqual(node.parameters["address"], "172.16.0.2/32,2606:4700:110:8a36::2/128")
        XCTAssertEqual(node.parameters["reserved"], "1,2,3")
        XCTAssertEqual(node.parameters["mtu"], "1280")
        XCTAssertEqual(node.parameters["keepalive"], "25")
    }

    func testParsesWGAliasAndQueryAliasesAndBase64Reserved() throws {
        let encodedPriv = keyWithSpecials.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keyWithSpecials
        let encodedPub = pubKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pubKey
        // "AQID" = base64([1, 2, 3])
        let url = "wg://\(encodedPriv)@[2606:4700:d0::a29f:c001]:2408?pbk=\(encodedPub)&reserved=AQID&ip=172.16.0.2/32#日本-WG"

        let node = try ProxyURLParser.parse(url)
        XCTAssertEqual(node.protocolType, .wireguard)
        XCTAssertEqual(node.host, "2606:4700:d0::a29f:c001")
        XCTAssertEqual(node.port, 2408)
        XCTAssertEqual(node.password, keyWithSpecials)
        XCTAssertEqual(node.parameters["publickey"], pubKey)
        XCTAssertEqual(node.parameters["reserved"], "1,2,3")
        XCTAssertEqual(node.parameters["address"], "172.16.0.2/32")
        XCTAssertEqual(node.name, "日本-WG")
    }

    func testRejectsWireGuardURLMissingPrivateKeyOrPublicKey() {
        XCTAssertThrowsError(try ProxyURLParser.parse("wireguard://engage.cloudflareclient.com:2408?publickey=\(pubKey)")) { err in
            XCTAssertEqual(err as? ProxyURLParseError, .missingCredential)
        }
        XCTAssertThrowsError(try ProxyURLParser.parse("wireguard://\(privKey)@engage.cloudflareclient.com:2408")) { err in
            XCTAssertEqual(err as? ProxyURLParseError, .missingCredential)
        }
    }

    // MARK: - Official WireGuard .conf INI format

    func testParsesStandardWireGuardConfINI() throws {
        let conf = """
        # Name = 家庭 OpenWrt
        [Interface]
        PrivateKey = \(privKey)
        Address = 10.66.66.2/32, fd42:42:42::2/128
        DNS = 1.1.1.1
        MTU = 1360

        [Peer]
        PublicKey = \(pubKey)
        PresharedKey = \(pskKey)
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = home.example.com:51820
        PersistentKeepalive = 25
        """
        XCTAssertTrue(WireGuardConfigParser.isWireGuardConfig(conf))
        let node = try WireGuardConfigParser.parse(conf)
        XCTAssertEqual(node.protocolType, .wireguard)
        XCTAssertEqual(node.name, "家庭 OpenWrt")
        XCTAssertEqual(node.host, "home.example.com")
        XCTAssertEqual(node.port, 51820)
        XCTAssertEqual(node.password, privKey)
        XCTAssertEqual(node.parameters["publickey"], pubKey)
        XCTAssertEqual(node.parameters["presharedkey"], pskKey)
        XCTAssertEqual(node.parameters["address"], "10.66.66.2/32,fd42:42:42::2/128")
        XCTAssertEqual(node.parameters["mtu"], "1360")
        XCTAssertEqual(node.parameters["keepalive"], "25")
        XCTAssertEqual(node.parameters["allowedips"], "0.0.0.0/0,::/0")
    }

    func testParsesWireGuardConfIPv6EndpointAndDefaultName() throws {
        let conf = """
        [Interface]
        PrivateKey = \(privKey)
        Address = 172.16.0.2/32

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = [2606:4700:d0::a29f:c001]:2408
        """
        let node = try WireGuardConfigParser.parse(conf, defaultName: "warp-ipv6")
        XCTAssertEqual(node.name, "warp-ipv6")
        XCTAssertEqual(node.host, "2606:4700:d0::a29f:c001")
        XCTAssertEqual(node.port, 2408)
    }

    func testRejectsAmneziaWGConfExplicitly() {
        let awg = """
        [Interface]
        PrivateKey = \(privKey)
        Address = 10.0.0.2/32
        Jc = 4
        Jmin = 40
        Jmax = 70
        S1 = 15
        S2 = 25
        H1 = 101
        H2 = 202
        H3 = 303
        H4 = 404

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = awg.example.com:51820
        """
        XCTAssertThrowsError(try WireGuardConfigParser.parse(awg)) { err in
            XCTAssertEqual(err as? ProxyURLParseError, .unsupportedProtocol(name: "AmneziaWG"))
        }
    }

    func testProxyURLParserAcceptsConfDirectly() throws {
        let conf = """
        [Interface]
        PrivateKey = \(privKey)
        Address = 172.16.0.2/32

        [Peer]
        PublicKey = \(pubKey)
        Endpoint = 162.159.192.1:2408
        """
        let single = try ProxyURLParser.parse(conf)
        XCTAssertEqual(single.protocolType, .wireguard)
        XCTAssertEqual(single.host, "162.159.192.1")
    }

    // MARK: - Clash / Mihomo YAML

    func testParsesClashWireGuardNode() throws {
        let yaml = """
        proxies:
          - name: "WARP-新加坡"
            type: wireguard
            server: engage.cloudflareclient.com
            port: 2408
            ip: 172.16.0.2/32
            ipv6: 2606:4700:110:8a36::2/128
            private-key: "\(privKey)"
            public-key: "\(pubKey)"
            pre-shared-key: "\(pskKey)"
            reserved: [12, 34, 56]
            mtu: 1280
            udp: true
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(errors.isEmpty, "\(errors)")
        XCTAssertEqual(nodes.count, 1)
        let n = try XCTUnwrap(nodes.first)
        XCTAssertEqual(n.protocolType, .wireguard)
        XCTAssertEqual(n.name, "WARP-新加坡")
        XCTAssertEqual(n.host, "engage.cloudflareclient.com")
        XCTAssertEqual(n.port, 2408)
        XCTAssertEqual(n.password, privKey)
        XCTAssertEqual(n.parameters["publickey"], pubKey)
        XCTAssertEqual(n.parameters["presharedkey"], pskKey)
        XCTAssertEqual(n.parameters["address"], "172.16.0.2/32,2606:4700:110:8a36::2/128")
        XCTAssertEqual(n.parameters["reserved"], "12,34,56")
        XCTAssertEqual(n.parameters["mtu"], "1280")
    }

    func testClashAmneziaWGRejectedWithReadableError() throws {
        let yaml = """
        proxies:
          - name: "AWG-Node"
            type: wireguard
            server: 1.2.3.4
            port: 51820
            ip: 10.0.0.2
            private-key: "\(privKey)"
            public-key: "\(pubKey)"
            amnezia-wg-option:
              jc: 4
        """
        let (nodes, errors) = try ClashConfigParser.parse(yaml)
        XCTAssertTrue(nodes.isEmpty)
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].reason.contains("AmneziaWG"), errors[0].reason)
    }

    // MARK: - NodeEncoder round-trip

    func testWireGuardShareLinkRoundTripWithSpecialBase64CharsAndIPv6() throws {
        let original = Node(
            name: "🇯🇵 东京 WARP",
            protocolType: .wireguard,
            host: "2606:4700:d0::a29f:c001",
            port: 2408,
            password: keyWithSpecials,
            parameters: [
                "publickey": keyWithSpecials,
                "presharedkey": pskKey,
                "address": "172.16.0.2/32,2606:4700:110:8a36::2/128",
                "reserved": "1,2,3",
                "mtu": "1280",
                "keepalive": "25"
            ]
        )
        let link = try XCTUnwrap(NodeEncoder.shareLink(original))
        XCTAssertTrue(link.hasPrefix("wireguard://"), link)
        let reparsed = try ProxyURLParser.parse(link)
        XCTAssertEqual(reparsed.name, original.name)
        XCTAssertEqual(reparsed.protocolType, .wireguard)
        XCTAssertEqual(reparsed.host, original.host)
        XCTAssertEqual(reparsed.port, original.port)
        XCTAssertEqual(reparsed.password, original.password)
        XCTAssertEqual(reparsed.parameters, original.parameters)
        XCTAssertEqual(reparsed.identityFingerprint, original.identityFingerprint)
    }
}
