import Darwin
import Foundation
import os
import XCTest
import QingzhouCore
@testable import QingzhouGuardRelayCore
@testable import XrayConfig
@testable import XrayCore

final class Hysteria2GuardRelayE2ETests: XCTestCase {
    /// 真实集成验证：XrayCore 运行 hysteria2 outbound + dialerProxy="relay" 时，
    /// 会向 RelayServer 发起 RFC 1928 CMD=0x03 (UDP ASSOCIATE) 并经由 RelayServer 把 QUIC 包发到目标 UDP 端口。
    /// 测完同时经本地 UDP 代理回 real hy2-in 完成握手，避免黑洞端口卡住 xray 全局 `hysteria.manager` 锁影响后续用例。
    func testHysteria2OutboundDialsThroughRelayServerUDPAssociate() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("hy2-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (certPath, keyPath, pinHex) = try generateSelfSignedCert(in: tempDir)
        let httpServer = try LoopbackHTTP200Server()
        defer { httpServer.stop() }
        let upstreamSocks = try LoopbackSOCKS5HTTP200Server()
        defer { upstreamSocks.stop() }

        let freePorts = try XrayCore.getFreePorts(2)
        let socksPort = freePorts[0]
        let hy2InPort = freePorts[1]

        // Local UDP bridge on sinkFD <-> 127.0.0.1:hy2InPort so we observe raw QUIC Initial arrival
        // on sinkFD while still completing a real QUIC handshake in milliseconds.
        let sinkFD = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(sinkFD, 0)
        defer { Darwin.close(sinkFD) }
        let upstreamFD = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(upstreamFD, 0)
        defer { Darwin.close(upstreamFD) }

        var sinkAddr = sockaddr_in()
        sinkAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sinkAddr.sin_family = sa_family_t(AF_INET)
        sinkAddr.sin_port = 0
        sinkAddr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRC = withUnsafePointer(to: &sinkAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.bind(sinkFD, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.getsockname(sinkFD, sap, &boundLen)
            }
        }
        let sinkPort = Int(UInt16(bigEndian: bound.sin_port))

        var hy2DestBuf = sockaddr_in()
        hy2DestBuf.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        hy2DestBuf.sin_family = sa_family_t(AF_INET)
        hy2DestBuf.sin_port = UInt16(hy2InPort).bigEndian
        hy2DestBuf.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let hy2Dest = hy2DestBuf

        let logPath = tempDir.appendingPathComponent("relay.log").path
        let creds = try XCTUnwrap(RelayAuthCredentials(
            forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
            control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
        ))
        let relayCfg = RelayConfig(
            port: 0,
            controlPort: 0,
            authFile: tempDir.appendingPathComponent("auth").path,
            logPath: logPath,
            tzOrigPath: tempDir.appendingPathComponent("tz").path
        )
        let relayServer = RelayServer(
            config: relayCfg,
            creds: creds,
            logger: RelayLogger(logPath: logPath),
            requirePhysicalInterface: false
        )
        let relayPorts = try relayServer.start()
        defer { relayServer.stop() }

        let receivedCount = OSAllocatedUnfairLock(initialState: 0)
        let lastPeer = OSAllocatedUnfairLock<sockaddr_in?>(initialState: nil)
        let stopBridge = OSAllocatedUnfairLock(initialState: false)
        defer { stopBridge.withLock { $0 = true } }

        let c2sThread = Thread {
            var buf = [UInt8](repeating: 0, count: 65535)
            while !stopBridge.withLock({ $0 }) {
                var src = sockaddr_in()
                var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = buf.withUnsafeMutableBufferPointer { p in
                    withUnsafeMutablePointer(to: &src) { sp in
                        sp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.recvfrom(sinkFD, p.baseAddress, p.count, 0, sap, &srcLen)
                        }
                    }
                }
                if n <= 0 { break }
                let capturedSrc = src
                receivedCount.withLock { $0 += 1 }
                lastPeer.withLock { $0 = capturedSrc }
                var dst = hy2Dest
                _ = buf.withUnsafeBytes { raw in
                    withUnsafePointer(to: &dst) { dp in
                        dp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.sendto(upstreamFD, raw.baseAddress, n, 0, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
        let s2cThread = Thread {
            var buf = [UInt8](repeating: 0, count: 65535)
            while !stopBridge.withLock({ $0 }) {
                let n = buf.withUnsafeMutableBufferPointer { p in
                    Darwin.recv(upstreamFD, p.baseAddress, p.count, 0)
                }
                if n <= 0 { break }
                guard var peer = lastPeer.withLock({ $0 }) else { continue }
                _ = buf.withUnsafeBytes { raw in
                    withUnsafePointer(to: &peer) { dp in
                        dp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                            Darwin.sendto(sinkFD, raw.baseAddress, n, 0, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
        c2sThread.start()
        s2cThread.start()

        let cfgObj: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [
                [
                    "tag": "socks-in",
                    "protocol": "socks",
                    "listen": "127.0.0.1",
                    "port": socksPort,
                    "settings": ["auth": "noauth", "udp": false]
                ],
                [
                    "tag": "hy2-in",
                    "protocol": "hysteria",
                    "listen": "127.0.0.1",
                    "port": hy2InPort,
                    "settings": ["version": 2, "clients": [["auth": "pw"]]],
                    "streamSettings": [
                        "network": "hysteria",
                        "security": "tls",
                        "tlsSettings": [
                            "alpn": ["h3"],
                            "certificates": [["certificateFile": certPath, "keyFile": keyPath]]
                        ],
                        "hysteriaSettings": ["version": 2]
                    ]
                ]
            ],
            "outbounds": [
                [
                    "tag": "hy2",
                    "protocol": "hysteria",
                    "settings": ["version": 2, "address": "127.0.0.1", "port": sinkPort],
                    "streamSettings": [
                        "network": "hysteria",
                        "security": "tls",
                        "tlsSettings": ["serverName": "hy.example.com", "alpn": ["h3"], "pinnedPeerCertSha256": pinHex],
                        "hysteriaSettings": ["version": 2, "auth": "pw"],
                        "sockopt": ["dialerProxy": "relay"]
                    ]
                ],
                [
                    "tag": "direct",
                    "protocol": "socks",
                    "settings": ["servers": [[
                        "address": "127.0.0.1",
                        "port": Int(upstreamSocks.port)
                    ]]]
                ],
                [
                    "tag": "relay",
                    "protocol": "socks",
                    "settings": ["servers": [[
                        "address": "127.0.0.1",
                        "port": Int(relayPorts.forwardPort),
                        "users": [["user": "fwd_u", "pass": "fwd_p"]]
                    ]]]
                ]
            ],
            "routing": [
                "domainStrategy": "AsIs",
                "rules": [
                    ["type": "field", "inboundTag": ["socks-in"], "outboundTag": "hy2"],
                    ["type": "field", "inboundTag": ["hy2-in"], "outboundTag": "direct"]
                ]
            ]
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfgObj)
        let cfgJSON = try XCTUnwrap(String(data: cfgData, encoding: .utf8))

        let delay = try XrayCore.ping(
            configJSON: cfgJSON,
            socksPort: socksPort,
            url: "http://127.0.0.1:\(httpServer.port)/healthz",
            timeoutSeconds: 5
        )
        XCTAssertGreaterThanOrEqual(delay, 0)
        XCTAssertGreaterThan(receivedCount.withLock { $0 }, 0,
                             "xray hysteria outbound 应经 RelayServer UDP ASSOCIATE 发出 QUIC Initial 包")
        let logText = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(logText.contains("UDP ASSOCIATE"), "Relay 日志应记录 UDP ASSOCIATE：\n\(logText)")
    }

    // MARK: - 真实 Hysteria2 QUIC 握手 + HTTP 端到端实验（含 RelayServer UDP ASSOCIATE 双向转发）

    func testHysteria2RealHandshakeDirectWithoutSyntheticQuicParams() throws {
        try runRealHysteria2Handshake(includeQuicParams: false, viaRelay: false)
    }

    func testHysteria2RealHandshakeWithBrutalThroughRelayServer() throws {
        try runRealHysteria2Handshake(
            includeQuicParams: false,
            viaRelay: true,
            extraQuicParams: [
                "brutalUp": "1000 mbps",
                "brutalDown": "1000 mbps",
            ]
        )
    }

    func testHysteria2RealHandshakeBidirectionalThroughRelayServer() throws {
        try runRealHysteria2Handshake(includeQuicParams: false, viaRelay: true, address: "127.0.0.1")
    }

    func testHysteria2RealHandshakeDomainAddressThroughRelayServer() throws {
        let stubDNS = try LoopbackUDPStubDNS { query, txid in
            [LoopbackUDPStubDNS.buildAResponse(for: query, txid: txid, ipOctets: [127, 0, 0, 1])]
        }
        defer { stubDNS.stop() }
        let customDNS = RelayDNS(servers: [RelayDNS.Server(host: "127.0.0.1", port: stubDNS.port)])
        try runRealHysteria2Handshake(includeQuicParams: false, viaRelay: true, address: "hy.example.com", dns: customDNS)
    }

    /// 回归验证：SplitExitPlan 在配置了 `relay`（`dialerProxy="relay"`）且跳板是带 `mport` / `hopInterval=5`
    /// 的 Hysteria2 节点时，会剥离 `udpHop`；即使连续运行超过 `hopInterval`（6 秒），xray 也不会把目标地址
    /// 篡改成 `0.0.0.0:<port>`，首尾请求均可通过 RelayServer 正常返回 200 OK。
    func testSplitExitPlanHysteria2WithMportThroughRelayServerStaysAliveAcrossHopInterval() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("hy2-split-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (certPath, keyPath, pinHex) = try generateSelfSignedCert(in: tempDir)
        let httpServer = try LoopbackHTTP200Server()
        defer { httpServer.stop() }
        // Xray 26's freedom outbound blackholes 127.0.0.1 targets on loopback; use two real byte-exact
        // SOCKS5 TCP relay servers so hy2-in -> direct -> exitSocks -> httpServer stays pure loopback.
        let hopEgressSocks = try LoopbackSOCKS5RelayServer()
        defer { hopEgressSocks.stop() }
        let exitSocks = try LoopbackSOCKS5RelayServer()
        defer { exitSocks.stop() }

        let stubDNS = try LoopbackUDPStubDNS { query, txid in
            [LoopbackUDPStubDNS.buildAResponse(for: query, txid: txid, ipOctets: [127, 0, 0, 1])]
        }
        defer { stubDNS.stop() }
        let customDNS = RelayDNS(servers: [RelayDNS.Server(host: "127.0.0.1", port: stubDNS.port)])

        let logPath = tempDir.appendingPathComponent("relay.log").path
        let creds = try XCTUnwrap(RelayAuthCredentials(
            forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
            control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
        ))
        let relayCfg = RelayConfig(
            port: 0,
            controlPort: 0,
            authFile: tempDir.appendingPathComponent("auth").path,
            logPath: logPath,
            tzOrigPath: tempDir.appendingPathComponent("tz").path
        )
        let relayServer = RelayServer(
            config: relayCfg,
            creds: creds,
            logger: RelayLogger(logPath: logPath),
            dns: customDNS,
            requirePhysicalInterface: false
        )
        let relayForwardPort = try relayServer.start().forwardPort
        defer { relayServer.stop() }

        let ports = try XrayCore.getFreePorts(2)
        let socksPort = ports[0]
        let hy2Port = ports[1]

        let exitNode = Node(
            name: "ExitSOCKS",
            protocolType: .socks5,
            host: "127.0.0.1",
            port: Int(exitSocks.port),
            password: nil
        )
        let hopNode = Node(
            name: "HY2-Hop",
            protocolType: .hysteria2,
            host: "hy.example.com",
            port: hy2Port,
            password: "pw",
            parameters: [
                "sni": "hy.example.com",
                "pinSHA256": pinHex,
                "mport": "20000-30000",
                "hopInterval": "5",
                "up": "1000",
                "down": "1000"
            ]
        )

        let plan = SplitExitPlan(
            exitNode: exitNode,
            hopNode: hopNode,
            relay: SplitExitPlan.RelayEndpoint(port: relayForwardPort, username: "fwd_u", password: "fwd_p")
        )
        // Only keep the exit/hop/relay outbounds built by SplitExitPlan and attach socks-in + hy2-in test harness.
        let planOutbounds = try plan.outbounds().filter { tagOb in
            let tag = tagOb["tag"] as? String
            return tag == SplitExitPlan.Tag.exit || tag == SplitExitPlan.Tag.hop || tag == SplitExitPlan.Tag.relay
        }
        let directOutbound: [String: Any] = [
            "tag": "direct",
            "protocol": "socks",
            "settings": ["servers": [[
                "address": "127.0.0.1",
                "port": Int(hopEgressSocks.port)
            ]]]
        ]

        let cfgObj: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [
                [
                    "tag": "socks-in",
                    "protocol": "socks",
                    "listen": "127.0.0.1",
                    "port": socksPort,
                    "settings": ["auth": "noauth", "udp": false]
                ],
                [
                    "tag": "hy2-in",
                    "protocol": "hysteria",
                    "listen": "127.0.0.1",
                    "port": hy2Port,
                    "settings": ["version": 2, "clients": [["auth": "pw"]]],
                    "streamSettings": [
                        "network": "hysteria",
                        "security": "tls",
                        "tlsSettings": [
                            "alpn": ["h3"],
                            "certificates": [["certificateFile": certPath, "keyFile": keyPath]]
                        ],
                        "hysteriaSettings": ["version": 2]
                    ]
                ]
            ],
            "outbounds": planOutbounds + [directOutbound],
            "routing": [
                "domainStrategy": "AsIs",
                "rules": [
                    ["type": "field", "inboundTag": ["socks-in"], "outboundTag": SplitExitPlan.Tag.exit],
                    ["type": "field", "inboundTag": ["hy2-in"], "outboundTag": "direct"]
                ]
            ]
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfgObj)
        let cfgJSON = try XCTUnwrap(String(data: cfgData, encoding: .utf8))

        try XrayCore.run(configJSON: cfgJSON, geoDir: "")
        defer { _ = XrayCore.stop() }

        func httpViaSocks(_ label: String) throws {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            XCTAssertGreaterThanOrEqual(fd, 0)
            defer { Darwin.close(fd) }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(socksPort).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let rc = withUnsafePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                    Darwin.connect(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            XCTAssertEqual(rc, 0, "\(label) connect socks failed")
            let greeting: [UInt8] = [0x05, 0x01, 0x00]
            _ = greeting.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, 3, 0) }
            var gReply = [UInt8](repeating: 0, count: 2)
            XCTAssertEqual(Darwin.recv(fd, &gReply, 2, 0), 2)
            let pBE = httpServer.port.bigEndian
            let reqBytes: [UInt8] = [0x05, 0x01, 0x00, 0x01, 127, 0, 0, 1, UInt8(pBE & 0xFF), UInt8(pBE >> 8)]
            _ = reqBytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, reqBytes.count, 0) }
            var cReply = [UInt8](repeating: 0, count: 10)
            XCTAssertEqual(Darwin.recv(fd, &cReply, 10, 0), 10)
            XCTAssertEqual(cReply[1], 0x00, "\(label) SOCKS CONNECT reply error")
            let httpReq = Array("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
            _ = httpReq.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, httpReq.count, 0) }
            var resp = [UInt8](repeating: 0, count: 512)
            let n = Darwin.recv(fd, &resp, resp.count, 0)
            let respStr = n > 0 ? String(bytes: resp.prefix(n), encoding: .utf8) ?? "" : ""
            XCTAssertTrue(respStr.contains("200 OK"), "\(label) expected 200 OK, got: \(respStr)")
        }

        try httpViaSocks("initial")
        Thread.sleep(forTimeInterval: 6.0)
        try httpViaSocks("after-hop-interval")

        let logText = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(logText.contains("UDP ASSOCIATE"), "Relay 日志应记录 UDP ASSOCIATE：\n\(logText)")
        XCTAssertFalse(logText.contains("0.0.0.0:"), "剥离 udpHop 后中继不应收到目标为 0.0.0.0 的 UDP 包：\n\(logText)")
    }

    private func generateSelfSignedCert(in tempDir: URL) throws -> (certPath: String, keyPath: String, pinHex: String) {
        let certPath = tempDir.appendingPathComponent("cert.pem").path
        let keyPath = tempDir.appendingPathComponent("key.pem").path
        let derPath = tempDir.appendingPathComponent("cert.der").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        gen.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyPath, "-out", certPath,
            "-days", "1", "-subj", "/CN=hy.example.com"
        ]
        try gen.run()
        gen.waitUntilExit()
        XCTAssertEqual(gen.terminationStatus, 0)

        let toDer = Process()
        toDer.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        toDer.arguments = ["x509", "-in", certPath, "-outform", "DER", "-out", derPath]
        try toDer.run()
        toDer.waitUntilExit()
        XCTAssertEqual(toDer.terminationStatus, 0)

        let derData = try Data(contentsOf: URL(fileURLWithPath: derPath))
        let pinProc = Process()
        pinProc.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        pinProc.arguments = ["-a", "256", derPath]
        let pinPipe = Pipe()
        pinProc.standardOutput = pinPipe
        try pinProc.run()
        pinProc.waitUntilExit()
        let pinOut = String(data: pinPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let pinHex = pinOut.split(separator: " ").first.map(String.init) ?? ""
        XCTAssertEqual(pinHex.count, 64, "unexpected sha256 pin from \(derData.count) DER bytes: \(pinOut)")
        return (certPath, keyPath, pinHex)
    }

    private func runRealHysteria2Handshake(
        includeQuicParams: Bool,
        viaRelay: Bool,
        address: String = "127.0.0.1",
        dns: RelayDNS = RelayDNS(),
        usePortAsUdpHop: Bool = false,
        extraQuicParams: [String: Any] = [:]
    ) throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("hy2-real-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let certPath = tempDir.appendingPathComponent("cert.pem").path
        let keyPath = tempDir.appendingPathComponent("key.pem").path
        let derPath = tempDir.appendingPathComponent("cert.der").path
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        gen.arguments = [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyPath, "-out", certPath,
            "-days", "1", "-subj", "/CN=hy.example.com"
        ]
        try gen.run()
        gen.waitUntilExit()
        XCTAssertEqual(gen.terminationStatus, 0)

        let toDer = Process()
        toDer.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        toDer.arguments = ["x509", "-in", certPath, "-outform", "DER", "-out", derPath]
        try toDer.run()
        toDer.waitUntilExit()
        XCTAssertEqual(toDer.terminationStatus, 0)

        let derData = try Data(contentsOf: URL(fileURLWithPath: derPath))
        let pinProc = Process()
        pinProc.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        pinProc.arguments = ["-a", "256", derPath]
        let pinPipe = Pipe()
        pinProc.standardOutput = pinPipe
        try pinProc.run()
        pinProc.waitUntilExit()
        let pinOut = String(data: pinPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let pinHex = pinOut.split(separator: " ").first.map(String.init) ?? ""
        XCTAssertEqual(pinHex.count, 64, "unexpected sha256 pin from \(derData.count) DER bytes: \(pinOut)")

        let httpServer = try LoopbackHTTP200Server()
        defer { httpServer.stop() }
        let upstreamSocks = try LoopbackSOCKS5HTTP200Server()
        defer { upstreamSocks.stop() }

        var relayServer: RelayServer?
        var relayForwardPort: UInt16 = 0
        let logPath = tempDir.appendingPathComponent("relay.log").path
        if viaRelay {
            let creds = try XCTUnwrap(RelayAuthCredentials(
                forwarding: CredentialPair(user: "fwd_u", pass: "fwd_p"),
                control: CredentialPair(user: "ctrl_u", pass: "ctrl_p")
            ))
            let relayCfg = RelayConfig(
                port: 0,
                controlPort: 0,
                authFile: tempDir.appendingPathComponent("auth").path,
                logPath: logPath,
                tzOrigPath: tempDir.appendingPathComponent("tz").path
            )
            let rs = RelayServer(
                config: relayCfg,
                creds: creds,
                logger: RelayLogger(logPath: logPath),
                dns: dns,
                requirePhysicalInterface: false
            )
            relayForwardPort = try rs.start().forwardPort
            relayServer = rs
        }
        defer { relayServer?.stop() }

        let ports = try XrayCore.getFreePorts(2)
        let socksPort = ports[0]
        let hy2Port = ports[1]

        var streamSettings: [String: Any] = [
            "network": "hysteria",
            "security": "tls",
            "tlsSettings": ["serverName": "hy.example.com", "alpn": ["h3"], "pinnedPeerCertSha256": pinHex],
            "hysteriaSettings": ["version": 2, "auth": "pw"]
        ]
        if includeQuicParams || !extraQuicParams.isEmpty || usePortAsUdpHop {
            var qp = extraQuicParams
            if usePortAsUdpHop {
                qp["udpHop"] = ["ports": "\(hy2Port)"]
            }
            if includeQuicParams {
                qp["keepAlivePeriod"] = 15
                qp["maxIdleTimeout"] = 120
            }
            streamSettings["finalmask"] = [
                "quicParams": qp
            ]
        }
        if viaRelay {
            streamSettings["sockopt"] = ["dialerProxy": "relay"]
        }

        var outbounds: [[String: Any]] = [
            [
                "tag": "hy2-out",
                "protocol": "hysteria",
                "settings": ["version": 2, "address": address, "port": hy2Port],
                "streamSettings": streamSettings
            ],
            [
                "tag": "direct",
                "protocol": "socks",
                "settings": ["servers": [[
                    "address": "127.0.0.1",
                    "port": Int(upstreamSocks.port)
                ]]]
            ]
        ]
        if viaRelay {
            outbounds.append([
                "tag": "relay",
                "protocol": "socks",
                "settings": ["servers": [[
                    "address": "127.0.0.1",
                    "port": Int(relayForwardPort),
                    "users": [["user": "fwd_u", "pass": "fwd_p"]]
                ]]]
            ])
        }

        let cfgObj: [String: Any] = [
            "log": ["loglevel": "debug"],
            "inbounds": [
                [
                    "tag": "socks-in",
                    "protocol": "socks",
                    "listen": "127.0.0.1",
                    "port": socksPort,
                    "settings": ["auth": "noauth", "udp": false]
                ],
                [
                    "tag": "hy2-in",
                    "protocol": "hysteria",
                    "listen": "127.0.0.1",
                    "port": hy2Port,
                    "settings": ["version": 2, "clients": [["auth": "pw"]]],
                    "streamSettings": [
                        "network": "hysteria",
                        "security": "tls",
                        "tlsSettings": [
                            "alpn": ["h3"],
                            "certificates": [["certificateFile": certPath, "keyFile": keyPath]]
                        ],
                        "hysteriaSettings": ["version": 2]
                    ]
                ]
            ],
            "outbounds": outbounds,
            "routing": [
                "domainStrategy": "AsIs",
                "rules": [
                    ["type": "field", "inboundTag": ["socks-in"], "outboundTag": "hy2-out"],
                    ["type": "field", "inboundTag": ["hy2-in"], "outboundTag": "direct"]
                ]
            ]
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfgObj)
        let cfgJSON = try XCTUnwrap(String(data: cfgData, encoding: .utf8))

        let delay: Int
        do {
            delay = try XrayCore.ping(
                configJSON: cfgJSON,
                socksPort: socksPort,
                url: "http://127.0.0.1:\(httpServer.port)/healthz",
                timeoutSeconds: 5
            )
        } catch {
            let logText = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "<no relay log>"
            XCTFail("ping failed (includeQuicParams=\(includeQuicParams), viaRelay=\(viaRelay), address=\(address)): \(error)\nRelayLog:\n\(logText)")
            return
        }
        XCTAssertGreaterThanOrEqual(
            delay, 0,
            "hy2 ping failed (includeQuicParams=\(includeQuicParams), viaRelay=\(viaRelay)), delay=\(delay)"
        )
    }
}

private final class LoopbackHTTP200Server: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackSocketError.socketFailed }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.bind(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw LoopbackSocketError.listenFailed
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                getsockname(fd, sap, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                guard let self else { break }
                self.lock.lock()
                let s = self.stopped
                self.lock.unlock()
                if s { break }
                let c = Darwin.accept(fd, nil, nil)
                if c < 0 { break }
                var buf = [UInt8](repeating: 0, count: 2048)
                _ = Darwin.read(c, &buf, buf.count)
                let resp = Array("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
                _ = resp.withUnsafeBytes { Darwin.write(c, $0.baseAddress, resp.count) }
                Darwin.close(c)
            }
        }
    }

    func stop() {
        lock.lock()
        let already = stopped
        stopped = true
        lock.unlock()
        if !already { Darwin.close(listenFD) }
    }
}

private final class LoopbackSOCKS5RelayServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackSocketError.socketFailed }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.bind(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw LoopbackSocketError.listenFailed
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                getsockname(fd, sap, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                guard let self else { break }
                self.lock.lock()
                let s = self.stopped
                self.lock.unlock()
                if s { break }
                let c = Darwin.accept(fd, nil, nil)
                if c < 0 { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.handleClient(c)
                }
            }
        }
    }

    private static func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
        var out = [UInt8]()
        out.reserveCapacity(count)
        var buf = [UInt8](repeating: 0, count: count)
        while out.count < count {
            let n = Darwin.read(fd, &buf, count - out.count)
            if n <= 0 { return nil }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }

    private static func handleClient(_ c: Int32) {
        guard let greetHdr = readExact(c, count: 2),
              greetHdr[0] == 0x05,
              readExact(c, count: Int(greetHdr[1])) != nil else {
            Darwin.close(c)
            return
        }
        let authReply: [UInt8] = [0x05, 0x00]
        _ = authReply.withUnsafeBytes { Darwin.write(c, $0.baseAddress, authReply.count) }

        guard let reqHdr = readExact(c, count: 4),
              reqHdr[0] == 0x05, reqHdr[1] == 0x01 else {
            Darwin.close(c)
            return
        }
        var dstAddr = sockaddr_in()
        dstAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dstAddr.sin_family = sa_family_t(AF_INET)
        switch reqHdr[3] {
        case 0x01:
            guard let ipPort = readExact(c, count: 6) else { Darwin.close(c); return }
            var ipBytes: UInt32 = 0
            withUnsafeMutableBytes(of: &ipBytes) { $0.copyBytes(from: ipPort[0..<4]) }
            dstAddr.sin_addr = in_addr(s_addr: ipBytes)
            dstAddr.sin_port = (UInt16(ipPort[4]) << 8 | UInt16(ipPort[5])).bigEndian
        case 0x03:
            guard let lenByte = readExact(c, count: 1),
                  let hostPort = readExact(c, count: Int(lenByte[0]) + 2) else { Darwin.close(c); return }
            dstAddr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let pIdx = hostPort.count - 2
            dstAddr.sin_port = (UInt16(hostPort[pIdx]) << 8 | UInt16(hostPort[pIdx + 1])).bigEndian
        default:
            Darwin.close(c)
            return
        }

        let u = socket(AF_INET, SOCK_STREAM, 0)
        guard u >= 0 else { Darwin.close(c); return }
        let connRC = withUnsafePointer(to: &dstAddr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.connect(u, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connRC == 0 else {
            Darwin.close(u)
            Darwin.close(c)
            return
        }
        let connReply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]
        _ = connReply.withUnsafeBytes { Darwin.write(c, $0.baseAddress, connReply.count) }

        DispatchQueue.global(qos: .userInitiated).async {
            pump(from: c, to: u)
            Darwin.shutdown(u, SHUT_WR)
        }
        pump(from: u, to: c)
        Darwin.close(u)
        Darwin.close(c)
    }

    private static func pump(from src: Int32, to dst: Int32) {
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(src, &buf, buf.count)
            if n <= 0 { break }
            var sent = 0
            while sent < n {
                let w = buf.withUnsafeBytes { raw in
                    Darwin.write(dst, raw.baseAddress!.advanced(by: sent), n - sent)
                }
                if w <= 0 { return }
                sent += w
            }
        }
    }

    func stop() {
        lock.lock()
        let already = stopped
        stopped = true
        lock.unlock()
        if !already { Darwin.close(listenFD) }
    }
}

