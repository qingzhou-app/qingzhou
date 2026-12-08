import Darwin
import Foundation
import Network
import os
import QingzhouCore

/// macOS 端远程控制监听服务运行状态快照。
public struct RemoteControlServerStatus: Sendable, Equatable {
    public var isRunning: Bool
    public var listeningPort: UInt16?
    public var connectedClientCount: Int
    public var lastError: String?

    public static let stopped = RemoteControlServerStatus(
        isRunning: false,
        listeningPort: nil,
        connectedClientCount: 0,
        lastError: nil
    )

    public init(
        isRunning: Bool,
        listeningPort: UInt16?,
        connectedClientCount: Int,
        lastError: String?
    ) {
        self.isRunning = isRunning
        self.listeningPort = listeningPort
        self.connectedClientCount = connectedClientCount
        self.lastError = lastError
    }
}

/// 基于 `Network.framework` 的端到端加密远程控制服务端（支持 macOS 与 iOS 环回测试）。
///
/// 并发不变量：
/// - 所有监听、会话、PSK、限流与节流状态均严格串行化在专用 `queue` 上读写；
/// - `status` 通过 `OSAllocatedUnfairLock` 暴露只读快照，避免回调或主线程读取时死锁。
public final class RemoteControlServer: @unchecked Sendable {
    private static let maxPendingHandshakeSessions = 32
    private static let log = os.Logger(subsystem: "com.sbraveyoung.qingzhou.remote-control", category: "server")

    private let deviceID: UUID
    private let preferredPort: UInt16
    private let advertiseBonjour: Bool
    private let bindHost: NWEndpoint.Host?
    private let onStatusChange: (@Sendable (RemoteControlServerStatus) -> Void)?
    private let commandHandler: @MainActor @Sendable (RemoteControlRequest) async -> RemoteControlResponse

    private let queue = DispatchQueue(label: "com.sbraveyoung.qingzhou.remote-control.server")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let statusLock = OSAllocatedUnfairLock<RemoteControlServerStatus>(initialState: .stopped)
    private let authFailureCountLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    private var psk: Data
    private var rateLimiter = RemoteAuthRateLimiter()
    private var listener: NWListener?
    private var generation: UInt64 = 0
    private var isRunning = false
    private var listeningPort: UInt16?
    private var lastError: String?
    private var sessions: [ObjectIdentifier: ServerSession] = [:]
    private var startContinuation: CheckedContinuation<UInt16, Error>?

    private var lastSnapshotBroadcastAt: DispatchTime?
    private var pendingSnapshot: RemoteMacSnapshot?
    private var snapshotThrottleWorkItem: DispatchWorkItem?
    private var snapshotThrottleEpoch: UInt64 = 0

    public init(
        deviceID: UUID,
        psk: Data,
        preferredPort: UInt16 = RemoteControlProtocolConstants.defaultPort,
        advertiseBonjour: Bool = true,
        bindHost: NWEndpoint.Host? = nil,
        onStatusChange: (@Sendable (RemoteControlServerStatus) -> Void)? = nil,
        commandHandler: @escaping @MainActor @Sendable (RemoteControlRequest) async -> RemoteControlResponse
    ) {
        self.deviceID = deviceID
        self.psk = Data(psk)
        self.preferredPort = preferredPort
        self.advertiseBonjour = advertiseBonjour
        self.bindHost = bindHost
        self.onStatusChange = onStatusChange
        self.commandHandler = commandHandler
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    public var status: RemoteControlServerStatus {
        statusLock.withLock { $0 }
    }

    internal var totalAuthFailuresRecordedForTesting: Int {
        authFailureCountLock.withLock { $0 }
    }

    public func start() async throws -> UInt16 {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard psk.count == 32 else {
                        continuation.resume(throwing: RemoteControlCryptoError.invalidPSKLength)
                        return
                    }
                    if isRunning, let port = listeningPort {
                        continuation.resume(returning: port)
                        return
                    }
                    if let stale = startContinuation {
                        startContinuation = nil
                        stale.resume(throwing: CancellationError())
                    }
                    if let oldListener = listener {
                        oldListener.stateUpdateHandler = nil
                        oldListener.newConnectionHandler = nil
                        oldListener.cancel()
                        listener = nil
                    }
                    generation &+= 1
                    let activeGen = generation
                    startContinuation = continuation
                    startListenerOnQueue(
                        port: preferredPort,
                        allowEphemeralFallback: preferredPort != 0,
                        generation: activeGen
                    )
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            stop()
        }
    }

