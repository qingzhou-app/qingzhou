import XCTest
@testable import QingzhouCore

final class RemoteControlCoreTests: XCTestCase {
    func testProtocolConstantsAndConfigDefaults() throws {
        XCTAssertEqual(RemoteControlProtocolConstants.version, 1)
        XCTAssertEqual(RemoteControlProtocolConstants.serviceType, "_qingzhou-ctrl._tcp")
        XCTAssertEqual(RemoteControlProtocolConstants.defaultPort, 19527)
        XCTAssertEqual(RemoteControlProtocolConstants.maxFrameBytes, 1_048_576)
        XCTAssertEqual(RemoteControlProtocolConstants.handshakeTimeoutSeconds, 5)
        XCTAssertEqual(RemoteControlProtocolConstants.maxConcurrentConnections, 4)
        XCTAssertEqual(RemoteControlProtocolConstants.pingIntervalSeconds, 15)
        XCTAssertEqual(RemoteControlProtocolConstants.snapshotThrottleSeconds, 0.5)

        let config = RemoteControlServerConfig()
        XCTAssertFalse(config.enabled)
        XCTAssertEqual(config.preferredPort, 19527)
        XCTAssertTrue(config.tailscaleControlBypassEnabled)

        let encodedConfig = try RemoteControlWireCodec.makeEncoder().encode(config)
        let decodedConfig = try RemoteControlWireCodec.makeDecoder().decode(RemoteControlServerConfig.self, from: encodedConfig)
        XCTAssertEqual(decodedConfig, config)

        let peerID = UUID()
        let peer = PairedMacPeer(
            deviceID: peerID,
            displayName: "My Mac",
            port: 19527,
            tailscaleHost: "100.64.0.10",
            manualHost: nil,
            lanHintHost: "192.168.1.5",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(peer.id, peerID)
        let encodedPeer = try RemoteControlWireCodec.makeEncoder().encode(peer)
        let decodedPeer = try RemoteControlWireCodec.makeDecoder().decode(PairedMacPeer.self, from: encodedPeer)
        XCTAssertEqual(decodedPeer, peer)
    }

    func testPairingURIRoundTripAndRejectsInvalidInputs() throws {
        // Use byte values including 0xFB/0xFE/0xFF so standard base64 would contain '+' and '/'
        let secret = Data((0..<32).map { UInt8((($0 * 17) + 0xE0) & 0xFF) })
        let payload = RemoteControlPairingPayload(
            deviceID: UUID(),
            macName: "sbrave的 MacBook Pro & Studio +1=2",
            port: 19527,
            secret: secret,
            tailscaleHost: "100.110.130.66",
            lanHintHost: "192.168.124.3"
        )
        let uri = RemoteControlPairingURI.encode(payload)
        XCTAssertTrue(uri.hasPrefix("qingzhou-remote://pair?"))
        let components = try XCTUnwrap(URLComponents(string: uri))
        let secretItem = components.queryItems?.first { $0.name == "secret" }?.value
        let unwrappedSecret = try XCTUnwrap(secretItem)
        XCTAssertFalse(unwrappedSecret.contains("="))
        XCTAssertFalse(unwrappedSecret.contains("+"))
        XCTAssertFalse(unwrappedSecret.contains("/"))
        XCTAssertEqual(unwrappedSecret.count, 43)

        XCTAssertEqual(try RemoteControlPairingURI.parse(uri), payload)

        // Minimal payload without optional ts / lan
        let minimal = RemoteControlPairingPayload(
            deviceID: UUID(),
            macName: "Studio",
            port: 20000,
            secret: secret,
            tailscaleHost: nil,
            lanHintHost: nil
        )
        let minimalURI = RemoteControlPairingURI.encode(minimal)
        XCTAssertFalse(minimalURI.contains("&ts="))
        XCTAssertFalse(minimalURI.contains("&lan="))
        XCTAssertEqual(try RemoteControlPairingURI.parse(minimalURI), minimal)

        // Wrong scheme, wrong host, version != 1, port == 0, secret != 32B, malformed UUID, blank name
        XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "qingzhou-remote://", with: "https://")))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "://pair?", with: "://other?")))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "v=1", with: "v=2")))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "port=19527", with: "port=0")))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "port=19527", with: "port=70000")))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=\(UUID().uuidString)&name=Mac&port=19527&secret=AAAA"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=\(UUID().uuidString)&name=Mac&port=19527&secret=\(unwrappedSecret)="))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=\(UUID().uuidString)&name=Mac&port=19527&secret=\(unwrappedSecret)&secret=\(unwrappedSecret)"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=not-a-uuid&name=Mac&port=19527&secret=\(unwrappedSecret)"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=\(UUID().uuidString)&name=%20%20&port=19527&secret=\(unwrappedSecret)"))

        // Whitespace / control characters in optional ts / lan
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("\(minimalURI)&ts=100.1.2.3%20bad"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("\(minimalURI)&ts=100.1.2.3%0A"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("\(minimalURI)&lan=192.168.1.2%09"))
        XCTAssertThrowsError(try RemoteControlPairingURI.parse("\(minimalURI)&lan=192.168.1.2%00"))
    }

    func testRemoteNodeSummaryContainsZeroCredentials() throws {
        let node = Node(
            name: "SG 01 2x",
            protocolType: .trojan,
            host: "secret-host.example.com",
            port: 8443,
            password: "super-secret-password",
            uuid: "11111111-2222-3333-4444-555555555555",
            cipher: "aes-256-gcm",
            alterId: 64,
            parameters: ["sni": "secret.sni", "privateKey": "wg-priv-key"],
            isExcluded: true,
            lastLatencyMs: 35,
            lastProxiedLatencyMs: 88
        )
        let summary = RemoteNodeSummary(node: node)
        XCTAssertEqual(summary.id, node.id)
        XCTAssertEqual(summary.name, "SG 01 2x")
        XCTAssertEqual(summary.region, node.region)
        XCTAssertEqual(summary.protocolType, .trojan)
        XCTAssertEqual(summary.lastLatencyMs, 35)
        XCTAssertEqual(summary.lastProxiedLatencyMs, 88)
        XCTAssertTrue(summary.isExcluded)
        XCTAssertEqual(summary.effectiveRate, 2.0)

        let data = try JSONEncoder().encode(summary)
        let json = String(decoding: data, as: UTF8.self)
        for forbidden in [
            "secret-host.example.com", "8443", "super-secret-password",
            "11111111-2222-3333-4444-555555555555", "aes-256-gcm",
            "secret.sni", "wg-priv-key",
            "\"host\"", "\"port\"", "\"password\"", "\"uuid\"",
            "\"cipher\"", "\"alterId\"", "\"parameters\"", "\"shareLink\""
        ] {
            XCTAssertFalse(json.contains(forbidden), "leaked \(forbidden)")
        }

        let manual = RemoteNodeSummary(
            id: UUID(),
            name: "JP 01",
            region: "日本",
            protocolType: .vless,
            lastLatencyMs: 40,
            lastProxiedLatencyMs: nil,
            isExcluded: false,
            effectiveRate: 1.5
        )
        XCTAssertEqual(manual.effectiveRate, 1.5)
    }

    func testFrameDecoderHandlesSplitCoalescedAndRejectsZeroOrOversize() throws {
        let f1 = try RemoteControlFrameCodec.encode(Data("hello".utf8))
        let f2 = try RemoteControlFrameCodec.encode(Data("world!".utf8))
        var coalesced = Data()
        coalesced.append(f1)
        coalesced.append(f2)

        var dec = RemoteControlFrameCodec.Decoder()
        XCTAssertEqual(try dec.append(coalesced), [Data("hello".utf8), Data("world!".utf8)])

        // Chunk ending mid-frame retains partial remainder for subsequent append
        var partialDec = RemoteControlFrameCodec.Decoder()
        let splitAt = f1.count + 2
        XCTAssertEqual(try partialDec.append(coalesced.prefix(splitAt)), [Data("hello".utf8)])
        XCTAssertEqual(try partialDec.append(coalesced.dropFirst(splitAt)), [Data("world!".utf8)])

        // 1-byte-at-a-time split across header + payload
        var byteDec = RemoteControlFrameCodec.Decoder()
        var out: [Data] = []
        for b in coalesced {
            out += try byteDec.append(Data([b]))
        }
        XCTAssertEqual(out, [Data("hello".utf8), Data("world!".utf8)])

        // Exact max 1 MiB succeeds
        let maxPayload = Data(repeating: 0xAB, count: RemoteControlProtocolConstants.maxFrameBytes)
        var maxDec = RemoteControlFrameCodec.Decoder()
        XCTAssertEqual(try maxDec.append(try RemoteControlFrameCodec.encode(maxPayload)), [maxPayload])

        // Zero-length header and oversize header reject immediately before payload arrives
        var zeroDec = RemoteControlFrameCodec.Decoder()
        XCTAssertThrowsError(try zeroDec.append(Data([0, 0, 0, 0]))) { err in
            XCTAssertEqual(err as? RemoteControlFrameError, .emptyPayload)
        }

        var overDec = RemoteControlFrameCodec.Decoder()
        let overLenValue = RemoteControlProtocolConstants.maxFrameBytes + 1
        var overLenBE = UInt32(overLenValue).bigEndian
        let overHeader = withUnsafeBytes(of: &overLenBE) { Data($0) }
        XCTAssertThrowsError(try overDec.append(overHeader)) { err in
            XCTAssertEqual(err as? RemoteControlFrameError, .frameTooLarge(overLenValue))
        }

        XCTAssertThrowsError(try RemoteControlFrameCodec.encode(Data())) { err in
            XCTAssertEqual(err as? RemoteControlFrameError, .emptyPayload)
        }
        let oversizePayload = Data(repeating: 0, count: overLenValue)
        XCTAssertThrowsError(try RemoteControlFrameCodec.encode(oversizePayload)) { err in
            XCTAssertEqual(err as? RemoteControlFrameError, .frameTooLarge(overLenValue))
        }
    }

    func testAuthRateLimiterBlocksAfterFiveFailuresInSixtySecondsAndExpiresAfterFiveMinutes() {
        var limiter = RemoteAuthRateLimiter()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 0..<4 {
            let t = t0.addingTimeInterval(Double(i * 10))
            XCTAssertFalse(limiter.recordFailure(key: "100.64.0.9", now: t))
            XCTAssertFalse(limiter.isBlocked(key: "100.64.0.9", now: t))
        }
        // 5th failure at +50s within 60s window blocks for 300s (until +350s)
        XCTAssertTrue(limiter.recordFailure(key: "100.64.0.9", now: t0.addingTimeInterval(50)))
        XCTAssertTrue(limiter.isBlocked(key: "100.64.0.9", now: t0.addingTimeInterval(349)))
        XCTAssertFalse(limiter.isBlocked(key: "100.64.0.9", now: t0.addingTimeInterval(351)))

        // Independent per key
        XCTAssertFalse(limiter.isBlocked(key: "192.168.1.20", now: t0.addingTimeInterval(60)))

        // recordSuccess clears accumulated failures
        for i in 0..<4 {
            XCTAssertFalse(limiter.recordFailure(key: "10.0.0.2", now: t0.addingTimeInterval(Double(i))))
        }
        limiter.recordSuccess(key: "10.0.0.2")
        XCTAssertFalse(limiter.recordFailure(key: "10.0.0.2", now: t0.addingTimeInterval(10)))
        XCTAssertFalse(limiter.isBlocked(key: "10.0.0.2", now: t0.addingTimeInterval(10)))

        // Failures older than 60s slide out of window
        for i in 0..<4 {
            XCTAssertFalse(limiter.recordFailure(key: "172.16.0.5", now: t0.addingTimeInterval(Double(i))))
        }
        // At +61s, failure at +0s slid out (3 left + 1 new = 4 < 5)
        XCTAssertFalse(limiter.recordFailure(key: "172.16.0.5", now: t0.addingTimeInterval(61)))
        // At +65s, failures at +1, +2, +3s all slid out (only +61 and +65 remain)
        XCTAssertFalse(limiter.recordFailure(key: "172.16.0.5", now: t0.addingTimeInterval(65)))
    }

    func testWireMessagesRoundTripISO8601Dates() throws {
        let encoder = RemoteControlWireCodec.makeEncoder()
        let decoder = RemoteControlWireCodec.makeDecoder()
        let tCaptured = Date(timeIntervalSince1970: 1_700_000_000)
        let tConnected = Date(timeIntervalSince1970: 1_699_999_000)
        let tAutoStop = Date(timeIntervalSince1970: 1_700_003_600)
        let nodeID = UUID()
        let macID = UUID()

        let actions: [RemoteControlAction] = [
            .getSnapshot,
            .setVPN(enabled: true),
            .selectNode(nodeID: nodeID),
            .setProxyMode(mode: .rule),
            .autoSelectBestNode,
            .ping
        ]
        for action in actions {
            let req = RemoteControlRequest(id: UUID(), action: action)
            let data = try encoder.encode(req)
            XCTAssertEqual(try decoder.decode(RemoteControlRequest.self, from: data), req)
        }

        let summary = RemoteNodeSummary(
            id: nodeID,
            name: "HK 01",
            region: "香港",
            protocolType: .vless,
            lastLatencyMs: 28,
            lastProxiedLatencyMs: 64,
            isExcluded: false,
            effectiveRate: 1.0
        )
        let snapshot = RemoteMacSnapshot(
            macDeviceID: macID,
            macName: "My Mac",
            capturedAt: tCaptured,
            isVPNRunning: true,
            isSwitchingTunnel: false,
            vpnStatusRaw: "connected",
            proxyMode: .rule,
            isSplitExitLocked: false,
            splitExitBlockedReason: nil,
            currentNodeID: nodeID,
            appliedNodeID: nodeID,
            appliedNodeName: "HK 01",
            appliedProtocol: .vless,
            connectedSince: tConnected,
            autoStopDeadline: tAutoStop,
            tunnelError: nil,
            healthSuspectNodeName: nil,
            healthSuspectReason: nil,
            directIP: "1.2.3.4",
            proxyIP: "5.6.7.8",
            proxyCountry: "HK",
            nodes: [summary]
        )

        let respEnvelope = RemoteControlServerEnvelope.response(
            RemoteControlResponse(
                requestID: UUID(),
                ok: true,
                message: "switched",
                errorMessage: nil,
                snapshot: snapshot
            )
        )
        let respData = try encoder.encode(respEnvelope)
        let respJSON = String(decoding: respData, as: UTF8.self)
        XCTAssertTrue(respJSON.contains("2023-11-14T22:13:20Z"))
        XCTAssertEqual(try decoder.decode(RemoteControlServerEnvelope.self, from: respData), respEnvelope)

        let eventEnvelope = RemoteControlServerEnvelope.event(.snapshotUpdated(snapshot))
        let eventData = try encoder.encode(eventEnvelope)
        XCTAssertEqual(try decoder.decode(RemoteControlServerEnvelope.self, from: eventData), eventEnvelope)
    }
}
