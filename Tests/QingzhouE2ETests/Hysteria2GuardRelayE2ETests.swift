import Darwin
import Foundation
import os
import XCTest
@testable import QingzhouGuardRelayCore
@testable import XrayCore

final class Hysteria2GuardRelayE2ETests: XCTestCase {
    /// 真实集成验证：XrayCore 运行 hysteria2 outbound + dialerProxy="relay" 时，
    /// 会向 RelayServer 发起 RFC 1928 CMD=0x03 (UDP ASSOCIATE) 并经由 RelayServer 把 QUIC 包发到目标 UDP 端口。
    func testHysteria2OutboundDialsThroughRelayServerUDPAssociate() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("hy2-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sinkFD = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(sinkFD, 0)
        defer { Darwin.close(sinkFD) }
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(sinkFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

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
        let sinkThread = Thread {
            var buf = [UInt8](repeating: 0, count: 2048)
            let n = Darwin.recv(sinkFD, &buf, buf.count, 0)
            if n > 0 {
                receivedCount.withLock { $0 += 1 }
            }
        }
        sinkThread.start()

        let freePorts = try XrayCore.getFreePorts(1)
        let socksPort = try XCTUnwrap(freePorts.first)
        let cfgObj: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [[
                "tag": "socks-in",
                "protocol": "socks",
                "listen": "127.0.0.1",
                "port": socksPort,
                "settings": ["auth": "noauth", "udp": false]
            ]],
            "outbounds": [
                [
                    "tag": "hy2",
                    "protocol": "hysteria",
                    "settings": ["version": 2, "address": "127.0.0.1", "port": sinkPort],
                    "streamSettings": [
                        "network": "hysteria",
                        "security": "tls",
                        "tlsSettings": ["serverName": "hy.example.com", "alpn": ["h3"]],
                        "hysteriaSettings": ["version": 2, "auth": "pw"],
                        "finalmask": ["quicParams": ["keepAlivePeriod": 15, "maxIdleTimeout": 120]],
                        "sockopt": ["dialerProxy": "relay"]
                    ]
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
                "rules": [[
                    "type": "field",
                    "inboundTag": ["socks-in"],
                    "outboundTag": "hy2"
                ]]
            ]
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfgObj)
        let cfgJSON = try XCTUnwrap(String(data: cfgData, encoding: .utf8))

        // Ping times out at QUIC handshake because sinkFD isn't a real server; what matters is
        // that xray-core actually dials CMD=0x03 UDP ASSOCIATE through RelayServer to sinkFD.
        _ = try? XrayCore.ping(
            configJSON: cfgJSON,
            socksPort: socksPort,
            url: "http://127.0.0.1:1/healthz",
            timeoutSeconds: 1
        )

        let deadline = Date().addingTimeInterval(2.0)
        while receivedCount.withLock({ $0 }) == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertGreaterThan(receivedCount.withLock { $0 }, 0,
                             "xray hysteria outbound 应经 RelayServer UDP ASSOCIATE 发出 QUIC Initial 包")
        let logText = try String(contentsOfFile: logPath, encoding: .utf8)
        XCTAssertTrue(logText.contains("UDP ASSOCIATE"), "Relay 日志应记录 UDP ASSOCIATE：\n\(logText)")
    }
}
