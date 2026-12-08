import Foundation

/// 远程控制协议常量（局域网 Bonjour + Tailscale 端到端加密通道）。
public enum RemoteControlProtocolConstants {
    public static let version: Int = 1
    public static let serviceType: String = "_qingzhou-ctrl._tcp"
    public static let defaultPort: UInt16 = 19527
    public static let maxFrameBytes: Int = 1_048_576
    public static let handshakeTimeoutSeconds: TimeInterval = 5
    public static let maxConcurrentConnections: Int = 4
    public static let pingIntervalSeconds: TimeInterval = 15
    public static let snapshotThrottleSeconds: TimeInterval = 0.5

    static let pairingScheme: String = "qingzhou-remote"
    static let pairingHost: String = "pair"
}

/// macOS 端远程控制服务端本地配置（独立存储，不进入 Settings / CloudVault）。
public struct RemoteControlServerConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var preferredPort: UInt16
    public var deviceID: UUID
    public var tailscaleControlBypassEnabled: Bool

    public init(
        enabled: Bool = false,
        preferredPort: UInt16 = RemoteControlProtocolConstants.defaultPort,
        deviceID: UUID = UUID(),
        tailscaleControlBypassEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.preferredPort = preferredPort
        self.deviceID = deviceID
        self.tailscaleControlBypassEnabled = tailscaleControlBypassEnabled
    }
}

/// iOS 端已配对的 Mac 设备记录（独立存储，不含 PSK）。
public struct PairedMacPeer: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { deviceID }
    public var deviceID: UUID
    public var displayName: String
    public var port: UInt16
    public var tailscaleHost: String?
    public var manualHost: String?
    public var lanHintHost: String?
    public var pairedAt: Date

    public init(
        deviceID: UUID,
        displayName: String,
        port: UInt16,
        tailscaleHost: String? = nil,
        manualHost: String? = nil,
        lanHintHost: String? = nil,
        pairedAt: Date = Date()
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.port = port
        self.tailscaleHost = tailscaleHost
        self.manualHost = manualHost
        self.lanHintHost = lanHintHost
        self.pairedAt = pairedAt
    }
}

/// 配对二维码 / 链接载荷。
public struct RemoteControlPairingPayload: Sendable, Equatable {
    public var version: Int
    public var deviceID: UUID
    public var macName: String
    public var port: UInt16
    public var secret: Data
    public var tailscaleHost: String?
    public var lanHintHost: String?

    public init(
        version: Int = RemoteControlProtocolConstants.version,
        deviceID: UUID,
        macName: String,
        port: UInt16,
        secret: Data,
        tailscaleHost: String? = nil,
        lanHintHost: String? = nil
    ) {
        self.version = version
        self.deviceID = deviceID
        self.macName = macName
        self.port = port
        self.secret = secret
        self.tailscaleHost = tailscaleHost
        self.lanHintHost = lanHintHost
    }
}

public enum RemoteControlPairingURIError: Error, Equatable, Sendable {
    case invalidURI
    case invalidScheme
    case invalidHost
    case duplicateParameter(String)
    case missingParameter(String)
    case unsupportedVersion(Int)
    case invalidDeviceID
    case emptyMacName
    case invalidPort
    case invalidSecret
    case invalidHostHint(String)
}

/// `qingzhou-remote://pair?v=1&id=...&name=...&port=...&secret=...[&ts=...][&lan=...]` 编解码器。
public enum RemoteControlPairingURI {
    private static let requiredSecretLength = 32

    public static func encode(_ payload: RemoteControlPairingPayload) -> String {
        var components = URLComponents()
        components.scheme = RemoteControlProtocolConstants.pairingScheme
        components.host = RemoteControlProtocolConstants.pairingHost
        var items: [URLQueryItem] = [
            URLQueryItem(name: "v", value: String(payload.version)),
            URLQueryItem(name: "id", value: payload.deviceID.uuidString),
            URLQueryItem(name: "name", value: payload.macName),
            URLQueryItem(name: "port", value: String(payload.port)),
            URLQueryItem(name: "secret", value: base64URLEncode(payload.secret)),
        ]
        if let ts = payload.tailscaleHost, !ts.isEmpty {
            items.append(URLQueryItem(name: "ts", value: ts))
        }
        if let lan = payload.lanHintHost, !lan.isEmpty {
            items.append(URLQueryItem(name: "lan", value: lan))
        }
        components.queryItems = items
        return components.string ?? ""
    }

