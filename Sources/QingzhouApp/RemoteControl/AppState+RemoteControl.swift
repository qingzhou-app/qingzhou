import Foundation
import QingzhouCore
#if canImport(UIKit)
import UIKit
#endif

/// 用于过滤 `capturedAt` 抖动的快照对比签名，避免 1s 轮询无变化时重复下发。
struct RemoteMacSnapshotSignature: Equatable {
    let macDeviceID: UUID
    let macName: String
    let isVPNRunning: Bool
    let isSwitchingTunnel: Bool
    let vpnStatusRaw: String
    let proxyMode: ProxyMode
    let isSplitExitLocked: Bool
    let splitExitBlockedReason: String?
    let currentNodeID: UUID?
    let appliedNodeID: UUID?
    let appliedNodeName: String?
    let appliedProtocol: ProxyProtocol?
    let connectedSince: Date?
    let autoStopDeadline: Date?
    let tunnelError: String?
    let healthSuspectNodeName: String?
    let healthSuspectReason: String?
    let directIP: String?
    let proxyIP: String?
    let proxyCountry: String?
    let nodes: [RemoteNodeSummary]

    init(snapshot: RemoteMacSnapshot) {
        self.macDeviceID = snapshot.macDeviceID
        self.macName = snapshot.macName
        self.isVPNRunning = snapshot.isVPNRunning
        self.isSwitchingTunnel = snapshot.isSwitchingTunnel
        self.vpnStatusRaw = snapshot.vpnStatusRaw
        self.proxyMode = snapshot.proxyMode
        self.isSplitExitLocked = snapshot.isSplitExitLocked
        self.splitExitBlockedReason = snapshot.splitExitBlockedReason
        self.currentNodeID = snapshot.currentNodeID
        self.appliedNodeID = snapshot.appliedNodeID
        self.appliedNodeName = snapshot.appliedNodeName
        self.appliedProtocol = snapshot.appliedProtocol
        self.connectedSince = snapshot.connectedSince
        self.autoStopDeadline = snapshot.autoStopDeadline
        self.tunnelError = snapshot.tunnelError
        self.healthSuspectNodeName = snapshot.healthSuspectNodeName
        self.healthSuspectReason = snapshot.healthSuspectReason
        self.directIP = snapshot.directIP
        self.proxyIP = snapshot.proxyIP
        self.proxyCountry = snapshot.proxyCountry
        self.nodes = snapshot.nodes
    }
}

extension AppState {
    // MARK: - 手机远程控制（Mac 服务端 + iOS 客户端生命周期与指令执行）

    private static var remoteControlDeviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    public func makeRemoteMacSnapshot() -> RemoteMacSnapshot {
        let suspectNodeName: String?
        let suspectReason: String?
        if let suspect = nodeHealthSuspect, suspect.state == .suspect {
            suspectNodeName = suspect.nodeName
            suspectReason = L("代理上行还在发、下行却没有回流")
        } else {
            suspectNodeName = nil
            suspectReason = nil
        }

        return RemoteMacSnapshot(
            macDeviceID: remoteControlServerConfig.deviceID,
            macName: Self.remoteControlDeviceName,
            capturedAt: Date(),
            isVPNRunning: isVPNRunning,
            isSwitchingTunnel: isSwitchingTunnel,
            vpnStatusRaw: tunnelManager.status.description,
            proxyMode: settings.proxyMode,
            isSplitExitLocked: isSplitExitModeLocked,
            splitExitBlockedReason: splitExitBlockedReason,
            currentNodeID: currentNodeId,
            appliedNodeID: appliedTunnelConfiguration?.nodeID,
            appliedNodeName: appliedTunnelConfiguration?.nodeName,
            appliedProtocol: appliedTunnelConfiguration?.protocolType,
            connectedSince: connectedSince,
            autoStopDeadline: autoStopDeadline,
            tunnelError: tunnelError,
            healthSuspectNodeName: suspectNodeName,
            healthSuspectReason: suspectReason,
            directIP: directIPInfo?.ip,
            proxyIP: proxyIPInfo?.ip,
            proxyCountry: proxyIPInfo?.country,
            nodes: sortedNodes.map(RemoteNodeSummary.init(node:))
        )
    }