    public func stop() {
        performSyncOnQueue {
            generation &+= 1
            isRunning = false
            listeningPort = nil
            lastError = nil

            resetSnapshotThrottleOnQueue()

            if let listener {
                listener.stateUpdateHandler = nil
                listener.newConnectionHandler = nil
                listener.cancel()
                self.listener = nil
            }

            closeAllSessionsOnQueue()

            if let cont = startContinuation {
                startContinuation = nil
                cont.resume(throwing: CancellationError())
            }
            publishStatusOnQueue()
        }
    }

    public func rotatePSK(_ newPSK: Data) {
        let normalized = Data(newPSK)
        guard normalized.count == 32 else {
            Self.log.error("Ignoring rotatePSK with invalid key length: \(normalized.count, privacy: .public) bytes")
            return
        }
        performSyncOnQueue {
            psk = normalized
            resetSnapshotThrottleOnQueue()
            closeAllSessionsOnQueue()
            publishStatusOnQueue()
        }
    }

    public func broadcastSnapshot(_ snapshot: RemoteMacSnapshot) {
        queue.async { [self] in
            guard isRunning else { return }
            let hasAuthenticated = sessions.values.contains { $0.isAuthenticated }
            guard hasAuthenticated else {
                pendingSnapshot = nil
                return
            }

            let now = DispatchTime.now()
            let throttleNs = UInt64(RemoteControlProtocolConstants.snapshotThrottleSeconds * 1_000_000_000)

            if let last = lastSnapshotBroadcastAt {
                let elapsedNs = now.uptimeNanoseconds &- last.uptimeNanoseconds
                if elapsedNs < throttleNs {
                    pendingSnapshot = snapshot
                    if snapshotThrottleWorkItem == nil {
                        let remainingNs = throttleNs - elapsedNs
                        let gen = generation
                        let epoch = snapshotThrottleEpoch
                        let item = DispatchWorkItem { [weak self] in
                            guard let self,
                                  self.generation == gen,
                                  self.snapshotThrottleEpoch == epoch,
                                  self.isRunning else { return }
                            self.snapshotThrottleWorkItem = nil
                            guard let latest = self.pendingSnapshot else { return }
                            self.pendingSnapshot = nil
                            self.sendSnapshotNowOnQueue(latest)
                        }
                        snapshotThrottleWorkItem = item
                        queue.asyncAfter(deadline: .now() + .nanoseconds(Int(remainingNs)), execute: item)
                    }
                    return
                }
            }

            snapshotThrottleWorkItem?.cancel()
            snapshotThrottleWorkItem = nil
            pendingSnapshot = nil
            sendSnapshotNowOnQueue(snapshot)
        }
    }

    // MARK: - Queue Helpers

    private func resetSnapshotThrottleOnQueue() {
        snapshotThrottleEpoch &+= 1
        snapshotThrottleWorkItem?.cancel()
        snapshotThrottleWorkItem = nil
        pendingSnapshot = nil
        lastSnapshotBroadcastAt = nil
    }

