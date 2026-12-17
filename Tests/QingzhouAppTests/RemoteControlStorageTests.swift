import Foundation
import Security
import XCTest
import QingzhouCore
@testable import QingzhouApp

final class RemoteControlStorageTests: XCTestCase {
    func testRemoteControlNeverEntersSnapshotOrCloudVault() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vaultContainer = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: vaultContainer)
        }

        let persistence = Persistence(directory: dir)
        let node = Node(name: "Tokyo 01", protocolType: .trojan, host: "tokyo.example.com", port: 443, password: "pw")
        let baseline = Persistence.Snapshot(nodes: [node], settings: Settings(), currentNodeId: node.id)
        try persistence.saveSnapshot(baseline)
        let beforeStateData = try Data(contentsOf: dir.appendingPathComponent("state.json"))
        let beforeLastGoodData = try Data(contentsOf: dir.appendingPathComponent("state-last-good.json"))

        let vaultStore = CloudVaultStore(containerProvider: { vaultContainer })
        let baselineHash = try VaultSnapshotNormalizer.contentHash(of: VaultSnapshotNormalizer.normalized(baseline))
        let vaultDoc = VaultDocument(
            revision: 1,
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deviceName: "TestMac",
            snapshot: baseline,
            contentHash: baselineHash
        )
        try await vaultStore.save(vaultDoc)
        let vaultDocURL = vaultContainer
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent(CloudVaultStore.fileName)
        let beforeVaultData = try Data(contentsOf: vaultDocURL)

        let store = RemoteControlLocalStore(persistence: persistence)
        let keychain = InMemoryRemoteControlKeychain()
        let serverSecret = try store.ensureServerSecret(keychain: keychain)
        XCTAssertEqual(serverSecret.count, 32)

        var cfg = store.loadServerConfig()
        XCTAssertFalse(cfg.enabled)
        XCTAssertEqual(cfg.preferredPort, RemoteControlProtocolConstants.defaultPort)
        XCTAssertTrue(cfg.tailscaleControlBypassEnabled)
        cfg.enabled = true
        try store.saveServerConfig(cfg)

        let peerID = UUID()
        let peerSecret = Data((0..<32).map { UInt8(($0 &+ 0x33) & 0xFF) })
        try keychain.writeSecret(peerSecret, account: RemoteControlKeychainAccount.peer(peerID))
        let peer = PairedMacPeer(
            deviceID: peerID,
            displayName: "My Mac",
            port: 19527,
            tailscaleHost: "100.110.130.66",
            manualHost: nil,
            lanHintHost: "192.168.1.5",
            pairedAt: Date(timeIntervalSince1970: 1_700_000_123)
        )
        _ = try store.upsertPeer(peer)

        // state.json, state-last-good.json, and CloudVault document bytes must remain completely untouched
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("state.json")), beforeStateData)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("state-last-good.json")), beforeLastGoodData)
        XCTAssertEqual(try Data(contentsOf: vaultDocURL), beforeVaultData)

        let serverURL = dir.appendingPathComponent("\(RemoteControlLocalStore.serverConfigFileName).json")
        let peersURL = dir.appendingPathComponent("\(RemoteControlLocalStore.peersFileName).json")
        let serverJSON = try String(contentsOf: serverURL, encoding: .utf8)
        let peersJSON = try String(contentsOf: peersURL, encoding: .utf8)

        let serverSecretURLSafe = serverSecret.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let peerSecretURLSafe = peerSecret.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        for forbidden in [
            serverSecret.base64EncodedString(),
            serverSecretURLSafe,
            peerSecret.base64EncodedString(),
            peerSecretURLSafe,
        ] {
            XCTAssertFalse(serverJSON.contains(forbidden))
            XCTAssertFalse(peersJSON.contains(forbidden))
        }

        #if os(macOS)
        let serverAttrs = try FileManager.default.attributesOfItem(atPath: serverURL.path)
        XCTAssertEqual(serverAttrs[.posixPermissions] as? Int, 0o600)
        let peersAttrs = try FileManager.default.attributesOfItem(atPath: peersURL.path)
        XCTAssertEqual(peersAttrs[.posixPermissions] as? Int, 0o600)
        #endif

        // Verify SystemRemoteControlKeychain query attributes without touching macOS login keychain
        XCTAssertEqual(RemoteControlKeychainAccount.service, "com.sbraveyoung.qingzhou.remote-control")
        XCTAssertEqual(RemoteControlKeychainAccount.serverPSK, "server-psk")
        XCTAssertEqual(RemoteControlKeychainAccount.peer(peerID), "peer-\(peerID.uuidString)")

        let systemKeychain = SystemRemoteControlKeychain()
        let baseQuery = systemKeychain.baseQuery(account: RemoteControlKeychainAccount.serverPSK)
        XCTAssertEqual(baseQuery[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(baseQuery[kSecAttrService as String] as? String, "com.sbraveyoung.qingzhou.remote-control")
        XCTAssertEqual(baseQuery[kSecAttrAccount as String] as? String, "server-psk")
        XCTAssertEqual(baseQuery[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(baseQuery[kSecUseDataProtectionKeychain as String] as? Bool, true)

        let addQuery = systemKeychain.addQuery(for: serverSecret, account: RemoteControlKeychainAccount.serverPSK)
        XCTAssertEqual(
            addQuery[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(addQuery[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(addQuery[kSecValueData as String] as? Data, serverSecret)
    }

    func testRotateServerSecretReplacesKeychainWithNew32ByteRandomKey() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RemoteControlLocalStore(persistence: Persistence(directory: dir))
        let keychain = InMemoryRemoteControlKeychain()

        let first = try store.ensureServerSecret(keychain: keychain)
        XCTAssertEqual(first.count, 32)
        XCTAssertNotEqual(first, Data(repeating: 0, count: 32))
        XCTAssertEqual(try store.ensureServerSecret(keychain: keychain), first)

        // Invalid length in keychain must be replaced by ensureServerSecret
        try keychain.writeSecret(Data(repeating: 0xAA, count: 16), account: RemoteControlKeychainAccount.serverPSK)
        let regenerated = try store.ensureServerSecret(keychain: keychain)
        XCTAssertEqual(regenerated.count, 32)
        XCTAssertEqual(try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK), regenerated)

        let rotated = try store.rotateServerSecret(keychain: keychain)
        XCTAssertEqual(rotated.count, 32)
        XCTAssertNotEqual(rotated, regenerated)
        XCTAssertEqual(try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK), rotated)
        XCTAssertEqual(try store.ensureServerSecret(keychain: keychain), rotated)

        try keychain.deleteSecret(account: RemoteControlKeychainAccount.serverPSK)
        XCTAssertNil(try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK))
    }

    func testPeerUpsertAndRemoveRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RemoteControlLocalStore(persistence: Persistence(directory: dir))
        XCTAssertTrue(store.loadPeers().isEmpty)

        let id1 = UUID()
        let id2 = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let peer1 = PairedMacPeer(
            deviceID: id1,
            displayName: "Mac Studio",
            port: 19527,
            tailscaleHost: "100.64.0.10",
            manualHost: nil,
            lanHintHost: "192.168.1.10",
            pairedAt: t0
        )
        let peer2 = PairedMacPeer(
            deviceID: id2,
            displayName: "MacBook Pro",
            port: 19528,
            tailscaleHost: "100.64.0.11",
            manualHost: "10.0.0.5",
            lanHintHost: "192.168.1.11",
            pairedAt: t0.addingTimeInterval(60)
        )

        XCTAssertEqual(try store.upsertPeer(peer1), [peer1])
        XCTAssertEqual(try store.upsertPeer(peer2), [peer1, peer2])

        var updatedPeer1 = peer1
        updatedPeer1.displayName = "Mac Studio M4"
        updatedPeer1.manualHost = "192.168.1.10"
        updatedPeer1.port = 20001
        let afterUpdate = try store.upsertPeer(updatedPeer1)
        XCTAssertEqual(afterUpdate, [updatedPeer1, peer2])

        // Re-read from disk using fresh RemoteControlLocalStore instance
        let reloadedStore = RemoteControlLocalStore(persistence: Persistence(directory: dir))
        XCTAssertEqual(reloadedStore.loadPeers(), [updatedPeer1, peer2])

        let afterRemove = try store.removePeer(deviceID: id1)
        XCTAssertEqual(afterRemove, [peer2])
        XCTAssertEqual(reloadedStore.loadPeers(), [peer2])

        // Removing unknown deviceID is a clean no-op
        XCTAssertEqual(try store.removePeer(deviceID: UUID()), [peer2])
        XCTAssertEqual(try store.removePeer(deviceID: id2), [])
        XCTAssertEqual(reloadedStore.loadPeers(), [])
    }

    func testNetworkAddressClassifierFindsTailscaleCGNATAndLANIPv4() {
        let snap = RemoteControlNetworkAddresses.classify(interfaces: [
            ("lo0", "127.0.0.1"),
            ("utun4", "10.0.10.1"),
            ("utun8", "100.110.130.66"),
            ("en0", "192.168.124.3"),
            ("en1", "192.168.1.9"),
            ("awdl0", "169.254.1.2"),
            ("llw0", "169.254.2.3"),
        ])
        XCTAssertEqual(snap.tailscaleIPv4, "100.110.130.66")
        XCTAssertEqual(snap.lanIPv4, "192.168.124.3")

        // Prefer en0 even when en1 precedes it in interface list
        let reversedOrder = RemoteControlNetworkAddresses.classify(interfaces: [
            ("en1", "192.168.1.9"),
            ("en0", "192.168.124.3"),
        ])
        XCTAssertEqual(reversedOrder.lanIPv4, "192.168.124.3")

        // Fall back to en1 if en0 only has link-local 169.254.*
        let linkLocalEn0 = RemoteControlNetworkAddresses.classify(interfaces: [
            ("en0", "169.254.44.55"),
            ("en1", "192.168.1.9"),
        ])
        XCTAssertEqual(linkLocalEn0.lanIPv4, "192.168.1.9")

        // Ignore Qingzhou TUN 10.0.10.1, awdl, llw, lo, and CGNAT on non-utun interfaces
        let ignoredOnly = RemoteControlNetworkAddresses.classify(interfaces: [
            ("lo0", "127.0.0.1"),
            ("utun4", "10.0.10.1"),
            ("awdl0", "192.168.50.1"),
            ("llw0", "192.168.50.2"),
            ("en0", "169.254.1.1"),
            ("en2", "10.0.10.1"),
        ])
        XCTAssertNil(ignoredOnly.tailscaleIPv4)
        XCTAssertNil(ignoredOnly.lanIPv4)

        let cgnatOnEn0 = RemoteControlNetworkAddresses.classify(interfaces: [
            ("en0", "100.64.0.5"),
        ])
        XCTAssertNil(cgnatOnEn0.tailscaleIPv4)
        XCTAssertEqual(cgnatOnEn0.lanIPv4, "100.64.0.5")

        // Exact 100.64.0.0/10 CGNAT boundaries
        XCTAssertFalse(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.63.255.255"))
        XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.64.0.0"))
        XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.64.0.1"))
        XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.110.130.66"))
        XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.127.255.254"))
        XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.127.255.255"))
        XCTAssertFalse(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.128.0.0"))
        XCTAssertFalse(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("100.128.0.1"))
        XCTAssertFalse(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("10.0.10.1"))
        XCTAssertFalse(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4("not-an-ip"))

        // Smoke-check live getifaddrs wrapper never leaks loopback / link-local / Qingzhou TUN
        let live = RemoteControlNetworkAddresses.current()
        if let lan = live.lanIPv4 {
            XCTAssertFalse(lan.hasPrefix("127."))
            XCTAssertFalse(lan.hasPrefix("169.254."))
            XCTAssertNotEqual(lan, "10.0.10.1")
        }
        if let ts = live.tailscaleIPv4 {
            XCTAssertTrue(RemoteControlNetworkAddresses.isTailscaleCGNATIPv4(ts))
        }
    }

    func testDialCandidatesNeverIncludeLanHintHost() {
        let lanHintOnly = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: nil,
            manualHost: nil,
            lanHintHost: "192.168.124.3",
            pairedAt: Date()
        )
        XCTAssertNil(RemoteControlEndpointPlanner.fallbackCandidate(for: lanHintOnly))
        XCTAssertFalse(RemoteControlEndpointPlanner.shouldUseManualInsteadOfTailscale(peer: lanHintOnly))

        let lanHintWithWhitespaceTailscale = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: "  \n ",
            manualHost: "\t ",
            lanHintHost: "192.168.124.3",
            pairedAt: Date()
        )
        XCTAssertNil(RemoteControlEndpointPlanner.fallbackCandidate(for: lanHintWithWhitespaceTailscale))
        XCTAssertFalse(RemoteControlEndpointPlanner.shouldUseManualInsteadOfTailscale(peer: lanHintWithWhitespaceTailscale))

        let withManual = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: "100.110.130.66",
            manualHost: "  192.168.124.3  ",
            lanHintHost: "192.168.124.3",
            pairedAt: Date()
        )
        XCTAssertTrue(RemoteControlEndpointPlanner.shouldUseManualInsteadOfTailscale(peer: withManual))
        XCTAssertEqual(
            RemoteControlEndpointPlanner.fallbackCandidate(for: withManual),
            .direct(host: "192.168.124.3", port: 19527, transport: .manual)
        )

        let tsOnly = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Mac",
            port: 19527,
            tailscaleHost: " 100.110.130.66 ",
            manualHost: "   ",
            lanHintHost: "192.168.124.3",
            pairedAt: Date()
        )
        XCTAssertFalse(RemoteControlEndpointPlanner.shouldUseManualInsteadOfTailscale(peer: tsOnly))
        XCTAssertEqual(
            RemoteControlEndpointPlanner.fallbackCandidate(for: tsOnly),
            .direct(host: "100.110.130.66", port: 19527, transport: .tailscale)
        )

        XCTAssertNotEqual(
            RemoteControlEndpointPlanner.Candidate.bonjour(name: "My Mac"),
            RemoteControlEndpointPlanner.Candidate.direct(host: "100.110.130.66", port: 19527, transport: .tailscale)
        )
        XCTAssertEqual(RemoteConnectionChannel.lanBonjour.rawValue, "lanBonjour")
        XCTAssertEqual(RemoteConnectionChannel.tailscale.rawValue, "tailscale")
        XCTAssertEqual(RemoteConnectionChannel.manual.rawValue, "manual")
    }

    func testSameLANSubnetMatchingAndEndpointPlannerFallbackCandidates() {
        let homeSubnets = [
            RemoteControlNetworkAddresses.LANInterfaceSubnet(ipv4: "192.168.124.18", netmask: "255.255.255.0"),
        ]
        XCTAssertTrue(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "192.168.124.3", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "192.168.1.3", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "100.110.130.66", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "127.0.0.1", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "169.254.10.2", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "10.0.10.1", localSubnets: homeSubnets))
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "192.168.124.3", localSubnets: []))

        // Reject overly broad (< /8) or non-contiguous masks
        let badMasks = [
            RemoteControlNetworkAddresses.LANInterfaceSubnet(ipv4: "192.168.124.18", netmask: "0.0.0.0"),
            RemoteControlNetworkAddresses.LANInterfaceSubnet(ipv4: "192.168.124.18", netmask: "255.0.255.0"),
            RemoteControlNetworkAddresses.LANInterfaceSubnet(ipv4: "192.168.124.18", netmask: "255.255.255.255"),
        ]
        XCTAssertFalse(RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: "192.168.124.3", localSubnets: badMasks))

        let peer = PairedMacPeer(
            deviceID: UUID(),
            displayName: "Home Mac",
            port: 19527,
            tailscaleHost: "100.110.130.66",
            manualHost: nil,
            lanHintHost: "192.168.124.3"
        )

        // Same subnet with LAN fallback enabled -> includes unverified lanHintHost AND Tailscale
        let sameSubnetCandidates = RemoteControlEndpointPlanner.fallbackCandidates(
            for: peer,
            enableLanHintFallback: true,
            localLANSubnets: homeSubnets
        )
        XCTAssertEqual(sameSubnetCandidates, [
            .direct(host: "192.168.124.3", port: 19527, transport: .lanBonjour, isUnverifiedLanHint: true),
            .direct(host: "100.110.130.66", port: 19527, transport: .tailscale, isUnverifiedLanHint: false),
        ])

        // Foreign Wi-Fi subnet -> NEVER includes lanHintHost, only Tailscale
        let foreignSubnets = [
            RemoteControlNetworkAddresses.LANInterfaceSubnet(ipv4: "192.168.1.44", netmask: "255.255.255.0"),
        ]
        let foreignCandidates = RemoteControlEndpointPlanner.fallbackCandidates(
            for: peer,
            enableLanHintFallback: true,
            localLANSubnets: foreignSubnets
        )
        XCTAssertEqual(foreignCandidates, [
            .direct(host: "100.110.130.66", port: 19527, transport: .tailscale, isUnverifiedLanHint: false),
        ])

        // When enableLanHintFallback == false -> never includes lanHintHost
        let noLanCandidates = RemoteControlEndpointPlanner.fallbackCandidates(
            for: peer,
            enableLanHintFallback: false,
            localLANSubnets: homeSubnets
        )
        XCTAssertEqual(noLanCandidates, [
            .direct(host: "100.110.130.66", port: 19527, transport: .tailscale, isUnverifiedLanHint: false),
        ])

        // Manual host always wins exclusively
        var manualPeer = peer
        manualPeer.manualHost = "10.20.30.40"
        XCTAssertEqual(
            RemoteControlEndpointPlanner.fallbackCandidates(
                for: manualPeer,
                enableLanHintFallback: true,
                localLANSubnets: homeSubnets
            ),
            [.direct(host: "10.20.30.40", port: 19527, transport: .manual, isUnverifiedLanHint: false)]
        )
    }
}