    public static func parse(_ raw: String) throws -> RemoteControlPairingPayload {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            throw RemoteControlPairingURIError.invalidURI
        }
        guard components.scheme?.lowercased() == RemoteControlProtocolConstants.pairingScheme else {
            throw RemoteControlPairingURIError.invalidScheme
        }
        guard components.host?.lowercased() == RemoteControlProtocolConstants.pairingHost,
              components.path.isEmpty,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil else {
            throw RemoteControlPairingURIError.invalidHost
        }

        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if params[item.name] != nil {
                throw RemoteControlPairingURIError.duplicateParameter(item.name)
            }
            params[item.name] = item.value ?? ""
        }

        guard let versionRaw = params["v"], let version = Int(versionRaw) else {
            throw RemoteControlPairingURIError.missingParameter("v")
        }
        guard version == RemoteControlProtocolConstants.version else {
            throw RemoteControlPairingURIError.unsupportedVersion(version)
        }

        guard let idRaw = params["id"], let deviceID = UUID(uuidString: idRaw) else {
            throw RemoteControlPairingURIError.invalidDeviceID
        }

        guard let macName = params["name"],
              !macName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RemoteControlPairingURIError.emptyMacName
        }

        guard let portRaw = params["port"],
              let port = UInt16(portRaw),
              port > 0 else {
            throw RemoteControlPairingURIError.invalidPort
        }

        guard let secretRaw = params["secret"],
              let secret = base64URLDecodeUnpadded(secretRaw),
              secret.count == requiredSecretLength else {
            throw RemoteControlPairingURIError.invalidSecret
        }

        let tailscaleHost = try validateOptionalHost(params["ts"])
        let lanHintHost = try validateOptionalHost(params["lan"])

        return RemoteControlPairingPayload(
            version: version,
            deviceID: deviceID,
            macName: macName,
            port: port,
            secret: secret,
            tailscaleHost: tailscaleHost,
            lanHintHost: lanHintHost
        )
    }

    private static func validateOptionalHost(_ raw: String?) throws -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let hasForbiddenChar = raw.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
        }
        if hasForbiddenChar {
            throw RemoteControlPairingURIError.invalidHostHint(raw)
        }
        return raw
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecodeUnpadded(_ raw: String) -> Data? {
        guard !raw.isEmpty else { return nil }
        let isValidAlphabet = raw.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x30...0x39, // 0-9
                 0x41...0x5A, // A-Z
                 0x61...0x7A, // a-z
                 0x2D,        // -
                 0x5F:        // _
                return true
            default:
                return false
            }
        }
        guard isValidAlphabet else { return nil }

        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        } else if remainder == 2 {
            base64 += "=="
        } else if remainder == 3 {
            base64 += "="
        }
        return Data(base64Encoded: base64)
    }
}

/// 节点脱敏摘要（严格零凭据：绝不含 host / port / password / uuid / cipher / parameters / shareLink）。
public struct RemoteNodeSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let region: String
    public let protocolType: ProxyProtocol
    public let lastLatencyMs: Int?
    public let lastProxiedLatencyMs: Int?
    public let isExcluded: Bool
    public let effectiveRate: Double?

    public init(
        id: UUID,
        name: String,
        region: String,
        protocolType: ProxyProtocol,
        lastLatencyMs: Int? = nil,
        lastProxiedLatencyMs: Int? = nil,
        isExcluded: Bool = false,
        effectiveRate: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.region = region
        self.protocolType = protocolType
        self.lastLatencyMs = lastLatencyMs
        self.lastProxiedLatencyMs = lastProxiedLatencyMs
        self.isExcluded = isExcluded
        self.effectiveRate = effectiveRate
    }

    public init(node: Node) {
        self.id = node.id
        self.name = node.name
        self.region = node.region
        self.protocolType = node.protocolType
        self.lastLatencyMs = node.lastLatencyMs
        self.lastProxiedLatencyMs = node.lastProxiedLatencyMs
        self.isExcluded = node.isExcluded
        self.effectiveRate = node.effectiveRate
    }
}

