import Darwin
import Foundation
import Network
import Observation
import os
import QingzhouCore

/// 远程控制客户端连接状态机。
public enum RemoteControlClientState: Sendable, Equatable {
    case disconnected
    case connecting(detail: String)
    case connected(channel: RemoteConnectionChannel, rttMs: Int?)
    case authFailed(message: String)
    case unreachable(message: String)
}

/// 远程控制客户端传输与请求错误。
public enum RemoteControlClientError: LocalizedError, Sendable, Equatable {
    case notConnected
    case connectionLost
    case requestTimedOut
    case invalidPSK
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return L("尚未连接到 Mac")
        case .connectionLost:
            return L("与 Mac 的连接已断开")
        case .requestTimedOut:
            return L("请求超时，请检查网络连接")
        case .invalidPSK:
            return L("配对密钥无效，请重新扫码配对")
        case .encodingFailed:
            return L("控制指令编码失败")
        }
    }
}

/// 基于 `Network.framework` 的端到端加密远程控制客户端（支持 Bonjour + Tailscale 错峰竞速建连）。
@MainActor
@Observable
public final class RemoteControlClient {
    private static let bonjourDiscoveryGraceSeconds: TimeInterval = 0.6
    private static let bonjourAuthGraceSeconds: TimeInterval = 1.2
    private static let bonjourOnlyTimeoutSeconds: TimeInterval = 8.0
    private static let bonjourPostFallbackGraceSeconds: TimeInterval = 5.0
    private static let commandTimeoutSeconds: TimeInterval = 60.0
    private static let pingTimeoutSeconds: TimeInterval = 10.0

    public private(set) var state: RemoteControlClientState = .disconnected
    public private(set) var snapshot: RemoteMacSnapshot?
    public private(set) var lastActionMessage: String?
    public private(set) var isPerformingAction: Bool = false
    internal var onSnapshotEventForTesting: ((RemoteMacSnapshot) -> Void)?

    private var connectionGeneration: UInt64 = 0
    private var currentPeerID: UUID?
    private var activeCoordinator: AttemptCoordinator?
    private var activeSession: ClientSession?
    private var activeBrowser: NWBrowser?
    private var attemptCoordinatorTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var activeUserActionCount: Int = 0
    private let browserQueue = DispatchQueue(label: "com.sbraveyoung.qingzhou.remote-control.browser")

    public init() {}

    public func connect(peer: PairedMacPeer, psk: Data, enableBonjour: Bool = true) {
        let fallbacks = RemoteControlEndpointPlanner.fallbackCandidates(
            for: peer,
            enableLanHintFallback: enableBonjour,
            localLANSubnets: enableBonjour ? RemoteControlNetworkAddresses.currentLANSubnets() : []
        )
        connect(
            peer: peer,
            psk: psk,
            enableBonjour: enableBonjour,
            overrideFallbackCandidatesForTesting: fallbacks
        )
    }

    internal func connect(
        peer: PairedMacPeer,
        psk: Data,
        enableBonjour: Bool,
        overrideFallbackCandidatesForTesting fallbacks: [RemoteControlEndpointPlanner.Candidate]
    ) {
        tearDownActiveTransport(preserveSnapshotIfSamePeer: peer.deviceID)
        currentPeerID = peer.deviceID
        lastActionMessage = nil

        guard psk.count == 32 else {
            state = .authFailed(message: L("配对密钥已重置，请重新扫码配对"))
            return
        }

        if !enableBonjour && fallbacks.isEmpty {
            state = .unreachable(message: Self.unreachableMessage(for: peer))
            return
        }

        let gen = connectionGeneration
        state = .connecting(detail: enableBonjour
            ? L("正在搜索局域网中的 \(peer.displayName)…")
            : L("正在连接 \(peer.displayName)…"))

        let coordinator = AttemptCoordinator(
            client: self,
            peer: peer,
            psk: Data(psk),
            enableBonjour: enableBonjour,
            fallbackCandidates: fallbacks,
            generation: gen
        )
        activeCoordinator = coordinator
        coordinator.start()
    }

    public func disconnect() {
        tearDownActiveTransport(preserveSnapshotIfSamePeer: nil)
        activeUserActionCount = 0
        isPerformingAction = false
        state = .disconnected
    }

