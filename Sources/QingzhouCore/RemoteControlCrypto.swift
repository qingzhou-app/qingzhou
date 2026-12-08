import CryptoKit
import Foundation
import os
import Security

/// 远程控制加密握手与会话加解密错误。
public enum RemoteControlCryptoError: Error, Equatable, Sendable {
    case invalidPSKLength
    case unsupportedVersion(Int)
    case deviceIDMismatch
    case invalidPublicKey
    case invalidNonceLength
    case authenticationFailed
    case decryptionFailed
    case counterExhausted
}

/// 握手第 1 步：客户端发起的明文 `ClientHello`。
public struct RemoteControlClientHello: Codable, Sendable, Equatable {
    public var v: Int
    public var type: String
    public var deviceID: UUID
    public var clientPubKey: Data
    public var clientNonce: Data

    public init(
        v: Int = RemoteControlProtocolConstants.version,
        type: String = "clientHello",
        deviceID: UUID,
        clientPubKey: Data,
        clientNonce: Data
    ) {
        self.v = v
        self.type = type
        self.deviceID = deviceID
        self.clientPubKey = clientPubKey
        self.clientNonce = clientNonce
    }
}

/// 握手第 2 步：服务端回复的明文 `ServerHello`。
public struct RemoteControlServerHello: Codable, Sendable, Equatable {
    public var type: String
    public var serverPubKey: Data
    public var serverNonce: Data
    public var serverProof: Data

    public init(
        type: String = "serverHello",
        serverPubKey: Data,
        serverNonce: Data,
        serverProof: Data
    ) {
        self.type = type
        self.serverPubKey = serverPubKey
        self.serverNonce = serverNonce
        self.serverProof = serverProof
    }
}

/// 握手第 3 步：客户端回复的明文 `ClientAuth`。
public struct RemoteControlClientAuth: Codable, Sendable, Equatable {
    public var type: String
    public var clientProof: Data

    public init(
        type: String = "clientAuth",
        clientProof: Data
    ) {
        self.type = type
        self.clientProof = clientProof
    }
}

/// 双向会话密钥（客户端到服务端 `c2sKey`、服务端到客户端 `s2cKey`）。
public struct RemoteControlSessionKeys: Sendable {
    public let c2sKey: SymmetricKey
    public let s2cKey: SymmetricKey

    public init(c2sKey: SymmetricKey, s2cKey: SymmetricKey) {
        self.c2sKey = c2sKey
        self.s2cKey = s2cKey
    }
}

private enum RemoteControlCryptoSupport {
    static let requiredPSKBytes = 32
    static let requiredPublicKeyBytes = 32
    static let requiredNonceBytes = 32
    static let tagBytes = 16

    static let serverProofDomain = Data("qz-rc-v1-server".utf8)
    static let clientProofDomain = Data("qz-rc-v1-client".utf8)
    static let c2sInfo = Data("qz-rc-v1-c2s".utf8)
    static let s2cInfo = Data("qz-rc-v1-s2c".utf8)

    static func validatePSK(_ psk: Data) throws -> Data {
        guard psk.count == requiredPSKBytes else {
            throw RemoteControlCryptoError.invalidPSKLength
        }
        return Data(psk)
    }

