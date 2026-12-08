# 手机远程控制电脑 VPN（方案 C1）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a zero-relay, end-to-end encrypted iPhone-to-Mac Qingzhou VPN remote control channel (LAN Bonjour `_qingzhou-ctrl._tcp` + off-LAN Tailscale `100.64.0.0/10` / manual host) with Tailscale data-plane and control-plane escape so a broken Mac proxy node never blocks remote recovery.

**Architecture:** `QingzhouCore` owns zero-IO protocol models, pairing URI codec, length-prefixed framing, per-IP auth rate limiting, and CryptoKit mutual-auth ECDH+PSK handshake with ChaChaPoly AEAD sequencing. `XrayConfig` and `Apps/Tunnel-Shared` exempt Tailscale CIDRs (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) and optionally escape `tailscale.com`/`tailscale.io` via paired direct routing + domain-scoped mainland-reachable DNS (suppressed under `guardRelay` kill switch). `QingzhouApp` runs `Network.framework` `RemoteControlServer` (macOS) and `RemoteControlClient` (iOS) backed by Keychain + isolated local JSON storage (never `Persistence.Snapshot`/`CloudVault`) and Jinghai Glass SwiftUI surfaces.

**Tech Stack:** Swift 6.0 (strict concurrency), iOS 17+ / macOS 14+, SwiftUI, `CryptoKit`, `Network.framework` (`NWListener`/`NWConnection`/`NWBrowser`), `Security.framework` (Keychain), `NetworkExtension`, `XCTest`, XcodeGen, `LibXray.xcframework` (existing).

**Spec:** [docs/superpowers/specs/2026-12-08-remote-control-mac-design.md](../specs/2026-12-08-remote-control-mac-design.md)

## Global Constraints

- **Platform & language floor:** Swift 6.0 strict concurrency (zero warnings/errors), deployment targets iOS 17.0+ and macOS 14.0+, zero new third-party dependencies.
- **Module dependency isolation:** `QingzhouCore` stays zero-IO/UI; `XrayConfig` stays pure Swift without `LibXray`; `QingzhouApp` MUST NOT depend on `XrayCore`.
- **Control scope boundary:** Strictly Qingzhou VPN operations on macOS (`getSnapshot`, `setVPN`, `selectNode`, `setProxyMode`, `autoSelectBestNode`, `ping`); NO macOS power/sleep/lock/shutdown/shell control.
- **Wire zero-credential redline:** `RemoteNodeSummary` NEVER carries `host`, `port`, `password`, `uuid`, `cipher`, `parameters`, or `shareLink`.
- **Storage & secret isolation:** Mac config lives in `remote-control-server.json` (POSIX `0600`), iOS peers live in `remote-control-peers.json` (`.completeFileProtectionUntilFirstUserAuthentication`), and 32-byte PSKs live solely in Keychain (`service: "com.sbraveyoung.qingzhou.remote-control"`, accounts `"server-psk"` and `"peer-<deviceID>"`). NONE of these may enter `Settings`, `Persistence.Snapshot`, or `CloudVault`.
- **Pairing URI & `lanHintHost` policy:** `qingzhou-remote://pair?v=1&id=<macUUID>&name=<percentEncodedMacName>&port=<uint16>&secret=<base64url32B>[&ts=<100.x.y.z>][&lan=<192.168.x.x>]` is in-app scan/paste only in v1 (NO `CFBundleURLTypes` in `Apps/project.yml`), redacted by `LogSanitizer.redact(_:)`. `lanHintHost` (`&lan=`) is display + one-tap copy to `manualHost` only and NEVER auto-dialed.
- **Project config & l10n redlines:** Modify ONLY `Apps/project.yml` (never hand-edit generated `.entitlements`/`Info.plist`) and run `xcodegen generate --spec Apps/project.yml`. Every new string in `Apps/App-Shared/Localizable.xcstrings` and `InfoPlist.xcstrings` MUST provide complete 4-language translations (`zh-Hans`, `zh-Hant`, `en`, `ja`) preserving Xcode `" : "` JSON formatting.
- **UI redlines (`DESIGN.md`):** Use `JinghaiPalette` / `JinghaiCanvasBackground` / `.jinghaiGlassCard()` / `JinghaiPillBadge`; support Dynamic Type and `accessibilityReduceMotion`; iOS touch targets ≥ 44×44pt; native `Button` only (no `.onTapGesture` substitute); NO `NavigationLink` inside `.toolbar` (use `.navigationDestination(isPresented:)`); `.sheet` attached at top level of `Form` with a stable `Bool`.
- **Workspace & HITL hygiene:** Keep existing uncommitted working-tree changes intact; do NOT run `git commit`, `git push`, `sudo`, create PRs, or redo App Store archive/screenshots until explicitly approved by the user. In this environment, run `swift test` and `xcodebuild` with `BypassSandbox: true` (sandbox blocks module cache / CoreSimulatorService).

## Review Focus

1. **Fragmented, coalesced, zero-length, and oversize TCP frames:** Stream decoder MUST reassemble 1-byte-split frames and unpack back-to-back coalesced frames in one chunk, accept `1_048_576` bytes, and immediately reject `0` bytes or `1_048_577` bytes → pinned by `RemoteControlCoreTests.testFrameDecoderHandlesSplitCoalescedAndRejectsZeroOrOversize` (Task 1).
2. **Cryptographic replay, direction swap, tampering, and wrong `deviceID`:** Handshake MUST reject wrong `deviceID`, tampered `serverProof`, and tampered `clientProof`; AEAD session MUST reject replayed ciphertexts, skipped/out-of-order frames, swapped `c2s`/`s2c` direction frames, and single-bit ciphertext flips → pinned by `RemoteControlCryptoTests.testHandshakeRejectsTamperedProofAndWrongDeviceID` and `testCipherRejectsReplayOutOfOrderWrongDirectionAndTampering` (Task 2).
3. **Global-mode / SplitExit DNS deadlock, zero non-Tailscale leak, and `guardRelay` suppression:** With `bypassTailscaleControl = true`, `.global` MUST keep `8.8.8.8`/`1.1.1.1` routed via `proxy` while routing `tailscale.com`/`tailscale.io` DNS (`223.5.5.5`, `119.29.29.29`, `https+local://dns.alidns.com/dns-query`) and traffic via `direct`; `SplitExitPlan` (`relay == nil`) MUST place `tailscaleControlDomains` BEFORE `geosite:geolocation-!cn` and in `domesticMatch`; `SplitExitPlan` (`relay != nil`) MUST suppress `bypassTailscaleControl`; all generated configs MUST pass real `XrayCore.testConfig` → pinned by `TailscaleEscapeTests` and `TailscaleEscapePrecheckTests` (Task 3).
4. **CloudVault non-contamination and zero RFC1918 auto-probing:** Saving remote-control server config/peers/keys MUST leave `Persistence.Snapshot` and `CloudVault` bytes completely unchanged, and `RemoteControlEndpointPlanner` MUST NEVER emit `lanHintHost` as an automatic dial candidate even when Bonjour has no matches and `tailscaleHost`/`manualHost` are both `nil` → pinned by `RemoteControlStorageTests.testRemoteControlNeverEntersSnapshotOrCloudVault` and `testDialCandidatesNeverIncludeLanHintHost` (Task 4).
5. **Mid-session key rotation revocation, concurrent connection cap, and SplitExit lock enforcement:** Resetting Mac PSK MUST immediately close active authenticated client sessions and reject reconnects with `.authenticationFailed`; exceeding 4 concurrent sessions MUST enforce the cap cleanly; remote `selectNode` / `setProxyMode(.global)` / `autoSelectBestNode` when Mac has `splitExitEnabled == true` MUST return `ok = false` with lock error without mutating Mac state → pinned by `RemoteControlTransportTests.testKeyRotationDisconnectsActiveClientAndRejectsReconnect`, `testMaxConcurrentConnectionsEnforced`, and `testSplitExitLockRejectsMutatingRemoteCommands` (Task 5).

---

## File Structure Map

- **Task 1 (`QingzhouCore` + `QingzhouLogging`):**
  - Create: `Sources/QingzhouCore/RemoteControlModels.swift`
  - Create: `Sources/QingzhouCore/RemoteControlFraming.swift`
  - Create: `Sources/QingzhouCore/RemoteAuthRateLimiter.swift`
  - Modify: `Sources/QingzhouLogging/LogSanitizer.swift:5-22`
  - Test: `Tests/QingzhouCoreTests/RemoteControlCoreTests.swift`, `Tests/QingzhouLoggingTests/LogSanitizerTests.swift`
- **Task 2 (`QingzhouCore`):**
  - Create: `Sources/QingzhouCore/RemoteControlCrypto.swift`
  - Test: `Tests/QingzhouCoreTests/RemoteControlCryptoTests.swift`