    public func send(_ action: RemoteControlAction) async throws -> RemoteControlResponse {
        guard case .connected = state, let session = activeSession else {
            throw RemoteControlClientError.notConnected
        }

        let gen = connectionGeneration
        let tracksActionState = (action != .ping)
        if tracksActionState {
            activeUserActionCount += 1
            isPerformingAction = true
        }
        defer {
            if tracksActionState && connectionGeneration == gen {
                activeUserActionCount = max(0, activeUserActionCount - 1)
                isPerformingAction = activeUserActionCount > 0
            }
        }

        let startedAt = ContinuousClock.now
        let timeout: TimeInterval = (action == .ping)
            ? Self.pingTimeoutSeconds
            : Self.commandTimeoutSeconds
        let response = try await session.send(RemoteControlRequest(action: action), timeout: timeout)

        if connectionGeneration == gen, activeSession === session {
            if let snap = response.snapshot {
                snapshot = snap
            }
            if action == .ping, response.ok, case .connected(let currentChannel, _) = state {
                state = .connected(channel: currentChannel, rttMs: Self.elapsedMilliseconds(since: startedAt))
            } else if tracksActionState && action != .getSnapshot {
                if response.ok {
                    lastActionMessage = response.message
                } else {
                    lastActionMessage = response.errorMessage
                }
            }
        }

        return response
    }

    // MARK: - Internal Coordination Helpers

    private func tearDownActiveTransport(preserveSnapshotIfSamePeer peerID: UUID?) {
        connectionGeneration &+= 1
        activeUserActionCount = 0
        isPerformingAction = false
        activeCoordinator?.cancelAllInFlight()
        activeCoordinator = nil
        attemptCoordinatorTask?.cancel()
        attemptCoordinatorTask = nil
        pingTask?.cancel()
        pingTask = nil

        if let browser = activeBrowser {
            browser.browseResultsChangedHandler = nil
            browser.stateUpdateHandler = nil
            browser.cancel()
            activeBrowser = nil
        }

        if let session = activeSession {
            session.clearLiveHandlers()
            session.close()
            activeSession = nil
        }

        if let peerID, peerID == currentPeerID {
            // Preserve last snapshot while reconnecting to the same peer
        } else {
            snapshot = nil
        }
    }

    fileprivate func isGenerationCurrent(_ gen: UInt64) -> Bool {
        connectionGeneration == gen
    }

    fileprivate func installBrowser(_ browser: NWBrowser?, for generation: UInt64) {
        guard connectionGeneration == generation else {
            browser?.cancel()
            return
        }
        activeBrowser?.cancel()
        activeBrowser = browser
    }

    fileprivate func installCoordinatorTask(_ task: Task<Void, Never>, for generation: UInt64) {
        guard connectionGeneration == generation else {
            task.cancel()
            return
        }
        attemptCoordinatorTask?.cancel()
        attemptCoordinatorTask = task
    }

