import CryptoKit
import Foundation
import XCTest
@testable import QingzhouCore

final class RemoteControlCryptoTests: XCTestCase {
    func testMutualAuthHandshakeAndBidirectionalAEADRoundTrip() throws {
        let deviceID = UUID()
        let psk = Data((0..<32).map { UInt8($0 ^ 0x5A) })
        let clientHS = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
        let serverHS = try RemoteControlHandshakeServer(deviceID: deviceID, psk: psk)

        let ch = clientHS.makeClientHello()
        XCTAssertEqual(ch.v, RemoteControlProtocolConstants.version)
        XCTAssertEqual(ch.type, "clientHello")
        XCTAssertEqual(ch.deviceID, deviceID)
        XCTAssertEqual(ch.clientPubKey.count, 32)
        XCTAssertEqual(ch.clientNonce.count, 32)
        // makeClientHello() must be pure and repeatable within one handshake object
        XCTAssertEqual(clientHS.makeClientHello(), ch)

        // Wire JSON round-trip of ClientHello
        let encoder = RemoteControlWireCodec.makeEncoder()
        let decoder = RemoteControlWireCodec.makeDecoder()
        let chDecoded = try decoder.decode(RemoteControlClientHello.self, from: try encoder.encode(ch))
        XCTAssertEqual(chDecoded, ch)

        let sh = try serverHS.processClientHello(chDecoded)
        XCTAssertEqual(sh.type, "serverHello")
        XCTAssertEqual(sh.serverPubKey.count, 32)
        XCTAssertEqual(sh.serverNonce.count, 32)
        XCTAssertEqual(sh.serverProof.count, 32)
        let shDecoded = try decoder.decode(RemoteControlServerHello.self, from: try encoder.encode(sh))
        XCTAssertEqual(shDecoded, sh)

        var (ca, clientCipher) = try clientHS.processServerHello(shDecoded)
        XCTAssertEqual(ca.type, "clientAuth")
        XCTAssertEqual(ca.clientProof.count, 32)
        let caDecoded = try decoder.decode(RemoteControlClientAuth.self, from: try encoder.encode(ca))
        XCTAssertEqual(caDecoded, ca)

        var serverCipher = try serverHS.verifyClientAuth(caDecoded)

        for i in 0..<5 {
            let msg = Data("ping-\(i)-\(String(repeating: "x", count: i * 17))".utf8)
            let sealedC2S = try clientCipher.seal(msg)
            XCTAssertEqual(sealedC2S.count, msg.count + 16)
            XCTAssertNotEqual(sealedC2S.dropLast(16), msg)
            XCTAssertEqual(try serverCipher.open(sealedC2S), msg)

            let reply = Data("pong-\(i)-\(String(repeating: "y", count: i * 13))".utf8)
            let sealedS2C = try serverCipher.seal(reply)
            XCTAssertEqual(sealedS2C.count, reply.count + 16)
            XCTAssertNotEqual(sealedS2C.dropLast(16), reply)
            XCTAssertEqual(try clientCipher.open(sealedS2C), reply)
        }

        // Empty plaintext (0 bytes) seals to 16-byte tag and opens back to empty Data
        let emptySealed = try clientCipher.seal(Data())
        XCTAssertEqual(emptySealed.count, 16)
        XCTAssertEqual(try serverCipher.open(emptySealed), Data())
    }