private final class LoopbackSOCKS5HTTP200Server: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LoopbackSocketError.socketFailed }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                Darwin.bind(fd, sap, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw LoopbackSocketError.listenFailed
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sap in
                getsockname(fd, sap, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while true {
                guard let self else { break }
                self.lock.lock()
                let s = self.stopped
                self.lock.unlock()
                if s { break }
                let c = Darwin.accept(fd, nil, nil)
                if c < 0 { break }
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { Darwin.close(c) }
                    var buf = [UInt8](repeating: 0, count: 2048)
                    // 1) greeting
                    _ = Darwin.read(c, &buf, buf.count)
                    let authReply: [UInt8] = [0x05, 0x00]
                    _ = authReply.withUnsafeBytes { Darwin.write(c, $0.baseAddress, authReply.count) }
                    // 2) CONNECT request
                    _ = Darwin.read(c, &buf, buf.count)
                    let connReply: [UInt8] = [0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0]
                    _ = connReply.withUnsafeBytes { Darwin.write(c, $0.baseAddress, connReply.count) }
                    // 3) HTTP request -> HTTP 200
                    _ = Darwin.read(c, &buf, buf.count)
                    let resp = Array("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
                    _ = resp.withUnsafeBytes { Darwin.write(c, $0.baseAddress, resp.count) }
                }
            }
        }
    }

    func stop() {
        lock.lock()
        let already = stopped
        stopped = true
        lock.unlock()
        if !already { Darwin.close(listenFD) }
    }
}