    fileprivate func completeWithWinner(
        session: ClientSession,
        channel: RemoteConnectionChannel,
        initialSnapshot: RemoteMacSnapshot?,
        rttMs: Int,
        generation: UInt64
    ) {
        guard connectionGeneration == generation else {
            session.close()
            return
        }

        activeCoordinator = nil
        attemptCoordinatorTask?.cancel()
        attemptCoordinatorTask = nil
        if let browser = activeBrowser {
            browser.browseResultsChangedHandler = nil
            browser.stateUpdateHandler = nil
            browser.cancel()
            activeBrowser = nil
        }

        let stillOpen = session.installLiveHandlers(
            onEvent: { [weak self] updatedSnapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == generation else { return }
                    self.snapshot = updatedSnapshot
                    self.onSnapshotEventForTesting?(updatedSnapshot)
                }
            },
            onUnexpectedDisconnect: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == generation else { return }
                    self.handleUnexpectedSessionDrop(generation: generation)
                }
            }
        )

        if let initialSnapshot {
            snapshot = initialSnapshot
        }
        guard stillOpen else {
            session.close()
            state = .disconnected
            return
        }

        activeSession = session
        state = .connected(channel: channel, rttMs: rttMs)
        startPingLoop(generation: generation)
    }

    fileprivate func completeWithAuthFailure(generation: UInt64) {
        guard connectionGeneration == generation else { return }
        tearDownActiveTransport(preserveSnapshotIfSamePeer: nil)
        state = .authFailed(message: L("配对密钥已重置，请重新扫码配对"))
    }

    fileprivate func completeWithUnreachable(peer: PairedMacPeer, localNetworkDenied: Bool, generation: UInt64) {
        guard connectionGeneration == generation else { return }
        tearDownActiveTransport(preserveSnapshotIfSamePeer: currentPeerID)
        state = .unreachable(message: Self.unreachableMessage(for: peer, localNetworkDenied: localNetworkDenied))
    }

    fileprivate func updateConnectingDetail(_ detail: String, generation: UInt64) {
        guard connectionGeneration == generation, case .connecting = state else { return }
        state = .connecting(detail: detail)
    }

    private func handleUnexpectedSessionDrop(generation: UInt64) {
        guard connectionGeneration == generation else { return }
        pingTask?.cancel()
        pingTask = nil
        if let session = activeSession {
            session.clearLiveHandlers()
            session.close()
            activeSession = nil
        }
        if case .connected = state {
            state = .disconnected
        }
    }

    private func startPingLoop(generation: UInt64) {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(RemoteControlProtocolConstants.pingIntervalSeconds))
                guard !Task.isCancelled,
                      let self,
                      self.connectionGeneration == generation,
                      case .connected(let channel, _) = self.state,
                      let session = self.activeSession else {
                    return
                }
                let startedAt = ContinuousClock.now
                do {
                    let response = try await session.send(
                        RemoteControlRequest(action: .ping),
                        timeout: Self.pingTimeoutSeconds
                    )
                    guard !Task.isCancelled,
                          self.connectionGeneration == generation,
                          case .connected = self.state else {
                        return
                    }
                    if response.ok {
                        self.state = .connected(
                            channel: channel,
                            rttMs: Self.elapsedMilliseconds(since: startedAt)
                        )
                    }
                } catch {
                    guard !Task.isCancelled, self.connectionGeneration == generation else { return }
                    self.handleUnexpectedSessionDrop(generation: generation)
                    return
                }
            }
        }
    }

    nonisolated static func unreachableMessage(for peer: PairedMacPeer, localNetworkDenied: Bool = false) -> String {
        if localNetworkDenied {
            return L("无法访问本地网络，请在系统「设置 → 隐私与安全性 → 本地网络」中允许「轻舟」查找局域网设备。")
        }
        if let tsHost = peer.tailscaleHost?.trimmingCharacters(in: .whitespacesAndNewlines), !tsHost.isEmpty {
            return L("局域网未发现该 Mac，且 Tailscale 地址 \(tsHost) 不可达。若你当前不在同一 Wi-Fi，请确认手机已开启 Tailscale，并确认 Mac 上的轻舟正在运行。")
        }
        if let manualHost = peer.manualHost?.trimmingCharacters(in: .whitespacesAndNewlines), !manualHost.isEmpty {
            let portText = String(peer.port)
            return L("无法连接到 \(manualHost):\(portText)，请确认两台设备在同一网络且 Mac 上的轻舟正在运行。")
        }
        return L("局域网未发现 \(peer.displayName)，请确认两台设备在同一 Wi-Fi 且 Mac 端已开启手机远程控制。")
    }

    internal nonisolated static func extractBonjourDeviceID(from metadata: NWBrowser.Result.Metadata) -> String? {
        guard case .bonjour(let txt) = metadata else { return nil }
        if let val = txt["id"]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
            return val
        }
        if let entry = txt.getEntry(for: "id") {
            switch entry {
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            case .data(let data):
                if let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !s.isEmpty {
                    return s
                }
            default:
                break
            }
        }
        return nil
    }

    fileprivate nonisolated static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now)
        let ms = (Double(duration.components.seconds) * 1000.0)
            + (Double(duration.components.attoseconds) / 1_000_000_000_000_000.0)
        return max(0, Int(ms.rounded()))
    }

    // MARK: - Staggered Happy Eyeballs Coordinator

    @MainActor
    private final class AttemptCoordinator {
        private weak var client: RemoteControlClient?
        private let peer: PairedMacPeer
        private let psk: Data
        private let enableBonjour: Bool
        private let fallbackCandidates: [RemoteControlEndpointPlanner.Candidate]
        private let generation: UInt64
        private let startedAt = ContinuousClock.now

        private var inFlight: [UUID: (session: ClientSession, task: Task<Void, Never>)] = [:]
        private var dialedBonjourEndpoints: Set<NWEndpoint> = []
        private var hasDiscoveredBonjour = false
        private var localNetworkPolicyDenied = false
        private var hasStartedFallback = false
        private var remainingFallbackAttempts = 0
        private var allFallbacksFailed = false
        private var finished = false
        private var fallbackTimerTask: Task<Void, Never>?
        private var bonjourGraceTask: Task<Void, Never>?

        init(
            client: RemoteControlClient,
            peer: PairedMacPeer,
            psk: Data,
            enableBonjour: Bool,
            fallbackCandidates: [RemoteControlEndpointPlanner.Candidate],
            generation: UInt64
        ) {
            self.client = client
            self.peer = peer
            self.psk = psk
            self.enableBonjour = enableBonjour
            self.fallbackCandidates = fallbackCandidates
            self.generation = generation
        }

        func start() {
            guard let client, client.isGenerationCurrent(generation) else { return }

            if !enableBonjour {
                startFallbackDialIfNeeded()
                return
            }

            let params = NWParameters()
            params.includePeerToPeer = false
            params.prohibitedInterfaceTypes = [.other, .cellular]
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: RemoteControlProtocolConstants.serviceType, domain: nil),
                using: params
            )
            let targetDeviceID = peer.deviceID
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                var matchedEndpoints: [NWEndpoint] = []
                for result in results {
                    guard let idStr = RemoteControlClient.extractBonjourDeviceID(from: result.metadata) else {
                        continue
                    }
                    matchedEndpoints.appendIfMatching(
                        endpoint: result.endpoint,
                        discoveredID: idStr,
                        targetID: targetDeviceID
                    )
                }
                guard !matchedEndpoints.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.handleBonjourMatches(matchedEndpoints)
                }
            }
            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    Task { @MainActor [weak self] in
                        self?.handleBonjourBrowserReady()
                    }
                case .waiting(let error):
                    if Self.isLocalNetworkPolicyDenied(error) {
                        Task { @MainActor [weak self] in
                            self?.handleLocalNetworkPolicyDenied()
                        }
                    }
                case .failed:
                    Task { @MainActor [weak self] in
                        self?.handleBonjourBrowserFailure()
                    }
                default:
                    break
                }
            }
            client.installBrowser(browser, for: generation)
            browser.start(queue: client.browserQueue)

            let discoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(RemoteControlClient.bonjourDiscoveryGraceSeconds))
                guard !Task.isCancelled, let self, !self.finished else { return }
                guard let client = self.client, client.isGenerationCurrent(self.generation) else { return }
                if !self.hasDiscoveredBonjour {
                    if !self.fallbackCandidates.isEmpty {
                        self.startFallbackDialIfNeeded()
                    } else {
                        try? await Task.sleep(for: .seconds(
                            RemoteControlClient.bonjourOnlyTimeoutSeconds - RemoteControlClient.bonjourDiscoveryGraceSeconds
                        ))
                        guard !Task.isCancelled, !self.finished,
                              let client = self.client, client.isGenerationCurrent(self.generation) else { return }
                        if self.inFlight.isEmpty {
                            self.finishWithUnreachable()
                        }
                    }
                }
            }
            fallbackTimerTask = discoveryTask
            client.installCoordinatorTask(discoveryTask, for: generation)
        }

        private nonisolated static func isLocalNetworkPolicyDenied(_ error: NWError) -> Bool {
            if case .dns(let code) = error, code == -65570 { // kDNSServiceErr_PolicyDenied
                return true
            }
            return false
        }

        private func handleBonjourBrowserReady() {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }
            localNetworkPolicyDenied = false
        }

        private func handleLocalNetworkPolicyDenied() {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }
            localNetworkPolicyDenied = true
        }

        private func handleBonjourMatches(_ endpoints: [NWEndpoint]) {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }
            localNetworkPolicyDenied = false

            var launchedNew = false
            for endpoint in endpoints where !dialedBonjourEndpoints.contains(endpoint) {
                dialedBonjourEndpoints.insert(endpoint)
                hasDiscoveredBonjour = true
                launchedNew = true
                launchAttempt(
                    endpoint: endpoint,
                    channel: .lanBonjour,
                    isFallbackAttempt: false,
                    isUnverifiedLanHint: false
                )
            }

            if launchedNew {
                client.updateConnectingDetail(L("已发现局域网 \(peer.displayName)，正在加密握手…"), generation: generation)
                bonjourGraceTask?.cancel()
                bonjourGraceTask = nil
                if !hasStartedFallback, !fallbackCandidates.isEmpty {
                    fallbackTimerTask?.cancel()
                    let authGraceTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(RemoteControlClient.bonjourAuthGraceSeconds))
                        guard !Task.isCancelled, let self, !self.finished else { return }
                        self.startFallbackDialIfNeeded()
                    }
                    fallbackTimerTask = authGraceTask
                    client.installCoordinatorTask(authGraceTask, for: generation)
                }
            }
        }

        private func handleBonjourBrowserFailure() {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }
            if !hasStartedFallback {
                if !fallbackCandidates.isEmpty {
                    startFallbackDialIfNeeded()
                } else if inFlight.isEmpty {
                    finishWithUnreachable()
                }
            }
        }

        private func startFallbackDialIfNeeded() {
            guard !finished, !hasStartedFallback, let client, client.isGenerationCurrent(generation) else { return }
            hasStartedFallback = true
            fallbackTimerTask?.cancel()
            fallbackTimerTask = nil

            var validDirects: [(host: String, port: UInt16, nwPort: NWEndpoint.Port, channel: RemoteConnectionChannel, isUnverifiedLanHint: Bool)] = []
            for candidate in fallbackCandidates {
                if case .direct(let host, let port, let channel, let isUnverifiedLanHint) = candidate,
                   let nwPort = NWEndpoint.Port(rawValue: port), port > 0 {
                    validDirects.append((host, port, nwPort, channel, isUnverifiedLanHint))
                }
            }

            guard !validDirects.isEmpty else {
                allFallbacksFailed = true
                evaluateCompletion()
                return
            }

            let primary = validDirects[0]
            let detail: String
            switch primary.channel {
            case .tailscale:
                detail = L("正在通过 Tailscale (\(primary.host)) 连接…")
            case .manual:
                let portText = String(primary.port)
                detail = L("正在连接 \(primary.host):\(portText)…")
            case .lanBonjour:
                let portText = String(primary.port)
                detail = L("正在连接 \(primary.host):\(portText)…")
            }
            client.updateConnectingDetail(detail, generation: generation)

            remainingFallbackAttempts = validDirects.count
            for target in validDirects {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(target.host), port: target.nwPort)
                launchAttempt(
                    endpoint: endpoint,
                    channel: target.channel,
                    isFallbackAttempt: true,
                    isUnverifiedLanHint: target.isUnverifiedLanHint
                )
            }
        }

        private func recordFallbackAttemptFailure() {
            remainingFallbackAttempts = max(0, remainingFallbackAttempts - 1)
            if remainingFallbackAttempts == 0 {
                allFallbacksFailed = true
            }
        }

        private func launchAttempt(
            endpoint: NWEndpoint,
            channel: RemoteConnectionChannel,
            isFallbackAttempt: Bool,
            isUnverifiedLanHint: Bool
        ) {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }

            let attemptID = UUID()
            let session: ClientSession
            do {
                session = try ClientSession(
                    endpoint: endpoint,
                    channel: channel,
                    bypassTunnelAndCellular: channel == .lanBonjour,
                    deviceID: peer.deviceID,
                    psk: psk
                )
            } catch {
                if (error as? RemoteControlCryptoError) == .invalidPSKLength {
                    finishWithAuthFailure()
                } else {
                    if isFallbackAttempt { recordFallbackAttemptFailure() }
                    evaluateCompletion()
                }
                return
            }

            let task = Task { @MainActor [weak self] in
                do {
                    let (initialSnap, rttMs) = try await session.startAndFetchInitialSnapshot(
                        timeout: RemoteControlProtocolConstants.handshakeTimeoutSeconds
                    )
                    guard let self, !self.finished,
                          let client = self.client, client.isGenerationCurrent(self.generation) else {
                        session.close()
                        return
                    }
                    self.finished = true
                    self.fallbackTimerTask?.cancel()
                    self.fallbackTimerTask = nil
                    self.bonjourGraceTask?.cancel()
                    self.bonjourGraceTask = nil

                    for (otherID, other) in self.inFlight where otherID != attemptID {
                        other.task.cancel()
                        other.session.close()
                    }
                    self.inFlight.removeAll()
                    client.completeWithWinner(
                        session: session,
                        channel: channel,
                        initialSnapshot: initialSnap,
                        rttMs: rttMs,
                        generation: self.generation
                    )
                } catch {
                    session.close()
                    guard let self else { return }
                    self.inFlight.removeValue(forKey: attemptID)
                    guard !self.finished,
                          let client = self.client, client.isGenerationCurrent(self.generation) else { return }

                    if let cryptoError = error as? RemoteControlCryptoError,
                       cryptoError == .authenticationFailed,
                       !isUnverifiedLanHint {
                        self.finishWithAuthFailure()
                        return
                    }
                    if isFallbackAttempt {
                        self.recordFallbackAttemptFailure()
                    }
                    self.evaluateCompletion()
                }
            }
            inFlight[attemptID] = (session: session, task: task)
        }

        private func evaluateCompletion() {
            guard !finished, let client, client.isGenerationCurrent(generation) else { return }
            guard inFlight.isEmpty else { return }

            if !enableBonjour {
                finishWithUnreachable()
                return
            }

            if fallbackCandidates.isEmpty {
                if hasDiscoveredBonjour {
                    finishWithUnreachable()
                }
                return
            }

            if hasDiscoveredBonjour && !hasStartedFallback {
                startFallbackDialIfNeeded()
                return
            }

            guard hasStartedFallback && allFallbacksFailed else { return }
            if hasDiscoveredBonjour {
                finishWithUnreachable()
                return
            }

            let elapsedSeconds = Double(RemoteControlClient.elapsedMilliseconds(since: startedAt)) / 1000.0
            let remainingGrace = RemoteControlClient.bonjourPostFallbackGraceSeconds - elapsedSeconds
            if remainingGrace <= 0 {
                finishWithUnreachable()
            } else if bonjourGraceTask == nil {
                bonjourGraceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(remainingGrace))
                    guard !Task.isCancelled, let self, !self.finished,
                          let client = self.client, client.isGenerationCurrent(self.generation) else { return }
                    if self.inFlight.isEmpty {
                        self.finishWithUnreachable()
                    }
                }
            }
        }

        private func finishWithAuthFailure() {
            guard !finished else { return }
            finished = true
            cancelAllInFlight()
            client?.completeWithAuthFailure(generation: generation)
        }

        private func finishWithUnreachable() {
            guard !finished else { return }
            finished = true
            cancelAllInFlight()
            client?.completeWithUnreachable(
                peer: peer,
                localNetworkDenied: localNetworkPolicyDenied,
                generation: generation
            )
        }

        func cancelAllInFlight() {
            finished = true
            fallbackTimerTask?.cancel()
            fallbackTimerTask = nil
            bonjourGraceTask?.cancel()
            bonjourGraceTask = nil
            for (_, entry) in inFlight {
                entry.task.cancel()
                entry.session.close()
            }
            inFlight.removeAll()
        }
    }
}