    static func randomBytes(count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else {
                return errSecParam
            }
            return SecRandomCopyBytes(kSecRandomDefault, count, baseAddress)
        }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with status \(status)")
        return data
    }

    static func parsePublicKey(_ raw: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard raw.count == requiredPublicKeyBytes,
              let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw) else {
            throw RemoteControlCryptoError.invalidPublicKey
        }
        return key
    }

    static func computeTranscript(
        version: Int,
        deviceID: UUID,
        clientPubKey: Data,
        clientNonce: Data,
        serverPubKey: Data,
        serverNonce: Data
    ) -> Data {
        var input = Data(capacity: 4 + 16 + 32 + 32 + 32 + 32)
        var versionBE = UInt32(version).bigEndian
        withUnsafeBytes(of: &versionBE) { input.append(contentsOf: $0) }
        withUnsafeBytes(of: deviceID.uuid) { input.append(contentsOf: $0) }
        input.append(clientPubKey)
        input.append(clientNonce)
        input.append(serverPubKey)
        input.append(serverNonce)
        return Data(SHA256.hash(data: input))
    }

    private static func makeAuthMessage(domain: Data, transcript: Data) -> Data {
        var message = Data(capacity: domain.count + transcript.count)
        message.append(domain)
        message.append(transcript)
        return message
    }

    static func computeProof(domain: Data, transcript: Data, using pskKey: SymmetricKey) -> Data {
        let message = makeAuthMessage(domain: domain, transcript: transcript)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: pskKey))
    }

    static func verifyProof(
        _ proof: Data,
        domain: Data,
        transcript: Data,
        using pskKey: SymmetricKey
    ) throws {
        let message = makeAuthMessage(domain: domain, transcript: transcript)
        guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message, using: pskKey) else {
            throw RemoteControlCryptoError.authenticationFailed
        }
    }

    static func deriveSessionKeys(
        privateKey: Curve25519.KeyAgreement.PrivateKey,
        peerPublicKey: Curve25519.KeyAgreement.PublicKey,
        psk: Data,
        clientNonce: Data,
        serverNonce: Data
    ) throws -> RemoteControlSessionKeys {
        let sharedSecret: SharedSecret
        do {
            sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey)
        } catch {
            throw RemoteControlCryptoError.invalidPublicKey
        }

        let sharedBytes = sharedSecret.withUnsafeBytes { Data($0) }
        var ikmBytes = Data(capacity: sharedBytes.count + psk.count)
        ikmBytes.append(sharedBytes)
        ikmBytes.append(psk)
        let ikm = SymmetricKey(data: ikmBytes)

        var salt = Data(capacity: clientNonce.count + serverNonce.count)
        salt.append(clientNonce)
        salt.append(serverNonce)

        let c2sKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: c2sInfo,
            outputByteCount: requiredPSKBytes
        )
        let s2cKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: s2cInfo,
            outputByteCount: requiredPSKBytes
        )
        return RemoteControlSessionKeys(c2sKey: c2sKey, s2cKey: s2cKey)
    }
}

/// 客户端双向认证与密钥协商握手状态机（iOS 端）。
public struct RemoteControlHandshakeClient: Sendable {
    private let deviceID: UUID
    private let pskData: Data
    private let pskKey: SymmetricKey
    private let privateKey: Curve25519.KeyAgreement.PrivateKey
    private let clientNonce: Data
    private let clientHello: RemoteControlClientHello

    public init(deviceID: UUID, psk: Data) throws {
        let validatedPSK = try RemoteControlCryptoSupport.validatePSK(psk)
        let ephemeralKey = Curve25519.KeyAgreement.PrivateKey()
        let nonce = RemoteControlCryptoSupport.randomBytes(count: RemoteControlCryptoSupport.requiredNonceBytes)

        self.deviceID = deviceID
        self.pskData = validatedPSK
        self.pskKey = SymmetricKey(data: validatedPSK)
        self.privateKey = ephemeralKey
        self.clientNonce = nonce
        self.clientHello = RemoteControlClientHello(
            v: RemoteControlProtocolConstants.version,
            type: "clientHello",
            deviceID: deviceID,
            clientPubKey: ephemeralKey.publicKey.rawRepresentation,
            clientNonce: nonce
        )
    }

    public func makeClientHello() -> RemoteControlClientHello {
        clientHello
    }