    private func performSyncOnQueue(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    private func startListenerOnQueue(port: UInt16, allowEphemeralFallback: Bool, generation gen: UInt64) {
        guard gen == self.generation else { return }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 15
        tcpOptions.keepaliveInterval = 15
        tcpOptions.keepaliveCount = 4

        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.allowLocalEndpointReuse = true

        let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        let createdListener: NWListener
        do {
            if let bindHost {
                parameters.requiredLocalEndpoint = .hostPort(host: bindHost, port: nwPort)
                createdListener = try NWListener(using: parameters)
            } else {
                createdListener = try NWListener(using: parameters, on: nwPort)
            }
        } catch {
            if allowEphemeralFallback && Self.isAddressInUse(error) {
                startListenerOnQueue(port: 0, allowEphemeralFallback: false, generation: gen)
                return
            }
            failStartupOnQueue(error: error)
            return
        }

        if advertiseBonjour {
            var service = NWListener.Service(type: RemoteControlProtocolConstants.serviceType)
            service.txtRecordObject = NWTXTRecord([
                "id": deviceID.uuidString,
                "v": "\(RemoteControlProtocolConstants.version)",
            ])
            createdListener.service = service
        }

        createdListener.stateUpdateHandler = { [weak self, weak createdListener] newState in
            guard let self, let createdListener else { return }
            self.handleListenerStateUpdate(
                newState,
                listener: createdListener,
                requestedPort: port,
                allowEphemeralFallback: allowEphemeralFallback,
                generation: gen
            )
        }
        createdListener.newConnectionHandler = { [weak self, weak createdListener] connection in
            guard let self, let createdListener else {
                connection.cancel()
                return
            }
            self.handleNewConnection(connection, listener: createdListener, generation: gen)
        }

        self.listener = createdListener
        createdListener.start(queue: queue)
    }

    private func handleListenerStateUpdate(
        _ state: NWListener.State,
        listener activeListener: NWListener,
        requestedPort: UInt16,
        allowEphemeralFallback: Bool,
        generation gen: UInt64
    ) {
        guard gen == self.generation, self.listener === activeListener else { return }

        switch state {
        case .ready:
            let boundPort = activeListener.port?.rawValue ?? (requestedPort > 0 ? requestedPort : 0)
            guard boundPort > 0 else {
                failStartupOnQueue(error: NWError.posix(.EADDRNOTAVAIL))
                return
            }
            isRunning = true
            listeningPort = boundPort
            lastError = nil
            publishStatusOnQueue()
            if let cont = startContinuation {
                startContinuation = nil
                cont.resume(returning: boundPort)
            }

        case .waiting(let error):
            if allowEphemeralFallback && startContinuation != nil && Self.isAddressInUse(error) {
                activeListener.stateUpdateHandler = nil
                activeListener.newConnectionHandler = nil
                activeListener.cancel()
                self.listener = nil
                startListenerOnQueue(port: 0, allowEphemeralFallback: false, generation: gen)
                return
            }

        case .failed(let error):
            if allowEphemeralFallback && Self.isAddressInUse(error) {
                activeListener.stateUpdateHandler = nil
                activeListener.newConnectionHandler = nil
                activeListener.cancel()
                self.listener = nil
                startListenerOnQueue(port: 0, allowEphemeralFallback: false, generation: gen)
                return
            }
            failStartupOnQueue(error: error)

        case .cancelled:
            if self.listener === activeListener {
                self.listener = nil
                isRunning = false
                listeningPort = nil
                if let cont = startContinuation {
                    startContinuation = nil
                    cont.resume(throwing: CancellationError())
                }
                publishStatusOnQueue()
            }

        default:
            break
        }
    }

    private func failStartupOnQueue(error: Error) {
        if let listener {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            self.listener = nil
        }
        isRunning = false
        listeningPort = nil
        lastError = error.localizedDescription
        closeAllSessionsOnQueue()
        publishStatusOnQueue()
        if let cont = startContinuation {
            startContinuation = nil
            cont.resume(throwing: error)
        }
    }

    private func handleNewConnection(_ connection: NWConnection, listener activeListener: NWListener, generation gen: UInt64) {
        guard gen == self.generation, self.listener === activeListener, isRunning else {
            connection.cancel()
            return
        }

        let remoteIP = Self.extractRemoteIP(from: connection.endpoint)
        if rateLimiter.isBlocked(key: remoteIP, now: Date()) {
            connection.cancel()
            return
        }

        let pendingCount = sessions.values.reduce(into: 0) { count, session in
            if !session.isAuthenticated { count += 1 }
        }
        guard pendingCount < Self.maxPendingHandshakeSessions else {
            connection.cancel()
            return
        }

        let session = ServerSession(
            connection: connection,
            remoteIP: remoteIP,
            deviceID: deviceID,
            psk: psk,
            generation: gen,
            server: self
        )
        sessions[ObjectIdentifier(session)] = session
        session.start(on: queue)
    }

    private func sendSnapshotNowOnQueue(_ snapshot: RemoteMacSnapshot) {
        let encoder = RemoteControlWireCodec.makeEncoder()
        let envelope = RemoteControlServerEnvelope.event(.snapshotUpdated(snapshot))
        guard let jsonData = try? encoder.encode(envelope) else { return }

        lastSnapshotBroadcastAt = DispatchTime.now()
        let activeSessions = sessions.values.filter { $0.isAuthenticated }
        for session in activeSessions {
            session.sendEnvelopeBytes(jsonData)
        }
    }

    private func closeAllSessionsOnQueue() {
        let existing = Array(sessions.values)
        sessions.removeAll()
        for session in existing {
            session.closeWithoutUnregistering()
        }
    }

    private func publishStatusOnQueue() {
        let authenticatedCount = sessions.values.reduce(into: 0) { count, session in
            if session.isAuthenticated { count += 1 }
        }
        let next = RemoteControlServerStatus(
            isRunning: isRunning,
            listeningPort: listeningPort,
            connectedClientCount: authenticatedCount,
            lastError: lastError
        )
        let changed = statusLock.withLock { current -> Bool in
            guard current != next else { return false }
            current = next
            return true
        }
        if changed {
            onStatusChange?(next)
        }
    }

    // MARK: - Session Callbacks (Queue-Isolated)

    fileprivate func isRateLimitedOnQueue(remoteIP: String) -> Bool {
        rateLimiter.isBlocked(key: remoteIP, now: Date())
    }

    fileprivate func recordAuthFailureOnQueue(remoteIP: String) {
        rateLimiter.recordFailure(key: remoteIP, now: Date())
        authFailureCountLock.withLock { $0 &+= 1 }
    }

    fileprivate func didAuthenticateSessionOnQueue(_ session: ServerSession) {
        guard sessions[ObjectIdentifier(session)] != nil else {
            session.closeWithoutUnregistering()
            return
        }
        rateLimiter.recordSuccess(key: session.remoteIP)

        // Evict oldest idle authenticated sessions until within maxConcurrentConnections
        var authenticated = sessions.values.filter { $0.isAuthenticated }
        while authenticated.count > RemoteControlProtocolConstants.maxConcurrentConnections {
            let candidates = authenticated.filter { $0 !== session }
            guard let victim = candidates.min(by: { $0.lastActivityAt < $1.lastActivityAt }) else {
                break
            }
            sessions.removeValue(forKey: ObjectIdentifier(victim))
            victim.closeWithoutUnregistering()
            authenticated.removeAll { $0 === victim }
        }

        publishStatusOnQueue()
    }

    fileprivate func sessionDidCloseOnQueue(_ session: ServerSession) {
        let removed = sessions.removeValue(forKey: ObjectIdentifier(session))
        if removed != nil {
            publishStatusOnQueue()
        }
    }

    fileprivate func dispatchCommand(_ request: RemoteControlRequest, from session: ServerSession) {
        let gen = session.generation
        Task { @MainActor [weak self, weak session] in
            guard let self else { return }
            let response = await self.commandHandler(request)
            self.queue.async { [weak self, weak session] in
                guard let self, let session,
                      self.generation == gen,
                      self.sessions[ObjectIdentifier(session)] != nil else { return }
                session.sendResponse(response)
            }
        }
    }

    // MARK: - Endpoint / Error Helpers

    private static func isAddressInUse(_ error: Error) -> Bool {
        if let nwError = error as? NWError {
            if case .posix(let code) = nwError, code == .EADDRINUSE {
                return true
            }
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EADDRINUSE)
    }

    private static func extractRemoteIP(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let ipv4):
                return formatIPv4(ipv4)
            case .ipv6(let ipv6):
                if let mapped = ipv6.asIPv4 {
                    return formatIPv4(mapped)
                }
                return formatIPv6(ipv6)
            case .name(let name, _):
                return name
            @unknown default:
                return String(describing: endpoint)
            }
        default:
            return String(describing: endpoint)
        }
    }

    private static func formatIPv4(_ address: IPv4Address) -> String {
        var inAddr = in_addr()
        let raw = address.rawValue
        guard raw.count == MemoryLayout<in_addr>.size else {
            return address.debugDescription
        }
        _ = raw.withUnsafeBytes { bytes in
            memcpy(&inAddr, bytes.baseAddress, MemoryLayout<in_addr>.size)
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &inAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return address.debugDescription
        }
        return buffer.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) } ?? address.debugDescription
        }
    }

    private static func formatIPv6(_ address: IPv6Address) -> String {
        var in6Addr = in6_addr()
        let raw = address.rawValue
        guard raw.count == MemoryLayout<in6_addr>.size else {
            return address.debugDescription
        }
        _ = raw.withUnsafeBytes { bytes in
            memcpy(&in6Addr, bytes.baseAddress, MemoryLayout<in6_addr>.size)
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &in6Addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
            return address.debugDescription
        }
        return buffer.withUnsafeBufferPointer { ptr in
            ptr.baseAddress.map { String(cString: $0) } ?? address.debugDescription
        }
    }
}