private extension Array where Element == NWEndpoint {
    mutating func appendIfMatching(endpoint: NWEndpoint, discoveredID: String, targetID: UUID?) {
        guard let targetID else { return }
        if discoveredID.caseInsensitiveCompare(targetID.uuidString) == .orderedSame {
            append(endpoint)
        }
    }
}

// MARK: - Single-Connection Transport & Session Cipher (Queue-Isolated)

private final class ClientSession: @unchecked Sendable {
    private enum Stage {
        case idle
        case connecting
        case awaitingServerHello
        case awaitingInitialSnapshot(requestID: UUID, sentAt: ContinuousClock.Instant)
        case connected
        case closed
    }

    private struct PendingRequest {
        let continuation: CheckedContinuation<RemoteControlResponse, Error>
        let timer: DispatchWorkItem
    }

    let channel: RemoteConnectionChannel
    private let endpoint: NWEndpoint
    private let bypassTunnelAndCellular: Bool
    private let handshakeClient: RemoteControlHandshakeClient
    private let queue = DispatchQueue(label: "com.sbraveyoung.qingzhou.remote-control.client.\(UUID().uuidString)")
    private let queueKey = DispatchSpecificKey<UInt8>()

    private var connection: NWConnection?
    private var stage: Stage = .idle
    private var cipher: RemoteControlSessionCipher?
    private var frameDecoder = RemoteControlFrameCodec.Decoder()
    private var connectContinuation: CheckedContinuation<(RemoteMacSnapshot?, Int), Error>?
    private var connectTimer: DispatchWorkItem?
    private var pendingRequests: [UUID: PendingRequest] = [:]

