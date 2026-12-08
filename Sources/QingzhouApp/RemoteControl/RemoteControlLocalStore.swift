import Foundation
import os
import QingzhouCore
import Security

/// 远程控制本地隔离存储：
/// 仅读写 `remote-control-server.json` 与 `remote-control-peers.json`，
/// 绝不写入 `Persistence.Snapshot`、`state.json` 或 `CloudVault`。
public final class RemoteControlLocalStore: Sendable {
    public static let serverConfigFileName = "remote-control-server"
    public static let peersFileName = "remote-control-peers"

    private static let requiredSecretBytes = 32

    private let persistence: Persistence
    private let mutationLock = OSAllocatedUnfairLock<Void>(initialState: ())

    public init(persistence: Persistence) {
        self.persistence = persistence
    }

    public func loadServerConfig() -> RemoteControlServerConfig {
        persistence.load(RemoteControlServerConfig.self, name: Self.serverConfigFileName)
            ?? RemoteControlServerConfig()
    }

    public func saveServerConfig(_ config: RemoteControlServerConfig) throws {
        try mutationLock.withLock {
            try persistence.save(config, name: Self.serverConfigFileName)
        }
    }

    public func loadPeers() -> [PairedMacPeer] {
        persistence.load([PairedMacPeer].self, name: Self.peersFileName) ?? []
    }

    public func savePeers(_ peers: [PairedMacPeer]) throws {
        try mutationLock.withLock {
            try persistence.save(peers, name: Self.peersFileName)
        }
    }

    @discardableResult
    public func upsertPeer(_ peer: PairedMacPeer) throws -> [PairedMacPeer] {
        try mutationLock.withLock {
            var peers = persistence.load([PairedMacPeer].self, name: Self.peersFileName) ?? []
            if let existingIndex = peers.firstIndex(where: { $0.deviceID == peer.deviceID }) {
                peers[existingIndex] = peer
                var keptPrimary = false
                peers.removeAll { candidate in
                    guard candidate.deviceID == peer.deviceID else { return false }
                    if !keptPrimary {
                        keptPrimary = true
                        return false
                    }
                    return true
                }
            } else {
                peers.append(peer)
            }
            try persistence.save(peers, name: Self.peersFileName)
            return peers
        }
    }

    @discardableResult
    public func removePeer(deviceID: UUID) throws -> [PairedMacPeer] {
        try mutationLock.withLock {
            var peers = persistence.load([PairedMacPeer].self, name: Self.peersFileName) ?? []
            peers.removeAll { $0.deviceID == deviceID }
            try persistence.save(peers, name: Self.peersFileName)
            return peers
        }
    }

    public func ensureServerSecret(keychain: any RemoteControlKeychainStore) throws -> Data {
        try mutationLock.withLock {
            if let existing = try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK),
               existing.count == Self.requiredSecretBytes {
                return existing
            }
            return try generateAndStoreServerSecretLocked(keychain: keychain)
        }
    }

    public func rotateServerSecret(keychain: any RemoteControlKeychainStore) throws -> Data {
        try mutationLock.withLock {
            try generateAndStoreServerSecretLocked(keychain: keychain)
        }
    }

    private func generateAndStoreServerSecretLocked(keychain: any RemoteControlKeychainStore) throws -> Data {
        let secret = try Self.generateRandomSecret()
        try keychain.writeSecret(secret, account: RemoteControlKeychainAccount.serverPSK)
        return secret
    }

    private static func generateRandomSecret() throws -> Data {
        var data = Data(count: requiredSecretBytes)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, requiredSecretBytes, baseAddress)
        }
        guard status == errSecSuccess else {
            throw RemoteControlKeychainError.unexpectedStatus(status)
        }
        return data
    }
}