// MARK: - Per-Connection Session State Machine (Queue-Isolated)

private final class ServerSession: @unchecked Sendable {
    private enum Stage {
        case awaitingClientHello
        case awaitingClientAuth(RemoteControlHandshakeServer)
        case authenticated(RemoteControlSessionCipher)
        case closed
    }

    private let connection: NWConnection
    let remoteIP: String
    private let deviceID: UUID
    private let serverPSK: Data
    let generation: UInt64
    private weak var server: RemoteControlServer?

    private var stage: Stage = .awaitingClientHello
    private var frameDecoder = RemoteControlFrameCodec.Decoder()
    private var handshakeTimer: DispatchWorkItem?
    private(set) var lastActivityAt: Date = Date()

    var isAuthenticated: Bool {
        if case .authenticated = stage { return true }
        return false
    }

    init(
        connection: NWConnection,
        remoteIP: String,
        deviceID: UUID,
        psk: Data,
        generation: UInt64,
        server: RemoteControlServer
    ) {
        self.connection = connection
        self.remoteIP = remoteIP
        self.deviceID = deviceID
        self.serverPSK = psk
        self.generation = generation
        self.server = server
    }

    func start(on queue: DispatchQueue) {
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch self.stage {
            case .awaitingClientHello:
                self.close()
            case .awaitingClientAuth:
                self.server?.recordAuthFailureOnQueue(remoteIP: self.remoteIP)
                self.close()
            case .authenticated, .closed:
                break
            }
        }
        handshakeTimer = timer
        queue.asyncAfter(
            deadline: .now() + RemoteControlProtocolConstants.handshakeTimeoutSeconds,
            execute: timer
        )

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.handleTermination()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNextChunk()
    }

    func sendResponse(_ response: RemoteControlResponse) {
        let encoder = RemoteControlWireCodec.makeEncoder()
        let envelope = RemoteControlServerEnvelope.response(response)
        guard let jsonData = try? encoder.encode(envelope) else {
            close()
            return
        }
        sendEnvelopeBytes(jsonData)
    }

    func sendEnvelopeBytes(_ jsonData: Data) {
        guard case .authenticated(var cipher) = stage else { return }
        do {
            let sealed = try cipher.seal(jsonData)
            stage = .authenticated(cipher)
            let framed = try RemoteControlFrameCodec.encode(sealed)
            connection.send(content: framed, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.close()
                }
            })
        } catch {
            close()
        }
    }

    func closeWithoutUnregistering() {
        guard case .closed = stage else {
            stage = .closed
            handshakeTimer?.cancel()
            handshakeTimer = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            return
        }
    }

    func close() {
        closeWithoutUnregistering()
        server?.sessionDidCloseOnQueue(self)
    }

    private func handleTermination() {
        if case .awaitingClientAuth = stage {
            server?.recordAuthFailureOnQueue(remoteIP: remoteIP)
        }
        close()
    }

    private func receiveNextChunk() {
        guard case .closed = stage else {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
                guard let self else { return }
                if case .closed = self.stage { return }

                if let content, !content.isEmpty {
                    do {
                        let frames = try self.frameDecoder.append(content)
                        for frame in frames {
                            if case .closed = self.stage { return }
                            self.processFrame(frame)
                        }
                    } catch {
                        switch self.stage {
                        case .awaitingClientHello, .awaitingClientAuth:
                            self.server?.recordAuthFailureOnQueue(remoteIP: self.remoteIP)
                        case .authenticated, .closed:
                            break
                        }
                        self.close()
                        return
                    }
                }

                if error != nil || isComplete {
                    self.handleTermination()
                    return
                }

                self.receiveNextChunk()
            }
            return
        }
    }

    private func processFrame(_ frame: Data) {
        switch stage {
        case .awaitingClientHello:
            if server?.isRateLimitedOnQueue(remoteIP: remoteIP) == true {
                close()
                return
            }
            do {
                let decoder = RemoteControlWireCodec.makeDecoder()
                let hello = try decoder.decode(RemoteControlClientHello.self, from: frame)
                let handshake = try RemoteControlHandshakeServer(deviceID: deviceID, psk: serverPSK)
                let serverHello = try handshake.processClientHello(hello)
                let replyData = try RemoteControlWireCodec.makeEncoder().encode(serverHello)
                let framedReply = try RemoteControlFrameCodec.encode(replyData)
                stage = .awaitingClientAuth(handshake)
                connection.send(content: framedReply, completion: .contentProcessed { [weak self] error in
                    if error != nil {
                        self?.handleTermination()
                    }
                })
            } catch {
                server?.recordAuthFailureOnQueue(remoteIP: remoteIP)
                close()
            }

        case .awaitingClientAuth(let handshake):
            if server?.isRateLimitedOnQueue(remoteIP: remoteIP) == true {
                close()
                return
            }
            do {
                let decoder = RemoteControlWireCodec.makeDecoder()
                let auth = try decoder.decode(RemoteControlClientAuth.self, from: frame)
                let cipher = try handshake.verifyClientAuth(auth)
                if server?.isRateLimitedOnQueue(remoteIP: remoteIP) == true {
                    close()
                    return
                }
                handshakeTimer?.cancel()
                handshakeTimer = nil
                lastActivityAt = Date()
                stage = .authenticated(cipher)
                server?.didAuthenticateSessionOnQueue(self)
            } catch {
                server?.recordAuthFailureOnQueue(remoteIP: remoteIP)
                close()
            }

        case .authenticated(var cipher):
            do {
                let plaintext = try cipher.open(frame)
                stage = .authenticated(cipher)
                lastActivityAt = Date()
                let request = try RemoteControlWireCodec.makeDecoder().decode(RemoteControlRequest.self, from: plaintext)
                server?.dispatchCommand(request, from: self)
            } catch {
                close()
            }

        case .closed:
            break
        }
    }
}
