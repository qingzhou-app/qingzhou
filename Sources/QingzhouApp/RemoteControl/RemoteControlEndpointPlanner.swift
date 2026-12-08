import Foundation
import QingzhouCore

/// 远程控制连接通道标识。
public enum RemoteConnectionChannel: String, Codable, Sendable, Equatable {
    case lanBonjour
    case tailscale
    case manual
}

/// 远程控制端点规划器：默认不盲拨陌生网段的 `lanHintHost`，仅在启用局域网模式且命中同一物理子网时作为 mDNS 组播丢包兜底。
public enum RemoteControlEndpointPlanner {
    public enum Candidate: Sendable, Equatable {
        case bonjour(name: String)
        case direct(host: String, port: UInt16, transport: RemoteConnectionChannel, isUnverifiedLanHint: Bool = false)
    }

    public static func fallbackCandidate(for peer: PairedMacPeer) -> Candidate? {
        if let manualHost = nonEmptyTrimmed(peer.manualHost) {
            return .direct(host: manualHost, port: peer.port, transport: .manual, isUnverifiedLanHint: false)
        }
        if let tailscaleHost = nonEmptyTrimmed(peer.tailscaleHost) {
            return .direct(host: tailscaleHost, port: peer.port, transport: .tailscale, isUnverifiedLanHint: false)
        }
        return nil
    }

    public static func fallbackCandidates(
        for peer: PairedMacPeer,
        enableLanHintFallback: Bool,
        localLANSubnets: [RemoteControlNetworkAddresses.LANInterfaceSubnet]
    ) -> [Candidate] {
        if let manualHost = nonEmptyTrimmed(peer.manualHost) {
            return [.direct(host: manualHost, port: peer.port, transport: .manual, isUnverifiedLanHint: false)]
        }
        var candidates: [Candidate] = []
        if enableLanHintFallback,
           let lanHint = nonEmptyTrimmed(peer.lanHintHost),
           RemoteControlNetworkAddresses.isSameLANSubnet(targetIPv4: lanHint, localSubnets: localLANSubnets) {
            candidates.append(.direct(host: lanHint, port: peer.port, transport: .lanBonjour, isUnverifiedLanHint: true))
        }
        if let tailscaleHost = nonEmptyTrimmed(peer.tailscaleHost) {
            candidates.append(.direct(host: tailscaleHost, port: peer.port, transport: .tailscale, isUnverifiedLanHint: false))
        }
        return candidates
    }

    public static func shouldUseManualInsteadOfTailscale(peer: PairedMacPeer) -> Bool {
        nonEmptyTrimmed(peer.manualHost) != nil
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