/// Mac 端轻舟运行态快照（严格零凭据）。
public struct RemoteMacSnapshot: Codable, Sendable, Equatable {
    public let macDeviceID: UUID
    public let macName: String
    public let capturedAt: Date
    public let isVPNRunning: Bool
    public let isSwitchingTunnel: Bool
    public let vpnStatusRaw: String
    public let proxyMode: ProxyMode
    public let isSplitExitLocked: Bool
    public let splitExitBlockedReason: String?
    public let currentNodeID: UUID?
    public let appliedNodeID: UUID?
    public let appliedNodeName: String?
    public let appliedProtocol: ProxyProtocol?
    public let connectedSince: Date?
    public let autoStopDeadline: Date?
    public let tunnelError: String?
    public let healthSuspectNodeName: String?
    public let healthSuspectReason: String?
    public let directIP: String?
    public let proxyIP: String?
    public let proxyCountry: String?
    public let nodes: [RemoteNodeSummary]

    public init(
        macDeviceID: UUID,
        macName: String,
        capturedAt: Date = Date(),
        isVPNRunning: Bool,
        isSwitchingTunnel: Bool = false,
        vpnStatusRaw: String,
        proxyMode: ProxyMode,
        isSplitExitLocked: Bool = false,
        splitExitBlockedReason: String? = nil,
        currentNodeID: UUID? = nil,
        appliedNodeID: UUID? = nil,
        appliedNodeName: String? = nil,
        appliedProtocol: ProxyProtocol? = nil,
        connectedSince: Date? = nil,
        autoStopDeadline: Date? = nil,
        tunnelError: String? = nil,
        healthSuspectNodeName: String? = nil,
        healthSuspectReason: String? = nil,
        directIP: String? = nil,
        proxyIP: String? = nil,
        proxyCountry: String? = nil,
        nodes: [RemoteNodeSummary] = []
    ) {
        self.macDeviceID = macDeviceID
        self.macName = macName
        self.capturedAt = capturedAt
        self.isVPNRunning = isVPNRunning
        self.isSwitchingTunnel = isSwitchingTunnel
        self.vpnStatusRaw = vpnStatusRaw
        self.proxyMode = proxyMode
        self.isSplitExitLocked = isSplitExitLocked
        self.splitExitBlockedReason = splitExitBlockedReason
        self.currentNodeID = currentNodeID
        self.appliedNodeID = appliedNodeID
        self.appliedNodeName = appliedNodeName
        self.appliedProtocol = appliedProtocol
        self.connectedSince = connectedSince
        self.autoStopDeadline = autoStopDeadline
        self.tunnelError = tunnelError
        self.healthSuspectNodeName = healthSuspectNodeName
        self.healthSuspectReason = healthSuspectReason
        self.directIP = directIP
        self.proxyIP = proxyIP
        self.proxyCountry = proxyCountry
        self.nodes = nodes
    }
}

/// 远程控制操作集合（严格限定于轻舟 VPN 控制，不含系统电源或 Shell 控制）。
public enum RemoteControlAction: Codable, Sendable, Equatable {
    case getSnapshot
    case setVPN(enabled: Bool)
    case selectNode(nodeID: UUID)
    case setProxyMode(mode: ProxyMode)
    case autoSelectBestNode
    case ping
}

public struct RemoteControlRequest: Codable, Sendable, Equatable {
    public let id: UUID
    public let action: RemoteControlAction

    public init(id: UUID = UUID(), action: RemoteControlAction) {
        self.id = id
        self.action = action
    }
}

public struct RemoteControlResponse: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let ok: Bool
    public let message: String?
    public let errorMessage: String?
    public let snapshot: RemoteMacSnapshot?

    public init(
        requestID: UUID,
        ok: Bool,
        message: String? = nil,
        errorMessage: String? = nil,
        snapshot: RemoteMacSnapshot? = nil
    ) {
        self.requestID = requestID
        self.ok = ok
        self.message = message
        self.errorMessage = errorMessage
        self.snapshot = snapshot
    }
}

public enum RemoteControlEvent: Codable, Sendable, Equatable {
    case snapshotUpdated(RemoteMacSnapshot)
}

public enum RemoteControlServerEnvelope: Codable, Sendable, Equatable {
    case response(RemoteControlResponse)
    case event(RemoteControlEvent)
}

/// 协议层统一 JSON 编解码器（ISO8601 日期策略）。
public enum RemoteControlWireCodec {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