- **Task 3 (`QingzhouCore` + `XrayConfig` + `QingzhouApp` + `Apps/Tunnel-Shared`):**
  - Modify: `Sources/QingzhouCore/AppliedTunnelConfiguration.swift:6-37`
  - Modify: `Sources/XrayConfig/XrayConfigComposer.swift:55-65,127,175,276-419`
  - Modify: `Sources/XrayConfig/SplitExitPlan.swift:109-154,334-488,584-647`
  - Modify: `Sources/QingzhouApp/VPNTunnelManager.swift:175-328,424-507`
  - Modify: `Sources/QingzhouApp/AppState.swift` (single hook property for Task 5 wiring)
  - Modify: `Sources/QingzhouApp/AppState+Tunnel.swift:225-290,623-715`
  - Modify: `Apps/Tunnel-Shared/PacketTunnelProvider.swift:103-110,192-282,296-305,516-535`
  - Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+Control.swift:100-132,169-176,270-305`
  - Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+Probing.swift:73-134`
  - Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+SplitExit.swift:89-103`
  - Test: `Tests/XrayConfigTests/TailscaleEscapeTests.swift`, `Tests/XrayCoreTests/TailscaleEscapePrecheckTests.swift`
- **Task 4 (`QingzhouApp/RemoteControl`):**
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlKeychain.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlLocalStore.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlNetworkAddresses.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlEndpointPlanner.swift`
  - Test: `Tests/QingzhouAppTests/RemoteControlStorageTests.swift`
- **Task 5 (`QingzhouApp/RemoteControl` + `AppState`):**
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlServer.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlClient.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/AppState+RemoteControl.swift`
  - Modify: `Sources/QingzhouApp/AppState.swift` (observable remote-control properties + injectable keychain in `init`)
  - Modify: `Sources/QingzhouApp/AppState+Schedulers.swift:15-71` (macOS server start/stop + throttled snapshot observer)
  - Test: `Tests/QingzhouAppTests/RemoteControlTransportTests.swift`
- **Task 6 (`Apps/project.yml` + L10n + UI):**
  - Modify: `Apps/project.yml:77-113,168-215`
  - Modify: `Apps/App-Shared/InfoPlist.xcstrings`
  - Modify: `Apps/App-Shared/Localizable.xcstrings`
  - Create: `Sources/QingzhouApp/RemoteControl/SettingsRemoteControlSection.swift`
  - Create: `Sources/QingzhouApp/RemoteControl/RemoteControlView.swift`
  - Modify: `Sources/QingzhouApp/SettingsView.swift:37-43,154-170,315-324`
  - Modify: `Sources/QingzhouApp/HomeView.swift:15-19,65-97`
  - Modify: `Apps/iOS/Sources/VPNiOSApp.swift:27-31` (disconnect client when `scenePhase != .active`)
  - Test: `Tests/QingzhouAppTests/RemoteControlUITests.swift`, `Tests/QingzhouAppTests/LocalizationTests.swift`
- **Task 7 (Verification, Simulator & Real-Device Dual Install):**
  - Run full verification commands, `XcodeBuildMCP` Simulator visual audit, signed Release builds and dual-device install/launch.

---

### Task 1: Core Protocol Models, Pairing URI, Stream Framing, Rate Limiter & Log Sanitizer

**Files:**
- Create: `Sources/QingzhouCore/RemoteControlModels.swift`
- Create: `Sources/QingzhouCore/RemoteControlFraming.swift`
- Create: `Sources/QingzhouCore/RemoteAuthRateLimiter.swift`
- Modify: `Sources/QingzhouLogging/LogSanitizer.swift:5-22`
- Test: `Tests/QingzhouCoreTests/RemoteControlCoreTests.swift`
- Test: `Tests/QingzhouLoggingTests/LogSanitizerTests.swift`

**Interfaces:**
- Consumes: `QingzhouCore.Node`, `QingzhouCore.ProxyMode`, `QingzhouCore.ProxyProtocol`
- Produces:
  - `RemoteControlProtocolConstants` (`version = 1`, `serviceType = "_qingzhou-ctrl._tcp"`, `defaultPort: UInt16 = 19527`, `maxFrameBytes = 1_048_576`, `handshakeTimeoutSeconds: TimeInterval = 5`, `maxConcurrentConnections = 4`, `pingIntervalSeconds: TimeInterval = 15`, `snapshotThrottleSeconds: TimeInterval = 0.5`)
  - `RemoteControlServerConfig: Codable, Sendable, Equatable` (`enabled: Bool`, `preferredPort: UInt16`, `deviceID: UUID`, `tailscaleControlBypassEnabled: Bool`)
  - `PairedMacPeer: Codable, Sendable, Equatable, Identifiable` (`id: UUID { deviceID }`, `deviceID: UUID`, `displayName: String`, `port: UInt16`, `tailscaleHost: String?`, `manualHost: String?`, `lanHintHost: String?`, `pairedAt: Date`)
  - `RemoteControlPairingPayload: Sendable, Equatable` (`version: Int`, `deviceID: UUID`, `macName: String`, `port: UInt16`, `secret: Data`, `tailscaleHost: String?`, `lanHintHost: String?`) + `RemoteControlPairingURI.encode(_:) -> String` & `.parse(_:) throws -> RemoteControlPairingPayload`
  - `RemoteNodeSummary: Codable, Sendable, Equatable, Identifiable` (`init(node: Node)` — strictly 8 fields: `id`, `name`, `region`, `protocolType`, `lastLatencyMs`, `lastProxiedLatencyMs`, `isExcluded`, `effectiveRate`)
  - `RemoteMacSnapshot: Codable, Sendable, Equatable` (all 22 fields from Spec §5.3)
  - `RemoteControlAction: Codable, Sendable, Equatable` (`getSnapshot`, `setVPN(enabled: Bool)`, `selectNode(nodeID: UUID)`, `setProxyMode(mode: ProxyMode)`, `autoSelectBestNode`, `ping`)
  - `RemoteControlRequest`, `RemoteControlResponse`, `RemoteControlEvent`, `RemoteControlServerEnvelope`
  - `RemoteControlFrameCodec` (`encode(_ payload: Data) throws -> Data`, `struct Decoder` with `mutating func append(_ chunk: Data) throws -> [Data]`)
  - `RemoteAuthRateLimiter` (`init(maxFailures: Int = 5, windowSeconds: TimeInterval = 60, blockSeconds: TimeInterval = 300)`, `mutating func isBlocked(key: String, now: Date) -> Bool`, `mutating func recordFailure(key: String, now: Date) -> Bool`, `mutating func recordSuccess(key: String)`)

- [ ] **Step 1: Write failing tests in `Tests/QingzhouCoreTests/RemoteControlCoreTests.swift` and `Tests/QingzhouLoggingTests/LogSanitizerTests.swift`**

```swift
// Tests/QingzhouCoreTests/RemoteControlCoreTests.swift
func testPairingURIRoundTripAndRejectsInvalidInputs() throws {
    let secret = Data((0..<32).map(UInt8.init))
    let payload = RemoteControlPairingPayload(
        deviceID: UUID(), macName: "sbrave的 MacBook Pro", port: 19527,
        secret: secret, tailscaleHost: "100.110.130.66", lanHintHost: "192.168.124.3"
    )
    let uri = RemoteControlPairingURI.encode(payload)
    XCTAssertTrue(uri.hasPrefix("qingzhou-remote://pair?"))
    XCTAssertEqual(try RemoteControlPairingURI.parse(uri), payload)
    // Wrong scheme, version != 1, port 0, secret != 32B must throw
    XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "qingzhou-remote://", with: "https://")))
    XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "v=1", with: "v=2")))
    XCTAssertThrowsError(try RemoteControlPairingURI.parse(uri.replacingOccurrences(of: "port=19527", with: "port=0")))
    XCTAssertThrowsError(try RemoteControlPairingURI.parse("qingzhou-remote://pair?v=1&id=\(UUID().uuidString)&name=Mac&port=19527&secret=AAAA"))
}

func testRemoteNodeSummaryContainsZeroCredentials() throws {
    let node = Node(name: "SG 01 2x", protocolType: .trojan, host: "secret-host.example.com", port: 8443,
                    password: "super-secret-password", uuid: "11111111-2222-3333-4444-555555555555",
                    parameters: ["sni": "secret.sni", "privateKey": "wg-priv-key"])
    let data = try JSONEncoder().encode(RemoteNodeSummary(node: node))
    let json = String(decoding: data, as: UTF8.self)
    for forbidden in ["secret-host.example.com", "8443", "super-secret-password", "11111111-2222-3333-4444-555555555555", "secret.sni", "wg-priv-key"] {
        XCTAssertFalse(json.contains(forbidden), "leaked \(forbidden)")
    }
    XCTAssertEqual(RemoteNodeSummary(node: node).effectiveRate, 2.0)
}

func testFrameDecoderHandlesSplitCoalescedAndRejectsZeroOrOversize() throws {
    let f1 = try RemoteControlFrameCodec.encode(Data("hello".utf8))
    let f2 = try RemoteControlFrameCodec.encode(Data("world!".utf8))
    var coalesced = Data(); coalesced.append(f1); coalesced.append(f2)
    var dec = RemoteControlFrameCodec.Decoder()
    XCTAssertEqual(try dec.append(coalesced), [Data("hello".utf8), Data("world!".utf8)])

    // 1-byte-at-a-time split across header + payload
    var byteDec = RemoteControlFrameCodec.Decoder()
    var out: [Data] = []
    for b in coalesced { out += try byteDec.append(Data([b])) }
    XCTAssertEqual(out, [Data("hello".utf8), Data("world!".utf8)])

    // Exact max 1 MiB succeeds; 0 and 1 MiB + 1 fail
    let maxPayload = Data(repeating: 0xAB, count: RemoteControlProtocolConstants.maxFrameBytes)
    var maxDec = RemoteControlFrameCodec.Decoder()
    XCTAssertEqual(try maxDec.append(try RemoteControlFrameCodec.encode(maxPayload)), [maxPayload])

    var zeroDec = RemoteControlFrameCodec.Decoder()
    XCTAssertThrowsError(try zeroDec.append(Data([0, 0, 0, 0])))
    var overDec = RemoteControlFrameCodec.Decoder()
    let overLen = UInt32(RemoteControlProtocolConstants.maxFrameBytes + 1).bigEndian
    XCTAssertThrowsError(try overDec.append(withUnsafeBytes(of: overLen) { Data($0) }))
    XCTAssertThrowsError(try RemoteControlFrameCodec.encode(Data()))
    XCTAssertThrowsError(try RemoteControlFrameCodec.encode(Data(repeating: 0, count: RemoteControlProtocolConstants.maxFrameBytes + 1)))
}

