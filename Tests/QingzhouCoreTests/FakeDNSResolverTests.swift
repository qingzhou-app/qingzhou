import XCTest
@testable import QingzhouCore

final class FakeDNSResolverTests: XCTestCase {

    // header: id, flags(0x8180 响应), qd=1, an=..., ns=0, ar=0
    private func header(answers: Int) -> [UInt8] {
        [0x12, 0x34, 0x81, 0x80, 0x00, 0x01,
         UInt8(answers >> 8), UInt8(answers & 0xFF), 0x00, 0x00, 0x00, 0x00]
    }
    // qname www.google.com + qtype A + qclass IN
    private let question: [UInt8] = [
        3,119,119,119, 6,103,111,111,103,108,101, 3,99,111,109, 0,
        0x00,0x01, 0x00,0x01
    ]
    // 一条 A 记录 answer（name 用压缩指针指向 qname）
    private func aRecord(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> [UInt8] {
        [0xC0,0x0C, 0x00,0x01, 0x00,0x01, 0x00,0x00,0x01,0x2C, 0x00,0x04, a,b,c,d]
    }
    // 一条 AAAA 记录（type 28, rdlength 16）
    private func aaaaRecord(_ v6: [UInt8]) -> [UInt8] {
        [0xC0,0x0C, 0x00,0x1C, 0x00,0x01, 0x00,0x00,0x01,0x2C, 0x00,0x10] + v6
    }

    func testParsesSingleARecord() {
        let bytes = header(answers: 1) + question + aRecord(198,18,11,144)
        let r = FakeDNSResolver.parseResponse(bytes)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.ip, "198.18.11.144")
        XCTAssertEqual(r.first?.domain, "www.google.com")
    }

    func testParsesMultipleARecords() {
        let bytes = header(answers: 2) + question + aRecord(198,18,0,1) + aRecord(198,18,0,2)
        let r = FakeDNSResolver.parseResponse(bytes)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(Set(r.map(\.ip)), ["198.18.0.1", "198.18.0.2"])
        XCTAssertTrue(r.allSatisfy { $0.domain == "www.google.com" })
    }

    func testSkipsNonARecord() {
        // 一条 CNAME（type 5, rdlength 2）应被跳过，不产出 IP
        let cname: [UInt8] = [0xC0,0x0C, 0x00,0x05, 0x00,0x01, 0x00,0x00,0x01,0x2C, 0x00,0x02, 0xC0,0x0C]
        let bytes = header(answers: 1) + question + cname
        XCTAssertTrue(FakeDNSResolver.parseResponse(bytes).isEmpty)
    }

    func testMalformedReturnsEmpty() {
        XCTAssertTrue(FakeDNSResolver.parseResponse([0x00, 0x01]).isEmpty)       // 太短
        XCTAssertTrue(FakeDNSResolver.parseResponse([]).isEmpty)
        XCTAssertTrue(FakeDNSResolver.parseResponse(header(answers: 0)).isEmpty) // 没 question
    }

    func testExtractsMappingFromFullIPPacket() {
        // IPv4 头(20)：0x45=IPv4/IHL5，protocol=17(UDP)，src IP 8.8.8.8
        let ip: [UInt8] = [0x45,0x00, 0x00,0x00, 0x00,0x00, 0x00,0x00, 0x40, 17, 0x00,0x00,
                           8,8,8,8, 10,0,10,1]
        let udp: [UInt8] = [0x00,0x35, 0xC0,0x00, 0x00,0x00, 0x00,0x00]  // 源端口 53
        let packet = ip + udp + header(answers: 1) + question + aRecord(198,18,11,144)
        let maps = FakeDNSResolver.mappingsFromIPPacket(packet)
        XCTAssertEqual(maps.first?.ip, "198.18.11.144")
        XCTAssertEqual(maps.first?.domain, "www.google.com")
        // 源端口不是 53（比如 443）→ 不是 DNS 响应，返回空
        var notDNS = packet; notDNS[20] = 0x01; notDNS[21] = 0xBB
        XCTAssertTrue(FakeDNSResolver.mappingsFromIPPacket(notDNS).isEmpty)
    }

    func testParsesAAAARecordAsCompressedIPv6() {
        let fc00_11: [UInt8] = [0xfc,0x00, 0,0, 0,0, 0,0, 0,0, 0,0, 0,0, 0x00,0x11]
        let bytes = header(answers: 1) + question + aaaaRecord(fc00_11)
        let r = FakeDNSResolver.parseResponse(bytes)
        XCTAssertEqual(r.first?.ip, "fc00::11", "假 IPv6 要压缩成和 xray access log 一致的形式")
        XCTAssertEqual(r.first?.domain, "www.google.com")
    }

    func testFormatIPv6MatchesGoStyle() {
        XCTAssertEqual(FakeDNSResolver.formatIPv6([0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]), "::1")
        XCTAssertEqual(FakeDNSResolver.formatIPv6([0xfc,0,0,1,0,0,0,0,0,0,0,0,0,0,0,2]), "fc00:1::2")
        XCTAssertEqual(FakeDNSResolver.formatIPv6([0x20,1,0x0d,0xb8,0,0,0,0,0,0,0,0,0,0,0,1]), "2001:db8::1")
    }

    func testExtractsMappingFromIPv6UDP53Packet() {
        // IPv6 固定头(40)：version=6 (0x60), nextHeader=17 (UDP) at byte 6
        var ipv6 = [UInt8](repeating: 0, count: 40)
        ipv6[0] = 0x60
        ipv6[6] = 17
        let udp: [UInt8] = [0x00, 0x35, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00] // srcPort=53
        let fc00_22: [UInt8] = [0xfc, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x22]
        let packet = ipv6 + udp + header(answers: 1) + question + aaaaRecord(fc00_22)
        let maps = FakeDNSResolver.mappingsFromIPPacket(packet)
        XCTAssertEqual(maps.count, 1)
        XCTAssertEqual(maps.first?.ip, "fc00::22")
        XCTAssertEqual(maps.first?.domain, "www.google.com")

        // Next Header != 17 (例如 TCP=6) → 忽略
        var tcpV6 = packet
        tcpV6[6] = 6
        XCTAssertTrue(FakeDNSResolver.mappingsFromIPPacket(tcpV6).isEmpty)
    }
}