    func testHandshakeMatchesExactTranscriptDomainSeparationAndNonceSpec() throws {
        let deviceID = UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!
        let psk = Data((0..<32).map { UInt8($0 &+ 0x10) })
        let pskKey = SymmetricKey(data: psk)

        let clientHS = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
        let serverHS = try RemoteControlHandshakeServer(deviceID: deviceID, psk: psk)

        let ch = clientHS.makeClientHello()
        let sh = try serverHS.processClientHello(ch)
        var (ca, clientCipher) = try clientHS.processServerHello(sh)
        var serverCipher = try serverHS.verifyClientAuth(ca)

        // Independent transcript calculation:
        // SHA256(bigEndianUInt32(1) + uuidBytes(16B) + clientPubKey(32B) + clientNonce(32B) + serverPubKey(32B) + serverNonce(32B))
        var transcriptInput = Data()
        transcriptInput.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        transcriptInput.append(contentsOf: [
            0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x99, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x00
        ])
        transcriptInput.append(ch.clientPubKey)
        transcriptInput.append(ch.clientNonce)
        transcriptInput.append(sh.serverPubKey)
        transcriptInput.append(sh.serverNonce)
        XCTAssertEqual(transcriptInput.count, 148)

        let transcript = Data(SHA256.hash(data: transcriptInput))
        let expectedServerProof = Data(HMAC<SHA256>.authenticationCode(
            for: Data("qz-rc-v1-server".utf8) + transcript,
            using: pskKey
        ))
        let expectedClientProof = Data(HMAC<SHA256>.authenticationCode(
            for: Data("qz-rc-v1-client".utf8) + transcript,
            using: pskKey
        ))
        XCTAssertEqual(sh.serverProof, expectedServerProof)
        XCTAssertEqual(ca.clientProof, expectedClientProof)

        // Verify exact HKDF domain separation ("qz-rc-v1-c2s" != "qz-rc-v1-s2c") and nonce layout:
        // At counter 0 with identical plaintext, c2s and s2c MUST produce distinct ciphertexts/tags
        // and MUST NOT decrypt in the opposite direction.
        let c2sAt0 = try clientCipher.seal(Data("msg-0".utf8))
        let s2cAt0 = try serverCipher.seal(Data("msg-0".utf8))
        XCTAssertNotEqual(c2sAt0, s2cAt0)
        var clientCrossCheck = clientCipher
        XCTAssertThrowsError(try clientCrossCheck.open(c2sAt0)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        var serverCrossCheck = serverCipher
        XCTAssertThrowsError(try serverCrossCheck.open(s2cAt0)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        let c2sCiphertext1 = try clientCipher.seal(Data("msg-1".utf8))
        XCTAssertEqual(try serverCipher.open(c2sAt0), Data("msg-0".utf8))
        XCTAssertEqual(try serverCipher.open(c2sCiphertext1), Data("msg-1".utf8))
        XCTAssertEqual(try clientCipher.open(s2cAt0), Data("msg-0".utf8))

        // Verify Data slices (non-zero startIndex) work cleanly for PSK, seal, and open
        let paddedPSK = Data([0xAA, 0xBB]) + psk + Data([0xCC])
        let slicePSK = paddedPSK[2..<34]
        let sliceClient = try RemoteControlHandshakeClient(deviceID: deviceID, psk: slicePSK)
        let sliceServer = try RemoteControlHandshakeServer(deviceID: deviceID, psk: slicePSK)
        let sliceSH = try sliceServer.processClientHello(sliceClient.makeClientHello())
        let (sliceCA, sliceClientCipherStart) = try sliceClient.processServerHello(sliceSH)
        var sliceClientCipher = sliceClientCipherStart
        var sliceServerCipher = try sliceServer.verifyClientAuth(sliceCA)
        let slicePlain = (Data([0xFF]) + Data("slice-payload".utf8)).dropFirst()
        let sliceSealed = try sliceClientCipher.seal(slicePlain)
        let wrappedSealed = (Data([0xEE, 0xDD]) + sliceSealed).dropFirst(2)
        XCTAssertEqual(try sliceServerCipher.open(wrappedSealed), Data("slice-payload".utf8))

        // Verify counter 2 uses nonce [0,0,0,0, 0,0,0,0,0,0,0,2]
        let probeKey = SymmetricKey(data: Data(repeating: 0xAA, count: 32))
        let otherKey = SymmetricKey(data: Data(repeating: 0xBB, count: 32))
        var probeCipher = RemoteControlSessionCipher(
            keys: RemoteControlSessionKeys(c2sKey: probeKey, s2cKey: otherKey),
            role: .client,
            initialSendCounter: 2,
            initialRecvCounter: 0
        )
        let sealedAt2 = try probeCipher.seal(Data("counter-2".utf8))
        let expectedNonce2 = try ChaChaPoly.Nonce(data: Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]))
        let refBox = try ChaChaPoly.SealedBox(
            nonce: expectedNonce2,
            ciphertext: sealedAt2.dropLast(16),
            tag: sealedAt2.suffix(16)
        )
        XCTAssertEqual(try ChaChaPoly.open(refBox, using: probeKey), Data("counter-2".utf8))
    }