    public func processServerHello(
        _ hello: RemoteControlServerHello
    ) throws -> (clientAuth: RemoteControlClientAuth, cipher: RemoteControlSessionCipher) {
        guard hello.type == "serverHello" else {
            throw RemoteControlCryptoError.authenticationFailed
        }
        let serverPubKey = try RemoteControlCryptoSupport.parsePublicKey(hello.serverPubKey)
        guard hello.serverNonce.count == RemoteControlCryptoSupport.requiredNonceBytes else {
            throw RemoteControlCryptoError.invalidNonceLength
        }

        let serverPubKeyData = Data(hello.serverPubKey)
        let serverNonceData = Data(hello.serverNonce)
        let transcript = RemoteControlCryptoSupport.computeTranscript(
            version: clientHello.v,
            deviceID: deviceID,
            clientPubKey: clientHello.clientPubKey,
            clientNonce: clientNonce,
            serverPubKey: serverPubKeyData,
            serverNonce: serverNonceData
        )

        try RemoteControlCryptoSupport.verifyProof(
            hello.serverProof,
            domain: RemoteControlCryptoSupport.serverProofDomain,
            transcript: transcript,
            using: pskKey
        )

        let keys = try RemoteControlCryptoSupport.deriveSessionKeys(
            privateKey: privateKey,
            peerPublicKey: serverPubKey,
            psk: pskData,
            clientNonce: clientNonce,
            serverNonce: serverNonceData
        )

        let clientProof = RemoteControlCryptoSupport.computeProof(
            domain: RemoteControlCryptoSupport.clientProofDomain,
            transcript: transcript,
            using: pskKey
        )
        return (
            clientAuth: RemoteControlClientAuth(clientProof: clientProof),
            cipher: RemoteControlSessionCipher(keys: keys, role: .client)
        )
    }
}

/// 服务端双向认证与密钥协商握手状态机（macOS 端）。
public final class RemoteControlHandshakeServer: Sendable {
    private enum State: Sendable {
        case awaitingClientHello
        case awaitingClientAuth(transcript: Data, keys: RemoteControlSessionKeys)
        case finished
    }

    private let deviceID: UUID
    private let pskData: Data
    private let pskKey: SymmetricKey
    private let state = OSAllocatedUnfairLock<State>(initialState: .awaitingClientHello)

    public init(deviceID: UUID, psk: Data) throws {
        let validatedPSK = try RemoteControlCryptoSupport.validatePSK(psk)
        self.deviceID = deviceID
        self.pskData = validatedPSK
        self.pskKey = SymmetricKey(data: validatedPSK)
    }

    public func processClientHello(_ hello: RemoteControlClientHello) throws -> RemoteControlServerHello {
        try state.withLock { currentState in
            guard case .awaitingClientHello = currentState else {
                throw RemoteControlCryptoError.authenticationFailed
            }
            guard hello.v == RemoteControlProtocolConstants.version else {
                throw RemoteControlCryptoError.unsupportedVersion(hello.v)
            }
            guard hello.type == "clientHello" else {
                throw RemoteControlCryptoError.authenticationFailed
            }
            guard hello.deviceID == deviceID else {
                throw RemoteControlCryptoError.deviceIDMismatch
            }
            let clientPubKey = try RemoteControlCryptoSupport.parsePublicKey(hello.clientPubKey)
            guard hello.clientNonce.count == RemoteControlCryptoSupport.requiredNonceBytes else {
                throw RemoteControlCryptoError.invalidNonceLength
            }

            let clientPubKeyData = Data(hello.clientPubKey)
            let clientNonceData = Data(hello.clientNonce)

            let serverPrivateKey = Curve25519.KeyAgreement.PrivateKey()
            let serverPubKeyData = serverPrivateKey.publicKey.rawRepresentation
            let serverNonceData = RemoteControlCryptoSupport.randomBytes(
                count: RemoteControlCryptoSupport.requiredNonceBytes
            )

            let keys = try RemoteControlCryptoSupport.deriveSessionKeys(
                privateKey: serverPrivateKey,
                peerPublicKey: clientPubKey,
                psk: pskData,
                clientNonce: clientNonceData,
                serverNonce: serverNonceData
            )

            let transcript = RemoteControlCryptoSupport.computeTranscript(
                version: hello.v,
                deviceID: deviceID,
                clientPubKey: clientPubKeyData,
                clientNonce: clientNonceData,
                serverPubKey: serverPubKeyData,
                serverNonce: serverNonceData
            )
            let serverProof = RemoteControlCryptoSupport.computeProof(
                domain: RemoteControlCryptoSupport.serverProofDomain,
                transcript: transcript,
                using: pskKey
            )

            currentState = .awaitingClientAuth(transcript: transcript, keys: keys)
            return RemoteControlServerHello(
                serverPubKey: serverPubKeyData,
                serverNonce: serverNonceData,
                serverProof: serverProof
            )
        }
    }