    public func handleRemoteCommand(_ request: RemoteControlRequest) async -> RemoteControlResponse {
        switch request.action {
        case .getSnapshot:
            return RemoteControlResponse(
                requestID: request.id,
                ok: true,
                snapshot: makeRemoteMacSnapshot()
            )

        case .ping:
            return RemoteControlResponse(
                requestID: request.id,
                ok: true,
                message: "pong",
                snapshot: nil
            )

        case .setVPN(let enabled):
            if enabled {
                await startTunnel()
                let err = tunnelError
                let snapshot = makeRemoteMacSnapshot()
                broadcastRemoteSnapshotIfNeeded(snapshot: snapshot)
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: err == nil,
                    errorMessage: err,
                    snapshot: snapshot
                )
            } else {
                await stopTunnel()
                let snapshot = makeRemoteMacSnapshot()
                broadcastRemoteSnapshotIfNeeded(snapshot: snapshot)
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: true,
                    snapshot: snapshot
                )
            }

        case .selectNode(let nodeID):
            if isSplitExitModeLocked {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("Mac 已开启分流方案，当前出口由分流设置固定"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            guard let node = nodes.first(where: { $0.id == nodeID }) else {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("未找到目标节点"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            let changed = currentNodeId != node.id
                || (isVPNRunning && appliedTunnelConfiguration?.matches(node) != true)
            currentNodeId = node.id
            logger.info("Selected node \(node.name) (remote)", category: "app")
            persist()
            var applyError: String?
            if isVPNRunning && changed {
                tunnelError = nil
                await reapplyRunningTunnel(scope: .nodeOnly)
                applyError = tunnelError
            }
            let snapshot = makeRemoteMacSnapshot()
            broadcastRemoteSnapshotIfNeeded(snapshot: snapshot)
            return RemoteControlResponse(
                requestID: request.id,
                ok: applyError == nil,
                errorMessage: applyError,
                snapshot: snapshot
            )

        case .setProxyMode(let mode):
            if isSplitExitModeLocked && mode != .rule {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("Mac 已开启分流方案，当前仅支持规则代理模式"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            if isVPNRunning && mode != .direct && currentNode == nil {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: VPNTunnelManager.TunnelError.noCurrentNode.errorDescription,
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            var applyError: String?
            if settings.proxyMode != mode {
                settings.proxyMode = mode
                applySettingsSideEffects()
                persist()
                logger.info("Proxy mode → \(mode.rawValue) (remote)", category: "app")
                if isVPNRunning {
                    tunnelError = nil
                    await reapplyRunningTunnel(scope: .full)
                    applyError = tunnelError
                }
            }
            let snapshot = makeRemoteMacSnapshot()
            broadcastRemoteSnapshotIfNeeded(snapshot: snapshot)
            return RemoteControlResponse(
                requestID: request.id,
                ok: applyError == nil,
                errorMessage: applyError,
                snapshot: snapshot
            )

        case .autoSelectBestNode:
            if isSplitExitModeLocked {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("Mac 已开启分流方案，已禁用自动择优"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            if nodes.isEmpty {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("当前没有可用节点"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            if directMeasurementID != nil {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("测速或择优正在进行中，请稍候"),
                    snapshot: makeRemoteMacSnapshot()
                )
            }
            let previousReportID = lastSelectionReport?.id
            tunnelError = nil
            await autoSelectBestNode(origin: .manual)
            let snapshot = makeRemoteMacSnapshot()
            broadcastRemoteSnapshotIfNeeded(snapshot: snapshot)
            if let err = tunnelError {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: err,
                    snapshot: snapshot
                )
            }
            guard let freshReport = lastSelectionReport, freshReport.id != previousReportID else {
                return RemoteControlResponse(
                    requestID: request.id,
                    ok: false,
                    errorMessage: L("未开始新一轮择优，已有测速任务或没有节点"),
                    snapshot: snapshot
                )
            }
            return RemoteControlResponse(
                requestID: request.id,
                ok: true,
                message: freshReport.summary,
                snapshot: snapshot
            )
        }
    }

    // MARK: - macOS 服务端管理

    public func setRemoteControlEnabled(_ enabled: Bool) {
        let changed = remoteControlServerConfig.enabled != enabled
        remoteControlServerConfig.enabled = enabled
        do {
            try remoteControlStore.saveServerConfig(remoteControlServerConfig)
        } catch {
            logger.error("Failed to save remote control server config: \(error)", category: "remote-control")
        }
        #if os(macOS)
        if enabled {
            refreshRemoteControlNetworkAddresses()
            startRemoteControlServerIfNeeded()
        } else {
            stopRemoteControlServer()
        }
        if changed && isVPNRunning {
            Task { await reapplyRunningTunnel(scope: .full) }
        }
        #else
        _ = changed
        #endif
    }

    public func setRemoteControlTailscaleBypass(_ enabled: Bool) {
        let changed = remoteControlServerConfig.tailscaleControlBypassEnabled != enabled
        remoteControlServerConfig.tailscaleControlBypassEnabled = enabled
        do {
            try remoteControlStore.saveServerConfig(remoteControlServerConfig)
        } catch {
            logger.error("Failed to save remote control server config: \(error)", category: "remote-control")
        }
        #if os(macOS)
        if changed && isVPNRunning {
            Task { await reapplyRunningTunnel(scope: .full) }
        }
        #else
        _ = changed
        #endif
    }

    public func resetRemoteControlPairingKey() throws {
        let newSecret = try remoteControlStore.rotateServerSecret(keychain: remoteControlKeychain)
        remoteControlServer?.rotatePSK(newSecret)
        logger.info("Rotated remote control pairing PSK", category: "remote-control")
    }

    public func remoteControlPairingURI() -> String? {
        do {
            // 始终把当前 deviceID 持久化，避免首次生成配对码后重启漂移
            try remoteControlStore.saveServerConfig(remoteControlServerConfig)
            let secret = try remoteControlStore.ensureServerSecret(keychain: remoteControlKeychain)
            refreshRemoteControlNetworkAddresses()
            let port = remoteControlServerStatus.listeningPort
                ?? (remoteControlServerConfig.preferredPort > 0
                    ? remoteControlServerConfig.preferredPort
                    : RemoteControlProtocolConstants.defaultPort)
            let payload = RemoteControlPairingPayload(
                deviceID: remoteControlServerConfig.deviceID,
                macName: Self.remoteControlDeviceName,
                port: port,
                secret: secret,
                tailscaleHost: remoteControlNetworkAddresses.tailscaleIPv4,
                lanHintHost: remoteControlNetworkAddresses.lanIPv4
            )
            return RemoteControlPairingURI.encode(payload)
        } catch {
            logger.error("Failed to create remote control pairing URI: \(error)", category: "remote-control")
            return nil
        }
    }

    public func refreshRemoteControlNetworkAddresses() {
        remoteControlNetworkAddresses = RemoteControlNetworkAddresses.current()
    }

    func startRemoteControlServerIfNeeded() {
        guard remoteControlServer == nil else { return }
        do {
            try remoteControlStore.saveServerConfig(remoteControlServerConfig)
            let secret = try remoteControlStore.ensureServerSecret(keychain: remoteControlKeychain)
            let serverToken = UUID()
            let server = RemoteControlServer(
                deviceID: remoteControlServerConfig.deviceID,
                psk: secret,
                preferredPort: remoteControlServerConfig.preferredPort,
                advertiseBonjour: true,
                bindHost: nil,
                onStatusChange: { [weak self] status in
                    Task { @MainActor [weak self] in
                        guard let self, self.remoteControlServerToken == serverToken else { return }
                        self.remoteControlServerStatus = status
                        if status.connectedClientCount == 0 {
                            self.lastBroadcastRemoteSnapshotSignature = nil
                        }
                    }
                },
                commandHandler: { [weak self] request in
                    guard let self else {
                        return RemoteControlResponse(
                            requestID: request.id,
                            ok: false,
                            errorMessage: L("控制服务已停止")
                        )
                    }
                    return await self.handleRemoteCommand(request)
                }
            )
            remoteControlServerToken = serverToken
            remoteControlServer = server
            Task { @MainActor [weak self, weak server] in
                guard let self, let server,
                      self.remoteControlServerToken == serverToken,
                      self.remoteControlServer === server else { return }
                do {
                    let port = try await server.start()
                    guard self.remoteControlServerToken == serverToken,
                          self.remoteControlServer === server else { return }
                    self.remoteControlServerStatus = server.status
                    self.logger.info("Remote control server listening on port \(port)", category: "remote-control")
                } catch {
                    guard self.remoteControlServerToken == serverToken,
                          self.remoteControlServer === server else { return }
                    self.remoteControlServer = nil
                    self.remoteControlServerToken = nil
                    self.remoteControlServerStatus = RemoteControlServerStatus(
                        isRunning: false,
                        listeningPort: nil,
                        connectedClientCount: 0,
                        lastError: error.localizedDescription
                    )
                    self.logger.error("Remote control server failed to start: \(error)", category: "remote-control")
                }
            }
        } catch {
            remoteControlServerStatus = RemoteControlServerStatus(
                isRunning: false,
                listeningPort: nil,
                connectedClientCount: 0,
                lastError: error.localizedDescription
            )
            logger.error("Remote control server setup failed: \(error)", category: "remote-control")
        }
    }

    func stopRemoteControlServer() {
        let server = remoteControlServer
        remoteControlServer = nil
        remoteControlServerToken = nil
        lastBroadcastRemoteSnapshotSignature = nil
        server?.stop()
        remoteControlServerStatus = .stopped
    }

    func broadcastRemoteSnapshotIfNeeded(snapshot existingSnapshot: RemoteMacSnapshot? = nil) {
        guard let server = remoteControlServer, server.status.connectedClientCount > 0 else {
            lastBroadcastRemoteSnapshotSignature = nil
            return
        }
        let snapshot = existingSnapshot ?? makeRemoteMacSnapshot()
        let signature = RemoteMacSnapshotSignature(snapshot: snapshot)
        guard signature != lastBroadcastRemoteSnapshotSignature else { return }
        lastBroadcastRemoteSnapshotSignature = signature
        server.broadcastSnapshot(snapshot)
    }

    // MARK: - iOS 客户端配对与连接管理

    @discardableResult
    public func pairMac(fromURI uriString: String) throws -> PairedMacPeer {
        let payload = try RemoteControlPairingURI.parse(uriString)
        try remoteControlKeychain.writeSecret(
            payload.secret,
            account: RemoteControlKeychainAccount.peer(payload.deviceID)
        )
        let existingManualHost = pairedMacPeers.first(where: { $0.deviceID == payload.deviceID })?.manualHost
        let peer = PairedMacPeer(
            deviceID: payload.deviceID,
            displayName: payload.macName,
            port: payload.port,
            tailscaleHost: payload.tailscaleHost,
            manualHost: existingManualHost,
            lanHintHost: payload.lanHintHost,
            pairedAt: Date()
        )
        pairedMacPeers = try remoteControlStore.upsertPeer(peer)
        activeRemotePeerID = peer.deviceID
        return peer
    }

    public func updatePairedMac(_ peer: PairedMacPeer) {
        do {
            pairedMacPeers = try remoteControlStore.upsertPeer(peer)
        } catch {
            logger.error("Failed to save paired Mac peer: \(error)", category: "remote-control")
        }
        if peer.deviceID == activeRemotePeerID {
            connectActiveRemotePeer()
        }
    }

    public func removePairedMac(deviceID: UUID) {
        let wasActive = activeRemotePeerID == deviceID
        if wasActive {
            disconnectRemotePeer()
        }
        do {
            pairedMacPeers = try remoteControlStore.removePeer(deviceID: deviceID)
        } catch {
            logger.error("Failed to remove paired Mac peer: \(error)", category: "remote-control")
        }
        try? remoteControlKeychain.deleteSecret(account: RemoteControlKeychainAccount.peer(deviceID))
        if wasActive {
            activeRemotePeerID = pairedMacPeers.first?.deviceID
        }
    }

    public func selectActiveRemotePeer(_ deviceID: UUID?) {
        guard activeRemotePeerID != deviceID else { return }
        disconnectRemotePeer()
        activeRemotePeerID = deviceID
    }

    public func connectActiveRemotePeer() {
        let targetID = activeRemotePeerID ?? pairedMacPeers.first?.deviceID
        guard let targetID,
              let peer = pairedMacPeers.first(where: { $0.deviceID == targetID }) else {
            remoteControlClient.disconnect()
            return
        }
        activeRemotePeerID = peer.deviceID
        let psk = (try? remoteControlKeychain.readSecret(account: RemoteControlKeychainAccount.peer(peer.deviceID))) ?? Data()
        remoteControlClient.connect(peer: peer, psk: psk, enableBonjour: true)
    }

    public func disconnectRemotePeer() {
        remoteControlClient.disconnect()
    }
}