func testAuthRateLimiterBlocksAfterFiveFailuresInSixtySecondsAndExpiresAfterFiveMinutes() {
    var limiter = RemoteAuthRateLimiter()
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    for i in 0..<4 {
        XCTAssertFalse(limiter.recordFailure(key: "100.64.0.9", now: t0.addingTimeInterval(Double(i * 10))))
        XCTAssertFalse(limiter.isBlocked(key: "100.64.0.9", now: t0.addingTimeInterval(Double(i * 10))))
    }
    XCTAssertTrue(limiter.recordFailure(key: "100.64.0.9", now: t0.addingTimeInterval(50)))
    XCTAssertTrue(limiter.isBlocked(key: "100.64.0.9", now: t0.addingTimeInterval(349)))
    XCTAssertFalse(limiter.isBlocked(key: "100.64.0.9", now: t0.addingTimeInterval(351)))
    XCTAssertFalse(limiter.isBlocked(key: "192.168.1.20", now: t0.addingTimeInterval(60)))
}
```
And in `Tests/QingzhouLoggingTests/LogSanitizerTests.swift`, add `testRedactsRemoteControlPairingURI` verifying `qingzhou-remote://pair?v=1&id=...&secret=TOPSECRET123&ts=100.1.2.3` becomes `qingzhou-remote://<redacted>` with `TOPSECRET123` completely absent.

- [ ] **Step 2: Run tests to verify they fail**

Run (with `BypassSandbox: true`): `swift test --filter "RemoteControlCoreTests|LogSanitizerTests"`
Expected: FAIL (missing `RemoteControl*` types / unredacted `qingzhou-remote://`).

- [ ] **Step 3: Implement `RemoteControlModels.swift`, `RemoteControlFraming.swift`, `RemoteAuthRateLimiter.swift`, and update `LogSanitizer.swift`**

- `Sources/QingzhouCore/RemoteControlModels.swift`:
  - Define `RemoteControlProtocolConstants`, `RemoteControlServerConfig` (defaults: `enabled = false`, `preferredPort = 19527`, `deviceID = UUID()`, `tailscaleControlBypassEnabled = true`), `PairedMacPeer`, `RemoteControlPairingPayload`, `RemoteControlPairingURI` (base64url without padding for 32-byte `secret`, percent-encoded `name`, strict validation of scheme `qingzhou-remote`, host `pair`, `v == 1`, `port > 0`, `secret.count == 32`, rejecting non-empty invalid `ts`/`lan` if containing whitespace), `RemoteNodeSummary`, `RemoteMacSnapshot`, `RemoteControlAction`, `RemoteControlRequest`, `RemoteControlResponse`, `RemoteControlEvent`, `RemoteControlServerEnvelope`.
  - Use ISO8601 date coding helper `RemoteControlWireCodec.makeEncoder()` / `.makeDecoder()` so all wire JSON dates decode consistently across platforms.
- `Sources/QingzhouCore/RemoteControlFraming.swift`:
  - Define `RemoteControlFrameError: Error, Equatable, Sendable` (`emptyPayload`, `frameTooLarge(Int)`).
  - `RemoteControlFrameCodec.encode(_:)` checks `1...RemoteControlProtocolConstants.maxFrameBytes`, prepends 4-byte big-endian `UInt32`.
  - `RemoteControlFrameCodec.Decoder` buffers incoming bytes, loops extracting frames while `buffer.count >= 4`, rejects `len == 0` or `len > maxFrameBytes` before waiting for payload bytes, and compacts buffer after draining.
- `Sources/QingzhouCore/RemoteAuthRateLimiter.swift`:
  - Maintain per-key failure timestamps pruned to `now - windowSeconds` and per-key `blockedUntil: Date`. `recordFailure` appends `now`, prunes older than `windowSeconds`, and if count ≥ `maxFailures` sets `blockedUntil = now + blockSeconds` and returns `true`. `recordSuccess` clears key state.
- `Sources/QingzhouLogging/LogSanitizer.swift`:
  - Add `qingzhou-remote` into `proxyShareSchemes` regex so `qingzhou-remote://...` is stripped to `qingzhou-remote://<redacted>`.

- [ ] **Step 4: Run tests to verify they pass**

Run (with `BypassSandbox: true`): `swift test --filter "RemoteControlCoreTests|LogSanitizerTests"`
Expected: PASS (0 failures).

---

### Task 2: CryptoKit Mutual-Auth Handshake & ChaChaPoly AEAD Session

**Files:**
- Create: `Sources/QingzhouCore/RemoteControlCrypto.swift`
- Test: `Tests/QingzhouCoreTests/RemoteControlCryptoTests.swift`

**Interfaces:**
- Consumes: `RemoteControlProtocolConstants` (Task 1)
- Produces:
  - `RemoteControlCryptoError: Error, Equatable, Sendable` (`invalidPSKLength`, `unsupportedVersion(Int)`, `deviceIDMismatch`, `invalidPublicKey`, `invalidNonceLength`, `authenticationFailed`, `decryptionFailed`, `counterExhausted`)
  - `RemoteControlClientHello: Codable, Sendable, Equatable` (`v: Int`, `type: String = "clientHello"`, `deviceID: UUID`, `clientPubKey: Data`, `clientNonce: Data`)
  - `RemoteControlServerHello: Codable, Sendable, Equatable` (`type: String = "serverHello"`, `serverPubKey: Data`, `serverNonce: Data`, `serverProof: Data`)
  - `RemoteControlClientAuth: Codable, Sendable, Equatable` (`type: String = "clientAuth"`, `clientProof: Data`)
  - `RemoteControlSessionKeys: Sendable` (`c2sKey: SymmetricKey`, `s2cKey: SymmetricKey`)
  - `RemoteControlHandshakeClient` (`init(deviceID: UUID, psk: Data) throws`, `func makeClientHello() -> RemoteControlClientHello`, `func processServerHello(_ hello: RemoteControlServerHello) throws -> (clientAuth: RemoteControlClientAuth, cipher: RemoteControlSessionCipher)`)
  - `RemoteControlHandshakeServer` (`init(deviceID: UUID, psk: Data) throws`, `func processClientHello(_ hello: RemoteControlClientHello) throws -> RemoteControlServerHello`, `func verifyClientAuth(_ auth: RemoteControlClientAuth) throws -> RemoteControlSessionCipher`)
  - `RemoteControlSessionCipher: Sendable` (`enum Role { case client, server }`, `init(keys: RemoteControlSessionKeys, role: Role)`, `mutating func seal(_ plaintext: Data) throws -> Data`, `mutating func open(_ combined: Data) throws -> Data`)

- [ ] **Step 1: Write failing tests in `Tests/QingzhouCoreTests/RemoteControlCryptoTests.swift`**

```swift
func testMutualAuthHandshakeAndBidirectionalAEADRoundTrip() throws {
    let deviceID = UUID()
    let psk = Data((0..<32).map { UInt8($0 ^ 0x5A) })
    let clientHS = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
    let serverHS = try RemoteControlHandshakeServer(deviceID: deviceID, psk: psk)

    let ch = clientHS.makeClientHello()
    let sh = try serverHS.processClientHello(ch)
    var (ca, clientCipher) = try clientHS.processServerHello(sh)
    var serverCipher = try serverHS.verifyClientAuth(ca)

    for i in 0..<5 {
        let msg = Data("ping-\(i)".utf8)
        let sealedC2S = try clientCipher.seal(msg)
        XCTAssertEqual(try serverCipher.open(sealedC2S), msg)
        let reply = Data("pong-\(i)".utf8)
        let sealedS2C = try serverCipher.seal(reply)
        XCTAssertEqual(try clientCipher.open(sealedS2C), reply)
    }
}

func testHandshakeRejectsTamperedProofAndWrongDeviceID() throws {
    let macID = UUID(), otherID = UUID()
    let psk = Data(repeating: 0x11, count: 32)
    let wrongPSK = Data(repeating: 0x22, count: 32)

    // Wrong deviceID rejected at ClientHello
    let badClient = try RemoteControlHandshakeClient(deviceID: otherID, psk: psk)
    let server1 = try RemoteControlHandshakeServer(deviceID: macID, psk: psk)
    XCTAssertThrowsError(try server1.processClientHello(badClient.makeClientHello())) { err in
        XCTAssertEqual(err as? RemoteControlCryptoError, .deviceIDMismatch)
    }

    // Tampered serverProof rejected by client
    let client2 = try RemoteControlHandshakeClient(deviceID: macID, psk: psk)
    let server2 = try RemoteControlHandshakeServer(deviceID: macID, psk: wrongPSK)
    let sh = try server2.processClientHello(client2.makeClientHello())
    XCTAssertThrowsError(try client2.processServerHello(sh)) { err in
        XCTAssertEqual(err as? RemoteControlCryptoError, .authenticationFailed)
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
}

func testCipherRejectsReplayOutOfOrderWrongDirectionAndTampering() throws {
    let deviceID = UUID()
    let psk = Data(repeating: 0x77, count: 32)
    let clientHS = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
    let serverHS = try RemoteControlHandshakeServer(deviceID: deviceID, psk: psk)
    let sh = try serverHS.processClientHello(clientHS.makeClientHello())
    var (ca, clientCipher) = try clientHS.processServerHello(sh)
    var serverCipher = try serverHS.verifyClientAuth(ca)

    let ct0 = try clientCipher.seal(Data("msg-0".utf8))
    let ct1 = try clientCipher.seal(Data("msg-1".utf8))
    // Wrong direction (opening c2s ciphertext on client's s2c decryptor) fails
    var clientCopy = clientCipher
    XCTAssertThrowsError(try clientCopy.open(ct0)) { XCTAssertEqual($0 as? RemoteControlCryptoError, .decryptionFailed) }
    // Normal decrypt ct0 succeeds; replaying ct0 fails
    XCTAssertEqual(try serverCipher.open(ct0), Data("msg-0".utf8))
    var serverReplay = serverCipher
    XCTAssertThrowsError(try serverReplay.open(ct0)) { XCTAssertEqual($0 as? RemoteControlCryptoError, .decryptionFailed) }
    // Tampering 1 bit of ct1 fails
    var tampered = ct1; tampered[0] ^= 0x01
    var serverTamper = serverCipher
    XCTAssertThrowsError(try serverTamper.open(tampered)) { XCTAssertEqual($0 as? RemoteControlCryptoError, .decryptionFailed) }
    // Out-of-order: skipping ct1 and sending ct2 fails
    let ct2 = try clientCipher.seal(Data("msg-2".utf8))
    XCTAssertThrowsError(try serverCipher.open(ct2)) { XCTAssertEqual($0 as? RemoteControlCryptoError, .decryptionFailed) }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlCryptoTests`