    public func verifyClientAuth(_ auth: RemoteControlClientAuth) throws -> RemoteControlSessionCipher {
        let (transcript, keys) = try state.withLock { currentState -> (Data, RemoteControlSessionKeys) in
            guard case .awaitingClientAuth(let transcript, let keys) = currentState else {
                throw RemoteControlCryptoError.authenticationFailed
            }
            currentState = .finished
            return (transcript, keys)
        }

        guard auth.type == "clientAuth" else {
            throw RemoteControlCryptoError.authenticationFailed
        }

        try RemoteControlCryptoSupport.verifyProof(
            auth.clientProof,
            domain: RemoteControlCryptoSupport.clientProofDomain,
            transcript: transcript,
            using: pskKey
        )

        return RemoteControlSessionCipher(keys: keys, role: .server)
    }
}

/// 双向单调递增序号 `ChaChaPoly` AEAD 帧加解密器（4 字节 0x00 || 8 字节大端序号）。
public struct RemoteControlSessionCipher: Sendable {
    public enum Role: Sendable, Equatable {
        case client
        case server
    }

    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private var sendCounter: UInt64
    private var recvCounter: UInt64

    public init(keys: RemoteControlSessionKeys, role: Role) {
        self.init(keys: keys, role: role, initialSendCounter: 0, initialRecvCounter: 0)
    }

    init(
        keys: RemoteControlSessionKeys,
        role: Role,
        initialSendCounter: UInt64,
        initialRecvCounter: UInt64
    ) {
        switch role {
        case .client:
            self.sendKey = keys.c2sKey
            self.recvKey = keys.s2cKey
        case .server:
            self.sendKey = keys.s2cKey
            self.recvKey = keys.c2sKey
        }
        self.sendCounter = initialSendCounter
        self.recvCounter = initialRecvCounter
    }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        guard sendCounter < UInt64.max else {
            throw RemoteControlCryptoError.counterExhausted
        }
        let sealedBox: ChaChaPoly.SealedBox
        do {
            let nonce = try Self.makeNonce(counter: sendCounter)
            sealedBox = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce)
        } catch {
            throw RemoteControlCryptoError.decryptionFailed
        }
        sendCounter += 1

        var combined = Data(capacity: sealedBox.ciphertext.count + sealedBox.tag.count)
        combined.append(sealedBox.ciphertext)
        combined.append(sealedBox.tag)
        return combined
    }

    public mutating func open(_ combined: Data) throws -> Data {
        guard recvCounter < UInt64.max else {
            throw RemoteControlCryptoError.counterExhausted
        }
        guard combined.count >= RemoteControlCryptoSupport.tagBytes else {
            throw RemoteControlCryptoError.decryptionFailed
        }

        let ciphertext = combined.dropLast(RemoteControlCryptoSupport.tagBytes)
        let tag = combined.suffix(RemoteControlCryptoSupport.tagBytes)
        let plaintext: Data
        do {
            let nonce = try Self.makeNonce(counter: recvCounter)
            let sealedBox = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            plaintext = try ChaChaPoly.open(sealedBox, using: recvKey)
        } catch {
            throw RemoteControlCryptoError.decryptionFailed
        }
        recvCounter += 1
        return plaintext
    }

    private static func makeNonce(counter: UInt64) throws -> ChaChaPoly.Nonce {
        var raw = Data(capacity: 12)
        raw.append(contentsOf: [0, 0, 0, 0])
        var bigEndian = counter.bigEndian
        withUnsafeBytes(of: &bigEndian) { raw.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: raw)
    }
}
