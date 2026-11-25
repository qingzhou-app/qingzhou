import Foundation
import Network

/// Builds `NWParameters` for TCP listeners and outbound connections in the guard relay
/// with OS-level TCP Keepalive and `TCP_NODELAY` enabled so long-lived idle streams
/// (such as LLM SSE responses) survive NAT / stateful firewall idle timeouts.
public enum RelayTCPParameters {
    public static let keepaliveIdle: Int = 15
    public static let keepaliveInterval: Int = 15
    public static let keepaliveCount: Int = 4

    /// Returns `NWParameters` configured with TCP keepalive (`15s` idle, `15s` interval,
    /// `4` probes) and `noDelay = true`.
    public static func make() -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = keepaliveIdle
        tcpOptions.keepaliveInterval = keepaliveInterval
        tcpOptions.keepaliveCount = keepaliveCount
        tcpOptions.noDelay = true
        return NWParameters(tls: nil, tcp: tcpOptions)
    }
}