Expected: FAIL (missing `RemoteControlHandshakeClient` / `RemoteControlHandshakeServer` / `RemoteControlSessionCipher`).

- [ ] **Step 3: Implement `Sources/QingzhouCore/RemoteControlCrypto.swift`**

Exact cryptographic construction (Spec §5.2):
- Validate `psk.count == 32`, `clientPubKey.count == 32`, `serverPubKey.count == 32`, `clientNonce.count == 32`, `serverNonce.count == 32`, `v == 1`.
- Transcript: `SHA256.hash(data: bigEndianUInt32(v) || deviceID.uuidBytes(16B) || clientPubKey(32B) || clientNonce(32B) || serverPubKey(32B) || serverNonce(32B))`.
- `serverProof = HMAC<SHA256>.authenticationCode(for: Data("qz-rc-v1-server".utf8) + transcript, using: SymmetricKey(data: psk))`; verify with `HMAC<SHA256>.isValidAuthenticationCode(_:authenticating:using:)` (constant-time).
- `clientProof = HMAC<SHA256>.authenticationCode(for: Data("qz-rc-v1-client".utf8) + transcript, using: SymmetricKey(data: psk))`; verify with constant-time `isValidAuthenticationCode`.
- Session key derivation:
  - `shared = try privateKey.sharedSecretFromKeyAgreement(with: peerPubKey)`
  - `ikm = SymmetricKey(data: shared.withUnsafeBytes { Data($0) } + psk)`
  - `salt = clientNonce + serverNonce`
  - `c2sKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("qz-rc-v1-c2s".utf8), outputByteCount: 32)`
  - `s2cKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("qz-rc-v1-s2c".utf8), outputByteCount: 32)`
- `RemoteControlSessionCipher`:
  - `role == .client` sends with `c2sKey`, receives with `s2cKey`; `.server` uses the reverse.
  - Nonce = `4 bytes 0x00 || bigEndian(UInt64 counter)` (12 bytes). Reject if `counter == UInt64.max` with `.counterExhausted`.
  - Wire payload for encrypted frame = `sealedBox.ciphertext + sealedBox.tag` (no redundant nonce on wire); on `open`, reconstruct `ChaChaPoly.SealedBox(nonce: expectedNonce, ciphertext: body.dropLast(16), tag: body.suffix(16))` and increment `recvCounter` only on successful open.

- [ ] **Step 4: Run test to verify it passes**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlCryptoTests`
Expected: PASS (0 failures).

---

### Task 3: Tailscale Data-Plane & Control-Plane Escape (XrayConfig + Tunnel Excluded Routes + Provider Plumbing)

**Files:**
- Modify: `Sources/QingzhouCore/AppliedTunnelConfiguration.swift:6-37`
- Modify: `Sources/XrayConfig/XrayConfigComposer.swift:55-65,127,175,276-419`
- Modify: `Sources/XrayConfig/SplitExitPlan.swift:109-154,334-488,584-647`
- Modify: `Sources/QingzhouApp/VPNTunnelManager.swift:175-328,424-507`
- Modify: `Sources/QingzhouApp/AppState.swift` (add `var effectiveBypassTailscaleControlForTunnel: Bool { false }` placeholder overridden/updated in Task 5 — or stored `var remoteControlServerConfig = RemoteControlServerConfig()`)
- Modify: `Sources/QingzhouApp/AppState+Tunnel.swift:225-290,623-715`
- Modify: `Apps/Tunnel-Shared/PacketTunnelProvider.swift:103-110,192-282,296-305,516-535`
- Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+Control.swift:100-132,169-176,270-305`
- Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+Probing.swift:73-134`
- Modify: `Apps/Tunnel-Shared/PacketTunnelProvider+SplitExit.swift:89-103`
- Test: `Tests/XrayConfigTests/TailscaleEscapeTests.swift`
- Test: `Tests/XrayCoreTests/TailscaleEscapePrecheckTests.swift`

**Interfaces:**
- Consumes: `RemoteControlServerConfig` (Task 1)
- Produces:
  - `AppliedTunnelConfiguration.bypassTailscaleControl: Bool?` (optional for backward-compatible decode of older `tunnel-session.json`; `init(..., bypassTailscaleControl: Bool? = nil)`)
  - `XrayConfigComposer.tailscalePrivateCIDRs = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"]`
  - `XrayConfigComposer.tailscaleControlDomains = ["domain:tailscale.com", "domain:tailscale.io"]`
  - `XrayConfigComposer.compose(..., bypassTailscaleControl: Bool = false) throws -> String`
  - `SplitExitPlan(..., bypassTailscaleControl: Bool = false)` and `SplitExitPlan.fromPayload(..., bypassTailscaleControl: Bool = false)`
  - `VPNTunnelManager.configure(..., bypassTailscaleControl: Bool = false)`, `makeProviderConfiguration(..., bypassTailscaleControl: Bool = false)`, `testNodeConfig(..., bypassTailscaleControl: Bool? = nil)`, `makeTestNodeMessage(..., bypassTailscaleControl: Bool? = nil)`
  - `AppState.remoteControlServerConfig: RemoteControlServerConfig` (stored observable property initialized to defaults in Task 3, hydrated from `RemoteControlLocalStore` in Task 5) and `AppState.effectiveBypassTailscaleControlForTunnel: Bool`
  - `PacketTunnelProvider` `ipv4.excludedRoutes` (`100.64.0.0/10` mask `255.192.0.0`) & `ipv6.excludedRoutes` (`fd7a:115c:a1e0::/48` prefixLength `48`)

- [ ] **Step 1: Write failing unit & real-xray precheck tests**

Create `Tests/XrayConfigTests/TailscaleEscapeTests.swift`:
- `testTailscalePrivateCIDRsDirectInAllModes`:
  - `.global` and `.rule` (even with `bypassTailscaleControl: false`) contain a `direct` IP rule including `"100.64.0.0/10"` and `"fd7a:115c:a1e0::/48"`; `SplitExitPlan.reservedCIDRs` includes both `"100.64.0.0/10"` and `"fd7a:115c:a1e0::/48"`.
- `testGlobalModeBypassTailscaleControlAvoidsDNSDeadlockAndNeverLeaksOtherDomains`:
  - With `mode: .global, bypassTailscaleControl: true`:
    - `dns["tag"] == "dns-module"`
    - `dns["servers"]` retains `"fakedns"`, `"8.8.8.8"`, `"1.1.1.1"` AND includes domain-scoped entries for `["domain:tailscale.com", "domain:tailscale.io"]` using `https+local://dns.alidns.com/dns-query`, `223.5.5.5:53`, `119.29.29.29:53`.
    - `routing["rules"][0]` is still `tun-in -> dns-out`; `[1]` is still QUIC reject; AFTER QUIC reject, there is a `direct` rule with `inboundTag: ["dns-module"]` scoped STRICTLY to `ip: ["223.5.5.5", "119.29.29.29"]` (NO blanket `inboundTag: ["dns-module"] -> direct`, so `8.8.8.8`/`1.1.1.1` stay on `proxy`!), AND a `direct` rule for `domain: ["domain:tailscale.com", "domain:tailscale.io"]` BEFORE catch-all `proxy`.
- `testRuleModeBypassTailscaleControlAddsScopedDirectDNSAndRouting`:
  - With `mode: .rule, bypassTailscaleControl: true`:
    - `dns["servers"]` includes `tailscaleControlDomains` scoped entries (`https+local://dns.alidns.com/dns-query`, `223.5.5.5:53`, `119.29.29.29:53`) ahead of `dns.google`.
    - `routing["rules"]` includes `"119.29.29.29"` in direct DNS IP rule AND `domain: tailscaleControlDomains -> direct` after DNS/QUIC rules and before catch-all.
