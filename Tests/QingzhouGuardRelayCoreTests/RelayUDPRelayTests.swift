import Darwin
import Foundation
import XCTest
@testable import QingzhouGuardRelayCore

final class RelayUDPRelayTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("relay-udp-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testSOCKS5UDPPacketEncodeDecodeRoundtripsAndRejectsInvalid() throws {
        var ipv4 = in_addr()
        XCTAssertEqual(inet_pton(AF_INET, "203.0.113.42", &ipv4), 1)
        let v4Packet = SOCKS5UDPPacket.encodeIPv4(ipv4, port: 443, payload: Data("quic".utf8))
        let decodedV4 = try XCTUnwrap(SOCKS5UDPPacket.decode(v4Packet))
        XCTAssertEqual(decodedV4.port, 443)
        XCTAssertEqual(decodedV4.payload, Data("quic".utf8))
        guard case .ipv4 = decodedV4.destination else {
            return XCTFail("expected ipv4")
        }
        XCTAssertEqual(decodedV4.destination.formattedHost, "203.0.113.42")

        // Domain ATYP=0x03
        let domain = "hy.example.com"
        var domPacket = Data([0x00, 0x00, 0x00, 0x03, UInt8(domain.utf8.count)])
        domPacket.append(contentsOf: domain.utf8)
        domPacket.append(contentsOf: [0x01, 0xBB]) // 443
        domPacket.append(Data("hello".utf8))
        let decodedDom = try XCTUnwrap(SOCKS5UDPPacket.decode(domPacket))
        XCTAssertEqual(decodedDom.destination, .domain(domain))
        XCTAssertEqual(decodedDom.port, 443)
        XCTAssertEqual(decodedDom.payload, Data("hello".utf8))

        // IPv6 ATYP=0x04
        var ipv6 = in6_addr()
        XCTAssertEqual(inet_pton(AF_INET6, "2001:db8::1", &ipv6), 1)
        let v6Packet = SOCKS5UDPPacket.encodeIPv6(ipv6, port: 8443, payload: Data([1, 2, 3]))
        let decodedV6 = try XCTUnwrap(SOCKS5UDPPacket.decode(v6Packet))
        XCTAssertEqual(decodedV6.port, 8443)
        XCTAssertEqual(decodedV6.payload, Data([1, 2, 3]))
        guard case .ipv6 = decodedV6.destination else {
            return XCTFail("expected ipv6")
        }
        XCTAssertEqual(decodedV6.destination.formattedHost, "2001:db8::1")

        // Reject FRAG != 0, bad RSV, port == 0, truncated header
        var frag = v4Packet
        frag[2] = 0x01
        XCTAssertNil(SOCKS5UDPPacket.decode(frag))

        var zeroPort = v4Packet
        zeroPort[8] = 0x00
        zeroPort[9] = 0x00
        XCTAssertNil(SOCKS5UDPPacket.decode(zeroPort))

        XCTAssertNil(SOCKS5UDPPacket.decode(Data([0x00, 0x00, 0x00, 0x01, 1, 2])))
    }

    func testUDPAssociateForwardsIPv4AndDomainDatagramsAndClosesWithControlSocket() throws {
        // 1. Start local UDP echo server on 127.0.0.1:0
        let (echoFD, echoPort) = try bindLoopbackUDP()
        defer { Darwin.close(echoFD) }
        let echoThread = Thread {
            var buf = [UInt8](repeating: 0, count: 4096)
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            for _ in 0..<8 {
                srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = buf.withUnsafeMutableBufferPointer { ptr in
                    withUnsafeMutablePointer(to: &src) { sptr in
                        sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.recvfrom(echoFD, ptr.baseAddress, ptr.count, 0, sap, &srcLen)
                        }
                    }
                }
                guard n > 0 else { break }
                var reply = Data("ECHO:".utf8)
                reply.append(contentsOf: buf[0..<n])
                reply.withUnsafeBytes { raw in
                    _ = withUnsafePointer(to: &src) { sptr in
                        sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.sendto(echoFD, raw.baseAddress, raw.count, 0, sap, srcLen)
                        }
                    }
                }
            }
        }
        echoThread.start()

        // 2. Start stub UDP DNS server resolving hy2.example.test -> 127.0.0.1
        let (dnsFD, dnsPort) = try bindLoopbackUDP()
        defer { Darwin.close(dnsFD) }
        let dnsThread = Thread {
            var buf = [UInt8](repeating: 0, count: 1500)
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buf.withUnsafeMutableBufferPointer { ptr in
                withUnsafeMutablePointer(to: &src) { sptr in
                    sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.recvfrom(dnsFD, ptr.baseAddress, ptr.count, 0, sap, &srcLen)
                    }
                }
            }
            guard n >= 12 else { return }
            let req = Data(buf[0..<n])
            let resp = Self.buildDNSAResponse(for: req, ipOctets: [127, 0, 0, 1])
            resp.withUnsafeBytes { raw in
                _ = withUnsafePointer(to: &src) { sptr in
                    sptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.sendto(dnsFD, raw.baseAddress, raw.count, 0, sap, srcLen)
                    }
                }
            }
        }
        dnsThread.start()

        // 3. Start RelayServer with stub DNS
        let creds = try XCTUnwrap(RelayAuthCredentials(
            forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
            control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
        ))
        let cfg = RelayConfig(
            port: 0,
            controlPort: 0,
            authFile: tempDir.appendingPathComponent("auth").path,
            logPath: tempDir.appendingPathComponent("relay.log").path,
            tzOrigPath: tempDir.appendingPathComponent("tz-orig").path
        )
        let relayDNS = RelayDNS(servers: [RelayDNS.Server(host: "127.0.0.1", port: dnsPort)], timeoutSeconds: 2)
        let server = RelayServer(
            config: cfg,
            creds: creds,
            logger: RelayLogger(logPath: cfg.logPath),
            dns: relayDNS,
            requirePhysicalInterface: false
        )
        let ports = try server.start()
        defer { server.stop() }

        // 4. Verify CMD=0x02 (BIND) is rejected with 0x07
        do {
            let bindFD = try connectLoopbackTCP(port: ports.forwardPort)
            defer { Darwin.close(bindFD) }
            let rep = try socks5Request(fd: bindFD, user: "fwd_u", pass: "fwd_p", cmd: 0x02)
            XCTAssertEqual(rep.rep, 0x07)
        }

        // 5. Perform CMD=0x03 (UDP ASSOCIATE)
        let ctrlFD = try connectLoopbackTCP(port: ports.forwardPort)
        var ctrlClosed = false
        defer { if !ctrlClosed { Darwin.close(ctrlFD) } }
        let assoc = try socks5Request(fd: ctrlFD, user: "fwd_u", pass: "fwd_p", cmd: 0x03)
        XCTAssertEqual(assoc.rep, 0x00)
        XCTAssertGreaterThan(assoc.boundPort, 0)

        let (clientUDP, _) = try bindLoopbackUDP()
        defer { Darwin.close(clientUDP) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(clientUDP, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // Send IPv4 UDP datagram via relay
        var dstAddr = in_addr()
        inet_pton(AF_INET, "127.0.0.1", &dstAddr)
        let v4Req = SOCKS5UDPPacket.encodeIPv4(dstAddr, port: echoPort, payload: Data("ping-v4".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: v4Req)
        let v4ReplyData = try recvUDP(fd: clientUDP)
        let v4Reply = try XCTUnwrap(SOCKS5UDPPacket.decode(v4ReplyData))
        XCTAssertEqual(v4Reply.port, echoPort)
        XCTAssertEqual(String(data: v4Reply.payload, encoding: .utf8), "ECHO:ping-v4")

        // Send domain-based UDP datagram via relay + RelayDNS
        let domain = "hy2.example.test"
        var domReq = Data([0x00, 0x00, 0x00, 0x03, UInt8(domain.utf8.count)])
        domReq.append(contentsOf: domain.utf8)
        domReq.append(UInt8(echoPort >> 8))
        domReq.append(UInt8(echoPort & 0xFF))
        domReq.append(Data("ping-dom".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: domReq)
        let domReplyData = try recvUDP(fd: clientUDP)
        let domReply = try XCTUnwrap(SOCKS5UDPPacket.decode(domReplyData))
        XCTAssertEqual(domReply.port, echoPort)
        XCTAssertEqual(String(data: domReply.payload, encoding: .utf8), "ECHO:ping-dom")

        // Closing TCP control socket tears down UDP relay
        Darwin.close(ctrlFD)
        ctrlClosed = true
        Thread.sleep(forTimeInterval: 0.15)
        try? sendUDP(fd: clientUDP, port: assoc.boundPort, data: v4Req)
        var shortTV = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(clientUDP, SOL_SOCKET, SO_RCVTIMEO, &shortTV, socklen_t(MemoryLayout<timeval>.size))
        var buf = [UInt8](repeating: 0, count: 64)
        let afterClose = Darwin.recv(clientUDP, &buf, buf.count, 0)
        XCTAssertLessThan(afterClose, 0)
    }

    func testUDPAssociateDropsUnspecifiedIPv4DestinationAndLogs() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("udp-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (echoFD, echoPort) = try bindLoopbackUDP()
        defer { Darwin.close(echoFD) }
        let echoThread = Thread {
            var buf = [UInt8](repeating: 0, count: 2048)
            var peer = sockaddr_storage()
            var peerLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = withUnsafeMutablePointer(to: &peer) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.recvfrom(echoFD, &buf, buf.count, 0, sap, &peerLen)
                }
            }
            if n > 0 {
                let reply = Data("ECHO:".utf8) + Data(buf[0..<n])
                reply.withUnsafeBytes { raw in
                    _ = withUnsafePointer(to: &peer) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.sendto(echoFD, raw.baseAddress, raw.count, 0, sap, peerLen)
                        }
                    }
                }
            }
        }
        echoThread.start()

        let creds = try XCTUnwrap(RelayAuthCredentials(
            forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
            control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
        ))
        let logPath = tempDir.appendingPathComponent("relay.log").path
        let cfg = RelayConfig(
            port: 0,
            controlPort: 0,
            authFile: tempDir.appendingPathComponent("auth").path,
            logPath: logPath,
            tzOrigPath: tempDir.appendingPathComponent("tz-orig").path
        )
        let server = RelayServer(
            config: cfg,
            creds: creds,
            logger: RelayLogger(logPath: logPath),
            dns: RelayDNS(servers: [RelayDNS.Server(host: "127.0.0.1", port: 53)], timeoutSeconds: 1),
            requirePhysicalInterface: false
        )
        let ports = try server.start()
        defer { server.stop() }

        let ctrlFD = try connectLoopbackTCP(port: ports.forwardPort)
        defer { Darwin.close(ctrlFD) }
        let assoc = try socks5Request(fd: ctrlFD, user: "fwd_u", pass: "fwd_p", cmd: 0x03)
        XCTAssertEqual(assoc.rep, 0x00)

        let (clientUDP, _) = try bindLoopbackUDP()
        defer { Darwin.close(clientUDP) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(clientUDP, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // 1. Send packet targeting 0.0.0.0:443 (should be dropped and logged)
        let bogusReq = SOCKS5UDPPacket.encodeIPv4(in_addr(s_addr: 0), port: 443, payload: Data("bad".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: bogusReq)

        // 2. Follow with a valid loopback target so we prove session stays healthy and relay queue drained
        var dstAddr = in_addr()
        inet_pton(AF_INET, "127.0.0.1", &dstAddr)
        let validReq = SOCKS5UDPPacket.encodeIPv4(dstAddr, port: echoPort, payload: Data("ok".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: validReq)
        let replyData = try recvUDP(fd: clientUDP)
        let reply = try XCTUnwrap(SOCKS5UDPPacket.decode(replyData))
        XCTAssertEqual(String(data: reply.payload, encoding: .utf8), "ECHO:ok")

        let logText = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(logText.contains("0.0.0.0:443"), "Expected relay log to record dropped 0.0.0.0:443 UDP packet, got:\n\(logText)")
    }

    func testUDPAssociateForwardsToMultipleDistinctEndpointsThroughConnectedSockets() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("udp-multi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func startEcho(prefix: String) throws -> (fd: Int32, port: UInt16) {
            let (fd, port) = try bindLoopbackUDP()
            let t = Thread {
                var buf = [UInt8](repeating: 0, count: 2048)
                var peer = sockaddr_storage()
                var peerLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let n = withUnsafeMutablePointer(to: &peer) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                        Darwin.recvfrom(fd, &buf, buf.count, 0, sap, &peerLen)
                    }
                }
                if n > 0 {
                    let reply = Data(prefix.utf8) + Data(buf[0..<n])
                    reply.withUnsafeBytes { raw in
                        _ = withUnsafePointer(to: &peer) { ptr in
                            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sap, peerLen)
                            }
                        }
                    }
                }
            }
            t.start()
            return (fd, port)
        }

        let echoA = try startEcho(prefix: "A:")
        defer { Darwin.close(echoA.fd) }
        let echoB = try startEcho(prefix: "B:")
        defer { Darwin.close(echoB.fd) }

        let creds = try XCTUnwrap(RelayAuthCredentials(
            forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
            control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
        ))
        let cfg = RelayConfig(
            port: 0,
            controlPort: 0,
            authFile: tempDir.appendingPathComponent("auth").path,
            logPath: tempDir.appendingPathComponent("relay.log").path,
            tzOrigPath: tempDir.appendingPathComponent("tz-orig").path
        )
        let server = RelayServer(
            config: cfg,
            creds: creds,
            logger: RelayLogger(logPath: cfg.logPath),
            dns: RelayDNS(servers: [RelayDNS.Server(host: "127.0.0.1", port: 53)], timeoutSeconds: 1),
            requirePhysicalInterface: false
        )
        let ports = try server.start()
        defer { server.stop() }

        let ctrlFD = try connectLoopbackTCP(port: ports.forwardPort)
        defer { Darwin.close(ctrlFD) }
        let assoc = try socks5Request(fd: ctrlFD, user: "fwd_u", pass: "fwd_p", cmd: 0x03)
        XCTAssertEqual(assoc.rep, 0x00)

        let (clientUDP, _) = try bindLoopbackUDP()
        defer { Darwin.close(clientUDP) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(clientUDP, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dstAddr = in_addr()
        inet_pton(AF_INET, "127.0.0.1", &dstAddr)

        let reqA = SOCKS5UDPPacket.encodeIPv4(dstAddr, port: echoA.port, payload: Data("one".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: reqA)
        let replyA = try XCTUnwrap(SOCKS5UDPPacket.decode(try recvUDP(fd: clientUDP)))
        XCTAssertEqual(replyA.port, echoA.port)
        XCTAssertEqual(String(data: replyA.payload, encoding: .utf8), "A:one")

        let reqB = SOCKS5UDPPacket.encodeIPv4(dstAddr, port: echoB.port, payload: Data("two".utf8))
        try sendUDP(fd: clientUDP, port: assoc.boundPort, data: reqB)
        let replyB = try XCTUnwrap(SOCKS5UDPPacket.decode(try recvUDP(fd: clientUDP)))
        XCTAssertEqual(replyB.port, echoB.port)
        XCTAssertEqual(String(data: replyB.payload, encoding: .utf8), "B:two")
    }

    // MARK: - Helpers

    private func bindLoopbackUDP() throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.bind(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(rc, 0)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.getsockname(fd, sap, &len)
            }
        }
        return (fd, UInt16(bigEndian: bound.sin_port))
    }

    private func connectLoopbackTCP(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.connect(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(rc, 0)
        return fd
    }

    private func socks5Request(fd: Int32, user: String, pass: String, cmd: UInt8) throws -> (rep: UInt8, boundPort: UInt16) {
        try sendAllTCP(fd, [0x05, 0x01, 0x02])
        let greet = try recvExactTCP(fd, count: 2)
        XCTAssertEqual(greet, [0x05, 0x02])

        var auth: [UInt8] = [0x01, UInt8(user.utf8.count)]
        auth.append(contentsOf: user.utf8)
        auth.append(UInt8(pass.utf8.count))
        auth.append(contentsOf: pass.utf8)
        try sendAllTCP(fd, auth)
        let authRep = try recvExactTCP(fd, count: 2)
        XCTAssertEqual(authRep, [0x01, 0x00])

        try sendAllTCP(fd, [0x05, cmd, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
        let rep = try recvExactTCP(fd, count: 10)
        let port = UInt16(rep[8]) << 8 | UInt16(rep[9])
        return (rep[1], port)
    }

    private func sendAllTCP(_ fd: Int32, _ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { raw in
                Darwin.send(fd, raw.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
            }
            if n <= 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            sent += n
        }
    }

    private func recvExactTCP(_ fd: Int32, count: Int) throws -> [UInt8] {
        var out = [UInt8]()
        var buf = [UInt8](repeating: 0, count: count)
        while out.count < count {
            let n = Darwin.recv(fd, &buf, count - out.count, 0)
            if n <= 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private func sendUDP(fd: Int32, port: UInt16, data: Data) throws {
        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        dst.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let n = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &dst) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        XCTAssertEqual(n, data.count)
    }

    private func recvUDP(fd: Int32) throws -> Data {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        XCTAssertGreaterThan(n, 0)
        return Data(buf[0..<n])
    }

    private static func buildDNSAResponse(for query: Data, ipOctets: [UInt8]) -> Data {
        var resp = Data(query.prefix(12))
        resp[2] = 0x81
        resp[3] = 0x80
        resp[6] = 0x00
        resp[7] = 0x01
        resp.append(query.dropFirst(12))
        resp.append(contentsOf: [0xC0, 0x0C])
        resp.append(contentsOf: [0x00, 0x01, 0x00, 0x01])
        resp.append(contentsOf: [0x00, 0x00, 0x00, 0x3C])
        resp.append(contentsOf: [0x00, 0x04])
        resp.append(contentsOf: ipOctets)
        return resp
    }
}
