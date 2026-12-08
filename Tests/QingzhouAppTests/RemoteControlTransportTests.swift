import Foundation
import Network
import XCTest
import QingzhouCore
import QingzhouLogging
import QingzhouProtocols
import QingzhouSpeedTest
@testable import QingzhouApp

@MainActor
final class RemoteControlTransportTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs = []
        try await super.tearDown()
    }

    private func makeTempPersistence() -> Persistence {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rc-transport-test-\(UUID().uuidString)", isDirectory: true)
        tempDirs.append(dir)
        return Persistence(directory: dir)
    }

    private func makeState(
        persistence: Persistence? = nil,
        keychain: any RemoteControlKeychainStore = InMemoryRemoteControlKeychain()
    ) -> AppState {
        let state = AppState(
            logger: Logger(capacity: 100, minimumLevel: .debug),
            persistence: persistence ?? makeTempPersistence(),
            remoteControlKeychain: keychain
        )
        state.settings.iCloudSyncEnabled = false
        return state
    }

    private func makePSK(_ fill: UInt8) -> Data {
        Data((0..<32).map { UInt8(($0 &+ Int(fill)) & 0xFF) })
    }

    private struct WaitTimeoutError: Error, CustomStringConvertible {
        let description: String
    }

    private func waitUntil(
        timeout: TimeInterval = 8.0,
        description: String,
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for: \(description)")
                throw WaitTimeoutError(description: "Timed out waiting for: \(description)")
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func testEncryptedLoopbackSnapshotAndControlCommands() async throws {
        let keychain = InMemoryRemoteControlKeychain()
        let state = makeState(keychain: keychain)
        let node1 = try ProxyURLParser.parse("trojan://secret-pw@secret-host-1.example.com:8443#Node1")
        let node2 = try ProxyURLParser.parse("vless://11111111-2222-3333-4444-555555555555@secret-host-2.example.com:443#Node2")
        state.nodes = [node1, node2]
        state.currentNodeId = node1.id
        state.settings.proxyMode = .rule
        state.settings.nodeSortOrder = .name

        let psk = makePSK(0x11)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            onStatusChange: { status in
                Task { @MainActor in
                    state.remoteControlServerStatus = status
                }
            },
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }

        let boundPort = try await server.start()
        XCTAssertGreaterThan(boundPort, 0)
        XCTAssertTrue(server.status.isRunning)
        XCTAssertEqual(server.status.listeningPort, boundPort)

        let client = RemoteControlClient()
        defer { client.disconnect() }

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "Loopback Mac",
            port: boundPort,
            tailscaleHost: nil,
            manualHost: "127.0.0.1",
            lanHintHost: nil,
            pairedAt: Date()
        )
        client.connect(peer: peer, psk: psk, enableBonjour: false)

        try await waitUntil(description: "client connected") {
            if case .connected(channel: .manual, rttMs: _) = client.state {
                return true
            }
            return false
        }

        let initialSnap = try XCTUnwrap(client.snapshot)
        XCTAssertEqual(initialSnap.nodes.map(\.id), [node1.id, node2.id])
        XCTAssertEqual(initialSnap.currentNodeID, node1.id)
        XCTAssertEqual(initialSnap.proxyMode, .rule)

        // Zero-credential redline check on serialized snapshot
        let snapJSON = String(decoding: try RemoteControlWireCodec.makeEncoder().encode(initialSnap), as: UTF8.self)
        for forbidden in [
            "secret-host-1.example.com",
            "secret-host-2.example.com",
            "secret-pw",
            "8443",
            "11111111-2222-3333-4444-555555555555",
        ] {
            XCTAssertFalse(snapJSON.contains(forbidden), "Snapshot leaked forbidden credential: \(forbidden)")
        }

        let selectResp = try await client.send(.selectNode(nodeID: node2.id))
        XCTAssertTrue(selectResp.ok)
        XCTAssertEqual(state.currentNodeId, node2.id)
        XCTAssertEqual(selectResp.snapshot?.currentNodeID, node2.id)

        let modeResp = try await client.send(.setProxyMode(mode: .global))
        XCTAssertTrue(modeResp.ok)
        XCTAssertEqual(state.settings.proxyMode, .global)
        XCTAssertEqual(modeResp.snapshot?.proxyMode, .global)

        let pingResp = try await client.send(.ping)
        XCTAssertTrue(pingResp.ok)
        XCTAssertEqual(pingResp.message, "pong")
        if case .connected(channel: .manual, rttMs: let rtt) = client.state {
            XCTAssertNotNil(rtt)
        } else {
            XCTFail("Expected .connected state after ping, got \(client.state)")
        }
    }

    func testKeyRotationDisconnectsActiveClientAndRejectsReconnect() async throws {
        let state = makeState()
        let psk1 = makePSK(0x21)
        let psk2 = makePSK(0x42)

        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk1,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "Loopback Mac",
            port: boundPort,
            tailscaleHost: nil,
            manualHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }

        client.connect(peer: peer, psk: psk1, enableBonjour: false)
        try await waitUntil(description: "initial connection") {
            if case .connected = client.state { return true }
            return false
        }

        server.rotatePSK(psk2)

        try await waitUntil(timeout: 2.0, description: "client disconnects on PSK rotation") {
            if case .connected = client.state { return false }
            return true
        }
        XCTAssertEqual(server.status.connectedClientCount, 0)

        // Reconnect with OLD PSK -> MUST yield .authFailed (not .unreachable)
        client.connect(peer: peer, psk: psk1, enableBonjour: false)
        try await waitUntil(description: "old PSK rejected with authFailed") {
            if case .authFailed(message: let msg) = client.state {
                return !msg.isEmpty
            }
            return false
        }

        // Reconnect with NEW PSK -> succeeds
        client.connect(peer: peer, psk: psk2, enableBonjour: false)
        try await waitUntil(description: "new PSK reconnect succeeds") {
            if case .connected(channel: .manual, rttMs: _) = client.state { return true }
            return false
        }
    }

    func testSplitExitLockRejectsMutatingRemoteCommands() async throws {
        let state = makeState()
        let node1 = try ProxyURLParser.parse("trojan://pw@a.example.com:443#Node1")
        let node2 = try ProxyURLParser.parse("trojan://pw@b.example.com:443#Node2")
        state.nodes = [node1, node2]
        state.currentNodeId = node1.id
        state.settings.proxyMode = .rule
        state.settings.splitExitEnabled = true

        let psk = makePSK(0x55)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "SplitExit Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: peer, psk: psk, enableBonjour: false)

        try await waitUntil(description: "connected") {
            if case .connected = client.state { return true }
            return false
        }
        XCTAssertEqual(client.snapshot?.isSplitExitLocked, true)

        let selectResp = try await client.send(.selectNode(nodeID: node2.id))
        XCTAssertFalse(selectResp.ok)
        XCTAssertTrue(selectResp.errorMessage?.contains("分流方案") == true, "got: \(selectResp.errorMessage ?? "nil")")
        XCTAssertEqual(state.currentNodeId, node1.id)

        let modeResp = try await client.send(.setProxyMode(mode: .global))
        XCTAssertFalse(modeResp.ok)
        XCTAssertTrue(modeResp.errorMessage?.contains("分流方案") == true, "got: \(modeResp.errorMessage ?? "nil")")
        XCTAssertEqual(state.settings.proxyMode, .rule)

        let autoResp = try await client.send(.autoSelectBestNode)
        XCTAssertFalse(autoResp.ok)
        XCTAssertTrue(autoResp.errorMessage?.contains("分流方案") == true, "got: \(autoResp.errorMessage ?? "nil")")
        XCTAssertEqual(state.currentNodeId, node1.id)
    }

    func testMaxConcurrentConnectionsEnforced() async throws {
        let state = makeState()
        let psk = makePSK(0x77)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "Concurrent Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )

        var clients: [RemoteControlClient] = []
        defer {
            for c in clients { c.disconnect() }
        }

        // Connect 4 clients in order so c0 is the oldest idle
        for idx in 0..<4 {
            let client = RemoteControlClient()
            clients.append(client)
            client.connect(peer: peer, psk: psk, enableBonjour: false)
            try await waitUntil(description: "client \(idx) connected") {
                if case .connected = client.state { return true }
                return false
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(server.status.connectedClientCount, 4)

        // Refresh c1..c3 activity so c0 is definitively oldest
        for idx in 1..<4 {
            let pingResp = try await clients[idx].send(.ping)
            XCTAssertTrue(pingResp.ok)
        }

        // 5th client connects -> cap enforced at 4 and c0 is evicted
        let c5 = RemoteControlClient()
        clients.append(c5)
        c5.connect(peer: peer, psk: psk, enableBonjour: false)
        try await waitUntil(description: "5th client connected") {
            if case .connected = c5.state { return true }
            return false
        }

        try await waitUntil(timeout: 2.0, description: "oldest idle client evicted") {
            if case .connected = clients[0].state { return false }
            return true
        }
        XCTAssertLessThanOrEqual(server.status.connectedClientCount, RemoteControlProtocolConstants.maxConcurrentConnections)
        XCTAssertEqual(server.status.connectedClientCount, 4)

        // Remaining clients c1..c3 and c5 remain healthy
        for idx in 1..<5 {
            let resp = try await clients[idx].send(.ping)
            XCTAssertTrue(resp.ok)
        }
    }

    func testRateLimiterBlocksRepeatedBadAuthOverLoopback() async throws {
        let state = makeState()
        let validPSK = makePSK(0x99)
        let wrongPSK = makePSK(0xAA)

        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: validPSK,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "RateLimit Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )

        for attempt in 0..<5 {
            let expectedFailures = attempt + 1
            let badClient = RemoteControlClient()
            badClient.connect(peer: peer, psk: wrongPSK, enableBonjour: false)
            try await waitUntil(description: "bad auth attempt \(attempt) reaches authFailed") {
                if case .authFailed = badClient.state { return true }
                return false
            }
            badClient.disconnect()
            try await waitUntil(description: "server recorded auth failure \(expectedFailures)") {
                server.totalAuthFailuresRecordedForTesting >= expectedFailures
            }
        }

        // 6th attempt even with VALID PSK must be rejected before handshake completes
        let goodClient = RemoteControlClient()
        defer { goodClient.disconnect() }
        goodClient.connect(peer: peer, psk: validPSK, enableBonjour: false)

        try await waitUntil(description: "6th attempt rejected by rate limiter") {
            switch goodClient.state {
            case .unreachable, .disconnected, .authFailed:
                return true
            case .connecting, .connected:
                return false
            }
        }
        if case .connected = goodClient.state {
            XCTFail("Rate-limited 6th attempt must not succeed")
        }
        XCTAssertEqual(server.status.connectedClientCount, 0)
    }

    func testUnreachableShowsTailscaleGuidanceAndSnapshotThrottleCoalesces() async throws {
        let state = makeState()
        let psk = makePSK(0xBB)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "Guidance Mac",
            port: boundPort,
            tailscaleHost: "100.110.130.66",
            manualHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: peer, psk: psk, enableBonjour: false)

        try await waitUntil(description: "connected for throttle test") {
            if case .connected = client.state { return true }
            return false
        }

        var receivedMacNames: [String] = []
        client.onSnapshotEventForTesting = { snap in
            receivedMacNames.append(snap.macName)
        }

        // Rapidly broadcast 4 snapshots -> throttled to <= 2/sec and coalesces to the latest
        for i in 1...4 {
            let snap = RemoteMacSnapshot(
                macDeviceID: state.remoteControlServerConfig.deviceID,
                macName: "Mac-\(i)",
                isVPNRunning: i % 2 == 0,
                vpnStatusRaw: "connected",
                proxyMode: .rule
            )
            server.broadcastSnapshot(snap)
        }

        try await waitUntil(timeout: 2.0, description: "latest coalesced snapshot received") {
            client.snapshot?.macName == "Mac-4"
        }
        client.onSnapshotEventForTesting = nil
        XCTAssertEqual(receivedMacNames, ["Mac-1", "Mac-4"])
        XCTAssertFalse(receivedMacNames.contains("Mac-2"))
        XCTAssertFalse(receivedMacNames.contains("Mac-3"))
        XCTAssertLessThanOrEqual(receivedMacNames.count, 2)

        // Stop server and dial closed port -> should report .unreachable with Tailscale guidance
        client.disconnect()
        server.stop()
        try await Task.sleep(for: .milliseconds(50))

        client.connect(peer: peer, psk: psk, enableBonjour: false)
        try await waitUntil(timeout: 6.0, description: "unreachable with Tailscale guidance") {
            if case .unreachable = client.state { return true }
            return false
        }
        guard case .unreachable(message: let msg) = client.state else {
            XCTFail("Expected .unreachable, got \(client.state)")
            return
        }
        XCTAssertTrue(msg.contains("100.110.130.66"), "Expected Tailscale IP in guidance, got: \(msg)")
        XCTAssertTrue(msg.contains("Tailscale"), "Expected Tailscale guidance, got: \(msg)")
    }

    func testAppStatePairingURIPersistenceAndPeerLifecycle() throws {
        let persistence = makeTempPersistence()
        let keychain = InMemoryRemoteControlKeychain()
        let macState = makeState(persistence: persistence, keychain: keychain)
        macState.remoteControlServerConfig.preferredPort = 19528

        let uri = try XCTUnwrap(macState.remoteControlPairingURI())
        let expectedDeviceID = macState.remoteControlServerConfig.deviceID

        // Reloading AppState from same persistence must retain identical deviceID
        let reloadedMac = makeState(persistence: persistence, keychain: keychain)
        XCTAssertEqual(reloadedMac.remoteControlServerConfig.deviceID, expectedDeviceID)

        // Pair on iOS-side AppState
        let iosPersistence = makeTempPersistence()
        let iosKeychain = InMemoryRemoteControlKeychain()
        let iosState = makeState(persistence: iosPersistence, keychain: iosKeychain)

        let paired = try iosState.pairMac(fromURI: uri)
        XCTAssertEqual(paired.deviceID, expectedDeviceID)
        XCTAssertEqual(paired.port, 19528)
        XCTAssertEqual(iosState.pairedMacPeers, [paired])
        XCTAssertEqual(iosState.activeRemotePeerID, paired.deviceID)
        XCTAssertEqual(
            try iosKeychain.readSecret(account: RemoteControlKeychainAccount.peer(paired.deviceID))?.count,
            32
        )

        var edited = paired
        edited.manualHost = "192.168.124.9"
        iosState.updatePairedMac(edited)
        XCTAssertEqual(iosState.pairedMacPeers.first?.manualHost, "192.168.124.9")

        iosState.removePairedMac(deviceID: paired.deviceID)
        XCTAssertTrue(iosState.pairedMacPeers.isEmpty)
        XCTAssertNil(iosState.activeRemotePeerID)
        XCTAssertNil(try iosKeychain.readSecret(account: RemoteControlKeychainAccount.peer(paired.deviceID)))
    }

    func testPreferredPortFallbackOnEADDRINUSE() async throws {
        let state = makeState()
        let psk = makePSK(0xCC)

        let blocker = RemoteControlServer(
            deviceID: UUID(),
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { blocker.stop() }
        let occupiedPort = try await blocker.start()

        let fallbackServer = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: occupiedPort,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { fallbackServer.stop() }
        let actualPort = try await fallbackServer.start()
        XCTAssertGreaterThan(actualPort, 0)
        XCTAssertNotEqual(actualPort, occupiedPort)
        XCTAssertEqual(fallbackServer.status.listeningPort, actualPort)
    }

    func testLanHintHostNeverAutoDialedByClient() async throws {
        let state = makeState()
        let psk = makePSK(0xDD)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let lanHintOnlyPeer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "LAN Hint Only Mac",
            port: boundPort,
            tailscaleHost: nil,
            manualHost: nil,
            lanHintHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: lanHintOnlyPeer, psk: psk, enableBonjour: false)

        try await waitUntil(timeout: 1.0, description: "lanHintHost-only peer rejected immediately as unreachable") {
            if case .unreachable = client.state { return true }
            return false
        }
        XCTAssertEqual(server.status.connectedClientCount, 0)
    }

    func testAutoSelectBestNodeOverLoopbackAndConfigPersistence() async throws {
        struct FixedHostProber: LatencyProber {
            let latenciesByHost: [String: Int]
            func probe(_ url: URL, timeout: TimeInterval) async -> LatencyResult {
                let ms = latenciesByHost[url.host ?? ""] ?? 500
                return LatencyResult(url: url, latencyMs: ms)
            }
        }

        let persistence = makeTempPersistence()
        let keychain = InMemoryRemoteControlKeychain()
        let prober = FixedHostProber(latenciesByHost: [
            "slow.example.com": 350,
            "fast.example.com": 25,
        ])
        let state = AppState(
            logger: Logger(capacity: 100, minimumLevel: .debug),
            persistence: persistence,
            nodeSelector: NodeSelector(prober: prober),
            remoteControlKeychain: keychain
        )
        state.settings.iCloudSyncEnabled = false
        let slow = try ProxyURLParser.parse("trojan://pw@slow.example.com:443#SlowNode")
        let fast = try ProxyURLParser.parse("trojan://pw@fast.example.com:443#FastNode")
        state.nodes = [slow, fast]
        state.currentNodeId = slow.id

        // Also verify setRemoteControlEnabled / setRemoteControlTailscaleBypass persistence
        state.remoteControlServerConfig.preferredPort = 0
        state.setRemoteControlTailscaleBypass(false)
        XCTAssertFalse(state.effectiveBypassTailscaleControlForTunnel)
        state.setRemoteControlEnabled(true)
        defer { state.setRemoteControlEnabled(false) }

        try await waitUntil(timeout: 3.0, description: "remote control server started via setRemoteControlEnabled") {
            state.remoteControlServerStatus.isRunning && (state.remoteControlServerStatus.listeningPort ?? 0) > 0
        }
        let port = try XCTUnwrap(state.remoteControlServerStatus.listeningPort)

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "AutoSelect Mac",
            port: port,
            manualHost: "127.0.0.1"
        )
        let psk = try XCTUnwrap(try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK))
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: peer, psk: psk, enableBonjour: false)

        try await waitUntil(description: "connected to AppState-managed server") {
            if case .connected = client.state { return true }
            return false
        }

        let autoResp = try await client.send(.autoSelectBestNode)
        XCTAssertTrue(autoResp.ok)
        XCTAssertNotNil(autoResp.message)
        XCTAssertEqual(state.currentNodeId, fast.id)
        XCTAssertEqual(autoResp.snapshot?.currentNodeID, fast.id)

        // Reload confirms server config persisted cleanly
        let reloaded = makeState(persistence: persistence, keychain: keychain)
        XCTAssertTrue(reloaded.remoteControlServerConfig.enabled)
        XCTAssertFalse(reloaded.remoteControlServerConfig.tailscaleControlBypassEnabled)
        XCTAssertEqual(reloaded.remoteControlServerConfig.deviceID, state.remoteControlServerConfig.deviceID)
    }

    func testSendIsolationAcrossUnexpectedDropAndReconnect() async throws {
        let state = makeState()
        let node = try ProxyURLParser.parse("trojan://pw@a.example.com:443#NodeA")
        state.nodes = [node]
        let psk1 = makePSK(0xE1)
        let psk2 = makePSK(0xE2)

        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk1,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                switch request.action {
                case .ping, .selectNode:
                    try? await Task.sleep(for: .milliseconds(200))
                default:
                    break
                }
                return await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "Isolation Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )

        let client = RemoteControlClient()
        defer { client.disconnect() }

        // 1. Unexpected drop while ping is in flight must not resurrect .connected
        client.connect(peer: peer, psk: psk1, enableBonjour: false)
        try await waitUntil(description: "initial connect before ping drop") {
            if case .connected = client.state { return true }
            return false
        }

        let pingTask = Task<RemoteControlResponse?, Never> {
            try? await client.send(.ping)
        }
        try await Task.sleep(for: .milliseconds(40))
        server.rotatePSK(psk2)

        try await waitUntil(timeout: 2.0, description: "client disconnects after rotatePSK") {
            client.state == .disconnected
        }
        let droppedPingResult = await pingTask.value
        XCTAssertNil(droppedPingResult)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(client.state, .disconnected)

        // 2. Stale send unwinding across disconnect -> reconnect must not clobber new isPerformingAction
        client.connect(peer: peer, psk: psk2, enableBonjour: false)
        try await waitUntil(description: "connected for stale action test") {
            if case .connected = client.state { return true }
            return false
        }

        let staleCmd = Task<RemoteControlResponse?, Never> {
            try? await client.send(.selectNode(nodeID: node.id))
        }
        try await waitUntil(timeout: 1.0, description: "isPerformingAction becomes true on stale command") {
            client.isPerformingAction
        }

        client.disconnect()
        XCTAssertFalse(client.isPerformingAction)
        client.connect(peer: peer, psk: psk2, enableBonjour: false)
        try await waitUntil(description: "reconnected after disconnect") {
            if case .connected = client.state { return true }
            return false
        }

        let activeCmd = Task<RemoteControlResponse, Error> {
            try await client.send(.selectNode(nodeID: node.id))
        }
        try await waitUntil(timeout: 1.0, description: "isPerformingAction true for active command") {
            client.isPerformingAction
        }

        _ = await staleCmd.value
        XCTAssertTrue(client.isPerformingAction, "Stale command defer must not clear active command's isPerformingAction")

        let activeResp = try await activeCmd.value
        XCTAssertTrue(activeResp.ok)
        XCTAssertFalse(client.isPerformingAction)
    }

    func testRapidServerRestartDoesNotOverwriteNewStatusWithOldStoppedCallback() async throws {
        let keychain = InMemoryRemoteControlKeychain()
        let state = makeState(keychain: keychain)
        state.remoteControlServerConfig.preferredPort = 0

        state.setRemoteControlEnabled(true)
        defer { state.setRemoteControlEnabled(false) }
        try await waitUntil(timeout: 3.0, description: "initial server start") {
            state.remoteControlServerStatus.isRunning && state.remoteControlServerStatus.listeningPort != nil
        }

        // Rapid off -> on toggle must preserve the newly started server's running status
        state.setRemoteControlEnabled(false)
        state.setRemoteControlEnabled(true)

        try await waitUntil(timeout: 3.0, description: "new server running after rapid restart") {
            state.remoteControlServerStatus.isRunning && state.remoteControlServerStatus.listeningPort != nil
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(state.remoteControlServerStatus.isRunning)
        XCTAssertNotNil(state.remoteControlServerStatus.listeningPort)
    }

    func testServerStartPreCancelledTaskAndInvalidPSK() async throws {
        let state = makeState()

        // Invalid PSK checked safely on queue
        let badServer = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: Data([0x01, 0x02, 0x03]),
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { badServer.stop() }
        do {
            _ = try await badServer.start()
            XCTFail("Expected invalidPSKLength error")
        } catch let error as RemoteControlCryptoError {
            XCTAssertEqual(error, .invalidPSKLength)
        }

        // Pre-cancelled Task calling start() must throw CancellationError and not leave listener running
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: makePSK(0xF3),
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }

        let cancelledTask = Task<UInt16, Error> {
            withUnsafeCurrentTask { _ in }
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await server.start()
        }
        cancelledTask.cancel()

        do {
            _ = try await cancelledTask.value
            XCTFail("Expected CancellationError for pre-cancelled start() task")
        } catch is CancellationError {
            // Expected
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(server.status.isRunning)
        XCTAssertNil(server.status.listeningPort)
    }

    func testInvalidLengthRotatePSKDoesNotPoisonValidPSKAndValidRotationClearsPendingThrottle() async throws {
        let state = makeState()
        let validPSK1 = makePSK(0x31)
        let validPSK2 = makePSK(0x62)

        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: validPSK1,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "RotateGuard Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )

        let client1 = RemoteControlClient()
        defer { client1.disconnect() }
        client1.connect(peer: peer, psk: validPSK1, enableBonjour: false)
        try await waitUntil(description: "client1 connected with validPSK1") {
            if case .connected = client1.state { return true }
            return false
        }

        // Invalid-length rotations (too short / too long) must be ignored cleanly
        server.rotatePSK(Data([0x01, 0x02, 0x03]))
        server.rotatePSK(Data(repeating: 0xAA, count: 64))

        XCTAssertEqual(server.status.connectedClientCount, 1)
        let ping1 = try await client1.send(.ping)
        XCTAssertTrue(ping1.ok)
        XCTAssertEqual(server.totalAuthFailuresRecordedForTesting, 0)

        let client2 = RemoteControlClient()
        defer { client2.disconnect() }
        client2.connect(peer: peer, psk: validPSK1, enableBonjour: false)
        try await waitUntil(description: "client2 connects with unpoisoned validPSK1") {
            if case .connected = client2.state { return true }
            return false
        }
        let ping2 = try await client2.send(.ping)
        XCTAssertTrue(ping2.ok)

        // Valid rotation must cancel any pending throttled pre-rotation snapshot before new sessions connect
        server.broadcastSnapshot(RemoteMacSnapshot(
            macDeviceID: state.remoteControlServerConfig.deviceID,
            macName: "PreRotate-Leading",
            isVPNRunning: false,
            vpnStatusRaw: "disconnected",
            proxyMode: .rule
        ))
        server.broadcastSnapshot(RemoteMacSnapshot(
            macDeviceID: state.remoteControlServerConfig.deviceID,
            macName: "PreRotate-ThrottledStale",
            isVPNRunning: true,
            vpnStatusRaw: "connected",
            proxyMode: .global
        ))
        try await waitUntil(timeout: 2.0, description: "client2 received leading pre-rotation snapshot") {
            client2.snapshot?.macName == "PreRotate-Leading"
        }

        server.rotatePSK(validPSK2)
        try await waitUntil(timeout: 2.0, description: "existing sessions disconnected after valid rotatePSK") {
            server.status.connectedClientCount == 0
        }

        var postRotationEvents: [String] = []
        let client3 = RemoteControlClient()
        defer { client3.disconnect() }
        client3.onSnapshotEventForTesting = { snap in
            postRotationEvents.append(snap.macName)
        }
        client3.connect(peer: peer, psk: validPSK2, enableBonjour: false)
        try await waitUntil(description: "client3 connected with validPSK2") {
            if case .connected = client3.state { return true }
            return false
        }

        // Wait past the 0.5s throttle window to confirm PreRotate-ThrottledStale never fires
        try await Task.sleep(for: .milliseconds(650))
        client3.onSnapshotEventForTesting = nil
        XCTAssertFalse(postRotationEvents.contains("PreRotate-ThrottledStale"))
        XCTAssertNotEqual(client3.snapshot?.macName, "PreRotate-ThrottledStale")
    }

    func testRemoteAutoSelectRejectsEmptyNodesAndInProgressRoundWithoutStaleSummary() async throws {
        struct FixedHostProber: LatencyProber {
            let latenciesByHost: [String: Int]
            func probe(_ url: URL, timeout: TimeInterval) async -> LatencyResult {
                LatencyResult(url: url, latencyMs: latenciesByHost[url.host ?? ""] ?? 500)
            }
        }

        let state = AppState(
            logger: Logger(capacity: 100, minimumLevel: .debug),
            persistence: makeTempPersistence(),
            nodeSelector: NodeSelector(prober: FixedHostProber(latenciesByHost: ["fast.example.com": 20])),
            remoteControlKeychain: InMemoryRemoteControlKeychain()
        )
        state.settings.iCloudSyncEnabled = false

        let fast = try ProxyURLParser.parse("trojan://pw@fast.example.com:443#FastNode")
        state.nodes = [fast]
        await state.autoSelectBestNode(origin: .manual)
        let staleSummary = try XCTUnwrap(state.lastSelectionReport?.summary)

        let psk = makePSK(0x44)
        let server = RemoteControlServer(
            deviceID: state.remoteControlServerConfig.deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()

        let peer = PairedMacPeer(
            deviceID: state.remoteControlServerConfig.deviceID,
            displayName: "AutoSelectGuard Mac",
            port: boundPort,
            manualHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: peer, psk: psk, enableBonjour: false)

        try await waitUntil(description: "connected for autoSelect guard tests") {
            if case .connected = client.state { return true }
            return false
        }

        // 1. In-progress round (directMeasurementID != nil) must fail without returning stale summary
        state.directMeasurementID = UUID()
        let busyResp = try await client.send(.autoSelectBestNode)
        state.directMeasurementID = nil
        XCTAssertFalse(busyResp.ok)
        XCTAssertNil(busyResp.message)
        XCTAssertNotEqual(busyResp.errorMessage, staleSummary)
        XCTAssertTrue(busyResp.errorMessage?.contains("正在进行中") == true, "got: \(busyResp.errorMessage ?? "nil")")

        // 2. Empty nodes must fail without returning stale summary
        state.nodes = []
        state.currentNodeId = nil
        let emptyResp = try await client.send(.autoSelectBestNode)
        XCTAssertFalse(emptyResp.ok)
        XCTAssertNil(emptyResp.message)
        XCTAssertNotEqual(emptyResp.errorMessage, staleSummary)
        XCTAssertTrue(emptyResp.errorMessage?.contains("没有可用节点") == true, "got: \(emptyResp.errorMessage ?? "nil")")

        // 3. Stale tunnelError before healthy round is cleared and fresh report summary is returned
        state.nodes = [fast]
        state.tunnelError = "stale tunnel error"
        let okResp = try await client.send(.autoSelectBestNode)
        XCTAssertTrue(okResp.ok)
        XCTAssertNil(okResp.errorMessage)
        XCTAssertNil(state.tunnelError)
        XCTAssertEqual(okResp.message, state.lastSelectionReport?.summary)
    }

    func testBonjourDiscoveryAndEncryptedHandshakeWithTailscaleOff() async throws {
        let state = makeState()
        let node1 = try ProxyURLParser.parse("trojan://pw@node1.example.com:443#Node1")
        let node2 = try ProxyURLParser.parse("vless://11111111-2222-3333-4444-555555555555@node2.example.com:443#Node2")
        state.nodes = [node1, node2]
        state.currentNodeId = node1.id

        let deviceID = UUID()
        state.remoteControlServerConfig.deviceID = deviceID
        let psk = makePSK(0x7A)
        let server = RemoteControlServer(
            deviceID: deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: true,
            bindHost: nil,
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let boundPort = try await server.start()
        XCTAssertGreaterThan(boundPort, 0)

        let peer = PairedMacPeer(
            deviceID: deviceID,
            displayName: "Bonjour Mac",
            port: boundPort,
            tailscaleHost: nil,
            manualHost: nil,
            lanHintHost: nil
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(peer: peer, psk: psk, enableBonjour: true)

        try await waitUntil(timeout: 4.5, description: "pure-LAN Bonjour discovery & encrypted handshake") {
            if case .connected(channel: .lanBonjour, rttMs: _) = client.state {
                return true
            }
            return false
        }

        let pingResp = try await client.send(.ping)
        XCTAssertTrue(pingResp.ok)
        XCTAssertEqual(pingResp.message, "pong")

        let selectResp = try await client.send(.selectNode(nodeID: node2.id))
        XCTAssertTrue(selectResp.ok)
        XCTAssertEqual(state.currentNodeId, node2.id)
    }

    func testSameSubnetLanHintFallbackWinsWhenBonjourUnavailableAndTailscaleDead() async throws {
        let state = makeState()
        let deviceID = UUID()
        state.remoteControlServerConfig.deviceID = deviceID
        let psk = makePSK(0x81)

        // Start live server with Bonjour disabled (simulates FTTR router dropping mDNS multicast)
        let server = RemoteControlServer(
            deviceID: deviceID,
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { server.stop() }
        let livePort = try await server.start()

        // Acquire a guaranteed-closed port to simulate disconnected Tailscale endpoint
        let deadServer = RemoteControlServer(
            deviceID: UUID(),
            psk: psk,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                RemoteControlResponse(requestID: request.id, ok: false)
            }
        )
        let deadPort = try await deadServer.start()
        deadServer.stop()

        let peer = PairedMacPeer(
            deviceID: deviceID,
            displayName: "FTTR LAN Mac",
            port: livePort,
            tailscaleHost: "127.0.0.1",
            manualHost: nil,
            lanHintHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(
            peer: peer,
            psk: psk,
            enableBonjour: true,
            overrideFallbackCandidatesForTesting: [
                .direct(host: "127.0.0.1", port: livePort, transport: .lanBonjour, isUnverifiedLanHint: true),
                .direct(host: "127.0.0.1", port: deadPort, transport: .tailscale, isUnverifiedLanHint: false),
            ]
        )

        try await waitUntil(timeout: 4.0, description: "same-subnet lanHintHost fallback connected via lanBonjour") {
            if case .connected(channel: .lanBonjour, rttMs: _) = client.state {
                return true
            }
            return false
        }

        let pingResp = try await client.send(.ping)
        XCTAssertTrue(pingResp.ok)
    }

    func testUnverifiedLanHintAuthFailureDoesNotMaskValidTailscaleFallback() async throws {
        let deviceID = UUID()
        let realPSK = makePSK(0x91)
        let wrongPSK = makePSK(0x92)

        // Stranger server on same subnet with same deviceID but wrong PSK -> triggers authenticationFailed on lanHintHost
        let strangerServer = RemoteControlServer(
            deviceID: deviceID,
            psk: wrongPSK,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                RemoteControlResponse(requestID: request.id, ok: false)
            }
        )
        defer { strangerServer.stop() }
        let strangerPort = try await strangerServer.start()

        let state = makeState()
        state.remoteControlServerConfig.deviceID = deviceID
        let realServer = RemoteControlServer(
            deviceID: deviceID,
            psk: realPSK,
            preferredPort: 0,
            advertiseBonjour: false,
            bindHost: .ipv4(.loopback),
            commandHandler: { request in
                await state.handleRemoteCommand(request)
            }
        )
        defer { realServer.stop() }
        let realPort = try await realServer.start()

        let peer = PairedMacPeer(
            deviceID: deviceID,
            displayName: "Real Mac",
            port: realPort,
            tailscaleHost: "127.0.0.1",
            manualHost: nil,
            lanHintHost: "127.0.0.1"
        )
        let client = RemoteControlClient()
        defer { client.disconnect() }
        client.connect(
            peer: peer,
            psk: realPSK,
            enableBonjour: false,
            overrideFallbackCandidatesForTesting: [
                .direct(host: "127.0.0.1", port: strangerPort, transport: .lanBonjour, isUnverifiedLanHint: true),
                .direct(host: "127.0.0.1", port: realPort, transport: .tailscale, isUnverifiedLanHint: false),
            ]
        )

        try await waitUntil(timeout: 4.0, description: "valid Tailscale fallback wins despite unverified lanHintHost auth mismatch") {
            if case .connected(channel: .tailscale, rttMs: _) = client.state {
                return true
            }
            return false
        }
    }

    func testExtractBonjourDeviceIDSupportsStringAndDataTXTRecords() {
        var stringRecord = NWTXTRecord()
        let id = UUID().uuidString
        stringRecord["id"] = id
        XCTAssertEqual(RemoteControlClient.extractBonjourDeviceID(from: .bonjour(stringRecord)), id)

        var dataRecord = NWTXTRecord()
        dataRecord.setEntry(.data(Data("  \(id)\n".utf8)), for: "id")
        XCTAssertEqual(RemoteControlClient.extractBonjourDeviceID(from: .bonjour(dataRecord)), id)

        XCTAssertNil(RemoteControlClient.extractBonjourDeviceID(from: .none))
    }
}