- `testSplitExitPlanBypassTailscaleControlRequiresNoRelay`:
  - `relay == nil, bypassTailscaleControl == true`: `dns` domestic server `domains` contains `"domain:tailscale.com"` and `"domain:tailscale.io"`; `routing.rules` contains `domain: tailscaleControlDomains -> direct` at an index STRICTLY LESS THAN the `geosite:geolocation-!cn` rule index!
  - `relay != nil, bypassTailscaleControl == true`: NEITHER `dns` domesticMatch NOR `routing.rules` contains `domain:tailscale.com` or `domain:tailscale.io` (kill-switch invariant preserved).
- `testAppliedTunnelConfigurationDecodesLegacyJSONWithoutBypassField`:
  - Legacy JSON missing `bypassTailscaleControl` decodes cleanly with `bypassTailscaleControl == nil`.

Create `Tests/XrayCoreTests/TailscaleEscapePrecheckTests.swift` (using `Apps/Tunnel-Shared/Resources` `datDir` and `tunInterfaceName: "utun9"` just like `DNSAntiPollutionPrecheckTests.swift`):
- `testGlobalRuleAndSplitExitEscapeConfigsPassRealXrayCoreTestConfig`:
  - Runs real `XrayCore.testConfig(configJSON:datDir:)` on:
    1. `XrayConfigComposer.compose(..., mode: .global, tunInterfaceName: "utun9", bypassTailscaleControl: true)`
    2. `XrayConfigComposer.compose(..., mode: .rule, tunInterfaceName: "utun9", bypassTailscaleControl: true)`
    3. `SplitExitPlan(..., relay: nil, bypassTailscaleControl: true).composeJSON(tunInterfaceName: "utun9")`
    4. `SplitExitPlan(..., relay: sampleRelay, bypassTailscaleControl: true).composeJSON(tunInterfaceName: "utun9")`
  - All 4 MUST pass `XCTAssertNoThrow`.

- [ ] **Step 2: Run tests to verify they fail**

Run (with `BypassSandbox: true`): `swift test --filter "TailscaleEscapeTests|TailscaleEscapePrecheckTests"`
Expected: FAIL (`extra argument 'bypassTailscaleControl' in call`).

- [ ] **Step 3: Implement Tailscale escape across `QingzhouCore`, `XrayConfig`, `QingzhouApp`, and `Apps/Tunnel-Shared`**

1. `Sources/QingzhouCore/AppliedTunnelConfiguration.swift`: add `public let bypassTailscaleControl: Bool?` (default `nil` in both initializers).
2. `Sources/XrayConfig/XrayConfigComposer.swift`:
   - Add `public static let tailscalePrivateCIDRs`, `tailscaleControlDomains`, `tailscaleControlDNSIPs`.
   - Always include `"100.64.0.0/10"` and `"fd7a:115c:a1e0::/48"` in `.global` direct IP rule and as an explicit direct IP rule next to `geoip:private` in `.rule`.
   - Add `bypassTailscaleControl: Bool = false` to `compose(...)`, `buildRouting(...)`, `buildDNS(...)`.
   - Implement exact scoped DNS + routing rules from Spec §7.2 (in `.global`, keep `rules[0]` = `tun-in:53 -> dns-out` and `rules[1]` = QUIC reject, insert `dns-module + ip:[223.5.5.5, 119.29.29.29] -> direct` and `domain: tailscaleControlDomains -> direct` immediately after QUIC reject; in `.rule`, keep `rules[0]` = `dns-module -> direct`, include `"119.29.29.29"` when enabled, insert `domain: tailscaleControlDomains -> direct` right after public DNS IP rule).
   - Note: if `XrayCore.testConfig` rejects a dictionary entry whose `address` is `https+local://...` with `domains`, verify via `TailscaleEscapePrecheckTests` and check exact xray v26.6.27 `dns.servers` object schema (for `https+local://`, omit `"port"` in the server object!).
3. `Sources/XrayConfig/SplitExitPlan.swift`:
   - Add `"fd7a:115c:a1e0::/48"` to `reservedCIDRs`.
   - Add `public var bypassTailscaleControl: Bool` (default `false` in `init` and `fromPayload`), with `private var effectiveBypassTailscaleControl: Bool { bypassTailscaleControl && relay == nil }`.
   - When `effectiveBypassTailscaleControl`: append `XrayConfigComposer.tailscaleControlDomains` to `rawDomesticMatch` in `dns()`, and insert `["type": "field", "domain": XrayConfigComposer.tailscaleControlDomains, "outboundTag": Tag.direct]` right after `reservedCIDRs` (BEFORE `geosite:geolocation-!cn`!).
4. `Sources/QingzhouApp/VPNTunnelManager.swift` + `Sources/QingzhouApp/AppState+Tunnel.swift`:
   - Add `bypassTailscaleControl: Bool = false` to `configure` and `makeProviderConfiguration` (always write `"bypassTailscaleControl": NSNumber(value: bypassTailscaleControl)` to overwrite stale preferences); add `bypassTailscaleControl: Bool? = nil` to `testNodeConfig` and `makeTestNodeMessage`.
   - On `AppState`, add computed property `var effectiveBypassTailscaleControlForTunnel: Bool` (on macOS: `remoteControlServerConfig.enabled && remoteControlServerConfig.tailscaleControlBypassEnabled && !(settings.splitExitEnabled && settings.guardRelayEnabled)`; on iOS: `false`; with `public internal(set) var remoteControlServerConfig = RemoteControlServerConfig()` declared on `AppState`).
   - In `AppState+Tunnel.swift`: pass `bypassTailscaleControl: effBypassTailscaleControl` into `configure(...)` and `testNodeConfig(...)`, AND gate the `switchNodeInPlace` fast path (line 656) with `(applied.bypassTailscaleControl ?? false) == effBypassTailscaleControl` so toggling escape forces a full restart to rebuild routing & DNS.
5. `Apps/Tunnel-Shared/PacketTunnelProvider*.swift`:
   - In `PacketTunnelProvider.swift`: add `var bypassTailscaleControl = false`; read from `providerConfig?["bypassTailscaleControl"]` in `startTunnel`; add `ipv4.excludedRoutes = [NEIPv4Route(destinationAddress: "100.64.0.0", subnetMask: "255.192.0.0")]` and `ipv6.excludedRoutes = [NEIPv6Route(destinationAddress: "fd7a:115c:a1e0::", networkPrefixLength: 48)]`; pass `bypassTailscaleControl` into `XrayConfigComposer.compose(...)`, `composeSplitExit(...)`, and `appliedConfiguration(...)`.
   - In `PacketTunnelProvider+Control.swift`, `+Probing.swift`, `+SplitExit.swift`: propagate `bypassTailscaleControl` through `reconfigure`, `switchNode` (preserve `old.bypassTailscaleControl`), `testNode`, `performTest`, and `composeSplitExit`.

- [ ] **Step 4: Run tests and verify extension compilation**

Run (with `BypassSandbox: true`):
- `swift test --filter "TailscaleEscapeTests|TailscaleEscapePrecheckTests|XrayConfigComposerTests|SplitExitPlanTests|AppliedTunnelStateTests"`
- `xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-macOS -configuration Debug -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build`
- `xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-iOS -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`
Expected: All tests PASS and both Xcode builds report `BUILD SUCCEEDED` (confirming `Apps/Tunnel-Shared` compiles cleanly on both platforms).

---

### Task 4: Local Storage, Keychain Abstraction, Interface Address Discovery & Endpoint Planner

**Files:**
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlKeychain.swift`
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlLocalStore.swift`
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlNetworkAddresses.swift`
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlEndpointPlanner.swift`
- Test: `Tests/QingzhouAppTests/RemoteControlStorageTests.swift`

**Interfaces:**
- Consumes: `RemoteControlServerConfig`, `PairedMacPeer`, `Persistence`
- Produces:
  - `protocol RemoteControlKeychainStore: Sendable` (`func readSecret(account: String) throws -> Data?`, `func writeSecret(_ data: Data, account: String) throws`, `func deleteSecret(account: String) throws`) + `RemoteControlKeychainAccount` (`static let serverPSK = "server-psk"`, `static func peer(_ deviceID: UUID) -> String`)
  - `SystemRemoteControlKeychain: RemoteControlKeychainStore` (`service = "com.sbraveyoung.qingzhou.remote-control"`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) + `InMemoryRemoteControlKeychain: RemoteControlKeychainStore` (thread-safe via `OSAllocatedUnfairLock` for tests)
  - `RemoteControlLocalStore: Sendable` (`init(persistence: Persistence)`, `func loadServerConfig() -> RemoteControlServerConfig`, `func saveServerConfig(_ config: RemoteControlServerConfig) throws`, `func loadPeers() -> [PairedMacPeer]`, `func savePeers(_ peers: [PairedMacPeer]) throws`, `func upsertPeer(_ peer: PairedMacPeer) throws -> [PairedMacPeer]`, `func removePeer(deviceID: UUID) throws -> [PairedMacPeer]`, `func ensureServerSecret(keychain: any RemoteControlKeychainStore) throws -> Data`, `func rotateServerSecret(keychain: any RemoteControlKeychainStore) throws -> Data`)
  - `RemoteControlNetworkAddresses` (`struct Snapshot: Sendable, Equatable { let lanIPv4: String?; let tailscaleIPv4: String? }`, `static func current() -> Snapshot`, `static func classify(interfaces: [(name: String, ipv4: String)]) -> Snapshot` — pure helper for deterministic unit testing)
  - `RemoteControlEndpointPlanner` (`enum Candidate: Sendable, Equatable { case bonjour(name: String); case direct(host: String, port: UInt16, transport: RemoteConnectionChannel) }`, `enum RemoteConnectionChannel: String, Sendable, Equatable { case lanBonjour, tailscale, manual }`, `static func fallbackCandidate(for peer: PairedMacPeer) -> Candidate?`, `static func shouldUseManualInsteadOfTailscale(peer: PairedMacPeer) -> Bool`)