    private var onEvent: (@Sendable (RemoteMacSnapshot) -> Void)?
    private var onUnexpectedDisconnect: (@Sendable () -> Void)?

    init(
        endpoint: NWEndpoint,
        channel: RemoteConnectionChannel,
        bypassTunnelAndCellular: Bool,
        deviceID: UUID,
        psk: Data
    ) throws {
        self.endpoint = endpoint
        self.channel = channel
        self.bypassTunnelAndCellular = bypassTunnelAndCellular
        self.handshakeClient = try RemoteControlHandshakeClient(deviceID: deviceID, psk: psk)
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    func installLiveHandlers(
        onEvent: @escaping @Sendable (RemoteMacSnapshot) -> Void,
        onUnexpectedDisconnect: @escaping @Sendable () -> Void
    ) -> Bool {
        var stillConnected = false
        performSyncOnQueue {
            if case .connected = stage {
                self.onEvent = onEvent
                self.onUnexpectedDisconnect = onUnexpectedDisconnect
                stillConnected = true
            }
        }
        return stillConnected
    }

    func clearLiveHandlers() {
        performSyncOnQueue {
            self.onEvent = nil
            self.onUnexpectedDisconnect = nil
        }
    }

    func startAndFetchInitialSnapshot(timeout: TimeInterval) async throws -> (RemoteMacSnapshot?, Int) {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard case .idle = stage else {
                        continuation.resume(throwing: RemoteControlClientError.connectionLost)
                        return
                    }
                    stage = .connecting
                    connectContinuation = continuation

                    let tcpOptions = NWProtocolTCP.Options()
                    tcpOptions.noDelay = true
                    tcpOptions.enableKeepalive = true
                    tcpOptions.keepaliveIdle = 15
                    tcpOptions.keepaliveInterval = 15
                    tcpOptions.keepaliveCount = 4

                    let params = NWParameters(tls: nil, tcp: tcpOptions)
                    if bypassTunnelAndCellular {
                        params.prohibitedInterfaceTypes = [.other, .cellular]
                    }
                    let conn = NWConnection(to: endpoint, using: params)
                    connection = conn

                    let timer = DispatchWorkItem { [weak self] in
                        self?.failSessionOnQueue(error: RemoteControlClientError.requestTimedOut)
                    }
                    connectTimer = timer
                    queue.asyncAfter(deadline: .now() + timeout, execute: timer)

                    conn.stateUpdateHandler = { [weak self] newState in
                        self?.handleConnectionStateUpdate(newState)
                    }
                    conn.start(queue: queue)
                    receiveNextChunk()
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            close()
        }
    }