    func testHandshakeRejectsTamperedProofAndWrongDeviceID() throws {
        let macID = UUID()
        let otherID = UUID()
        let psk = Data(repeating: 0x11, count: 32)
        let wrongPSK = Data(repeating: 0x22, count: 32)

        // Invalid PSK lengths
        for badLen in [0, 16, 31, 33, 64] {
            let badPSK = Data(repeating: 0x33, count: badLen)
            XCTAssertThrowsError(try RemoteControlHandshakeClient(deviceID: macID, psk: badPSK)) { err in
                XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPSKLength)
            }
            XCTAssertThrowsError(try RemoteControlHandshakeServer(deviceID: macID, psk: badPSK)) { err in
                XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPSKLength)
            }
        }

        // Wrong deviceID rejected at ClientHello
        let badClient = try RemoteControlHandshakeClient(deviceID: otherID, psk: psk)
        let server1 = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        XCTAssertThrowsError(try server1.processClientHello(badClient.makeClientHello())) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .deviceIDMismatch)
        }

        // Unsupported version rejected at ClientHello
        let clientV = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let serverV = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        var badVersionHello = clientV.makeClientHello()
        badVersionHello.v = 2
        XCTAssertThrowsError(try serverV.processClientHello(badVersionHello)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .unsupportedVersion(2))
        }

        // Wrong message type rejected
        var badTypeClientHello = clientV.makeClientHello()
        badTypeClientHello.type = "serverHello"
        XCTAssertThrowsError(try serverV.processClientHello(badTypeClientHello)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Invalid clientPubKey length & low-order all-zero public key
        var badKeyLenHello = clientV.makeClientHello()
        badKeyLenHello.clientPubKey = Data(repeating: 0x01, count: 31)
        XCTAssertThrowsError(try serverV.processClientHello(badKeyLenHello)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPublicKey)
        }
        var zeroKeyHello = clientV.makeClientHello()
        zeroKeyHello.clientPubKey = Data(repeating: 0x00, count: 32)
        XCTAssertThrowsError(try serverV.processClientHello(zeroKeyHello)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPublicKey)
        }

        // Invalid clientNonce length
        var badNonceLenHello = clientV.makeClientHello()
        badNonceLenHello.clientNonce = Data(repeating: 0x02, count: 16)
        XCTAssertThrowsError(try serverV.processClientHello(badNonceLenHello)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidNonceLength)
        }

        // Wrong server PSK rejected by client
        let client2 = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server2 = try RemoteControlHandshakeServer(deviceID: macID, psk: wrongPSK)
        let shWrongPSK = try server2.processClientHello(client2.makeClientHello())
        XCTAssertThrowsError(try client2.processServerHello(shWrongPSK)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Tampered serverProof rejected by client
        let client2b = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server2b = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        var shTamperedProof = try server2b.processClientHello(client2b.makeClientHello())
        shTamperedProof.serverProof[0] ^= 0xFF
        XCTAssertThrowsError(try client2b.processServerHello(shTamperedProof)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Wrong serverHello type / invalid serverPubKey / invalid serverNonce
        let client2c = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server2c = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        let shValid = try server2c.processClientHello(client2c.makeClientHello())

        var shBadType = shValid
        shBadType.type = "clientHello"
        XCTAssertThrowsError(try client2c.processServerHello(shBadType)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        var shBadPubKey = shValid
        shBadPubKey.serverPubKey = Data(repeating: 0x01, count: 16)
        XCTAssertThrowsError(try client2c.processServerHello(shBadPubKey)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPublicKey)
        }

        var shBadNonce = shValid
        shBadNonce.serverNonce = Data(repeating: 0x01, count: 31)
        XCTAssertThrowsError(try client2c.processServerHello(shBadNonce)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidNonceLength)
        }

        // Tampered clientProof rejected by server
        let client3 = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server3 = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        let sh3 = try server3.processClientHello(client3.makeClientHello())
        var (ca3, _) = try client3.processServerHello(sh3)
        ca3.clientProof[0] ^= 0xFF
        XCTAssertThrowsError(try server3.verifyClientAuth(ca3)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Tampered serverNonce / serverPubKey rejected by serverProof check
        let client3b = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server3b = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        let sh3b = try server3b.processClientHello(client3b.makeClientHello())
        var shBadServerNonce = sh3b
        shBadServerNonce.serverNonce[0] ^= 0x01
        XCTAssertThrowsError(try client3b.processServerHello(shBadServerNonce)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }
        var shBadServerKey = sh3b
        shBadServerKey.serverPubKey[0] ^= 0x01
        XCTAssertThrowsError(try client3b.processServerHello(shBadServerKey)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Low-order all-zero serverPubKey with valid proof (e.g. compromised PSK) rejected as .invalidPublicKey
        let ch3b = client3b.makeClientHello()
        let zeroServerKey = Data(repeating: 0x00, count: 32)
        let validNonce = Data(repeating: 0x44, count: 32)
        var tInput = Data([0, 0, 0, 1])
        withUnsafeBytes(of: macID.uuid) { tInput.append(contentsOf: $0) }
        tInput.append(ch3b.clientPubKey)
        tInput.append(ch3b.clientNonce)
        tInput.append(zeroServerKey)
        tInput.append(validNonce)
        let zeroTranscript = Data(SHA256.hash(data: tInput))
        let validZeroServerProof = Data(HMAC<SHA256>.authenticationCode(
            for: Data("qz-rc-v1-server".utf8) + zeroTranscript,
            using: SymmetricKey(data: psk)
        ))
        let shZeroKey = RemoteControlServerHello(
            serverPubKey: zeroServerKey,
            serverNonce: validNonce,
            serverProof: validZeroServerProof
        )
        XCTAssertThrowsError(try client3b.processServerHello(shZeroKey)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .invalidPublicKey)
        }

        // verifyClientAuth before processClientHello rejected
        let serverUninit = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        XCTAssertThrowsError(try serverUninit.verifyClientAuth(RemoteControlClientAuth(clientProof: Data(repeating: 0, count: 32)))) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Wrong clientAuth type and replay of verifyClientAuth after completion rejected
        let client4 = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server4 = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        let ch4 = client4.makeClientHello()
        let sh4 = try server4.processClientHello(ch4)
        // Calling processClientHello twice on same server rejected
        XCTAssertThrowsError(try server4.processClientHello(ch4)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }
        let (ca4, _) = try client4.processServerHello(sh4)
        _ = try server4.verifyClientAuth(ca4)
        XCTAssertThrowsError(try server4.verifyClientAuth(ca4)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }

        // Wrong clientAuth type on fresh server rejected
        let client5 = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
        let server5 = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
        let sh5 = try server5.processClientHello(client5.makeClientHello())
        var (ca5, _) = try client5.processServerHello(sh5)
        ca5.type = "serverHello"
        XCTAssertThrowsError(try server5.verifyClientAuth(ca5)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
        }
    }

    func testCipherRejectsReplayOutOfOrderWrongDirectionAndTampering() throws {
        let deviceID = UUID()
        let psk = Data(repeating: 0x77, count: 32)
        let clientHS = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
        let serverHS = try RemoteControlHandshakeServer(deviceID: deviceID, psk: psk)
        let sh = try serverHS.processClientHello(clientHS.makeClientHello())
        let (ca, clientCipherStart) = try clientHS.processServerHello(sh)
        var clientCipher = clientCipherStart
        var serverCipher = try serverHS.verifyClientAuth(ca)

        let ct0 = try clientCipher.seal(Data("msg-0".utf8))
        let ct1 = try clientCipher.seal(Data("msg-1".utf8))
        let ct2 = try clientCipher.seal(Data("msg-2".utf8))

        // Wrong direction (opening c2s ciphertext on client's s2c decryptor) fails
        var clientCopy = clientCipher
        XCTAssertThrowsError(try clientCopy.open(ct0)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }

        // Truncated (<16B) fails without advancing recvCounter
        var serverTruncated = serverCipher
        XCTAssertThrowsError(try serverTruncated.open(Data())) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        XCTAssertThrowsError(try serverTruncated.open(Data(repeating: 0xAA, count: 15))) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        // recvCounter was NOT incremented by failed open; ct0 still opens cleanly
        XCTAssertEqual(try serverTruncated.open(ct0), Data("msg-0".utf8))

        // Normal decrypt ct0 succeeds; replaying ct0 fails
        XCTAssertEqual(try serverCipher.open(ct0), Data("msg-0".utf8))
        var serverReplay = serverCipher
        XCTAssertThrowsError(try serverReplay.open(ct0)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }

        // Tampering 1 bit of ciphertext or tag of ct1 fails AND does not advance recvCounter
        var tamperedPayload = ct1
        tamperedPayload[0] ^= 0x01
        var serverTamper = serverCipher
        XCTAssertThrowsError(try serverTamper.open(tamperedPayload)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        var tamperedTag = ct1
        tamperedTag[tamperedTag.count - 1] ^= 0x80
        XCTAssertThrowsError(try serverTamper.open(tamperedTag)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
        // Still at counter 1: valid ct1 still opens after failed tampered attempts
        XCTAssertEqual(try serverTamper.open(ct1), Data("msg-1".utf8))

        // Out-of-order: skipping ct1 and sending ct2 fails
        XCTAssertThrowsError(try serverCipher.open(ct2)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .decryptionFailed)
        }
    }

    func testCipherRejectsCounterExhaustion() throws {
        let c2sKey = SymmetricKey(data: Data(repeating: 0x41, count: 32))
        let s2cKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
        let keys = RemoteControlSessionKeys(c2sKey: c2sKey, s2cKey: s2cKey)

        // Client at sendCounter = UInt64.max - 1 can seal one final frame, then next hits UInt64.max
        var senderNearMax = RemoteControlSessionCipher(
            keys: keys,
            role: .client,
            initialSendCounter: UInt64.max - 1,
            initialRecvCounter: 0
        )
        var receiverNearMax = RemoteControlSessionCipher(
            keys: keys,
            role: .server,
            initialSendCounter: 0,
            initialRecvCounter: UInt64.max - 1
        )
        let lastFrame = try senderNearMax.seal(Data("final".utf8))
        XCTAssertEqual(try receiverNearMax.open(lastFrame), Data("final".utf8))

        XCTAssertThrowsError(try senderNearMax.seal(Data("overflow".utf8))) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .counterExhausted)
        }
        XCTAssertThrowsError(try receiverNearMax.open(lastFrame)) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .counterExhausted)
        }

        // Direct initialization at UInt64.max immediately throws .counterExhausted
        var exhaustedSender = RemoteControlSessionCipher(
            keys: keys,
            role: .server,
            initialSendCounter: UInt64.max,
            initialRecvCounter: 0
        )
        XCTAssertThrowsError(try exhaustedSender.seal(Data("nope".utf8))) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .counterExhausted)
        }

        var exhaustedReceiver = RemoteControlSessionCipher(
            keys: keys,
            role: .client,
            initialSendCounter: 0,
            initialRecvCounter: UInt64.max
        )
        XCTAssertThrowsError(try exhaustedReceiver.open(Data(repeating: 0xCC, count: 20))) { err in
            XCTAssertEqual(err as? RemoteControlCryptoError, .counterExhausted)
        }
    }
}