- [ ] **Step 1: Write failing tests in `Tests/QingzhouAppTests/RemoteControlStorageTests.swift`**

```swift
func testRemoteControlNeverEntersSnapshotOrCloudVault() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let persistence = Persistence(directory: dir)
    let baseline = Persistence.Snapshot(settings: Settings())
    try persistence.saveSnapshot(baseline)
    let beforeStateData = try Data(contentsOf: dir.appendingPathComponent("state.json"))

    let store = RemoteControlLocalStore(persistence: persistence)
    let keychain = InMemoryRemoteControlKeychain()
    let secret = try store.ensureServerSecret(keychain: keychain)
    XCTAssertEqual(secret.count, 32)
    var cfg = store.loadServerConfig()
    cfg.enabled = true
    try store.saveServerConfig(cfg)
    _ = try store.upsertPeer(PairedMacPeer(deviceID: UUID(), displayName: "Mac", port: 19527,
                                           tailscaleHost: "100.110.130.66", manualHost: nil,
                                           lanHintHost: "192.168.1.5", pairedAt: Date()))

    // state.json untouched; remote-control JSON files contain zero secret bytes
    XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("state.json")), beforeStateData)
    let serverJSON = try String(contentsOf: dir.appendingPathComponent("remote-control-server.json"), encoding: .utf8)
    let peersJSON = try String(contentsOf: dir.appendingPathComponent("remote-control-peers.json"), encoding: .utf8)
    XCTAssertFalse(serverJSON.contains(secret.base64EncodedString()))
    XCTAssertFalse(peersJSON.contains(secret.base64EncodedString()))
}

func testRotateServerSecretReplacesKeychainWithNew32ByteRandomKey() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = RemoteControlLocalStore(persistence: Persistence(directory: dir))
    let keychain = InMemoryRemoteControlKeychain()
    let first = try store.ensureServerSecret(keychain: keychain)
    XCTAssertEqual(try store.ensureServerSecret(keychain: keychain), first)
    let rotated = try store.rotateServerSecret(keychain: keychain)
    XCTAssertEqual(rotated.count, 32)
    XCTAssertNotEqual(rotated, first)
    XCTAssertEqual(try keychain.readSecret(account: RemoteControlKeychainAccount.serverPSK), rotated)
}

func testNetworkAddressClassifierFindsTailscaleCGNATAndLANIPv4() {
    let snap = RemoteControlNetworkAddresses.classify(interfaces: [
        ("lo0", "127.0.0.1"),
        ("utun4", "10.0.10.1"),
        ("utun8", "100.110.130.66"),
        ("en0", "192.168.124.3"),
        ("awdl0", "169.254.1.2")
    ])
    XCTAssertEqual(snap.tailscaleIPv4, "100.110.130.66")
    XCTAssertEqual(snap.lanIPv4, "192.168.124.3")
}

func testDialCandidatesNeverIncludeLanHintHost() {
    // Only lanHintHost populated -> fallbackCandidate MUST be nil
    let lanHintOnly = PairedMacPeer(deviceID: UUID(), displayName: "Mac", port: 19527,
                                    tailscaleHost: nil, manualHost: nil, lanHintHost: "192.168.124.3", pairedAt: Date())
    XCTAssertNil(RemoteControlEndpointPlanner.fallbackCandidate(for: lanHintOnly))

    // manualHost overrides tailscaleHost
    let withManual = PairedMacPeer(deviceID: UUID(), displayName: "Mac", port: 19527,
                                   tailscaleHost: "100.110.130.66", manualHost: "192.168.124.3", lanHintHost: "192.168.124.3", pairedAt: Date())
    XCTAssertEqual(RemoteControlEndpointPlanner.fallbackCandidate(for: withManual),
                   .direct(host: "192.168.124.3", port: 19527, transport: .manual))

    // tailscaleHost used when manualHost is nil/blank
    let tsOnly = PairedMacPeer(deviceID: UUID(), displayName: "Mac", port: 19527,
                               tailscaleHost: "100.110.130.66", manualHost: "   ", lanHintHost: "192.168.124.3", pairedAt: Date())
    XCTAssertEqual(RemoteControlEndpointPlanner.fallbackCandidate(for: tsOnly),
                   .direct(host: "100.110.130.66", port: 19527, transport: .tailscale))
}
```

- [ ] **Step 2: Run test to verify it fails**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlStorageTests`
Expected: FAIL (missing `RemoteControlLocalStore` / `RemoteControlKeychain` / `RemoteControlNetworkAddresses` / `RemoteControlEndpointPlanner`).

- [ ] **Step 3: Implement the 4 files under `Sources/QingzhouApp/RemoteControl/`**

- `RemoteControlKeychain.swift`: `SystemRemoteControlKeychain` uses `SecItemCopyMatching` / `SecItemAdd` / `SecItemUpdate` / `SecItemDelete` with `kSecClassGenericPassword`, `kSecAttrService: "com.sbraveyoung.qingzhou.remote-control"`, `kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable: kCFBooleanFalse` (never sync to iCloud Keychain).
- `RemoteControlLocalStore.swift`: delegates JSON persistence to `Persistence.save`/`load` under names `"remote-control-server"` and `"remote-control-peers"` (inheriting `0o600` on macOS and `.completeFileProtectionUntilFirstUserAuthentication` on iOS). Generates 32-byte random keys with `SecRandomCopyBytes`.
- `RemoteControlNetworkAddresses.swift`: uses POSIX `getifaddrs` (`IFF_UP`, `!IFF_LOOPBACK`, `AF_INET`), classifies `utun*` matching `100.64.0.0/10` (`(ip & 0xFFC0_0000) == 0x6440_0000`) as `tailscaleIPv4` and `en*` private/routable non-link-local IPv4 (preferring `en0`) as `lanIPv4`.
- `RemoteControlEndpointPlanner.swift`: pure function selecting fallback dial candidate (`manualHost` trimmed non-empty → `.direct(..., .manual)`; else `tailscaleHost` trimmed non-empty → `.direct(..., .tailscale)`; NEVER `lanHintHost`).

- [ ] **Step 4: Run test to verify it passes**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlStorageTests`
Expected: PASS (0 failures).

---

### Task 5: `RemoteControlServer`, `RemoteControlClient`, `AppState+RemoteControl` & Loopback E2E

**Files:**
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlServer.swift`
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlClient.swift`
- Create: `Sources/QingzhouApp/RemoteControl/AppState+RemoteControl.swift`
- Modify: `Sources/QingzhouApp/AppState.swift` (add remote-control observable state + optional `remoteControlKeychain` init parameter)
- Modify: `Sources/QingzhouApp/AppState+Schedulers.swift:15-71` (start/stop macOS server + snapshot push hook)
- Test: `Tests/QingzhouAppTests/RemoteControlTransportTests.swift`

**Interfaces:**
- Consumes: Tasks 1–4 (`RemoteControlModels`, `RemoteControlFraming`, `RemoteAuthRateLimiter`, `RemoteControlCrypto`, `RemoteControlKeychain`, `RemoteControlLocalStore`, `RemoteControlNetworkAddresses`, `RemoteControlEndpointPlanner`)
- Produces:
  - `RemoteControlServerStatus: Sendable, Equatable` (`isRunning: Bool`, `listeningPort: UInt16?`, `connectedClientCount: Int`, `lastError: String?`)
  - `RemoteControlServer` (`@MainActor` or `actor` with `@MainActor` handler closure; compiles on both macOS and iOS so loopback tests run in `swift test`):
    - `init(deviceID: UUID, psk: Data, preferredPort: UInt16 = 19527, advertiseBonjour: Bool = true, bindHost: NWEndpoint.Host? = nil, commandHandler: @escaping @MainActor (RemoteControlRequest) async -> RemoteControlResponse)`
    - `func start() async throws -> UInt16` (falls back to ephemeral port `0` if `preferredPort` is `EADDRINUSE`, publishes Bonjour `_qingzhou-ctrl._tcp` with TXT `["id": deviceID.uuidString, "v": "1"]` when `advertiseBonjour == true`)
    - `func stop()`
    - `func rotatePSK(_ newPSK: Data)` (immediately cancels all active sessions and swaps server PSK)
    - `func broadcastSnapshot(_ snapshot: RemoteMacSnapshot)` (throttled ≤ 2 pushes/sec; coalesces latest snapshot)
  - `RemoteControlClientState: Sendable, Equatable` (`disconnected`, `connecting(detail: String)`, `connected(channel: RemoteConnectionChannel, rttMs: Int?)`, `authFailed(message: String)`, `unreachable(message: String)`)
  - `RemoteControlClient` (`@MainActor @Observable`):
    - `var state: RemoteControlClientState`
    - `var snapshot: RemoteMacSnapshot?`
    - `var lastActionMessage: String?`
    - `var isPerformingAction: Bool`
    - `func connect(peer: PairedMacPeer, psk: Data, enableBonjour: Bool = true)` (staggered Happy Eyeballs: Bonjour match dials immediately; if Bonjour hasn't authenticated within 1.2s OR hasn't discovered within 0.6s, dial `RemoteControlEndpointPlanner.fallbackCandidate(for: peer)`; first completed handshake wins and cancels losers; 15s `ping` keepalive updating `rttMs`)
    - `func disconnect()`
    - `func send(_ action: RemoteControlAction) async throws -> RemoteControlResponse`
  - `AppState+RemoteControl.swift`:
    - `func makeRemoteMacSnapshot() -> RemoteMacSnapshot` (reads `AppState` fields, zero credentials, maps `nodeHealthSuspect` to `healthSuspectNodeName`/`healthSuspectReason`)
    - `func handleRemoteCommand(_ request: RemoteControlRequest) async -> RemoteControlResponse` (reuses `startTunnel`, `stopTunnel`, `select(_:)`, `setProxyMode(_:)`, `autoSelectBestNode(origin: .manual)`, enforces `isSplitExitModeLocked`)
    - macOS controls: `setRemoteControlEnabled(_:)`, `setRemoteControlTailscaleBypass(_:)` (triggers `reapplyRunningTunnel(scope: .full)` when VPN running), `resetRemoteControlPairingKey()`, `remoteControlPairingURI() -> String?`, `refreshRemoteControlNetworkAddresses()`
    - iOS controls: `pairMac(fromURI:) throws -> PairedMacPeer`, `updatePairedMac(_:)` (if editing `activeRemotePeerID`, immediately reconnects to verify updated address/port), `removePairedMac(deviceID:)`, `selectActiveRemotePeer(_:)`, `connectActiveRemotePeer()`, `disconnectRemotePeer()`