    func send(_ request: RemoteControlRequest, timeout: TimeInterval) async throws -> RemoteControlResponse {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard case .connected = stage,
                          var activeCipher = cipher,
                          let conn = connection else {
                        continuation.resume(throwing: RemoteControlClientError.connectionLost)
                        return
                    }

                    let framed: Data
                    do {
                        let jsonData = try RemoteControlWireCodec.makeEncoder().encode(request)
                        let sealed = try activeCipher.seal(jsonData)
                        cipher = activeCipher
                        framed = try RemoteControlFrameCodec.encode(sealed)
                    } catch {
                        continuation.resume(throwing: error)
                        failSessionOnQueue(error: error)
                        return
                    }

                    let requestID = request.id
                    let timer = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        if let entry = self.pendingRequests.removeValue(forKey: requestID) {
                            entry.continuation.resume(throwing: RemoteControlClientError.requestTimedOut)
                        }
                    }
                    pendingRequests[requestID] = PendingRequest(continuation: continuation, timer: timer)
                    queue.asyncAfter(deadline: .now() + timeout, execute: timer)

                    conn.send(content: framed, completion: .contentProcessed { [weak self] error in
                        if let error {
                            self?.failSessionOnQueue(error: error)
                        }
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            let requestID = request.id
            queue.async { [weak self] in
                guard let self,
                      let entry = self.pendingRequests.removeValue(forKey: requestID) else { return }
                entry.timer.cancel()
                entry.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func close() {
        performSyncOnQueue {
            failSessionOnQueue(error: CancellationError(), notifyDisconnectIfConnected: false)
        }
    }

    private func performSyncOnQueue(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    private func handleConnectionStateUpdate(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            guard case .connecting = stage else { return }
            sendClientHelloOnQueue()
        case .waiting(let error):
            if Self.isImmediateConnectFailure(error) {
                failSessionOnQueue(error: error)
            }
        case .failed(let error):
            failSessionOnQueue(error: error)
        case .cancelled:
            failSessionOnQueue(error: RemoteControlClientError.connectionLost)
        default:
            break
        }
    }

    private func sendClientHelloOnQueue() {
        guard let conn = connection else {
            failSessionOnQueue(error: RemoteControlClientError.connectionLost)
            return
        }
        do {
            let hello = handshakeClient.makeClientHello()
            let jsonData = try RemoteControlWireCodec.makeEncoder().encode(hello)
            let framed = try RemoteControlFrameCodec.encode(jsonData)
            stage = .awaitingServerHello
            conn.send(content: framed, completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.failSessionOnQueue(error: error)
                }
            })
        } catch {
            failSessionOnQueue(error: error)
        }
    }

    private func receiveNextChunk() {
        guard case .closed = stage else {
            guard let conn = connection else { return }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
                guard let self else { return }
                if case .closed = self.stage { return }

                if let content, !content.isEmpty {
                    do {
                        let frames = try self.frameDecoder.append(content)
                        for frame in frames {
                            if case .closed = self.stage { return }
                            self.processFrameOnQueue(frame)
                        }
                    } catch {
                        self.failSessionOnQueue(error: error)
                        return
                    }
                }

                if let error {
                    self.failSessionOnQueue(error: error)
                    return
                }
                if isComplete {
                    self.failSessionOnQueue(error: RemoteControlClientError.connectionLost)
                    return
                }

                self.receiveNextChunk()
            }
            return
        }
    }

