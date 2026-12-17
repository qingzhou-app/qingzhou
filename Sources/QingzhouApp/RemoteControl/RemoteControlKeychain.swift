import Foundation
import os
import Security

/// 远程控制钥匙串服务与账号命名约定。
public enum RemoteControlKeychainAccount: Sendable {
    public static let service = "com.sbraveyoung.qingzhou.remote-control"
    public static let serverPSK = "server-psk"

    public static func peer(_ deviceID: UUID) -> String {
        "peer-\(deviceID.uuidString)"
    }
}

/// 远程控制钥匙串操作错误。
public enum RemoteControlKeychainError: Error, Equatable, Sendable {
    case unexpectedStatus(OSStatus)
    case invalidData
}

/// 远程控制 PSK 密钥存储抽象（仅存本机钥匙串，绝不同步 iCloud）。
public protocol RemoteControlKeychainStore: Sendable {
    func readSecret(account: String) throws -> Data?
    func writeSecret(_ data: Data, account: String) throws
    func deleteSecret(account: String) throws
}

/// 基于 Security.framework 的系统钥匙串实现（显式禁用 iCloud 同步，仅本机首次解锁后可访问）。
public struct SystemRemoteControlKeychain: RemoteControlKeychainStore {
    public let service: String

    public init(service: String = RemoteControlKeychainAccount.service) {
        self.service = service
    }

    public func readSecret(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue as CFBoolean
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw RemoteControlKeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data else {
            throw RemoteControlKeychainError.invalidData
        }
        return data
    }

    public func writeSecret(_ data: Data, account: String) throws {
        let normalizedData = Data(data)
        let query = baseQuery(account: account)
        let attributes = updateAttributes(for: normalizedData)

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw RemoteControlKeychainError.unexpectedStatus(updateStatus)
        }

        let addStatus = SecItemAdd(addQuery(for: normalizedData, account: account) as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        if addStatus == errSecDuplicateItem {
            let retryStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard retryStatus == errSecSuccess else {
                throw RemoteControlKeychainError.unexpectedStatus(retryStatus)
            }
            return
        }
        throw RemoteControlKeychainError.unexpectedStatus(addStatus)
    }

    public func deleteSecret(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw RemoteControlKeychainError.unexpectedStatus(status)
    }

    func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as CFBoolean,
            // 显式启用 Data Protection Keychain，使 macOS 真正生效 kSecAttrAccessible 并避免签名变动弹窗阻塞。
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as CFBoolean,
        ]
    }

    func addQuery(for data: Data, account: String) -> [String: Any] {
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return query
    }

    func updateAttributes(for data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }
}

/// 线程安全的内存钥匙串替身，供单元测试使用（避免触发 macOS 登录钥匙串弹窗）。
public final class InMemoryRemoteControlKeychain: RemoteControlKeychainStore {
    private let storage: OSAllocatedUnfairLock<[String: Data]>

    public init(initialSecrets: [String: Data] = [:]) {
        let normalized = initialSecrets.mapValues { Data($0) }
        self.storage = OSAllocatedUnfairLock(initialState: normalized)
    }

    public func readSecret(account: String) throws -> Data? {
        storage.withLock { $0[account] }
    }

    public func writeSecret(_ data: Data, account: String) throws {
        let normalized = Data(data)
        storage.withLock { $0[account] = normalized }
    }

    public func deleteSecret(account: String) throws {
        storage.withLock { _ = $0.removeValue(forKey: account) }
    }
}