- [ ] **Step 1: Write failing loopback E2E tests in `Tests/QingzhouAppTests/RemoteControlTransportTests.swift`**

Write deterministic loopback tests (`bindHost: .ipv4(.loopback)`, `advertiseBonjour: false`, `preferredPort: 0`, `enableBonjour: false`, `InMemoryRemoteControlKeychain`):
- `testEncryptedLoopbackSnapshotAndControlCommands`:
  - Starts `RemoteControlServer` backed by a real `AppState` (with 2 nodes, `ScreenshotDemoMode` off, mock/temp `Persistence`), connects `RemoteControlClient` using `manualHost: "127.0.0.1"` and actual bound port.
  - Verifies `.connected(channel: .manual, ...)` and initial `getSnapshot` receives both nodes with zero credentials.
  - Sends `selectNode(node2.id)` → verifies `state.currentNodeId == node2.id` and `response.ok == true`.
  - Sends `setProxyMode(.global)` → verifies `state.settings.proxyMode == .global` and `response.ok == true`.
  - Sends `ping` → verifies `response.ok == true` and RTT populated.
- `testKeyRotationDisconnectsActiveClientAndRejectsReconnect`:
  - Authenticated client is connected; call `server.rotatePSK(newPSK)`.
  - Verify client transitions away from `.connected` within 2s.
  - Reconnect client with OLD PSK → verify client reaches `.authFailed` (not `.unreachable`).
  - Reconnect client with NEW PSK → verify `.connected` succeeds.
- `testSplitExitLockRejectsMutatingRemoteCommands`:
  - On macOS `AppState` with `settings.splitExitEnabled = true`, send `selectNode`, `setProxyMode(.global)`, and `autoSelectBestNode` over encrypted loopback → all 3 return `ok == false` with non-empty `errorMessage` mentioning 分流方案, and `state.settings.proxyMode` / `currentNodeId` remain unchanged.
- `testMaxConcurrentConnectionsEnforced`:
  - Connect 5 authenticated clients to one server (cap = 4); verify server `connectedClientCount <= 4` and oldest idle session is evicted cleanly without crashing or leaking tasks.
- `testRateLimiterBlocksRepeatedBadAuthOverLoopback`:
  - 5 consecutive failed handshakes with wrong PSK from `127.0.0.1` cause the 6th attempt (even with valid PSK) to be rejected immediately by the rate limiter before completing handshake.

- [ ] **Step 2: Run test to verify it fails**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlTransportTests`
Expected: FAIL (missing `RemoteControlServer` / `RemoteControlClient`).

- [ ] **Step 3: Implement `RemoteControlServer.swift`, `RemoteControlClient.swift`, `AppState+RemoteControl.swift`, and wire `AppState.swift` + `AppState+Schedulers.swift`**

Key design details to ensure Swift 6 concurrency cleanliness and zero races:
- Use `NWProtocolTCP.Options()` with `noDelay = true` on both `NWListener` and `NWConnection`.
- Encapsulate per-connection framing + handshake + AEAD state inside an internal actor/class serialized on a dedicated `DispatchQueue` (one queue per server/client) with 5-second handshake timeout timer (`DispatchWorkItem` or Swift `Task` cancelled on auth completion).
- `RemoteControlServer`:
  - Tracks active sessions with `lastActivityAt`; when accepting a new authenticated session and count reaches `maxConcurrentConnections` (4), evict the session with the oldest `lastActivityAt`.
  - On `broadcastSnapshot(_:)`, throttle to ≥ 0.5s between sends; if a newer snapshot arrives inside the cooldown window, store as `pendingSnapshot` and flush once when the window elapses.
  - When `NWListener` fails to bind `preferredPort` with `POSIXErrorCode.EADDRINUSE`, retry once on `.any` (ephemeral port) and report the actual `listener.port!.rawValue`.
- `RemoteControlClient`:
  - Staggered Happy Eyeballs:
    - When `enableBonjour == true`, start `NWBrowser` for `_qingzhou-ctrl._tcp` with `includePeerToPeer = false`, matching TXT `id == peer.deviceID.uuidString`.
    - Wait up to `0.6s` for Bonjour discovery before starting fallback candidate dial (`RemoteControlEndpointPlanner.fallbackCandidate(for: peer)`).
    - If Bonjour discovers endpoint first, start Bonjour attempt immediately; if it hasn't finished auth within `1.2s`, start fallback attempt in parallel.
    - First attempt to complete `processServerHello` + send `ClientAuth` + receive first `getSnapshot` response wins and cancels all other pending attempts.
    - If ANY attempt fails with `RemoteControlCryptoError.authenticationFailed`, record `.authFailed(L("配对密钥已重置，请重新扫码配对"))` and do NOT mask it as `.unreachable`.
    - When all candidates fail with network errors and `peer.tailscaleHost != nil`, emit `.unreachable` with Spec §6.2's exact guidance message.
- `AppState+RemoteControl.swift`:
  - `AppState.init` loads `remoteControlServerConfig` (macOS) and `pairedMacPeers` (iOS) from `RemoteControlLocalStore(persistence: persistence)`.
  - `startSchedulers()` starts the macOS server if `remoteControlServerConfig.enabled` (skipped in `ScreenshotDemoMode` or when `NSClassFromString("XCTestCase") != nil` unless explicitly started, so existing unit tests never bind network ports!).
  - `stopSchedulers()` stops the macOS server and disconnects any active iOS remote client.
  - In `trafficPollingLoop()` (1s tick on macOS when `remoteControlServer?.hasConnectedClients == true`), compute snapshot signature and call `broadcastSnapshot` only when state changed (and also call immediately after `handleRemoteCommand` completes).
  - For `selectNode(nodeID:)` in `handleRemoteCommand`: when `isVPNRunning` and `!isSplitExitModeLocked`, update `currentNodeId`, persist, and `await reapplyRunningTunnel(scope: .nodeOnly)` directly (instead of fire-and-forget `Task`) so the returned `RemoteMacSnapshot` reflects the post-switch applied node! Same for `setProxyMode`: `await reapplyRunningTunnel(scope: .full)`.

- [ ] **Step 4: Run tests to verify they pass**

Run (with `BypassSandbox: true`): `swift test --filter RemoteControlTransportTests`
Expected: PASS (0 failures).

---

### Task 6: Permissions (`Apps/project.yml`), 4-Language Localization & Jinghai Glass UI

> **Required Skill for UI step:** Load the `ui-ux-pro-max` skill (`--stack swiftui`) before authoring SwiftUI views, and follow `DESIGN.md` 「静海玻璃」 tokens strictly.

**Files:**
- Modify: `Apps/project.yml:77-113,168-215`
- Modify: `Apps/App-Shared/InfoPlist.xcstrings`
- Modify: `Apps/App-Shared/Localizable.xcstrings`
- Create: `Sources/QingzhouApp/RemoteControl/SettingsRemoteControlSection.swift`
- Create: `Sources/QingzhouApp/RemoteControl/RemoteControlView.swift`
- Modify: `Sources/QingzhouApp/SettingsView.swift:37-43,154-170,315-324`
- Modify: `Sources/QingzhouApp/HomeView.swift:15-19,65-97`
- Modify: `Apps/iOS/Sources/VPNiOSApp.swift:27-31`
- Test: `Tests/QingzhouAppTests/RemoteControlUITests.swift`
- Test: `Tests/QingzhouAppTests/LocalizationTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 4, 5 (`RemoteControlServerConfig`, `PairedMacPeer`, `RemoteMacSnapshot`, `RemoteControlClient`, `AppState+RemoteControl`, `QRCodeView`, `QRCodeScannerView`, `JinghaiPalette`)
- Produces:
  - `SettingsRemoteControlSection: View` (macOS Settings → 高级网络 card matching Spec §9.1: enable toggle, status dot + listening port + connected count, LAN & Tailscale addresses, Tailscale escape toggle with guardRelay suppression footnote, QR code + copy pairing link + reset key confirmation)
  - `RemoteControlView: View` (iOS remote console matching Spec §9.2: empty `ContentUnavailableView` with scan QR + paste pairing link; connected Hero card with channel/RTT badge, VPN toggle, active node/protocol, connected duration, proxy mode picker honoring `isSplitExitLocked`; fault alert banner + 「一键择优救网」 + refresh; searchable Mac node list; top `Menu` for switching/editing/adding/unpairing Macs; edit sheet showing read-only `lanHintHost` with one-tap 「填入固定地址」 button)
  - `HomeView` iOS toolbar `Button` (`desktopcomputer`, `.accessibilityLabel`) + `.navigationDestination(isPresented: $showRemoteControl)`
  - `SettingsView` iOS 「高级网络」 secondary `NavigationLink` to `RemoteControlView` & macOS 「高级网络」 mounting `SettingsRemoteControlSection`