    private func processFrameOnQueue(_ frame: Data) {
        switch stage {
        case .awaitingServerHello:
            do {
                let serverHello = try RemoteControlWireCodec.makeDecoder()
                    .decode(RemoteControlServerHello.self, from: frame)
                var (clientAuth, sessionCipher) = try handshakeClient.processServerHello(serverHello)

                let authData = try RemoteControlWireCodec.makeEncoder().encode(clientAuth)
                let framedAuth = try RemoteControlFrameCodec.encode(authData)

                let initialRequest = RemoteControlRequest(action: .getSnapshot)
                let reqData = try RemoteControlWireCodec.makeEncoder().encode(initialRequest)
                let sealedReq = try sessionCipher.seal(reqData)
                let framedReq = try RemoteControlFrameCodec.encode(sealedReq)

                cipher = sessionCipher
                stage = .awaitingInitialSnapshot(requestID: initialRequest.id, sentAt: .now)

                var batch = Data(capacity: framedAuth.count + framedReq.count)
                batch.append(framedAuth)
                batch.append(framedReq)

                connection?.send(content: batch, completion: .contentProcessed { [weak self] error in
                    if let error {
                        self?.failSessionOnQueue(error: error)
                    }
                })
            } catch {
                failSessionOnQueue(error: error)
            }

        case .awaitingInitialSnapshot(let requestID, let sentAt):
            guard var activeCipher = cipher else {
                failSessionOnQueue(error: RemoteControlClientError.connectionLost)
                return
            }
            do {
                let plaintext = try activeCipher.open(frame)
                cipher = activeCipher
                let envelope = try RemoteControlWireCodec.makeDecoder()
                    .decode(RemoteControlServerEnvelope.self, from: plaintext)
                switch envelope {
                case .response(let resp) where resp.requestID == requestID:
                    connectTimer?.cancel()
                    connectTimer = nil
                    stage = .connected
                    let rtt = RemoteControlClient.elapsedMilliseconds(since: sentAt)
                    let cont = connectContinuation
                    connectContinuation = nil
                    cont?.resume(returning: (resp.snapshot, rtt))
                case .response:
                    break
                case .event:
                    break
                }
            } catch {
                failSessionOnQueue(error: error)
            }

        case .connected:
            guard var activeCipher = cipher else {
                failSessionOnQueue(error: RemoteControlClientError.connectionLost)
                return
            }
            do {
                let plaintext = try activeCipher.open(frame)
                cipher = activeCipher
                let envelope = try RemoteControlWireCodec.makeDecoder()
                    .decode(RemoteControlServerEnvelope.self, from: plaintext)
                switch envelope {
                case .response(let resp):
                    if let entry = pendingRequests.removeValue(forKey: resp.requestID) {
                        entry.timer.cancel()
                        entry.continuation.resume(returning: resp)
                    }
                case .event(.snapshotUpdated(let snap)):
                    onEvent?(snap)
                }
            } catch {
                failSessionOnQueue(error: error)
            }

        case .idle, .connecting, .closed:
            break
        }
    }

    private func failSessionOnQueue(error: Error, notifyDisconnectIfConnected: Bool = true) {
        let wasConnected: Bool
        if case .connected = stage {
            wasConnected = true
        } else {
            wasConnected = false
        }
        guard case .closed = stage else {
            stage = .closed
            connectTimer?.cancel()
            connectTimer = nil
            connection?.stateUpdateHandler = nil
            connection?.cancel()
            connection = nil

            if let cont = connectContinuation {
                connectContinuation = nil
                cont.resume(throwing: error)
            }

            let pending = pendingRequests
            pendingRequests.removeAll()
            for (_, entry) in pending {
                entry.timer.cancel()
                entry.continuation.resume(throwing: RemoteControlClientError.connectionLost)
            }

            if wasConnected && notifyDisconnectIfConnected {
                onUnexpectedDisconnect?()
            }
            return
        }
    }

    private static func isImmediateConnectFailure(_ error: NWError) -> Bool {
        guard case .posix(let code) = error else { return false }
        switch code {
        case .ECONNREFUSED, .ENETUNREACH, .EHOSTUNREACH, .EADDRNOTAVAIL, .ENETDOWN:
            return true
        default:
            return false
        }
    }
}