- [ ] **Step 1: Write failing UI-logic & localization tests in `Tests/QingzhouAppTests/RemoteControlUITests.swift` and `Tests/QingzhouAppTests/LocalizationTests.swift`**

```swift
// Tests/QingzhouAppTests/RemoteControlUITests.swift
func testNodeSearchChannelBadgeAndLanHintCopy() {
    let nodes = [
        RemoteNodeSummary(id: UUID(), name: "SG 02", region: "新加坡", protocolType: .vless,
                          lastLatencyMs: 42, lastProxiedLatencyMs: 95, isExcluded: false, effectiveRate: 1.0),
        RemoteNodeSummary(id: UUID(), name: "JP 01", region: "日本", protocolType: .trojan,
                          lastLatencyMs: 60, lastProxiedLatencyMs: nil, isExcluded: false, effectiveRate: 2.0)
    ]
    XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "新加坡").map(\.name), ["SG 02"])
    XCTAssertEqual(RemoteControlView.filterNodes(nodes, query: "trojan").map(\.name), ["JP 01"])
    XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .lanBonjour, rttMs: 3), "局域网直连 · 3 ms")
    XCTAssertEqual(RemoteControlView.channelBadgeText(channel: .tailscale, rttMs: 42), "Tailscale · 42 ms")
    let peer = PairedMacPeer(deviceID: UUID(), displayName: "Mac", port: 19527,
                             tailscaleHost: "100.110.130.66", manualHost: nil,
                             lanHintHost: "192.168.124.3", pairedAt: Date())
    let copied = RemoteControlView.peerWithLanHintAsManualHost(peer)
    XCTAssertEqual(copied.manualHost, "192.168.124.3")
    XCTAssertEqual(copied.tailscaleHost, "100.110.130.66")
}

func testProjectYMLDeclaresRequiredPermissionsAndNoExternalURLScheme() throws {
    let text = try String(contentsOf: repoRoot.appendingPathComponent("Apps/project.yml"), encoding: .utf8)
    XCTAssertTrue(text.contains("com.apple.security.network.server: true"))
    XCTAssertTrue(text.contains("NSLocalNetworkUsageDescription"))
    XCTAssertTrue(text.contains("_qingzhou-ctrl._tcp"))
    XCTAssertFalse(text.contains("CFBundleURLTypes"))
}

func testRemoteControlSourcesAndInfoPlistHaveCompleteFourLanguageTranslations() throws {
    // Verify InfoPlist.xcstrings contains NSLocalNetworkUsageDescription in zh-Hans/zh-Hant/en/ja
    // and scan Sources/QingzhouApp/RemoteControl/*.swift uninterpolated Han string literals
    // against Apps/App-Shared/Localizable.xcstrings (same regex discipline as LocalizationTests).
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run (with `BypassSandbox: true`): `swift test --filter "RemoteControlUITests|LocalizationTests"`
Expected: FAIL (missing permissions in `project.yml`, missing `InfoPlist.xcstrings` key, missing UI types/strings).

- [ ] **Step 3: Update `Apps/project.yml`, run `xcodegen`, add 4-language localizations, and implement UI views**

1. Edit `Apps/project.yml`:
   - `Qingzhou-macOS` `entitlements.properties`: add `com.apple.security.network.server: true`.
   - `Qingzhou-macOS` `info.properties`: add `NSLocalNetworkUsageDescription: 轻舟用于局域网内接收已配对手机的加密控制指令` and `NSBonjourServices: ["_qingzhou-ctrl._tcp"]`.
   - `Qingzhou-iOS` `info.properties`: add `NSLocalNetworkUsageDescription: 轻舟用于局域网内发现并连接你已配对的 Mac 设备` and `NSBonjourServices: ["_qingzhou-ctrl._tcp"]`.
   - Run `xcodegen generate --spec Apps/project.yml`.
2. Update `Apps/App-Shared/InfoPlist.xcstrings` (`NSLocalNetworkUsageDescription` in 4 languages) and `Apps/App-Shared/Localizable.xcstrings` (all new UI/status/error keys in `zh-Hans`, `zh-Hant`, `en`, `ja`, preserving Xcode `" : "` spacing).
3. Implement `SettingsRemoteControlSection.swift` (macOS) and `RemoteControlView.swift` (iOS + macOS-safe preview/compilation guards around `#if os(iOS)` `QRCodeScannerView` / `UIPasteboard`):
   - Strictly use `JinghaiPalette`, `JinghaiCanvasBackground`, `.jinghaiGlassCard()`, `JinghaiPillBadge`, `JinghaiSectionHeader`.
   - Every iOS interactive button has ≥ 44×44pt hit target (`.frame(minWidth: 44, minHeight: 44)` or `.buttonStyle(.borderedProminent)` with `.controlSize(.regular)`).
   - Attach `.sheet` modifiers at the top level of `RemoteControlView` / `SettingsView` with dedicated stable `Bool` states (`showScannerSheet`, `showPasteSheet`, `showEditPeerSheet`), never inside a `Form` `Section`.
   - In `RemoteControlView`, observe `@Environment(\.scenePhase)`: disconnect when `scenePhase != .active` or `.onDisappear`, reconnect when `.active` and view visible.
4. Wire entry points:
   - `HomeView.swift` (iOS): add `@State private var showRemoteControl = false`, add `.toolbar` `Button` (`Image(systemName: "desktopcomputer")`) with `.accessibilityLabel("遥控 Mac")`, and `.navigationDestination(isPresented: $showRemoteControl) { RemoteControlView(state: state) }`.
   - `SettingsView.swift`: mount `SettingsRemoteControlSection(state: state)` in macOS `.advanced` category, and add an iOS 「遥控 Mac」 `NavigationLink` row in iOS `.advanced` category.
   - `Apps/iOS/Sources/VPNiOSApp.swift`: in `.onChange(of: scenePhase)`, when `newPhase != .active`, call `state.disconnectRemotePeer()`.

- [ ] **Step 4: Run tests to verify they pass**

Run (with `BypassSandbox: true`):
- `xcodegen generate --spec Apps/project.yml`
- `swift test --filter "RemoteControlUITests|LocalizationTests"`
Expected: PASS (0 failures).

---

### Task 7: Full Verification, Simulator UI Audit & Dual-Device Build/Install

**Files:**
- Verify all modified and created files across SPM + Xcode targets.

**Interfaces:**
- Consumes: Tasks 1–6

- [ ] **Step 1: Run full SPM test suite and all static checks**

Run (with `BypassSandbox: true` for `swift test`):
1. `xcodegen generate --spec Apps/project.yml`
2. `swift test` — Expected: 0 failures across all 11 test targets (including all new `RemoteControl*` and `TailscaleEscape*` suites).
3. `sh Tools/check-scripts.sh` — Expected: exit 0.
4. `python3 scripts/extract-geosite-cn.py --check` — Expected: exit 0.
5. `plutil -lint Apps/App-Shared/PrivacyInfo.xcprivacy` — Expected: `OK`.
6. `gofmt -l scripts/patches/` — Expected: empty output.

- [ ] **Step 2: Build both real Xcode targets (including Tunnel & Widget extensions)**

Run (with `BypassSandbox: true`):
- `xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-macOS -configuration Debug -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build`
- `xcodebuild -project Apps/Qingzhou.xcodeproj -scheme Qingzhou-iOS -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`
Expected: Both `BUILD SUCCEEDED`.

- [ ] **Step 3: iOS Simulator visual render verification (`XcodeBuildMCP`)**

- Boot/use `iPhone 17 Pro` simulator (`FF9D29EB-2235-41D7-BF52-4C73529D8076`).
- Call `XcodeBuildMCP` `build_run_sim`, `snapshot_ui`, and `screenshot` on `HomeView` (verify top-right `desktopcomputer` toolbar button) and `RemoteControlView` (empty state + layout in both Light and Dark appearances), checking accessibility tree & zero console errors.

- [ ] **Step 4: Signed Release dual-device build & install (Mac + iPhone 14 Pro)**

- Check Mac keychain unlocked (`security show-keychain-info ~/Library/Keychains/login.keychain-db`).
- Build signed `Qingzhou-macOS` Release and install/relaunch `/Applications/Qingzhou.app`.
- Build signed `Qingzhou-iOS` Release and install/launch on `sbrave的 iPhone 14 Pro` (`00008120-000A1C1E0CD0C01E`) via `xcrun devicectl`.
- Present concrete Mac + iPhone real-device acceptance steps (LAN Bonjour pairing/control with iPhone Qingzhou VPN ON + cellular Tailscale broken-node recovery).
